defmodule Estimate.EstimationEngine.Copy do
  @moduledoc false

  alias Estimate.EstimationEngine.{Epic, Estimation, EstimationRole, Task, TaskEstimate}
  alias Estimate.EstimationEngine.Estimations
  alias Estimate.Repo
  alias Estimate.Search

  @dialyzer :no_opaque

  def copy_estimation(%Estimation{} = estimation, new_name, project_id, org_id) do
    Repo.ensure_org_context(fn ->
      estimation = Estimations.get_estimation!(estimation.id, org_id)

      Ecto.Multi.new()
      |> Ecto.Multi.insert(:estimation, fn _ ->
        Estimation.changeset(%Estimation{}, %{
          name: new_name,
          description: estimation.description,
          currency_id: estimation.currency_id,
          project_id: project_id
        })
      end)
      |> Ecto.Multi.run(:roles, fn _repo, %{estimation: new_estimation} ->
        estimation.roles
        |> Repo.insert_each(fn old_role ->
          EstimationRole.changeset(%EstimationRole{}, %{
            name: old_role.name,
            abbreviation: old_role.abbreviation,
            hourly_rate: old_role.hourly_rate,
            pm_overhead: old_role.pm_overhead,
            qa_overhead: old_role.qa_overhead,
            risk_buffer: old_role.risk_buffer,
            position: old_role.position,
            estimation_id: new_estimation.id,
            project_role_id: carried_project_role_id(old_role, estimation, new_estimation)
          })
        end)
        |> case do
          {:ok, new_roles} ->
            {:ok, Map.new(Enum.zip(estimation.roles, new_roles), fn {o, n} -> {o.id, n.id} end)}

          error ->
            error
        end
      end)
      |> Ecto.Multi.run(:epics_tasks, fn _repo,
                                         %{estimation: new_estimation, roles: role_mapping} ->
        copy_epics_with_estimates(estimation.epics, new_estimation.id, role_mapping)
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{estimation: estimation}} ->
          copy = Estimations.get_estimation!(estimation.id, org_id)
          Search.index_estimation(Repo.preload(copy, [project: :customer], force: true))
          {:ok, copy}

        {:error, _op, changeset, _} ->
          {:error, changeset}
      end
    end)
  end

  # The link to the project role it came from is only meaningful inside that
  # project; a copy into another project must not point at the other project's role.
  defp carried_project_role_id(old_role, %{project_id: same}, %{project_id: same}),
    do: old_role.project_role_id

  defp carried_project_role_id(_old_role, _source, _copy), do: nil

  defp copy_epics_with_estimates(epics, estimation_id, role_mapping) do
    with {:ok, new_epics} <-
           Repo.insert_each(epics, fn old_epic ->
             Epic.changeset(%Epic{}, %{
               name: old_epic.name,
               description: old_epic.description,
               position: old_epic.position,
               estimation_id: estimation_id
             })
           end),
         :ok <-
           epics
           |> Enum.zip(new_epics)
           |> Repo.each_ok(fn {old_epic, new_epic} ->
             copy_tasks_with_estimates(old_epic.tasks, new_epic.id, role_mapping)
           end) do
      {:ok, new_epics}
    end
  end

  defp copy_tasks_with_estimates(tasks, epic_id, role_mapping) do
    with {:ok, new_tasks} <-
           Repo.insert_each(tasks, fn old_task ->
             Task.changeset(%Task{}, %{
               name: old_task.name,
               description: old_task.description,
               position: old_task.position,
               priority: old_task.priority,
               epic_id: epic_id
             })
           end),
         :ok <-
           tasks
           |> Enum.zip(new_tasks)
           |> Repo.each_ok(fn {old_task, new_task} ->
             copy_estimates(old_task.estimates, new_task.id, role_mapping)
           end) do
      {:ok, new_tasks}
    end
  end

  # Estimates whose role was not copied (no mapping) are skipped, as before.
  defp copy_estimates(estimates, new_task_id, role_mapping) do
    estimates
    |> Enum.filter(&Map.has_key?(role_mapping, &1.estimation_role_id))
    |> Repo.insert_each(fn old_estimate ->
      TaskEstimate.changeset(%TaskEstimate{}, %{
        hours: old_estimate.hours,
        task_id: new_task_id,
        estimation_role_id: Map.fetch!(role_mapping, old_estimate.estimation_role_id)
      })
    end)
  end
end
