defmodule EstimateWeb.LiveAccessTest do
  # Not async: the query-count test attaches a global telemetry handler.
  use EstimateWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures
  import Estimate.PortfolioFixtures

  alias Estimate.Accounts.Membership
  alias Estimate.{Organizations, Portfolio, Repo}

  @reload_flash "Your access has changed — the page was reloaded."

  defp members_path(org), do: ~p"/org/#{org.id}/settings/members"
  defp customers_path(org), do: ~p"/org/#{org.id}/customers"

  defp setup_org(_) do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{org: org, owner: owner}
  end

  defp add_member(org, role) do
    user = user_fixture()
    %{user: user, membership: membership_fixture(user, org, role)}
  end

  describe "Organizations.live_access/3" do
    setup :setup_org

    test "member without a project", %{org: org} do
      %{user: user} = add_member(org, "member")
      assert Organizations.live_access(user.id, org.id) == {"member", nil}
    end

    test "non-member", %{org: org} do
      assert Organizations.live_access(user_fixture().id, org.id) == {nil, nil}
    end

    test "member with a collaborator row on the project", %{org: org, owner: owner} do
      %{user: user} = add_member(org, "member")
      project = project_fixture(customer_fixture(org), owner)
      {:ok, _} = Portfolio.add_collaborator(project.id, user.id, "editor")

      assert Organizations.live_access(user.id, org.id, project.id) == {"member", "editor"}
    end

    test "member without a collaborator row on the tracked project", %{org: org, owner: owner} do
      %{user: user} = add_member(org, "member")
      project = project_fixture(customer_fixture(org), owner)

      assert Organizations.live_access(user.id, org.id, project.id) == {"member", nil}
    end

    test "issues exactly one query", %{org: org, owner: owner} do
      %{user: user} = add_member(org, "member")
      project = project_fixture(customer_fixture(org), owner)

      test_pid = self()
      handler_id = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler_id,
        [:estimate, :repo, :query],
        fn _event, _measurements, %{query: sql}, _config -> send(test_pid, {:sql, sql}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      Organizations.live_access(user.id, org.id, project.id)

      assert [_one] = drain_sql([])
    end
  end

  describe "stale role" do
    setup :setup_org

    test "demoted admin: approve_request is dropped and the page reloads", %{
      conn: conn,
      org: org
    } do
      %{user: admin, membership: admin_membership} = add_member(org, "admin")
      requester = user_fixture()
      {:ok, request} = Organizations.create_join_request(requester.id, org.id)

      {:ok, view, _} = live(log_in_user(conn, admin), members_path(org))
      {:ok, _} = Organizations.update_membership_role(admin_membership, "member")

      render_click(view, "approve_request", %{"id" => request.id})

      assert Repo.reload!(request).status == "pending"
      assert Organizations.get_user_membership(requester.id, org.id) == nil

      {path, flash} = assert_redirect(view)
      assert path == members_path(org)
      assert flash["info"] == @reload_flash

      {:ok, fresh, _} = live(log_in_user(conn, admin), members_path(org))
      refute has_element?(fresh, "[phx-click=approve_request]")
    end

    test "removed member: next event ends at the not-a-member redirect", %{conn: conn, org: org} do
      %{user: member, membership: membership} = add_member(org, "member")

      {:ok, view, _} = live(log_in_user(conn, member), customers_path(org))
      {:ok, _} = Organizations.delete_membership(membership)

      render_hook(view, "validate", %{"customer" => %{"name" => "x"}})

      {path, flash} = assert_redirect(view)
      assert path == customers_path(org)
      assert flash["info"] == @reload_flash

      # The navigation re-mounts the page; OrgAuth turns the non-member away.
      assert {:error, {:redirect, %{to: "/organizations", flash: remount_flash}}} =
               live(log_in_user(conn, member), path)

      assert remount_flash["error"] == "You don't have access to this organization."
    end

    test "promoted member: page reloads and shows admin controls", %{conn: conn, org: org} do
      %{user: member, membership: membership} = add_member(org, "member")

      {:ok, view, _} = live(log_in_user(conn, member), members_path(org))
      refute has_element?(view, ~s(form[phx-submit="send_invite"]))
      {:ok, _} = Organizations.update_membership_role(membership, "admin")

      render_click(view, "switch_tab", %{"tab" => "invites"})

      {path, flash} = assert_redirect(view)
      assert path == members_path(org)
      assert flash["info"] == @reload_flash

      {:ok, fresh, _} = live(log_in_user(conn, member), path)
      assert has_element?(fresh, ~s(form[phx-submit="send_invite"]))
    end

    test "demoted admin: live patch (handle_params) is refused the same way", %{
      conn: conn,
      org: org
    } do
      %{user: admin, membership: membership} = add_member(org, "admin")

      {:ok, view, _} = live(log_in_user(conn, admin), customers_path(org))
      {:ok, _} = Organizations.update_membership_role(membership, "member")

      render_patch(view, ~p"/org/#{org.id}/customers/new")

      {_path, flash} = assert_redirect(view)
      assert flash["info"] == @reload_flash
    end

    test "the reload keeps the query string", %{conn: conn, org: org} do
      %{user: member, membership: membership} = add_member(org, "member")
      path = customers_path(org) <> "?watchtower=missing_description"

      {:ok, view, _} = live(log_in_user(conn, member), path)
      {:ok, _} = Organizations.update_membership_role(membership, "admin")

      render_hook(view, "validate", %{"customer" => %{}})

      {to, _flash} = assert_redirect(view)
      assert to == path
    end
  end

  describe "current role" do
    setup :setup_org

    test "unchanged user: events are handled, no redirect", %{conn: conn, org: org, owner: owner} do
      {:ok, view, _} = live(log_in_user(conn, owner), members_path(org))

      for tab <- Enum.take(Stream.cycle(~w(invites requests members)), 9) do
        render_click(view, "switch_tab", %{"tab" => tab})
      end

      render_click(view, "switch_tab", %{"tab" => "members"})

      refute_redirected(view)
      assert :sys.get_state(view.pid).socket.assigns.current_tab == :members
    end

    test "ownership transfer: the former owner's page keeps working without a reload loop", %{
      conn: conn,
      org: org,
      owner: owner
    } do
      %{membership: target} = add_member(org, "member")

      {:ok, view, _} = live(log_in_user(conn, owner), members_path(org))
      render_click(view, "confirm_transfer_ownership", %{"id" => target.id})
      render_click(view, "transfer_ownership", %{})

      assert Repo.get_by!(Membership, user_id: owner.id, organization_id: org.id).role == "admin"

      render_click(view, "switch_tab", %{"tab" => "invites"})
      render_click(view, "switch_tab", %{"tab" => "members"})

      refute_redirected(view)
      assert :sys.get_state(view.pid).socket.assigns.current_tab == :members
    end
  end

  describe "track_project/3" do
    setup :setup_org

    defp bare_socket(user, org, org_role) do
      %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, current_user: user, org_id: org.id},
        private: %{live_access: {org_role, nil}}
      }
    end

    test "stores the project id and the given collaborator's role, keeping the org role", %{
      org: org,
      owner: owner
    } do
      %{user: user} = add_member(org, "member")
      project = project_fixture(customer_fixture(org), owner)
      {:ok, collab} = Portfolio.add_collaborator(project.id, user.id, "editor")

      tracked =
        EstimateWeb.LiveAccess.track_project(bare_socket(user, org, "member"), project.id, collab)

      assert tracked.private.live_access == {"member", "editor"}
      assert tracked.private.live_access_project_id == project.id
    end

    test "a nil collaborator is stored as no project role", %{org: org, owner: owner} do
      %{user: user} = add_member(org, "admin")
      project = project_fixture(customer_fixture(org), owner)

      tracked =
        EstimateWeb.LiveAccess.track_project(bare_socket(user, org, "admin"), project.id, nil)

      assert tracked.private.live_access == {"admin", nil}
    end

    test "stores the role it was given even when the database says otherwise; the first event reloads",
         %{org: org, owner: owner} do
      %{user: user} = add_member(org, "member")
      project = project_fixture(customer_fixture(org), owner)
      {:ok, collab} = Portfolio.add_collaborator(project.id, user.id, "editor")
      # the page read the "editor" row, then the database changed
      {:ok, _} = Portfolio.update_collaborator_role(collab, "viewer")

      tracked =
        EstimateWeb.LiveAccess.track_project(bare_socket(user, org, "member"), project.id, collab)

      assert tracked.private.live_access == {"member", "editor"}
      assert Organizations.live_access(user.id, org.id, project.id) == {"member", "viewer"}
    end
  end

  defp drain_sql(acc) do
    receive do
      {:sql, sql} -> drain_sql([sql | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
