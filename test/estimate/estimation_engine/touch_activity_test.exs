defmodule Estimate.EstimationEngine.TouchActivityTest do
  # Working inside an estimation (epics, tasks, hours, roles) moves the
  # estimation's `updated_at` — at most once a minute, in a statement of its
  # own after the change has committed. Not async: a global telemetry handler
  # captures every Repo query in one of the tests.
  use Estimate.DataCase, async: false

  import Ecto.Query
  import Estimate.{AccountsFixtures, EstimationEngineFixtures, MCPFixtures, PortfolioFixtures}
  import Estimate.MCPTestHelpers

  alias Estimate.{EstimationEngine, Portfolio}
  alias Estimate.EstimationEngine.{Estimation, EstimationRole, Estimations, Helpers}
  alias EstimateWeb.MCP.Tools.SetTaskEffort

  @two_hours 2 * 3600

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    estimation = estimation_fixture(project)
    epic = epic_fixture(estimation)
    other_epic = epic_fixture(estimation)
    task = task_fixture(epic)

    {:ok, role} =
      EstimationEngine.create_role(%{
        "estimation_id" => estimation.id,
        "name" => "Backend",
        "abbreviation" => "BE"
      })

    {:ok, other_role} =
      EstimationEngine.create_role(%{
        "estimation_id" => estimation.id,
        "name" => "Frontend",
        "abbreviation" => "FE"
      })

    {:ok, _} = EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: "3"})

    age(estimation.id)

    %{
      owner: owner,
      org: org,
      project: project,
      estimation: estimation,
      epic: epic,
      other_epic: other_epic,
      task: task,
      role: role,
      other_role: other_role
    }
  end

  defp age(estimation_id, seconds \\ @two_hours) do
    past = DateTime.add(DateTime.utc_now(), -seconds) |> DateTime.truncate(:second)

    Estimate.Repo.update_all(from(e in Estimation, where: e.id == ^estimation_id),
      set: [updated_at: past]
    )

    past
  end

  defp updated_at(estimation_id) do
    Estimate.Repo.without_rls(fn ->
      Estimate.Repo.one!(
        from(e in Estimation, where: e.id == ^estimation_id, select: e.updated_at)
      )
    end)
  end

  defp fresh?(%DateTime{} = at), do: DateTime.diff(DateTime.utc_now(), at) in -2..10

  # The request shape: estimate_app role on the connection, org/user only in
  # the process dictionary (as OrgAuth / MCP.Scope leave them).
  defp act_as(org, user) do
    Estimate.Repo.assume_app_role()
    Estimate.Repo.put_org_id(org.id)
    Estimate.Repo.put_user_id(user.id)
  end

  @mutations [
    :create_epic,
    :update_epic,
    :delete_epic,
    :reorder_epics,
    :create_task,
    :create_task_with_estimates,
    :update_task,
    :delete_task,
    :reorder_tasks,
    :upsert_estimate_create,
    :upsert_estimate_update,
    :upsert_estimate_with_estimation_id,
    :create_role,
    :update_role,
    :delete_role,
    :reorder_roles
  ]

  defp mutate(:create_epic, c) do
    {:ok, _} =
      EstimationEngine.create_epic(%{"name" => "New", "estimation_id" => c.estimation.id})
  end

  defp mutate(:update_epic, c),
    do: {:ok, _} = EstimationEngine.update_epic(c.epic, %{"name" => "Renamed"})

  defp mutate(:delete_epic, c), do: {:ok, _} = EstimationEngine.delete_epic(c.other_epic)

  defp mutate(:reorder_epics, c),
    do: {:ok, _} = EstimationEngine.reorder_epics(c.estimation.id, [c.other_epic.id, c.epic.id])

  defp mutate(:create_task, c),
    do: {:ok, _} = EstimationEngine.create_task(%{"name" => "New", "epic_id" => c.epic.id})

  defp mutate(:create_task_with_estimates, c) do
    {:ok, _} =
      EstimationEngine.create_task_with_estimates(c.epic.id, %{"name" => "New"}, %{c.role.id => 4})
  end

  defp mutate(:update_task, c),
    do: {:ok, _} = EstimationEngine.update_task(c.task, %{"name" => "Renamed"})

  defp mutate(:delete_task, c), do: {:ok, _} = EstimationEngine.delete_task(c.task)

  defp mutate(:reorder_tasks, c) do
    second = task_fixture(c.epic)
    age(c.estimation.id)
    {:ok, _} = EstimationEngine.reorder_tasks(c.epic.id, [second.id, c.task.id])
  end

  defp mutate(:upsert_estimate_create, c),
    do:
      {:ok, _} = EstimationEngine.upsert_task_estimate(c.task.id, c.other_role.id, %{hours: "2"})

  defp mutate(:upsert_estimate_update, c),
    do: {:ok, _} = EstimationEngine.upsert_task_estimate(c.task.id, c.role.id, %{hours: "9"})

  defp mutate(:upsert_estimate_with_estimation_id, c) do
    {:ok, _} =
      EstimationEngine.upsert_task_estimate(c.task.id, c.role.id, %{hours: "9"}, c.estimation.id)
  end

  defp mutate(:create_role, c) do
    {:ok, _} =
      EstimationEngine.create_role(%{
        "estimation_id" => c.estimation.id,
        "name" => "QA",
        "abbreviation" => "QA"
      })
  end

  defp mutate(:update_role, c),
    do: {:ok, _} = EstimationEngine.update_role(c.role, %{"name" => "Renamed"})

  defp mutate(:delete_role, c), do: {:ok, _} = EstimationEngine.delete_role(c.other_role)

  defp mutate(:reorder_roles, c) do
    all_ids =
      Estimate.Repo.all(
        from(r in EstimationRole, where: r.estimation_id == ^c.estimation.id, select: r.id)
      )

    :ok = EstimationEngine.reorder_roles(c.estimation.id, Enum.reverse(all_ids))
  end

  describe "every change to an estimation's content moves updated_at" do
    for name <- @mutations do
      test "#{name}", ctx do
        mutate(unquote(name), ctx)

        assert fresh?(updated_at(ctx.estimation.id))
      end
    end
  end

  describe "throttle and exclusions" do
    test "a second change within a minute leaves updated_at untouched", ctx do
      {:ok, _} = EstimationEngine.update_epic(ctx.epic, %{"name" => "One"})
      first = updated_at(ctx.estimation.id)
      assert fresh?(first)

      # Pushed back 30 s: still inside the throttle window, so a second change
      # must not touch it.
      within_window = age(ctx.estimation.id, 30)
      {:ok, _} = EstimationEngine.update_epic(ctx.epic, %{"name" => "Two"})

      assert updated_at(ctx.estimation.id) == within_window
    end

    test "a change after the throttle window touches again", ctx do
      age(ctx.estimation.id, 90)
      {:ok, _} = EstimationEngine.update_epic(ctx.epic, %{"name" => "Two"})

      assert fresh?(updated_at(ctx.estimation.id))
    end

    test "a failed change does not touch", ctx do
      past = updated_at(ctx.estimation.id)

      assert {:error, _} =
               EstimationEngine.create_epic(%{"name" => "", "estimation_id" => ctx.estimation.id})

      assert {:error, _} = EstimationEngine.update_epic(ctx.epic, %{"name" => ""})
      assert {:error, _} = EstimationEngine.update_task(ctx.task, %{"name" => ""})

      assert {:error, _} =
               EstimationEngine.upsert_task_estimate(ctx.task.id, ctx.role.id, %{hours: "-1"})

      assert updated_at(ctx.estimation.id) == past
    end

    test "a soft-deleted estimation is not touched", ctx do
      Estimate.Repo.update_all(from(e in Estimation, where: e.id == ^ctx.estimation.id),
        set: [deleted_at: DateTime.utc_now() |> DateTime.truncate(:second)]
      )

      past = updated_at(ctx.estimation.id)
      {:ok, _} = EstimationEngine.update_epic(ctx.epic, %{"name" => "Renamed"})

      assert updated_at(ctx.estimation.id) == past
    end

    test "touch_activity/1 returns :ok for an unknown id", _ctx do
      assert :ok = Estimations.touch_activity(Ecto.UUID.generate())
    end

    test "touch_activity/1 swallows a failure (malformed id) and returns :ok", _ctx do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert :ok = Estimations.touch_activity("not-a-uuid")
        end)

      assert log =~ "touch_activity failed"
    end

    test "the broadcast is delivered even when the activity touch fails", ctx do
      # A malformed id makes the touch raise (and be swallowed); the event goes
      # out first. broadcast_from excludes the sender, so announce from a task.
      :ok = EstimationEngine.subscribe("not-a-uuid")

      ExUnit.CaptureLog.capture_log(fn ->
        Task.async(fn -> Helpers.announce_change("not-a-uuid", {:probe, ctx.epic.id}) end)
        |> Task.await()
      end)

      assert_received {:probe, _}
    end

    test "the broadcast goes out before the touch statement", ctx do
      :ok = EstimationEngine.subscribe(ctx.estimation.id)
      age(ctx.estimation.id)
      parent = self()

      # Telemetry runs in the announcing process: the UPDATE reports itself to
      # the test process, and the mailbox order is the order of sending.
      handler_id = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler_id,
        [:estimate, :repo, :query],
        fn _event, _m, %{query: sql}, _config ->
          if sql =~ ~s(UPDATE "estimations"), do: send(parent, {:touch_ran, self()})
        end,
        nil
      )

      Task.async(fn -> Helpers.announce_change(ctx.estimation.id, {:probe, 1}) end)
      |> Task.await()

      :telemetry.detach(handler_id)

      assert {:messages, [{:probe, 1}, {:touch_ran, _}]} = Process.info(self(), :messages)
    end
  end

  describe "statement order" do
    defp capture_sql(fun) do
      test_pid = self()
      handler_id = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler_id,
        [:estimate, :repo, :query],
        fn _event, _measurements, %{query: sql}, _config ->
          # The handler runs in the process that issued the statement: keep only
          # the test process's own (async re-indexing issues its own begin/commit).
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

    # Transaction nesting depth right before the statement at `index`.
    defp depth_before(statements, index) do
      statements
      |> Enum.take(index)
      |> Enum.reduce(0, fn sql, depth ->
        cond do
          sql =~ ~r/^begin/i -> depth + 1
          sql =~ ~r/^(commit|rollback)/i -> depth - 1
          true -> depth
        end
      end)
    end

    test "upsert_task_estimate: UPDATE estimations comes after the edit, outside any transaction",
         ctx do
      statements =
        capture_sql(fn ->
          {:ok, _} =
            EstimationEngine.upsert_task_estimate(ctx.task.id, ctx.role.id, %{hours: "9"})
        end)

      edit = Enum.find_index(statements, &(&1 =~ ~s(UPDATE "task_estimates")))
      touch = Enum.find_index(statements, &(&1 =~ ~s(UPDATE "estimations")))

      assert edit && touch
      assert edit < touch
      assert depth_before(statements, touch) == 0
    end

    test "a reorder pays one org context for reorder and touch together", ctx do
      act_as(ctx.org, ctx.owner)

      statements =
        capture_sql(fn ->
          {:ok, _} =
            EstimationEngine.reorder_epics(ctx.estimation.id, [ctx.other_epic.id, ctx.epic.id])
        end)

      # one set + one restore, not one pair for the reorder and another for the touch
      assert Enum.count(statements, &(&1 =~ "set_config")) == 2
    end

    test "create_task_with_estimates: UPDATE estimations comes after the transaction commits",
         ctx do
      statements =
        capture_sql(fn ->
          {:ok, _} =
            EstimationEngine.create_task_with_estimates(ctx.epic.id, %{"name" => "New"}, %{
              ctx.role.id => 4
            })
        end)

      insert = Enum.find_index(statements, &(&1 =~ ~s(INSERT INTO "task_estimates")))
      commit = Enum.find_index(statements, &(&1 =~ ~r/^commit/i))
      touch = Enum.find_index(statements, &(&1 =~ ~s(UPDATE "estimations")))

      assert insert && commit && touch
      assert insert < commit and commit < touch
      assert depth_before(statements, touch) == 0
    end
  end

  describe "row-level security (request shape)" do
    test "an editor collaborator editing hours moves updated_at", ctx do
      editor = user_fixture()
      _ = membership_fixture(editor, ctx.org, "member")
      {:ok, _} = Portfolio.add_collaborator(ctx.project.id, editor.id, "editor")

      act_as(ctx.org, editor)

      assert {:ok, _} =
               EstimationEngine.upsert_task_estimate(ctx.task.id, ctx.role.id, %{hours: "11"})

      assert fresh?(updated_at(ctx.estimation.id))
    end

    test "touch_activity/1 for a project the caller cannot access changes nothing", ctx do
      outsider = user_fixture()
      _ = membership_fixture(outsider, ctx.org, "member")
      past = updated_at(ctx.estimation.id)

      act_as(ctx.org, outsider)

      assert :ok = Estimations.touch_activity(ctx.estimation.id)
      assert updated_at(ctx.estimation.id) == past
    end
  end

  describe "dashboard ordering" do
    test "an old estimation whose hours were edited leads 'recent' but not 'newest'", ctx do
      old = ctx.estimation
      newer = estimation_fixture(ctx.project)

      long_ago = DateTime.add(DateTime.utc_now(), -10 * 86_400) |> DateTime.truncate(:second)
      day_ago = DateTime.add(DateTime.utc_now(), -86_400) |> DateTime.truncate(:second)

      Estimate.Repo.update_all(from(e in Estimation, where: e.id == ^old.id),
        set: [inserted_at: long_ago, updated_at: long_ago]
      )

      Estimate.Repo.update_all(from(e in Estimation, where: e.id == ^newer.id),
        set: [inserted_at: day_ago, updated_at: day_ago]
      )

      ids = fn list -> Enum.map(list, & &1.id) end

      assert ids.(Estimations.list_estimations_for_org(ctx.org.id)) == [
               newer.id,
               old.id
             ]

      {:ok, _} = EstimationEngine.upsert_task_estimate(ctx.task.id, ctx.role.id, %{hours: "12"})

      assert ids.(Estimations.list_estimations_for_org(ctx.org.id)) == [
               old.id,
               newer.id
             ]

      assert ids.(Estimations.list_estimations_for_org(ctx.org.id, order_by: :inserted_at)) == [
               newer.id,
               old.id
             ]
    end
  end

  describe "MCP write tool" do
    test "set_task_effort moves updated_at", ctx do
      enable_mcp_write(ctx.org)

      assert {:reply, resp, _} =
               SetTaskEffort.execute(
                 %{task_id: ctx.task.id, role: "BE", hours: 7.0},
                 mcp_frame(ctx.owner, ctx.org, "owner")
               )

      refute resp.isError
      assert json_content(resp)["hours"] == "7"
      assert fresh?(updated_at(ctx.estimation.id))
    end
  end
end
