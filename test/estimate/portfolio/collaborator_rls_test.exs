defmodule Estimate.Portfolio.CollaboratorRlsTest do
  # Who may add, re-role and remove project collaborators, enforced twice:
  #
  # - "request shape": the context functions as a LiveView or MCP request calls
  #   them (app role, ids only in the process dictionary). The acting user is
  #   re-authorized inside the transaction, after the locks, so authority that
  #   was lost after the UI/MCP gate ran cannot make one more change.
  # - "database layer": raw statements on a connection pinned to the app role
  #   and a user context, no application check at all. The RLS write policies
  #   on project_collaborators must refuse on their own.
  #
  # The sandbox rolls back `SET ROLE` and the settings with the test
  # transaction; the process dictionary dies with the test process.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, PortfolioFixtures}
  alias Estimate.Accounts.Membership
  alias Estimate.Portfolio
  alias Estimate.Portfolio.ProjectCollaborator

  setup do
    %{user: admin, organization: org} = user_with_organization_fixture()

    [owner, editor, viewer, plain] =
      for _ <- 1..4 do
        user = user_fixture()
        _ = membership_fixture(user, org)
        user
      end

    # `owner` is a plain org member who created (so owns) the project
    project = project_fixture(customer_fixture(org), owner)
    editor_collab = insert_collab!(project, editor, "editor")
    viewer_collab = insert_collab!(project, viewer, "viewer")

    %{user: other_admin, organization: other_org} = user_with_organization_fixture()

    %{
      org: org,
      admin: admin,
      owner: owner,
      editor: editor,
      viewer: viewer,
      plain: plain,
      project: project,
      owner_collab: Portfolio.get_collaborator(project.id, owner.id),
      editor_collab: editor_collab,
      viewer_collab: viewer_collab,
      other_org: other_org,
      other_admin: other_admin
    }
  end

  # Fixture rows are written as the table owner, before any test assumes the app role.
  defp insert_collab!(project, user, role) do
    Repo.insert!(%ProjectCollaborator{project_id: project.id, user_id: user.id, role: role})
  end

  defp as_request(org, user) do
    Repo.assume_app_role()
    Repo.put_org_id(org.id)
    Repo.put_user_id(user.id)
  end

  defp role_of(%ProjectCollaborator{id: id}) do
    Repo.one(from(pc in ProjectCollaborator, where: pc.id == ^id, select: pc.role))
  end

  describe "request shape: the acting user is re-checked under lock" do
    test "a project owner manages the project's collaborators", ctx do
      as_request(ctx.org, ctx.owner)

      assert {:ok, %{role: "viewer"}} =
               Portfolio.update_collaborator_role(ctx.editor_collab, "viewer")

      assert {:ok, _} = Portfolio.remove_collaborator(ctx.viewer_collab)

      assert {:ok, %{role: "editor"}} =
               Portfolio.add_collaborator(ctx.project.id, ctx.plain.id, "editor")
    end

    test "an org admin manages a project they do not collaborate on", ctx do
      as_request(ctx.org, ctx.admin)

      assert {:ok, %{role: "owner"}} =
               Portfolio.update_collaborator_role(ctx.editor_collab, "owner")

      assert {:ok, _} = Portfolio.add_collaborator(ctx.project.id, ctx.plain.id, "viewer")
      assert {:ok, _} = Portfolio.remove_collaborator(ctx.viewer_collab)
    end

    test "an editor cannot promote, demote, add or remove", ctx do
      as_request(ctx.org, ctx.editor)

      assert {:error, :unauthorized} =
               Portfolio.update_collaborator_role(ctx.viewer_collab, "owner")

      assert {:error, :unauthorized} =
               Portfolio.update_collaborator_role(ctx.editor_collab, "owner")

      assert {:error, :unauthorized} = Portfolio.remove_collaborator(ctx.owner_collab)

      assert {:error, :unauthorized} =
               Portfolio.add_collaborator(ctx.project.id, ctx.plain.id, "owner")

      assert role_of(ctx.viewer_collab) == "viewer"
      assert role_of(ctx.editor_collab) == "editor"
      assert role_of(ctx.owner_collab) == "owner"
      refute Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.plain.id)
    end

    test "an owner demoted after the UI gate ran cannot make one more change", ctx do
      # A second owner demotes `owner` between `owner`'s page load (where
      # can_manage_collaborators was computed) and their click.
      _ = insert_collab!(ctx.project, ctx.plain, "owner")

      Repo.update_all(from(pc in ProjectCollaborator, where: pc.id == ^ctx.owner_collab.id),
        set: [role: "editor"]
      )

      as_request(ctx.org, ctx.owner)

      assert {:error, :unauthorized} =
               Portfolio.update_collaborator_role(ctx.viewer_collab, "owner")

      assert {:error, :unauthorized} = Portfolio.remove_collaborator(ctx.viewer_collab)
      assert role_of(ctx.viewer_collab) == "viewer"
    end

    test "an admin downgraded to member after the UI gate ran cannot make one more change", ctx do
      Repo.update_all(
        from(m in Membership,
          where: m.user_id == ^ctx.admin.id and m.organization_id == ^ctx.org.id
        ),
        set: [role: "member"]
      )

      as_request(ctx.org, ctx.admin)

      assert {:error, :unauthorized} =
               Portfolio.update_collaborator_role(ctx.editor_collab, "owner")

      # Not a collaborator and no longer an admin: the project itself is now
      # invisible under RLS, the same answer as for an unknown project.
      assert {:error, :not_a_member} =
               Portfolio.add_collaborator(ctx.project.id, ctx.plain.id, "owner")

      assert role_of(ctx.editor_collab) == "editor"
      refute Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.plain.id)
    end

    test "another organization's admin cannot touch the project's collaborators", ctx do
      as_request(ctx.other_org, ctx.other_admin)

      assert {:error, :unauthorized} =
               Portfolio.update_collaborator_role(ctx.editor_collab, "owner")

      assert {:error, :unauthorized} = Portfolio.remove_collaborator(ctx.viewer_collab)
      assert role_of(ctx.editor_collab) == "editor"
    end

    test "the acting user's membership is locked before the owner rows, then re-checked", ctx do
      as_request(ctx.org, ctx.owner)

      statements =
        capture_sql(fn ->
          assert {:ok, _} = Portfolio.update_collaborator_role(ctx.editor_collab, "viewer")
        end)

      membership = index_of(statements, &(&1 =~ ~s(FROM "memberships") and &1 =~ "FOR SHARE"))

      owners =
        index_of(statements, &(&1 =~ ~s(FROM "project_collaborators") and &1 =~ "FOR UPDATE"))

      check = index_of(statements, &(&1 =~ "can_manage_project_collaborators"))
      update = index_of(statements, &(&1 =~ ~s(UPDATE "project_collaborators")))

      assert membership < owners and owners < check and check < update
    end

    test "add_collaborator locks the memberships, then the owner rows, then re-checks", ctx do
      as_request(ctx.org, ctx.owner)

      statements =
        capture_sql(fn ->
          assert {:ok, _} = Portfolio.add_collaborator(ctx.project.id, ctx.plain.id, "viewer")
        end)

      membership = index_of(statements, &(&1 =~ ~s(FROM "memberships") and &1 =~ "FOR SHARE"))

      owners =
        index_of(statements, &(&1 =~ ~s(FROM "project_collaborators") and &1 =~ "FOR SHARE"))

      check = index_of(statements, &(&1 =~ "can_manage_project_collaborators"))
      insert = index_of(statements, &(&1 =~ ~s(INSERT INTO "project_collaborators")))

      assert membership < owners and owners < check and check < insert
    end

    # The sandbox gives the test one connection, so two real transactions cannot
    # race here. The concurrent request is played deterministically instead
    # (as in OAuthRefreshRacesTest): right after add_collaborator has taken its
    # membership locks, the actor is demoted, as a demotion that committed just
    # before those locks were granted would be. The re-check runs after the
    # locks and must see it.
    test "an owner demoted while add_collaborator waits for its locks adds no one", ctx do
      as_request(ctx.org, ctx.owner)

      after_statement(~s(FROM "memberships"), fn ->
        # another owner is made, then demotes `owner`
        for {collab, role} <- [{ctx.viewer_collab, "owner"}, {ctx.owner_collab, "editor"}] do
          Repo.update_all(from(pc in ProjectCollaborator, where: pc.id == ^collab.id),
            set: [role: role]
          )
        end
      end)

      assert {:error, :unauthorized} =
               Portfolio.add_collaborator(ctx.project.id, ctx.plain.id, "editor")

      refute Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.plain.id)
    end

    test "an admin downgraded while add_collaborator waits for its locks adds no one", ctx do
      as_request(ctx.org, ctx.admin)

      after_statement(~s(FROM "memberships"), fn ->
        Repo.update_all(
          from(m in Membership,
            where: m.user_id == ^ctx.admin.id and m.organization_id == ^ctx.org.id
          ),
          set: [role: "member"]
        )
      end)

      assert {:error, :unauthorized} =
               Portfolio.add_collaborator(ctx.project.id, ctx.plain.id, "editor")

      refute Repo.get_by(ProjectCollaborator, project_id: ctx.project.id, user_id: ctx.plain.id)
    end
  end

  describe "database layer: RLS write policies without any application check" do
    test "an editor cannot promote themselves or anyone else", ctx do
      setup_rls(ctx.org.id, ctx.editor.id)

      assert {0, _} =
               Repo.update_all(
                 from(pc in ProjectCollaborator, where: pc.project_id == ^ctx.project.id),
                 set: [role: "owner"]
               )

      assert role_of(ctx.editor_collab) == "editor"
      assert role_of(ctx.viewer_collab) == "viewer"
    end

    test "a non-manager cannot delete someone else's row, but may delete their own", ctx do
      setup_rls(ctx.org.id, ctx.viewer.id)

      assert {0, _} =
               Repo.delete_all(
                 from(pc in ProjectCollaborator, where: pc.id == ^ctx.owner_collab.id)
               )

      assert {1, _} =
               Repo.delete_all(
                 from(pc in ProjectCollaborator, where: pc.id == ^ctx.viewer_collab.id)
               )
    end

    test "a project owner's and an org admin's writes go through", ctx do
      setup_rls(ctx.org.id, ctx.owner.id)

      assert {1, _} =
               Repo.update_all(
                 from(pc in ProjectCollaborator, where: pc.id == ^ctx.editor_collab.id),
                 set: [role: "viewer"]
               )

      setup_rls(ctx.org.id, ctx.admin.id)

      assert {1, _} =
               Repo.update_all(
                 from(pc in ProjectCollaborator, where: pc.id == ^ctx.editor_collab.id),
                 set: [role: "owner"]
               )
    end

    test "another organization's admin changes nothing", ctx do
      setup_rls(ctx.other_org.id, ctx.other_admin.id)

      assert {0, _} =
               Repo.update_all(
                 from(pc in ProjectCollaborator, where: pc.project_id == ^ctx.project.id),
                 set: [role: "viewer"]
               )

      assert {0, _} =
               Repo.delete_all(
                 from(pc in ProjectCollaborator, where: pc.project_id == ^ctx.project.id)
               )
    end

    test "a member cannot insert themselves as owner of an existing project", ctx do
      setup_rls(ctx.org.id, ctx.plain.id)

      # The failed statement aborts the sandbox transaction, so it goes last.
      assert_raise Postgrex.Error, ~r/row-level security/, fn ->
        Repo.insert!(%ProjectCollaborator{
          project_id: ctx.project.id,
          user_id: ctx.plain.id,
          role: "owner"
        })
      end
    end

    test "a plain member cannot claim a project that has no collaborators", ctx do
      created_in_an_earlier_transaction!(ctx.project)
      Repo.delete_all(from(pc in ProjectCollaborator, where: pc.project_id == ^ctx.project.id))
      setup_rls(ctx.org.id, ctx.plain.id)

      assert_raise Postgrex.Error, ~r/row-level security/, fn ->
        Repo.insert!(%ProjectCollaborator{
          project_id: ctx.project.id,
          user_id: ctx.plain.id,
          role: "owner"
        })
      end
    end

    test "the only owner leaving does not hand the project to the next member", ctx do
      created_in_an_earlier_transaction!(ctx.project)

      Repo.delete_all(
        from(pc in ProjectCollaborator,
          where: pc.project_id == ^ctx.project.id and pc.user_id != ^ctx.owner.id
        )
      )

      # Deleting one's own row is allowed by RLS (the last-owner guard is
      # application code), so the project is left without collaborators ...
      setup_rls(ctx.org.id, ctx.owner.id)

      assert {1, _} =
               Repo.delete_all(
                 from(pc in ProjectCollaborator, where: pc.id == ^ctx.owner_collab.id)
               )

      # ... but another member cannot then claim it as a "new" project.
      setup_rls(ctx.org.id, ctx.plain.id)

      assert_raise Postgrex.Error, ~r/row-level security/, fn ->
        Repo.insert!(%ProjectCollaborator{
          project_id: ctx.project.id,
          user_id: ctx.plain.id,
          role: "owner"
        })
      end
    end

    test "an org admin can give a project without collaborators an owner", ctx do
      created_in_an_earlier_transaction!(ctx.project)
      Repo.delete_all(from(pc in ProjectCollaborator, where: pc.project_id == ^ctx.project.id))
      setup_rls(ctx.org.id, ctx.admin.id)

      assert %ProjectCollaborator{role: "owner"} =
               Repo.insert!(%ProjectCollaborator{
                 project_id: ctx.project.id,
                 user_id: ctx.plain.id,
                 role: "owner"
               })
    end

    test "the creating transaction is stamped on insert and cannot be rewritten", ctx do
      created_xact = fn ->
        Repo.query!("SELECT created_xact::text FROM projects WHERE id = $1", [
          Ecto.UUID.dump!(ctx.project.id)
        ]).rows
      end

      current = Repo.query!("SELECT pg_current_xact_id()::text").rows
      assert created_xact.() == current

      # Even the table owner cannot move it: the trigger keeps the old value.
      Repo.query!("UPDATE projects SET created_xact = NULL WHERE id = $1", [
        Ecto.UUID.dump!(ctx.project.id)
      ])

      assert created_xact.() == current

      created_in_an_earlier_transaction!(ctx.project)

      Repo.query!("UPDATE projects SET created_xact = pg_current_xact_id() WHERE id = $1", [
        Ecto.UUID.dump!(ctx.project.id)
      ])

      assert created_xact.() == [[nil]]
    end

    test "a plain member still becomes owner of the project they create", ctx do
      customer = customer_fixture(ctx.org)
      as_request(ctx.org, ctx.plain)

      assert {:ok, project} =
               Portfolio.create_project(
                 %{"name" => "Mine"},
                 customer.id,
                 ctx.plain.id,
                 ctx.org.id
               )

      assert %ProjectCollaborator{role: "owner"} =
               Portfolio.get_collaborator(project.id, ctx.plain.id)
    end
  end

  # The whole test runs in one sandbox transaction, so the fixture project was
  # created in the transaction the test is still in: exactly what the
  # new-project claim allows. Make it look like it was created earlier. The
  # stamping trigger refuses to change `created_xact`, so it is switched off
  # (session_replication_role = replica, superuser-only, transaction-local) for
  # this one statement.
  defp created_in_an_earlier_transaction!(project) do
    Repo.query!("SET LOCAL session_replication_role = replica")

    Repo.query!("UPDATE projects SET created_xact = NULL WHERE id = $1", [
      Ecto.UUID.dump!(project.id)
    ])

    Repo.query!("SET LOCAL session_replication_role = origin")
  end

  defp index_of(statements, fun) do
    index = Enum.find_index(statements, fun)
    assert index, "statement not found in:\n" <> Enum.join(statements, "\n")
    index
  end

  # Runs `action` in this test process right after the first statement whose
  # SQL contains `needle`, standing in for a concurrent request. Telemetry
  # handlers are global; only this process's statements count (async test).
  defp after_statement(needle, action) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler_id,
        [:estimate, :repo, :query],
        fn _event, _measurements, %{query: sql}, _config ->
          if self() == test_pid and String.contains?(sql, needle) and
               Process.get(:race_fired) != true do
            Process.put(:race_fired, true)
            action.()
          end
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  defp capture_sql(fun) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:estimate, :repo, :query],
      # The handler is global; only this test process's queries count (async test).
      fn _event, _measurements, %{query: sql}, _config ->
        if self() == test_pid, do: send(test_pid, {:sql, sql})
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler_id)
    end

    drain_sql([])
  end

  defp drain_sql(acc) do
    receive do
      {:sql, sql} -> drain_sql([sql | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
