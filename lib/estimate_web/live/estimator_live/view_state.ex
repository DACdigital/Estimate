defmodule EstimateWeb.EstimatorLive.ViewState do
  @moduledoc """
  Pure view-state toggles: breakdown panel, all-in rates, MoSCoW priority
  filter, and closing the generic modal. No engine writes; none of these are
  edit-gated (viewers may use them). The task-notes mode is browser-side
  (`JS` commands in the grid), not here.

  Reads: `:show_breakdown`, `:show_all_in_rates`, `:enabled_priorities`.
  Writes: the same three, plus `:modal`, `:epic_form`, `:task_form`, `:current_epic_id`
  (close_modal), stream `:rows`, `:totals`, `:grid_empty?` (via Grid).
  """
  use EstimateWeb, :live_handlers

  alias EstimateWeb.EstimatorLive.{Grid, Rows}

  @all_priorities MapSet.new(["must", "should", "could", "wont"])

  def close_modal(socket, _params) do
    {:noreply,
     socket
     |> assign(:modal, nil)
     |> assign(:epic_form, nil)
     |> assign(:task_form, nil)
     |> assign(:current_epic_id, nil)}
  end

  def toggle_breakdown(socket, _params),
    do: {:noreply, assign(socket, :show_breakdown, !socket.assigns.show_breakdown)}

  def toggle_all_in_rates(socket, _params),
    do:
      {:noreply,
       socket |> assign(:show_all_in_rates, !socket.assigns.show_all_in_rates) |> Grid.reset()}

  def toggle_priority(socket, %{"priority" => priority}) do
    current = socket.assigns.enabled_priorities

    updated =
      if MapSet.member?(current, priority) and MapSet.size(current) > 1,
        do: MapSet.delete(current, priority),
        else: MapSet.put(current, priority)

    {:noreply,
     socket
     |> assign(:enabled_priorities, updated)
     |> Grid.patch(socket.assigns.estimation, Rows.view(socket.assigns))
     |> push_event("save_priorities", %{priorities: MapSet.to_list(updated)})}
  end

  def restore_priorities(socket, %{"priorities" => priorities}) do
    valid = MapSet.intersection(MapSet.new(priorities), @all_priorities)

    if MapSet.size(valid) > 0,
      do:
        {:noreply,
         socket
         |> assign(:enabled_priorities, valid)
         |> Grid.patch(socket.assigns.estimation, Rows.view(socket.assigns))},
      else: {:noreply, socket}
  end
end
