defmodule EstimateWeb.EstimatorLive.Grid do
  @moduledoc """
  Owner of the estimator's `:rows` stream and its derived assigns
  (`:totals`, `:grid_empty?`). Every stream mutation goes through here so
  the update matrix (spec 3C) has one implementation.

  Three ways to update the grid, cheapest first:

    * `upsert_task/2`, `upsert_epic_header/2`, `refresh_editing/3` re-insert
      rows the caller names (cell edits, renames);
    * `patch/4` compares the grid before and after any change to
      `@estimation` or the priority filter and sends only the rows that
      differ: deleted, inserted at their index, updated in place, or moved;
    * `reset/1` re-sends every row (role, currency and all-in rate changes,
      where every row changes anyway).

  `stream_insert/3` with the default `at: -1` APPENDS any dom_id not
  currently rendered; every targeted update must therefore only touch rows
  already in the DOM, or fall back to `reset/1`.

  Reads: `:estimation`, `:enabled_priorities`, `:show_all_in_rates`.
  Writes: stream `:rows`, `:totals`, `:grid_empty?`.
  """
  import Phoenix.Component, only: [assign: 3]

  import Phoenix.LiveView,
    only: [
      stream: 4,
      stream_configure: 3,
      stream_insert: 3,
      stream_insert: 4,
      stream_delete_by_dom_id: 3
    ]

  import EstimateWeb.EstimatorLive.Helpers, only: [display_roles: 2]
  alias EstimateWeb.EstimatorLive.{Authz, Rows, Totals}

  @doc "Configure the stream (once, in mount) and render the initial rows."
  def init(socket) do
    socket
    |> stream_configure(:rows, dom_id: & &1.id)
    |> reset()
  end

  @doc "Rebuild every row and every total from `@estimation` and the view state."
  def reset(socket) do
    estimation = socket.assigns.estimation
    view = Rows.view(socket.assigns)
    # Filtered once, shared by the row builder and the totals — the two used
    # to each filter the estimation's epics independently.
    filtered = Rows.filtered_epics(estimation, view.enabled_priorities)
    rows = Rows.build_from_filtered(filtered, estimation, view)

    socket
    |> stream(:rows, rows, reset: true)
    |> assign_totals(filtered, view)
    |> assign(:grid_empty?, rows == [])
  end

  @doc false
  def assign_totals(socket, filtered_epics, view) do
    assign(
      socket,
      :totals,
      Totals.compute(filtered_epics, socket.assigns.estimation.roles, view.show_all_in_rates)
    )
  end

  @doc """
  Re-insert the task's row (+ its epic subtotal) and recompute totals. A
  task the priority filter hides has no row and adds nothing to the totals,
  so there is nothing to send; a task that is not in `@estimation` at all
  means the caller's patch went wrong, and the grid is rebuilt.
  """
  def upsert_task(socket, task_id) do
    estimation = socket.assigns.estimation
    view = Rows.view(socket.assigns)
    filtered = Rows.filtered_epics(estimation, view.enabled_priorities)

    case Rows.for_task(estimation, view, task_id) do
      [] ->
        if Authz.find_task(estimation, task_id), do: socket, else: reset(socket)

      rows ->
        rows
        |> Enum.reduce(socket, &stream_insert(&2, :rows, &1))
        |> assign_totals(filtered, view)
    end
  end

  @doc """
  Bring the rendered rows from what `old_estimation` under `old_view` showed
  to what `@estimation` under the current view shows, sending only the
  difference:

    * rows that disappeared are deleted;
    * new rows are inserted at their index;
    * rows whose content changed are re-inserted in place;
    * rows whose order changed are moved (deleted and inserted at their new
      index) — only those outside the longest run that kept its order.

  Falls back to `reset/1` when the columns or every row's numbers change
  (roles, currency, all-in rates).

  Options:

    * `:moved` — row ids whose place in the browser's DOM is unknown, e.g.
      rows the user just dragged (the client moved them before the server
      saw the reorder). They are always re-inserted at their index.
  """
  def patch(socket, old_estimation, old_view, opts \\ []) do
    estimation = socket.assigns.estimation
    view = Rows.view(socket.assigns)

    if old_estimation.roles != estimation.roles or
         old_estimation.currency != estimation.currency or
         old_view.show_all_in_rates != view.show_all_in_rates do
      reset(socket)
    else
      do_patch(socket, Rows.specs(old_estimation, old_view), estimation, view, opts)
    end
  end

  defp do_patch(socket, old_specs, estimation, view, opts) do
    filtered = Rows.filtered_epics(estimation, view.enabled_priorities)
    new_specs = Rows.specs_from_filtered(filtered)
    moved = MapSet.new(Keyword.get(opts, :moved, []))

    old = old_specs |> Enum.with_index() |> Map.new(fn {s, i} -> {Rows.spec_id(s), {i, s}} end)

    # rows present before and after, in their new order, keyed by old index
    retained =
      for spec <- new_specs,
          id = Rows.spec_id(spec),
          {i, _} <- [Map.get(old, id)],
          not MapSet.member?(moved, id),
          do: {id, i}

    stay = longest_increasing(retained)

    deletes =
      for spec <- old_specs,
          id = Rows.spec_id(spec),
          not MapSet.member?(stay, id),
          do: id

    socket = Enum.reduce(deletes, socket, &stream_delete_by_dom_id(&2, :rows, &1))

    raw_roles = estimation.roles
    roles = display_roles(raw_roles, view.show_all_in_rates)

    # ascending index order: with the deletes applied first (they are, in the
    # browser and in the test client), each insert lands at its final place
    socket =
      new_specs
      |> Enum.with_index()
      |> Enum.reduce(socket, fn {spec, index}, sock ->
        id = Rows.spec_id(spec)

        if MapSet.member?(stay, id) and elem(Map.fetch!(old, id), 1) == spec do
          sock
        else
          stream_insert(sock, :rows, Rows.materialize(spec, raw_roles, roles), at: index)
        end
      end)

    socket
    |> assign_totals(filtered, view)
    |> assign(:grid_empty?, new_specs == [])
  end

  @doc false
  # The ids of a longest subsequence of `items` ({id, key}, keys distinct)
  # whose keys increase: the rows that can stay where they are while the
  # rest move around them. Patience sorting, O(n log n).
  def longest_increasing(items) do
    {tails, prev, len} =
      Enum.reduce(items, {:array.new(), %{}, 0}, fn {id, key}, {tails, prev, len} ->
        i = lower_bound(tails, key, 0, len)
        before = if i > 0, do: elem(:array.get(i - 1, tails), 1)
        {:array.set(i, {key, id}, tails), Map.put(prev, id, before), max(len, i + 1)}
      end)

    if len == 0 do
      MapSet.new()
    else
      {_, last} = :array.get(len - 1, tails)
      last |> Stream.iterate(&Map.fetch!(prev, &1)) |> Enum.take_while(& &1) |> MapSet.new()
    end
  end

  # first index in tails[lo, hi) whose key is >= key
  defp lower_bound(_tails, _key, lo, lo), do: lo

  defp lower_bound(tails, key, lo, hi) do
    mid = div(lo + hi, 2)

    if elem(:array.get(mid, tails), 0) < key,
      do: lower_bound(tails, key, mid + 1, hi),
      else: lower_bound(tails, key, lo, mid)
  end

  @doc """
  Re-insert one epic header row. No totals recompute: the header row shows
  no numbers and priority is a task field.
  """
  def upsert_epic_header(socket, epic_id) do
    socket.assigns.estimation
    |> Rows.for_epic_header(epic_id)
    |> Enum.reduce(socket, &stream_insert(&2, :rows, &1))
  end

  @doc """
  Re-insert the task rows behind the previous and the new editing key
  ("<task_id>-<role_id>"). Falls back to `reset/1` for a task that is no
  longer visible.
  """
  def refresh_editing(socket, old_key, new_key) do
    # editing keys are "<task_id>-<role_id>"; both are 36-char UUIDs (dashes inside), so slice, don't split
    [old_key, new_key]
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.slice(&1, 0, 36))
    |> Enum.uniq()
    |> Enum.reduce(socket, fn task_id, sock -> upsert_task_rows_only(sock, task_id) end)
  end

  defp upsert_task_rows_only(socket, task_id) do
    case Rows.for_task(socket.assigns.estimation, Rows.view(socket.assigns), task_id) do
      [] -> reset(socket)
      rows -> Enum.reduce(rows, socket, &stream_insert(&2, :rows, &1))
    end
  end
end
