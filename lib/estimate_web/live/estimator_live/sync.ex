defmodule EstimateWeb.EstimatorLive.Sync do
  @moduledoc """
  Maps PubSub events from `Estimate.EstimationEngine` onto the grid (spec 3C
  update matrix). Payload-carrying events patch `@estimation` in memory and
  send only the rows they affect: cell edits and renames re-insert their
  rows; tasks and epics created, deleted or reordered, and priority changes,
  go through `Structure.change/3` (`Grid.patch/4`). Role and estimation
  changes, malformed payloads and anything unknown reload and reset.

  Reads: `:estimation`. Writes: `:estimation`, stream `:rows`, `:totals`, `:grid_empty?`.
  """
  import EstimateWeb.EstimatorLive.Authz, only: [reload_estimation: 1, find_task: 2]
  import Phoenix.Component, only: [assign: 3]
  require Logger
  alias EstimateWeb.EstimatorLive.{Estimates, Grid, Structure}

  def handle({:estimate_updated, %{task_id: task_id} = estimate}, socket)
      when is_binary(task_id) do
    estimation = Estimates.update_estimate_in_memory(socket.assigns.estimation, estimate)
    {:noreply, socket |> assign(:estimation, estimation) |> Grid.upsert_task(task_id)}
  end

  def handle({:task_updated, %{id: id, name: _} = task}, socket) when is_binary(id) do
    # A priority change can move the task across the active filter boundary
    # (into or out of the visible set), which shifts which epics have a
    # subtotal row too: that takes the structural patch, not a row re-insert.
    case find_task(socket.assigns.estimation, id) do
      nil ->
        {:noreply, reload_estimation(socket)}

      %{priority: priority} when priority == task.priority ->
        estimation = Estimates.update_task_in_memory(socket.assigns.estimation, task)
        {:noreply, socket |> assign(:estimation, estimation) |> Grid.upsert_task(id)}

      _ ->
        {:noreply, Structure.change(socket, &{:ok, Estimates.update_task_in_memory(&1, task)})}
    end
  end

  def handle({:task_created, %{id: id, epic_id: epic_id} = task}, socket)
      when is_binary(id) and is_binary(epic_id),
      do: {:noreply, Structure.change(socket, &Structure.put_task(&1, task))}

  def handle({:task_deleted, %{id: id}}, socket) when is_binary(id),
    do: {:noreply, Structure.change(socket, &Structure.drop_task(&1, id))}

  def handle({:tasks_reordered, epic_id, ids}, socket) when is_binary(epic_id) and is_list(ids),
    do: {:noreply, Structure.change(socket, &Structure.reorder_tasks(&1, epic_id, ids))}

  def handle({:epic_created, %{id: id, estimation_id: _} = epic}, socket) when is_binary(id),
    do: {:noreply, Structure.change(socket, &Structure.put_epic(&1, epic))}

  def handle({:epic_deleted, %{id: id}}, socket) when is_binary(id),
    do: {:noreply, Structure.change(socket, &Structure.drop_epic(&1, id))}

  def handle({:epics_reordered, ids}, socket) when is_list(ids),
    do: {:noreply, Structure.change(socket, &Structure.reorder_epics(&1, ids))}

  def handle({:epic_updated, %{id: id, name: _} = epic}, socket) when is_binary(id) do
    estimation = Estimates.update_epic_in_memory(socket.assigns.estimation, epic)
    {:noreply, socket |> assign(:estimation, estimation) |> Grid.upsert_epic_header(id)}
  end

  def handle({:role_updated, %{id: id, hourly_rate: _} = role}, socket) when is_binary(id) do
    estimation = Estimates.update_role_in_memory(socket.assigns.estimation, role)
    {:noreply, socket |> assign(:estimation, estimation) |> Grid.reset()}
  end

  # role and estimation changes, and any malformed payload
  def handle(event, socket) do
    label = if is_tuple(event), do: inspect(elem(event, 0)), else: inspect(event)
    Logger.debug("estimator sync: reload for #{label}")
    {:noreply, reload_estimation(socket)}
  end
end
