defmodule EstimateWeb.EstimatorLive.Structure do
  @moduledoc """
  Structural changes to the in-memory `@estimation` (tasks and epics added,
  removed or reordered), and `change/3`, which applies one and patches the
  grid with only the rows it affects.

  The edits are pure and keep the read-side order of
  `EstimationEngine.get_estimation!/2`: children by position, then
  inserted_at, then id. Each returns `{:ok, estimation}`, or `:error` when
  the change does not fit what is in memory (unknown epic, a reorder whose
  ids differ from the children); `change/3` then reloads from the database,
  as every structural change did before.

  Reads: `:estimation`, `:enabled_priorities`, `:show_all_in_rates`.
  Writes: `:estimation`, stream `:rows`, `:totals`, `:grid_empty?` (via Grid).
  """
  import Phoenix.Component, only: [assign: 3]
  import EstimateWeb.EstimatorLive.Authz, only: [reload_estimation: 1]

  alias EstimateWeb.EstimatorLive.{Grid, Rows}

  @type result :: {:ok, map()} | :error

  @doc """
  Applies `edit` (estimation -> result) to `@estimation` and patches the
  grid. `opts` go to `Grid.patch/4`. Reloads on `:error`.
  """
  def change(socket, edit, opts \\ []) when is_function(edit, 1) do
    old = socket.assigns.estimation

    case edit.(old) do
      {:ok, estimation} ->
        socket
        |> assign(:estimation, estimation)
        |> Grid.patch(old, Rows.view(socket.assigns), opts)

      :error ->
        reload_estimation(socket)
    end
  end

  @doc "Adds the task to its epic (or replaces it there), in read order. New tasks have no estimates loaded: they get `[]`."
  @spec put_task(map(), map()) :: result()
  def put_task(estimation, %{id: id, epic_id: epic_id} = task) do
    task = %{task | estimates: loaded(task.estimates)}

    update_epic(estimation, epic_id, fn epic ->
      {:ok, %{epic | tasks: epic.tasks |> Enum.reject(&(&1.id == id)) |> insert_ordered(task)}}
    end)
  end

  @doc "Removes the task."
  @spec drop_task(map(), String.t()) :: result()
  def drop_task(estimation, task_id) do
    case Enum.find(estimation.epics, fn epic -> Enum.any?(epic.tasks, &(&1.id == task_id)) end) do
      nil ->
        :error

      epic ->
        update_epic(estimation, epic.id, fn epic ->
          {:ok, %{epic | tasks: Enum.reject(epic.tasks, &(&1.id == task_id))}}
        end)
    end
  end

  @doc "Adds a new epic (no tasks yet), in read order. An epic already in memory is an error."
  @spec put_epic(map(), map()) :: result()
  def put_epic(estimation, %{id: id} = epic) do
    if Enum.any?(estimation.epics, &(&1.id == id)) do
      :error
    else
      epic = %{epic | tasks: loaded(epic.tasks)}
      {:ok, %{estimation | epics: insert_ordered(estimation.epics, epic)}}
    end
  end

  @doc "Removes the epic and its tasks."
  @spec drop_epic(map(), String.t()) :: result()
  def drop_epic(estimation, epic_id) do
    if Enum.any?(estimation.epics, &(&1.id == epic_id)),
      do: {:ok, %{estimation | epics: Enum.reject(estimation.epics, &(&1.id == epic_id))}},
      else: :error
  end

  @doc "Orders the epic's tasks as `ids` (positions 0..n-1, as `Repo.reorder_children/4` stores them)."
  @spec reorder_tasks(map(), String.t(), [String.t()]) :: result()
  def reorder_tasks(estimation, epic_id, ids) do
    update_epic(estimation, epic_id, fn epic ->
      with {:ok, tasks} <- reorder(epic.tasks, ids), do: {:ok, %{epic | tasks: tasks}}
    end)
  end

  @doc "Orders the epics as `ids` (positions 0..n-1)."
  @spec reorder_epics(map(), [String.t()]) :: result()
  def reorder_epics(estimation, ids) do
    with {:ok, epics} <- reorder(estimation.epics, ids),
         do: {:ok, %{estimation | epics: epics}}
  end

  defp update_epic(estimation, epic_id, fun) do
    case Enum.find_index(estimation.epics, &(&1.id == epic_id)) do
      nil ->
        :error

      index ->
        with {:ok, epic} <- fun.(Enum.at(estimation.epics, index)),
             do: {:ok, %{estimation | epics: List.replace_at(estimation.epics, index, epic)}}
    end
  end

  defp reorder(children, ids) do
    by_id = Map.new(children, &{&1.id, &1})

    if length(ids) == map_size(by_id) and Enum.all?(ids, &Map.has_key?(by_id, &1)) do
      {:ok, ids |> Enum.with_index() |> Enum.map(fn {id, i} -> %{by_id[id] | position: i} end)}
    else
      :error
    end
  end

  # children are already in read order; put the new one before the first
  # that sorts after it
  defp insert_ordered(children, child) do
    key = order_key(child)
    {before, rest} = Enum.split_while(children, &(order_key(&1) <= key))
    before ++ [child | rest]
  end

  # position (nil last, like Postgres ASC), inserted_at, id
  defp order_key(%{position: position, inserted_at: inserted_at, id: id}),
    do: {position, inserted_at && DateTime.to_unix(inserted_at, :microsecond), id}

  defp loaded(%Ecto.Association.NotLoaded{}), do: []
  defp loaded(list) when is_list(list), do: list
end
