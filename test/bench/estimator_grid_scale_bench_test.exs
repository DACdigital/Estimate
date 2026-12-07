defmodule EstimateWeb.Bench.EstimatorGridScaleBenchTest do
  @moduledoc """
  Server-side cost of estimator grid updates at two sizes. Run with:

      mix test --include bench test/bench/estimator_grid_scale_bench_test.exs

  Unlike `estimator_grid_bench_test.exs` (which times `render_click/2`, i.e.
  includes the test client re-rendering the whole page to HTML), this one
  reports what a browser actually pays for:

    * server ms: `handle_event` + `render` telemetry spans for client
      events; for PubSub messages, from resuming the (suspended) LiveView to
      the end of its last render. Wall clock, so it moves with machine load.
    * kred: thousands of reductions the LiveView process spent on the
      operation: the BEAM's unit of work, independent of load. Compare runs
      by this column first.
    * diff bytes: the JSON size of every diff/reply the LiveView process sent
      for the operation (traced, `Jason.encode!/1`)

  Each line is the median of `@runs` repetitions (by server time). Record the printed block
  in the commit message of the change it measures.
  """
  use EstimateWeb.ConnCase, async: false
  @moduletag :bench
  @moduletag timeout: :infinity

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, PortfolioFixtures, EstimationEngineFixtures}

  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.TaskEstimate
  alias Estimate.Repo

  @runs 7

  for {epics, tasks} <- [{20, 5}, {50, 20}] do
    @tag epics: epics, tasks_per_epic: tasks
    test "grid update costs, #{epics} epics x #{tasks} tasks", ctx do
      run_bench(ctx)
    end
  end

  defp run_bench(%{conn: conn, epics: n_epics, tasks_per_epic: n_tasks}) do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    est = estimation_fixture(project)
    seed(est, n_epics, n_tasks)

    est = EstimationEngine.get_estimation!(est.id, org.id)
    conn = log_in_user(conn, owner)
    path = ~p"/org/#{org.id}/projects/#{project.id}/estimations/#{est.id}/estimator"
    {:ok, lv, html} = live(conn, path)

    roles = est.roles
    role = hd(roles)
    tasks = Enum.flat_map(est.epics, & &1.tasks)
    epic = Enum.at(est.epics, div(length(est.epics), 2))
    :ok = attach_telemetry(lv.pid)
    :erlang.trace(lv.pid, true, [:send])

    # disjoint slices of the task list, so no operation touches a task an
    # earlier one already changed or deleted
    slice = fn k, i -> Enum.at(tasks, k * div(length(tasks), 5) + i) end

    results = [
      {"cell edit (edit + save)",
       measure_event(lv, fn i ->
         task = slice.(0, i)
         render_click(lv, "edit_estimate", %{"key" => "#{task.id}-#{role.id}"})

         render_click(lv, "save_estimate", %{
           "task-id" => task.id,
           "role-id" => role.id,
           "value" => Integer.to_string(10 + i)
         })
       end)},
      {"remote cell edit (pubsub)",
       measure_info(lv, fn i ->
         task = slice.(1, i)
         estimate = Enum.find(task.estimates, &(&1.estimation_role_id == role.id))
         send(lv.pid, {:estimate_updated, %{estimate | hours: Decimal.new(20 + i)}})
       end)},
      {"remote task rename (pubsub)",
       measure_info(lv, fn i ->
         task = slice.(2, i)
         send(lv.pid, {:task_updated, %{task | name: "Renamed #{i}"}})
       end)},
      # the next two broadcast for real: the test process is not the LiveView
      {"remote task create (pubsub)",
       measure_info(lv, fn i -> task_fixture(epic, %{name: "Remote new #{i}"}) end)},
      {"remote task delete (pubsub)",
       measure_info(lv, fn i -> {:ok, _} = EstimationEngine.delete_task(slice.(3, i)) end)},
      {"add task (modal save)",
       measure_event(lv, fn i ->
         render_click(lv, "add_task", %{"epic-id" => epic.id})
         render_submit(lv, "save_task", %{"task" => %{"name" => "Local new #{i}"}})
       end)},
      {"delete task (confirm)",
       measure_event(lv, fn i ->
         render_click(lv, "confirm_delete_task", %{"id" => slice.(4, i).id})
         render_click(lv, "delete_task", %{})
       end)},
      {"priority toggle (could off+on)",
       measure_event(lv, fn _ ->
         render_click(lv, "toggle_priority", %{"priority" => "could"})
         render_click(lv, "toggle_priority", %{"priority" => "could"})
       end)}
    ]

    :erlang.trace(lv.pid, false, [:send])
    :telemetry.detach({__MODULE__, lv.pid})

    IO.puts("""

    estimator grid scale bench (#{length(tasks)} tasks x #{length(roles)} roles, #{byte_size(html)} B initial HTML, median of #{@runs})
    #{Enum.map_join(results, "\n", &format_line/1)}
    """)

    assert render(lv) =~ "Local new"
  end

  defp format_line({label, {us, red, bytes}}) do
    "  " <>
      String.pad_trailing(label, 30) <>
      String.pad_leading("#{Float.round(us / 1000, 2)} ms", 11) <>
      String.pad_leading("#{div(red, 1000)} kred", 12) <>
      String.pad_leading("#{bytes} B", 11)
  end

  # Every task gets an estimate for every second role, so cells and totals are
  # not all zero; every fourth task is a "could", so the priority toggle hides
  # and shows a quarter of the grid. One insert_all per epic keeps seeding fast.
  defp seed(est, n_epics, n_tasks) do
    roles = Repo.preload(est, :roles).roles |> Enum.take_every(2)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    for e <- 1..n_epics do
      epic = epic_fixture(est, %{name: "Epic #{e}", position: e})

      rows =
        for t <- 1..n_tasks,
            task =
              task_fixture(epic, %{
                name: "Task #{e}.#{t}",
                position: t,
                description: "Note #{e}.#{t}",
                priority: if(rem(t, 4) == 0, do: "could", else: "must")
              }),
            {role, r} <- Enum.with_index(roles) do
          %{
            id: Ecto.UUID.generate(),
            task_id: task.id,
            estimation_role_id: role.id,
            hours: Decimal.new(rem(e + t + r, 9) + 1),
            inserted_at: now,
            updated_at: now
          }
        end

      Repo.insert_all(TaskEstimate, rows)
    end
  end

  # --- measurement ---------------------------------------------------------

  defp attach_telemetry(pid) do
    test = self()

    :telemetry.attach_many(
      {__MODULE__, pid},
      [[:phoenix, :live_view, :handle_event, :stop], [:phoenix, :live_view, :render, :stop]],
      fn event, %{duration: d}, _meta, _ ->
        if self() == pid do
          send(test, {:bench_span, d})

          if Enum.at(event, 2) == :render,
            do: send(test, {:bench_rendered, System.monotonic_time()})
        end
      end,
      nil
    )
  end

  defp measure_event(lv, fun) do
    samples =
      for i <- 0..(@runs - 1) do
        flush(lv.pid)
        r0 = reductions(lv.pid)
        fun.(i)
        r1 = reductions(lv.pid)
        bytes = flush(lv.pid)
        drain_rendered(nil)
        {drain_spans(0), r1 - r0, bytes}
      end

    median(samples)
  end

  # The LiveView is suspended while `cause` runs (a direct send/2, or a
  # context call whose broadcast reaches it), so the clock covers exactly
  # handling the queued message(s) and rendering: from resume to the end of
  # the last render. (`:sys.get_state/1` alone would also time copying the
  # whole LiveView state, estimation included, to the test process.)
  defp measure_info(lv, cause) do
    samples =
      for i <- 0..(@runs - 1) do
        flush(lv.pid)
        drain_spans(0)
        drain_rendered(nil)
        :ok = :sys.suspend(lv.pid)
        cause.(i)
        r0 = reductions(lv.pid)
        t0 = System.monotonic_time()
        :ok = :sys.resume(lv.pid)
        # a cheap system call: answered after the queued messages are handled,
        # without copying the LiveView state the way :sys.get_state/1 does
        {:ok, _} = :sys.statistics(lv.pid, :get)
        r1 = reductions(lv.pid)
        t1 = drain_rendered(nil) || raise "no render for sample #{i}"
        bytes = flush(lv.pid)
        drain_spans(0)
        # keep the test client's DOM in step with the server
        render(lv)
        {t1 - t0, r1 - r0, bytes}
      end

    median(samples)
  end

  defp reductions(pid), do: pid |> Process.info(:reductions) |> elem(1)

  defp drain_rendered(last) do
    receive do
      {:bench_rendered, t} -> drain_rendered(t)
    after
      0 -> last
    end
  end

  defp drain_spans(acc) do
    receive do
      {:bench_span, d} -> drain_spans(acc + d)
    after
      0 -> acc
    end
  end

  # Collect every traced send from the LiveView and sum the JSON size of the
  # diffs/replies among them.
  defp flush(pid) do
    ref = :erlang.trace_delivered(pid)

    receive do
      {:trace_delivered, ^pid, ^ref} -> :ok
    end

    collect(pid, 0)
  end

  defp collect(pid, acc) do
    receive do
      {:trace, ^pid, :send, msg, _to} -> collect(pid, acc + diff_bytes(msg))
    after
      0 -> acc
    end
  end

  defp diff_bytes(%Phoenix.Socket.Reply{payload: payload}), do: json_size(payload)
  defp diff_bytes(%Phoenix.Socket.Message{event: "diff", payload: p}), do: json_size(p)
  defp diff_bytes(_), do: 0

  defp json_size(payload) when payload == %{}, do: 0
  defp json_size(payload), do: payload |> Jason.encode!() |> byte_size()

  defp median(samples) do
    {native, red, bytes} = samples |> Enum.sort() |> Enum.at(div(length(samples), 2))
    {System.convert_time_unit(native, :native, :microsecond), red, bytes}
  end
end
