defmodule EstimateWeb.LiveAccessProjectTest do
  # Not async: the query-count test attaches a global telemetry handler.
  use EstimateWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Estimate.AccessHelpers
  import Estimate.AccountsFixtures
  import Estimate.PortfolioFixtures
  import Estimate.EstimationEngineFixtures
  import EstimateWeb.EstimatorLiveHelpers

  alias Estimate.Portfolio

  @reload_flash "Your access has changed — the page was reloaded."

  defp project_path(org, project), do: "/org/#{org.id}/projects/#{project.id}"

  defp hours_for(estimation, task_id, role_id) do
    estimation.epics
    |> Enum.flat_map(& &1.tasks)
    |> Enum.find(&(&1.id == task_id))
    |> Map.fetch!(:estimates)
    |> Enum.find(&(&1.estimation_role_id == role_id))
    |> case do
      nil -> nil
      est -> est.hours
    end
  end

  defp save(lv, ctx, value) do
    render_click(lv, "save_estimate", %{
      "task-id" => ctx.task1.id,
      "role-id" => ctx.role.id,
      "value" => value
    })
  end

  # An org member with a collaborator row of `role` on the project. Role
  # changes in the tests go through the context (another user's action).
  defp collaborator(ctx, role) do
    user = user_fixture()
    _ = membership_fixture(user, ctx.org, "member")

    {:ok, collab} =
      without_request_context(fn -> Portfolio.add_collaborator(ctx.project.id, user.id, role) end)

    %{user: user, collab: collab}
  end

  defp mount_estimator(ctx, user),
    do: live(log_in_user(build_conn(), user), estimator_path(ctx.org, ctx.project, ctx.est))

  describe "estimator" do
    setup :setup_estimator

    test "editor demoted to viewer: estimator edit is dropped", ctx do
      %{user: editor, collab: collab} = collaborator(ctx, "editor")
      {:ok, lv, _} = mount_estimator(ctx, editor)

      set_collaborator_role_silently(collab, "viewer")
      save(lv, ctx, "7")

      assert hours_for(refetch(ctx.est, ctx.org), ctx.task1.id, ctx.role.id) == nil

      {path, flash} = assert_redirect(lv)
      assert path == estimator_path(ctx.org, ctx.project, ctx.est)
      assert flash["info"] == @reload_flash
    end

    test "unchanged editor: 50 consecutive events, same process, no reload", ctx do
      %{user: editor} = collaborator(ctx, "editor")
      {:ok, lv, _} = mount_estimator(ctx, editor)
      pid = lv.pid

      for i <- 1..50, do: save(lv, ctx, "#{i}")

      refute_redirected(lv)
      assert lv.pid == pid

      assert Decimal.equal?(
               hours_for(refetch(ctx.est, ctx.org), ctx.task1.id, ctx.role.id),
               Decimal.new(50)
             )
    end

    test "the access check adds exactly one query to an event", ctx do
      %{user: editor} = collaborator(ctx, "editor")
      {:ok, lv, _} = mount_estimator(ctx, editor)

      test_pid = self()
      handler_id = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler_id,
        [:estimate, :repo, :query],
        fn _event, _measurements, %{query: sql}, _config -> send(test_pid, {:sql, sql}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      # edit_estimate only sets an assign: its single query is the access check
      render_click(lv, "edit_estimate", %{"key" => "#{ctx.task1.id}-#{ctx.role.id}"})
      assert [sql] = drain_sql([])
      assert sql =~ "memberships" and sql =~ "project_collaborators"

      # a cell save: exactly one access-check query among its own
      save(lv, ctx, "3")
      sqls = drain_sql([])
      assert Enum.count(sqls, &(&1 =~ "memberships" and &1 =~ "project_collaborators")) == 1
    end
  end

  describe "pushed collaborator changes" do
    setup :setup_estimator

    test "a role change reaches the open estimator tab without any event", ctx do
      %{user: editor, collab: collab} = collaborator(ctx, "editor")
      {:ok, lv, _} = mount_estimator(ctx, editor)

      # the editor's own mount left their context in this process; this is someone else
      {:ok, _} =
        without_request_context(fn -> Portfolio.update_collaborator_role(collab, "viewer") end)

      {path, flash} = assert_redirect(lv)
      assert path == estimator_path(ctx.org, ctx.project, ctx.est)
      assert flash["info"] == @reload_flash
    end

    test "removal from the project reaches the open tab without any event", ctx do
      %{user: editor, collab: collab} = collaborator(ctx, "editor")
      {:ok, lv, _} = mount_estimator(ctx, editor)

      {:ok, _} = without_request_context(fn -> Portfolio.remove_collaborator(collab) end)

      {_path, flash} = assert_redirect(lv)
      assert flash["info"] == @reload_flash
    end
  end

  describe "project page" do
    setup do
      %{user: owner, organization: org} = user_with_organization_fixture()
      project = project_fixture(nil, owner)
      %{org: org, owner: owner, project: project}
    end

    test "collaborator removed from the project: next event ends at the no-access redirect",
         ctx do
      %{user: user, collab: collab} = collaborator(ctx, "viewer")
      {:ok, lv, _} = live(log_in_user(build_conn(), user), project_path(ctx.org, ctx.project))

      remove_collaborator_silently(collab)
      render_hook(lv, "validate", %{"project" => %{"name" => "x"}})

      {path, flash} = assert_redirect(lv)
      assert path == project_path(ctx.org, ctx.project)
      assert flash["info"] == @reload_flash

      assert {:error, {:redirect, %{to: to, flash: remount_flash}}} =
               live(log_in_user(build_conn(), user), path)

      assert to == "/org/#{ctx.org.id}/projects"
      assert remount_flash["error"] == "You don't have access to this project."
    end

    test "collaborator added as owner while the page is open: reload shows the delete control",
         ctx do
      %{user: user, collab: collab} = collaborator(ctx, "editor")
      {:ok, lv, _} = live(log_in_user(build_conn(), user), project_path(ctx.org, ctx.project))
      refute has_element?(lv, ~s([phx-click="confirm_delete_project"]))

      set_collaborator_role_silently(collab, "owner")
      render_hook(lv, "validate", %{"project" => %{"name" => "x"}})

      {path, _flash} = assert_redirect(lv)
      {:ok, fresh, _} = live(log_in_user(build_conn(), user), path)
      assert has_element?(fresh, ~s([phx-click="confirm_delete_project"]))
    end
  end

  describe "new-estimation dialog" do
    setup do
      %{user: owner, organization: org} = user_with_organization_fixture()
      project = project_fixture(nil, owner)
      _ = estimation_fixture(project)
      viewer = user_fixture()
      _ = membership_fixture(viewer, org, "member")
      {:ok, _} = Portfolio.add_collaborator(project.id, viewer.id, "viewer")
      %{org: org, owner: owner, project: project, viewer: viewer}
    end

    test "viewer opening the new-estimation route is patched away with an error", ctx do
      base = project_path(ctx.org, ctx.project)

      conn = log_in_user(build_conn(), ctx.viewer)

      assert {:error, {:live_redirect, %{to: to, flash: %{"error" => "Not authorized"}}}} =
               live(conn, base <> "/estimations/new")

      assert to == base <> "/estimations"

      {:ok, lv, _} = live(conn, to)
      refute has_element?(lv, "#new-estimation-modal")
    end

    test "viewer's forged open_estimation_modal is refused", ctx do
      base = project_path(ctx.org, ctx.project)
      {:ok, lv, _} = live(log_in_user(build_conn(), ctx.viewer), base <> "/estimations")

      assert render_click(lv, "open_estimation_modal", %{}) =~ "Not authorized"
      refute has_element?(lv, "#new-estimation-modal")
    end

    test "viewer promoted to editor in-session: the page reloads, then the dialog opens", ctx do
      base = project_path(ctx.org, ctx.project)
      {:ok, lv, _} = live(log_in_user(build_conn(), ctx.viewer), base <> "/estimations")

      collab = Portfolio.get_collaborator(ctx.project.id, ctx.viewer.id)
      set_collaborator_role_silently(collab, "editor")

      render_click(lv, "open_estimation_modal", %{})
      {path, flash} = assert_redirect(lv)
      assert flash["info"] == @reload_flash

      {:ok, fresh, _} = live(log_in_user(build_conn(), ctx.viewer), path)
      render_click(fresh, "open_estimation_modal", %{})
      assert has_element?(fresh, "#new-estimation-modal")
    end

    test "editor still opens the dialog", ctx do
      base = project_path(ctx.org, ctx.project)
      {:ok, lv, _} = live(log_in_user(build_conn(), ctx.owner), base <> "/estimations")

      render_click(lv, "open_estimation_modal", %{})
      assert has_element?(lv, "#new-estimation-modal")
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
