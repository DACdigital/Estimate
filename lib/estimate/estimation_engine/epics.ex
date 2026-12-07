defmodule Estimate.EstimationEngine.Epics do
  @moduledoc false

  import Ecto.Query
  alias Estimate.EstimationEngine.Epic
  alias Estimate.Repo

  alias Estimate.EstimationEngine.Helpers

  def create_epic(attrs) do
    Repo.ensure_org_context(fn ->
      attrs = Helpers.put_next_position(attrs, Epic, :estimation_id, :estimation_id)

      result =
        %Epic{}
        |> Epic.changeset(attrs)
        |> Repo.insert()

      case result do
        {:ok, epic} -> Helpers.with_broadcast(result, epic.estimation_id, &{:epic_created, &1})
        error -> error
      end
    end)
  end

  def update_epic(%Epic{} = epic, attrs) do
    Repo.ensure_org_context(fn ->
      epic
      |> Epic.update_changeset(attrs)
      |> Repo.update()
      |> Helpers.with_broadcast(epic.estimation_id, &{:epic_updated, &1})
    end)
  end

  def delete_epic(%Epic{} = epic) do
    estimation_id = epic.estimation_id

    Repo.ensure_org_context(fn ->
      Repo.delete(epic)
      |> Helpers.with_broadcast(estimation_id, &{:epic_deleted, &1})
    end)
  end

  def get_epic!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(ep in Epic,
        join: e in assoc(ep, :estimation),
        where: ep.id == ^id and e.organization_id == ^org_id
      )
      |> Repo.one!()
    end)
  end

  @doc """
  Orders the estimation's epics as `epic_ids`, which may list only the epics
  the caller can see (the priority filter hides epics with no visible task):
  hidden epics keep their slots, see `Repo.reorder_visible_children/4`. The
  broadcast carries the merged order of all epics, which is also returned
  as `{:ok, all_ids}`.
  """
  def reorder_epics(estimation_id, epic_ids) do
    # One org context around reorder and announcement: the activity touch is a
    # single statement, outside the reorder's own transaction.
    Repo.ensure_org_context(fn ->
      with {:ok, all_ids} <-
             Repo.reorder_visible_children(Epic, :estimation_id, estimation_id, epic_ids) do
        Helpers.announce_change(estimation_id, {:epics_reordered, all_ids})
        {:ok, all_ids}
      end
    end)
  end
end
