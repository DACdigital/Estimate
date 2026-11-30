defmodule Estimate.EstimationEngine.Tasks do
  @moduledoc false

  import Ecto.Query
  alias Estimate.EstimationEngine.{Epic, Task, TaskEstimate}
  alias Estimate.EstimationEngine.Helpers
  alias Estimate.Repo

  def create_task(attrs) do
    Repo.ensure_org_context(fn ->
      attrs = Helpers.put_next_position(attrs, Task, :epic_id, :epic_id)

      result =
        %Task{}
        |> Task.changeset(attrs)
        |> Repo.insert()

      case result do
        {:ok, task} ->
          epic = get_epic_for_task!(task)
          Estimate.EstimationEngine.broadcast(epic.estimation_id, {:task_created, task})
          Estimate.EstimationEngine.reindex_estimation_async(epic.estimation_id)
          {:ok, task}

        error ->
          error
      end
    end)
  end

  def create_task_with_estimates(epic_id, task_attrs, effort_by_role_id)
      when is_map(effort_by_role_id) do
    Repo.ensure_org_context(fn ->
      task_attrs =
        task_attrs
        |> Map.put("epic_id", epic_id)
        |> Helpers.put_next_position(Task, :epic_id, :epic_id)

      Ecto.Multi.new()
      |> Ecto.Multi.insert(:task, Task.changeset(%Task{}, task_attrs))
      |> Ecto.Multi.run(:estimates, fn _repo, %{task: task} ->
        Repo.insert_each(effort_by_role_id, fn {role_id, hours} ->
          %TaskEstimate{}
          |> TaskEstimate.changeset(%{
            "task_id" => task.id,
            "estimation_role_id" => role_id,
            "hours" => to_string(hours)
          })
          |> Ecto.Changeset.foreign_key_constraint(:estimation_role_id)
        end)
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{task: task}} ->
          task = Repo.preload(task, :estimates)
          epic = Repo.get!(Epic, epic_id)
          Estimate.EstimationEngine.broadcast(epic.estimation_id, {:task_created, task})
          Estimate.EstimationEngine.reindex_estimation_async(epic.estimation_id)
          {:ok, task}

        {:error, _op, changeset, _} ->
          {:error, changeset}
      end
    end)
  end

  def update_task(%Task{} = task, attrs) do
    Repo.ensure_org_context(fn ->
      result =
        task
        |> Task.update_changeset(attrs)
        |> Repo.update()

      case result do
        {:ok, task} ->
          epic = get_epic_for_task!(task)
          Estimate.EstimationEngine.broadcast(epic.estimation_id, {:task_updated, task})

          if attrs["name"] || attrs[:name] do
            Estimate.EstimationEngine.reindex_estimation_async(epic.estimation_id)
          end

          {:ok, task}

        error ->
          error
      end
    end)
  end

  def delete_task(%Task{} = task) do
    Repo.ensure_org_context(fn ->
      epic = get_epic_for_task!(task)
      result = Repo.delete(task)

      case result do
        {:ok, task} ->
          Estimate.EstimationEngine.broadcast(epic.estimation_id, {:task_deleted, task})
          Estimate.EstimationEngine.reindex_estimation_async(epic.estimation_id)
          {:ok, task}

        error ->
          error
      end
    end)
  end

  def get_task!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(t in Task,
        join: ep in assoc(t, :epic),
        join: e in assoc(ep, :estimation),
        where: t.id == ^id and e.organization_id == ^org_id
      )
      |> Repo.one!()
    end)
  end

  def reorder_tasks(epic_id, task_ids) do
    epic = Repo.ensure_org_context(fn -> Repo.get!(Epic, epic_id) end)

    with :ok <- Repo.reorder_children(Task, :epic_id, epic_id, task_ids) do
      Estimate.EstimationEngine.broadcast(
        epic.estimation_id,
        {:tasks_reordered, epic_id, task_ids}
      )

      :ok
    end
  end

  defp get_epic_for_task!(%Task{epic_id: epic_id}) do
    from(ep in Epic,
      join: e in assoc(ep, :estimation),
      where: ep.id == ^epic_id,
      select: ep
    )
    |> Repo.one!()
  end
end
