defmodule EstimateWeb.EstimatorLive.Rows do
  @moduledoc """
  Pure builder of the estimator grid's stream rows. Three kinds, stable DOM ids:

    * `%Rows.EpicHeader{id: "epic-<id>"}`
    * `%Rows.Task{id: "task-<id>"}` with precomputed `total_hours`/`total_cost`
    * `%Rows.EpicSubtotal{id: "epic-<id>-subtotal"}` — only when the epic has
      more than one *visible* task (mirrors the pre-streams template)

  Row totals are computed here, once per build/insert, never at render.
  """
  alias Estimate.EstimationEngine.Calculator
  import EstimateWeb.EstimatorLive.Helpers, only: [display_roles: 2]

  defmodule EpicHeader, do: defstruct([:id, :epic])
  defmodule Task, do: defstruct([:id, :task, :epic_id, :total_hours, :total_cost])

  defmodule EpicSubtotal,
    do: defstruct([:id, :epic_id, :role_hours, :epic_hours, :epic_total_cost])

  @type view :: %{enabled_priorities: MapSet.t(), show_all_in_rates: boolean()}
  @type row :: %EpicHeader{} | %Task{} | %EpicSubtotal{}

  @doc "The view-state slice rows depend on, taken from socket assigns."
  @spec view(map()) :: view()
  def view(assigns),
    do: %{
      enabled_priorities: assigns.enabled_priorities,
      show_all_in_rates: assigns.show_all_in_rates
    }

  @spec build(map(), view()) :: [row()]
  def build(estimation, view) do
    estimation
    |> filtered_epics(view.enabled_priorities)
    |> build_from_filtered(estimation, view)
  end

  @doc """
  Same as `build/2`, but takes epics already narrowed by
  `filtered_epics/2` — for callers (`Grid.reset/1`) that need that
  filtered list for something else too and would otherwise filter twice.
  """
  @spec build_from_filtered([map()], map(), view()) :: [row()]
  def build_from_filtered(filtered_epics, estimation, view) do
    roles = display_roles(estimation.roles, view.show_all_in_rates)

    filtered_epics
    |> specs_from_filtered()
    |> Enum.map(&materialize(&1, estimation.roles, roles))
  end

  @typedoc """
  What one row is built from, without its numbers: cheap to produce for the
  whole grid and to compare, so `Grid.patch/3` can tell which rows changed
  before building (and rendering) only those. Equal specs (same roles, same
  view) build equal rows.
  """
  @type spec ::
          {:header, String.t(), map()}
          | {:task, String.t(), map(), String.t()}
          | {:subtotal, String.t(), map()}

  @doc "Row specs, in grid order, for the estimation under the view's priority filter."
  @spec specs(map(), view()) :: [spec()]
  def specs(estimation, view),
    do: estimation |> filtered_epics(view.enabled_priorities) |> specs_from_filtered()

  @doc "Same as `specs/2`, for epics already narrowed by `filtered_epics/2`."
  @spec specs_from_filtered([map()]) :: [spec()]
  def specs_from_filtered(filtered_epics), do: Enum.flat_map(filtered_epics, &epic_specs/1)

  defp epic_specs(epic) do
    # `position` is not rendered: specs leave it out (nil), so a reorder
    # re-sends only the rows that move, not every row whose position changed.
    # The header shows the epic's own fields only, so its spec leaves the
    # tasks out: a task change does not re-send the header. The subtotal is
    # sums over the tasks, so its spec keeps them in id order: a task reorder
    # does not re-send it.
    epic = %{epic | position: nil, tasks: Enum.map(epic.tasks, &%{&1 | position: nil})}

    [{:header, "epic-#{epic.id}", %{epic | tasks: []}}] ++
      Enum.map(epic.tasks, &{:task, "task-#{&1.id}", &1, epic.id}) ++
      if(length(epic.tasks) < 2,
        do: [],
        else: [
          {:subtotal, "epic-#{epic.id}-subtotal",
           %{epic | tasks: Enum.sort_by(epic.tasks, & &1.id)}}
        ]
      )
  end

  @doc "The DOM id of the row a spec builds."
  @spec spec_id(spec()) :: String.t()
  def spec_id(spec), do: elem(spec, 1)

  @doc "Builds the row for a spec. `raw_roles` feed subtotal hours, `roles` (display roles) the costs."
  @spec materialize(spec(), [map()], [map()]) :: row()
  def materialize({:header, id, epic}, _raw_roles, _roles), do: %EpicHeader{id: id, epic: epic}

  def materialize({:task, _id, task, epic_id}, _raw_roles, roles),
    do: task_row(task, %{id: epic_id}, roles)

  def materialize({:subtotal, _id, epic}, raw_roles, roles),
    do: epic |> subtotal_rows(raw_roles, roles) |> hd()

  @spec for_task(map(), view(), String.t()) :: [row()]
  def for_task(estimation, view, task_id) do
    roles = display_roles(estimation.roles, view.show_all_in_rates)

    estimation
    |> filtered_epics(view.enabled_priorities)
    |> Enum.find_value([], fn epic ->
      case Enum.find(epic.tasks, &(&1.id == task_id)) do
        nil -> nil
        task -> [task_row(task, epic, roles) | subtotal_rows(epic, estimation.roles, roles)]
      end
    end)
  end

  @doc "Epics with tasks narrowed to the enabled priorities; epics left empty are dropped. Unfiltered when all four are enabled."
  @spec filtered_epics(map(), MapSet.t()) :: [map()]
  def filtered_epics(estimation, enabled_priorities) do
    if MapSet.size(enabled_priorities) == 4 do
      estimation.epics
    else
      estimation.epics
      |> Enum.map(fn epic ->
        %{
          epic
          | tasks:
              Enum.filter(epic.tasks, &MapSet.member?(enabled_priorities, &1.priority || "must"))
        }
      end)
      |> Enum.reject(&Enum.empty?(&1.tasks))
    end
  end

  @spec for_epic_header(map(), String.t()) :: [row()]
  def for_epic_header(estimation, epic_id) do
    case Enum.find(estimation.epics, &(&1.id == epic_id)) do
      nil -> []
      epic -> [header_row(epic)]
    end
  end

  defp header_row(epic), do: %EpicHeader{id: "epic-#{epic.id}", epic: %{epic | tasks: []}}

  defp task_row(task, epic, roles) do
    %Task{
      id: "task-#{task.id}",
      task: task,
      epic_id: epic.id,
      total_hours: Calculator.task_total_hours(task),
      total_cost: Calculator.task_total_cost(task, roles)
    }
  end

  defp subtotal_rows(%{tasks: tasks}, _raw_roles, _roles) when length(tasks) < 2, do: []

  defp subtotal_rows(epic, raw_roles, roles) do
    [
      %EpicSubtotal{
        id: "epic-#{epic.id}-subtotal",
        epic_id: epic.id,
        role_hours: Map.new(raw_roles, &{&1.id, Calculator.epic_role_hours(epic, &1.id)}),
        epic_hours: Calculator.epic_hours(epic),
        epic_total_cost: Calculator.epic_total_cost(epic, roles)
      }
    ]
  end
end
