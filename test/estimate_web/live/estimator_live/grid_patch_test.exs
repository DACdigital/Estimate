defmodule EstimateWeb.EstimatorLive.GridPatchTest do
  @moduledoc """
  `Grid.patch/4` sends only the rows a change affects. The contract that
  matters: after any sequence of changes, the rows in the (test client's)
  DOM are exactly what a fresh mount of the same estimation renders — same
  rows, same order, same markup.
  """
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import EstimateWeb.EstimatorLiveHelpers
  import Estimate.EstimationEngineFixtures, only: [epic_fixture: 2, task_fixture: 2]

  alias Estimate.EstimationEngine
  alias EstimateWeb.EstimatorLive.Grid

  @priorities ~w(must should could wont)

  describe "longest_increasing/1" do
    test "examples" do
      ids = fn keys -> keys |> Enum.with_index() |> Enum.map(fn {k, i} -> {i, k} end) end
      assert Grid.longest_increasing([]) == MapSet.new()
      assert Grid.longest_increasing(ids.([0, 1, 2])) == MapSet.new([0, 1, 2])
      assert MapSet.size(Grid.longest_increasing(ids.([2, 1, 0]))) == 1
      # one row moved to the front: everything else stays
      assert Grid.longest_increasing(ids.([3, 0, 1, 2])) == MapSet.new([1, 2, 3])
    end

    test "is a longest increasing subsequence (against brute force)" do
      :rand.seed(:exsss, {1, 2, 3})

      for _ <- 1..300 do
        n = Enum.random(0..9)
        keys = Enum.take_random(0..20, n)
        items = keys |> Enum.with_index() |> Enum.map(fn {k, i} -> {i, k} end)
        stay = Grid.longest_increasing(items)

        kept = for {id, k} <- items, MapSet.member?(stay, id), do: k
        assert kept == Enum.sort(kept)
        assert length(kept) == brute_lis(keys), inspect(keys)
      end
    end
  end

  defp brute_lis([]), do: 0

  defp brute_lis(keys) do
    keys
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {k, i}, best ->
      prev = for {j, len} <- best, Enum.at(keys, j) < k, do: len
      Map.put(best, i, Enum.max([0 | prev]) + 1)
    end)
    |> Map.values()
    |> Enum.max()
  end

  describe "structural events patch the grid without a reload or a reset" do
    setup :setup_estimator

    setup ctx do
      watch(ctx.lv)
      render(ctx.lv)
      drain()
      :ok
    end

    test "remote task create, rename to another priority, delete", ctx do
      {:ok, task} =
        EstimationEngine.create_task(%{
          "epic_id" => ctx.epic.id,
          "name" => "Remote",
          "position" => 5
        })

      assert render(ctx.lv) =~ "Remote"
      assert_patched(ctx)

      {:ok, _} = EstimationEngine.update_task(task, %{"priority" => "wont"})
      render(ctx.lv)
      assert_patched(ctx)

      {:ok, _} = EstimationEngine.delete_task(task)
      refute render(ctx.lv) =~ "Remote"
      assert_patched(ctx)
      assert_same_as_fresh_mount(ctx)
    end

    test "remote epic create, reorder, delete", ctx do
      {:ok, epic} =
        EstimationEngine.create_epic(%{"name" => "Beta", "estimation_id" => ctx.est.id})

      assert render(ctx.lv) =~ "Beta"
      assert_patched(ctx)

      {:ok, _} = EstimationEngine.reorder_epics(ctx.est.id, [epic.id, ctx.epic.id])
      render(ctx.lv)
      assert_patched(ctx)
      assert_same_as_fresh_mount(ctx)

      {:ok, _} = EstimationEngine.delete_epic(epic)
      refute render(ctx.lv) =~ "Beta"
      assert_patched(ctx)
    end

    test "local add, reorder and delete of tasks", ctx do
      render_click(ctx.lv, "add_task", %{"epic-id" => ctx.epic.id})
      render_submit(ctx.lv, "save_task", %{"task" => %{"name" => "Local"}})
      assert render(ctx.lv) =~ "Local"
      assert_patched(ctx)

      local = Enum.find(hd(assigns(ctx.lv).estimation.epics).tasks, &(&1.name == "Local"))
      ids = [local.id, ctx.task2.id, ctx.task1.id]
      render_hook(ctx.lv, "reorder_tasks", %{"epic_id" => ctx.epic.id, "ids" => ids})
      assert_patched(ctx)

      assert dom_ids(ctx.lv) |> Enum.filter(&String.starts_with?(&1, "task-")) ==
               Enum.map(ids, &"task-#{&1}")

      render_click(ctx.lv, "confirm_delete_task", %{"id" => local.id})
      render_click(ctx.lv, "delete_task", %{})
      refute render(ctx.lv) =~ "Local"
      assert_patched(ctx)
      assert_same_as_fresh_mount(ctx)
    end

    test "a priority filter toggle off sends deletes only", ctx do
      {:ok, _} = EstimationEngine.update_task(ctx.task2, %{"priority" => "could"})
      render(ctx.lv)
      drain()

      render_click(ctx.lv, "toggle_priority", %{"priority" => "could"})
      refute has_element?(ctx.lv, "#task-#{ctx.task2.id}")
      # one visible task left: its epic's subtotal row goes too
      refute has_element?(ctx.lv, "#epic-#{ctx.epic.id}-subtotal")
      assert_patched(ctx)
      assert [] = inserted_ids()

      render_click(ctx.lv, "toggle_priority", %{"priority" => "could"})
      assert has_element?(ctx.lv, "#task-#{ctx.task2.id}")
      assert_patched(ctx)
      assert_same_as_fresh_mount(ctx)
    end

    test "a remote task reorder re-sends only the moved row", ctx do
      c = task_fixture(ctx.epic, %{name: "T-three", position: 2})
      render(ctx.lv)
      drain()

      {:ok, _} = EstimationEngine.reorder_tasks(ctx.epic.id, [c.id, ctx.task1.id, ctx.task2.id])
      render(ctx.lv)
      assert_patched(ctx)
      # position is not rendered: the rows that kept their order are not re-sent
      assert inserted_ids() == ["task-#{c.id}"]
      assert_same_as_fresh_mount(ctx)
    end

    test "a remote epic reorder re-sends only the moved epic's rows", ctx do
      beta = epic_fixture(ctx.est, %{name: "Beta"})
      only = task_fixture(beta, %{name: "B-task"})
      render(ctx.lv)
      drain()

      {:ok, _} = EstimationEngine.reorder_epics(ctx.est.id, [beta.id, ctx.epic.id])
      render(ctx.lv)
      assert_patched(ctx)
      assert Enum.sort(inserted_ids()) == Enum.sort(["epic-#{beta.id}", "task-#{only.id}"])
      assert_same_as_fresh_mount(ctx)
    end

    test "a local task reorder under the priority filter patches with the merged order", ctx do
      [a, b] = [ctx.task1, ctx.task2]
      h = task_fixture(ctx.epic, %{name: "T-hidden", priority: "wont"})
      c = task_fixture(ctx.epic, %{name: "T-three"})
      {:ok, _} = EstimationEngine.reorder_tasks(ctx.epic.id, [a.id, h.id, b.id, c.id])
      render_click(ctx.lv, "toggle_priority", %{"priority" => "wont"})
      refute has_element?(ctx.lv, "#task-#{h.id}")
      drain()

      # the browser sends the visible tasks only
      render_hook(ctx.lv, "reorder_tasks", %{
        "epic_id" => ctx.epic.id,
        "ids" => [c.id, a.id, b.id]
      })

      assert_patched(ctx)
      expected = [c.id, h.id, a.id, b.id]
      assert Enum.map(hd(refetch(ctx.est, ctx.org).epics).tasks, & &1.id) == expected
      assert Enum.map(hd(assigns(ctx.lv).estimation.epics).tasks, & &1.id) == expected

      assert dom_ids(ctx.lv) |> Enum.filter(&String.starts_with?(&1, "task-")) ==
               Enum.map([c, a, b], &"task-#{&1.id}")

      assert_same_as_fresh_mount(ctx)
    end

    test "a local epic reorder under the priority filter patches with the merged order", ctx do
      hidden = epic_fixture(ctx.est, %{name: "Hidden"})
      task_fixture(hidden, %{name: "H-task", priority: "wont"})
      last = epic_fixture(ctx.est, %{name: "Last"})
      task_fixture(last, %{name: "L-task"})
      {:ok, _} = EstimationEngine.reorder_epics(ctx.est.id, [ctx.epic.id, hidden.id, last.id])
      render_click(ctx.lv, "toggle_priority", %{"priority" => "wont"})
      refute has_element?(ctx.lv, "#epic-#{hidden.id}")
      drain()

      render_hook(ctx.lv, "reorder_epics", %{"ids" => [last.id, ctx.epic.id]})

      assert_patched(ctx)
      expected = [last.id, hidden.id, ctx.epic.id]
      assert Enum.map(refetch(ctx.est, ctx.org).epics, & &1.id) == expected
      assert Enum.map(assigns(ctx.lv).estimation.epics, & &1.id) == expected
      assert_same_as_fresh_mount(ctx)
    end
  end

  describe "events the patch cannot apply reload" do
    setup :setup_estimator

    test "an update for a task that is not in memory", ctx do
      watch(ctx.lv)
      render(ctx.lv)
      drain()

      send(ctx.lv.pid, {:task_updated, %{ctx.task1 | id: Ecto.UUID.generate(), name: "Ghost"}})
      _ = :sys.get_state(ctx.lv.pid)
      assert_received {:reloaded, _}
    end

    test "a reorder whose ids do not match the children", ctx do
      watch(ctx.lv)
      render(ctx.lv)
      drain()

      send(ctx.lv.pid, {:tasks_reordered, ctx.epic.id, [ctx.task1.id]})
      _ = :sys.get_state(ctx.lv.pid)
      assert_received {:reloaded, _}
    end
  end

  describe "random sequences of changes (model check)" do
    setup :setup_estimator

    for seed <- 1..4 do
      @tag seed: seed
      test "the grid matches a fresh mount after every step, seed #{seed}", ctx do
        :rand.seed(:exsss, {ctx.seed, 42, 7})

        for e <- 1..2 do
          epic = epic_fixture(ctx.est, %{name: "Seed epic #{e}", position: e})

          for t <- 1..3,
              do: task_fixture(epic, %{name: "S#{e}.#{t}", priority: Enum.random(@priorities)})
        end

        send(ctx.lv.pid, {:estimation_updated, nil})

        for step <- 1..25 do
          op = random_op(ctx, step)
          assert_same_as_fresh_mount(ctx, "seed #{ctx.seed} step #{step}: #{inspect(op)}")
        end
      end
    end
  end

  # --- random operations -----------------------------------------------------

  defp random_op(ctx, step) do
    est = refetch(ctx.est, ctx.org)
    tasks = Enum.flat_map(est.epics, & &1.tasks)
    epic = if est.epics != [], do: Enum.random(est.epics)
    task = if tasks != [], do: Enum.random(tasks)

    ops =
      [:toggle_priority, :remote_create_epic] ++
        if(epic,
          do: [:remote_create_task, :local_add_task, :remote_reorder_epics, :local_reorder_epics],
          else: []
        ) ++
        if(epic && length(est.epics) > 1, do: [:remote_delete_epic], else: []) ++
        if(task,
          do: [
            :remote_delete_task,
            :local_delete_task,
            :remote_priority,
            :remote_estimate,
            :remote_reorder_tasks,
            :local_reorder_tasks
          ],
          else: []
        )

    op = Enum.random(ops)
    run_op(op, ctx, est, epic, task, step)
    op
  end

  defp run_op(:toggle_priority, ctx, _est, _epic, _task, _step),
    do: render_click(ctx.lv, "toggle_priority", %{"priority" => Enum.random(@priorities)})

  defp run_op(:remote_create_epic, _ctx, est, _epic, _task, step),
    do:
      {:ok, _} = EstimationEngine.create_epic(%{"name" => "E#{step}", "estimation_id" => est.id})

  defp run_op(:remote_create_task, _ctx, _est, epic, _task, step) do
    {:ok, _} =
      EstimationEngine.create_task(%{
        "epic_id" => epic.id,
        "name" => "R#{step}",
        "priority" => Enum.random(@priorities),
        "position" => Enum.random([nil, 0, 1, 2, 9])
      })
  end

  defp run_op(:local_add_task, ctx, _est, epic, _task, step) do
    render_click(ctx.lv, "add_task", %{"epic-id" => epic.id})

    render_submit(ctx.lv, "save_task", %{
      "task" => %{"name" => "L#{step}", "priority" => Enum.random(@priorities)}
    })
  end

  defp run_op(:remote_delete_epic, _ctx, _est, epic, _task, _step),
    do: {:ok, _} = EstimationEngine.delete_epic(epic)

  defp run_op(:remote_reorder_epics, _ctx, est, _epic, _task, _step),
    do:
      {:ok, _} =
        EstimationEngine.reorder_epics(est.id, est.epics |> Enum.map(& &1.id) |> Enum.shuffle())

  defp run_op(:local_reorder_epics, ctx, est, _epic, _task, _step),
    do:
      render_hook(ctx.lv, "reorder_epics", %{
        "ids" => est.epics |> Enum.map(& &1.id) |> Enum.shuffle()
      })

  defp run_op(:remote_delete_task, _ctx, _est, _epic, task, _step),
    do: {:ok, _} = EstimationEngine.delete_task(task)

  defp run_op(:local_delete_task, ctx, _est, _epic, task, _step) do
    render_click(ctx.lv, "confirm_delete_task", %{"id" => task.id})
    render_click(ctx.lv, "delete_task", %{})
  end

  defp run_op(:remote_priority, _ctx, _est, _epic, task, _step),
    do: {:ok, _} = EstimationEngine.update_task(task, %{"priority" => Enum.random(@priorities)})

  defp run_op(:remote_estimate, ctx, est, _epic, task, _step) do
    role = Enum.random(est.roles)
    hours = Decimal.new(Enum.random(1..9))

    {:ok, _} =
      EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: hours}, ctx.est.id)
  end

  defp run_op(:remote_reorder_tasks, _ctx, est, _epic, task, _step) do
    epic = Enum.find(est.epics, &(&1.id == task.epic_id))

    {:ok, _} =
      EstimationEngine.reorder_tasks(epic.id, epic.tasks |> Enum.map(& &1.id) |> Enum.shuffle())
  end

  defp run_op(:local_reorder_tasks, ctx, est, _epic, task, _step) do
    epic = Enum.find(est.epics, &(&1.id == task.epic_id))
    ids = epic.tasks |> Enum.map(& &1.id) |> Enum.shuffle()
    render_hook(ctx.lv, "reorder_tasks", %{"epic_id" => epic.id, "ids" => ids})
  end

  # --- assertions ------------------------------------------------------------

  defp dom_rows(lv) do
    lv
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#epics-container > tr")
    |> Enum.map(fn row ->
      [id] = LazyHTML.attribute(row, "id")
      {id, row |> LazyHTML.to_html() |> String.replace(~r/ data-phx-stream="[^"]*"/, "")}
    end)
  end

  defp dom_ids(lv), do: lv |> dom_rows() |> Enum.map(&elem(&1, 0))

  defp assert_same_as_fresh_mount(ctx, label \\ "") do
    enabled = MapSet.to_list(assigns(ctx.lv).enabled_priorities)
    {:ok, fresh, _} = live(ctx.conn, estimator_path(ctx.org, ctx.project, ctx.est))
    render_hook(fresh, "restore_priorities", %{"priorities" => enabled})

    actual = dom_rows(ctx.lv)
    expected = dom_rows(fresh)
    assert Enum.map(actual, &elem(&1, 0)) == Enum.map(expected, &elem(&1, 0)), label
    assert actual == expected, label
    assert assigns(ctx.lv).totals == assigns(fresh).totals, label
  end

  # A reload is `get_estimation!/2` in the LiveView process; of its queries,
  # only the roles preload is not also made by the writes themselves
  # (activity and search bookkeeping read "estimations", creates read
  # "epics"). A reset is a stream diff with the reset flag. Both are traced.
  defp watch(lv) do
    test = self()
    handler = "grid-patch-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:estimate, :repo, :query],
      fn _e, _m, %{source: source, query: query}, _ ->
        if source == "estimation_roles" and String.starts_with?(query, "SELECT") and
             self() == lv.pid,
           do: send(test, {:reloaded, query})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    :erlang.trace(lv.pid, true, [:send])
  end

  defp drain do
    receive do
      {:reloaded, _} -> drain()
      {:trace, _, :send, _, _} -> drain()
    after
      0 -> :ok
    end
  end

  defp assert_patched(ctx) do
    _ = :sys.get_state(ctx.lv.pid)
    refute_received {:reloaded, _}
    streams = traced_streams()
    refute Enum.any?(streams, &match?([_, _, _, true], &1)), "stream was reset"
    Process.put(:last_streams, streams)
  end

  defp inserted_ids do
    for [_ref, inserts | _] <- Process.get(:last_streams, []), [id | _] <- inserts, do: id
  end

  defp traced_streams(acc \\ []) do
    receive do
      {:trace, _, :send, msg, _} -> traced_streams(acc ++ streams_in(msg))
    after
      0 -> acc
    end
  end

  defp streams_in(%Phoenix.Socket.Reply{payload: p}), do: find_streams(p)
  defp streams_in(%Phoenix.Socket.Message{event: "diff", payload: p}), do: find_streams(p)
  defp streams_in(_), do: []

  defp find_streams(%{} = map) do
    own = for {k, v} <- map, k in [:stream, "stream"], do: v
    own ++ Enum.flat_map(map, fn {_k, v} -> find_streams(v) end)
  end

  defp find_streams(list) when is_list(list), do: Enum.flat_map(list, &find_streams/1)
  defp find_streams(_), do: []
end
