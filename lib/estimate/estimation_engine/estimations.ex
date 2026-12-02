defmodule Estimate.EstimationEngine.Estimations do
  @moduledoc false

  import Ecto.Query
  require Logger
  alias Estimate.ChangesetHelpers
  alias Estimate.EstimationEngine.{Calculator, Estimation, EstimationRole}
  alias Estimate.Portfolio.Project
  alias Estimate.Repo
  alias Estimate.Search

  @dialyzer :no_opaque

  def count_estimations_for_org(org_id) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.organization_id == ^org_id and is_nil(e.deleted_at)
      )
      |> Repo.aggregate(:count)
    end)
  end

  @doc """
  The org's live estimations, latest first by `:order_by` (default
  `:updated_at`, ties broken by id so equal timestamps keep one order),
  `:limit` rows (default 5). Project, customer and currencies are preloaded;
  for hours and cost see `base_totals/1`.
  """
  def list_estimations_for_org(org_id, opts \\ []) do
    order_field = Keyword.get(opts, :order_by, :updated_at)
    limit = Keyword.get(opts, :limit, 5)

    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.organization_id == ^org_id and is_nil(e.deleted_at),
        order_by: [{:desc, field(e, ^order_field)}, desc: e.id],
        limit: ^limit,
        preload: [:currency, project: [:customer, :currency]]
      )
      |> Repo.all()
    end)
  end

  @doc """
  Total hours and base cost (all priorities, as the project page shows them) of
  the given estimations: `%{estimation_id => %{hours: Decimal, cost: Decimal}}`.
  Each estimation's tree is loaded once and dropped; only the sums are returned.
  """
  def base_totals([]), do: %{}

  def base_totals(estimation_ids) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.id in ^estimation_ids,
        preload: [:roles, epics: [tasks: :estimates]]
      )
      |> Repo.all()
    end)
    |> Map.new(fn e ->
      {e.id,
       %{
         hours: Calculator.calc_total_hours(e.epics),
         cost: Calculator.calc_base_cost(e.epics, e.roles)
       }}
    end)
  end

  @activity_throttle_seconds 60

  @doc """
  Moves the estimation's `updated_at` to now, so "recently updated" lists show
  work done inside it (epics, tasks, hours, roles) and not only edits of the
  estimation itself.

  One statement, throttled in its WHERE clause: nothing is written unless
  `updated_at` is older than #{@activity_throttle_seconds} s, so a burst of cell
  edits costs one write a minute. Soft-deleted estimations are left alone, and
  a row the caller cannot see under row-level security matches nothing.

  Call it after the change has committed, never inside the change's own
  transaction: the lock order is project row, then its estimation rows, and a
  child row must not be held while waiting for the estimation row. The edit has
  already succeeded, so a failure here is logged and swallowed. Always `:ok`.
  """
  @spec touch_activity(Ecto.UUID.t()) :: :ok
  def touch_activity(estimation_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    stale_before = DateTime.add(now, -@activity_throttle_seconds)

    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.id == ^estimation_id and is_nil(e.deleted_at) and e.updated_at < ^stale_before
      )
      |> Repo.update_all(set: [updated_at: now])
    end)

    :ok
  rescue
    error ->
      Logger.warning("touch_activity failed: #{Exception.message(error)}")
      :ok
  end

  def list_estimations(project_id, org_id) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where:
          e.project_id == ^project_id and e.organization_id == ^org_id and
            is_nil(e.deleted_at),
        order_by: [desc: e.updated_at],
        preload: [:roles, :currency]
      )
      |> Repo.all()
    end)
  end

  def get_estimation!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.id == ^id and e.organization_id == ^org_id and is_nil(e.deleted_at),
        preload: [
          :currency,
          roles:
            ^from(r in EstimationRole, order_by: [asc: r.position, asc: r.inserted_at, asc: r.id]),
          epics:
            ^from(ep in Estimate.EstimationEngine.Epic,
              order_by: [asc: ep.position, asc: ep.inserted_at, asc: ep.id],
              preload: [
                tasks:
                  ^from(t in Estimate.EstimationEngine.Task,
                    order_by: [asc: t.position, asc: t.inserted_at, asc: t.id],
                    preload: [:estimates]
                  )
              ]
            )
        ]
      )
      |> Repo.one!()
    end)
  end

  def get_estimation_project_id(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.id == ^id and e.organization_id == ^org_id and is_nil(e.deleted_at),
        select: e.project_id
      )
      |> Repo.one()
    end)
  end

  def create_estimation(attrs) do
    alias Estimate.EstimationEngine.Helpers

    Helpers.build_estimation_multi(attrs, fn estimation ->
      EstimationRole.default_roles()
      |> Enum.with_index()
      |> Repo.insert_each(fn {role_attrs, idx} ->
        EstimationRole.changeset(
          %EstimationRole{},
          Map.merge(role_attrs, %{estimation_id: estimation.id, position: idx})
        )
      end)
    end)
  end

  def create_estimation_with_roles(attrs, role_ids) when is_list(role_ids) do
    alias Estimate.EstimationEngine.{Helpers, Roles}

    Helpers.build_estimation_multi(attrs, fn estimation ->
      project_roles = Estimate.Portfolio.list_project_roles_by_ids(role_ids)
      Roles.insert_roles_from_project_roles(estimation.id, project_roles)
    end)
  end

  def update_estimation(%Estimation{} = estimation, attrs) do
    Repo.ensure_org_context(fn ->
      result =
        estimation
        |> Estimation.update_changeset(attrs)
        |> ChangesetHelpers.validate_org_reference(
          :currency_id,
          Estimate.Accounts.Currency,
          estimation.organization_id
        )
        |> Repo.update()

      case result do
        {:ok, estimation} ->
          Estimate.EstimationEngine.broadcast(estimation.id, {:estimation_updated, estimation})
          estimation = Repo.preload(estimation, [project: :customer], force: true)
          Search.index_estimation(estimation)
          {:ok, estimation}

        error ->
          error
      end
    end)
  end

  def soft_delete_estimation(%Estimation{} = estimation) do
    Repo.ensure_org_context(fn ->
      result =
        estimation
        |> Estimation.soft_delete_changeset()
        |> Repo.update()

      case result do
        {:ok, estimation} ->
          Search.remove_index("estimation", estimation.id)
          {:ok, estimation}

        error ->
          error
      end
    end)
  end

  def set_current_estimation(%Estimation{} = estimation) do
    Repo.ensure_org_context(fn ->
      Ecto.Multi.new()
      |> Ecto.Multi.update_all(
        :unset_others,
        from(e in Estimation,
          where:
            e.project_id == ^estimation.project_id and e.id != ^estimation.id and
              e.is_current == true
        ),
        set: [is_current: false]
      )
      |> Ecto.Multi.update(:set_current, Estimation.set_current_changeset(estimation))
      |> Repo.transaction()
      |> case do
        {:ok, %{set_current: estimation}} -> {:ok, estimation}
        {:error, _op, changeset, _} -> {:error, changeset}
      end
    end)
  end

  @doc """
  Restores a soft-deleted estimation, auto-marking it current if the project
  has no current estimation.

  Locks the project row, then the estimation row (the order `delete_project/1`'s
  cascade uses), and re-reads the estimation under that lock: a stale struct
  (purged, already restored, or its project deleted meanwhile) answers
  `{:error, :not_found}` instead of raising.

  Returns `{:ok, estimation} | {:error, :not_deleted} | {:error, :not_found} | {:error, Ecto.Changeset.t()}`.
  """
  def restore_estimation(%Estimation{deleted_at: nil}), do: {:error, :not_deleted}

  def restore_estimation(%Estimation{} = estimation) do
    Repo.ensure_org_context(fn ->
      Ecto.Multi.new()
      |> Ecto.Multi.run(:project, fn _repo, _ -> lock_project(estimation.project_id) end)
      |> Ecto.Multi.run(:trashed, fn _repo, _ -> lock_trashed(estimation.id) end)
      |> Ecto.Multi.update(:restore, fn %{trashed: trashed} ->
        Estimation.restore_changeset(trashed)
      end)
      |> Ecto.Multi.run(:auto_current, fn _repo, %{restore: restored} ->
        auto_set_current_if_none(restored)
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{restore: estimation}} ->
          estimation = Repo.preload(estimation, [project: :customer], force: true)
          Search.index_estimation(estimation)
          {:ok, estimation}

        {:error, _op, reason, _} ->
          {:error, reason}
      end
    end)
  end

  def hard_delete_estimation(%Estimation{deleted_at: nil}), do: {:error, :not_deleted}

  @doc """
  Permanently deletes a trashed estimation. Re-reads the row under lock: a
  stale struct (already purged, or restored meanwhile) answers
  `{:error, :not_found}` instead of raising.
  """
  def hard_delete_estimation(%Estimation{} = estimation) do
    Repo.ensure_org_context(fn ->
      Ecto.Multi.new()
      |> Ecto.Multi.run(:trashed, fn _repo, _ -> lock_trashed(estimation.id) end)
      |> Ecto.Multi.delete(:delete, fn %{trashed: trashed} -> trashed end)
      |> Repo.transaction()
      |> case do
        {:ok, %{delete: deleted}} ->
          Search.remove_index("estimation", deleted.id)
          {:ok, deleted}

        {:error, _op, reason, _} ->
          {:error, reason}
      end
    end)
  end

  # The estimation, only while it is still in the trash, locked for the rest of
  # the transaction (single-row lock; no membership/collaborator rows involved).
  defp lock_trashed(id) do
    case Repo.one(
           from(e in Estimation,
             where: e.id == ^id and not is_nil(e.deleted_at),
             lock: "FOR UPDATE"
           )
         ) do
      nil -> {:error, :not_found}
      trashed -> {:ok, trashed}
    end
  end

  def list_deleted_estimations(project_id) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.project_id == ^project_id and not is_nil(e.deleted_at),
        order_by: [desc: e.deleted_at],
        preload: [:roles, :currency]
      )
      |> Repo.all()
    end)
  end

  def list_deleted_estimations_for_org(org_id, limit \\ 10) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.organization_id == ^org_id and not is_nil(e.deleted_at),
        order_by: [desc: e.deleted_at],
        limit: ^limit,
        preload: [:currency, project: [:customer]]
      )
      |> Repo.all()
    end)
  end

  def count_deleted_estimations_for_org(org_id) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation,
        where: e.organization_id == ^org_id and not is_nil(e.deleted_at)
      )
      |> Repo.aggregate(:count)
    end)
  end

  def change_estimation(%Estimation{} = estimation, attrs \\ %{}) do
    Estimation.changeset(estimation, attrs)
  end

  @doc false
  def prepare_estimation_attrs(attrs) do
    project_id = attrs["project_id"] || attrs[:project_id]
    is_first = count_estimations_for_project(project_id) == 0
    if is_first, do: Map.put(attrs, "is_current", true), else: attrs
  end

  defp count_estimations_for_project(project_id) do
    Repo.ensure_org_context(fn ->
      from(e in Estimation, where: e.project_id == ^project_id and is_nil(e.deleted_at))
      |> Repo.aggregate(:count)
    end)
  end

  # The project row, locked for the rest of the transaction. Lock order
  # everywhere: join-request rows, membership rows, project-collaborator rows;
  # project row, then its estimation rows. delete_project/1 is one DELETE whose
  # cascade takes the project row first and then the estimation rows, so a
  # transaction that locks an estimation first and the project afterwards could
  # deadlock with it.
  #
  # Taking it first also serialises two concurrent restores (or a restore racing
  # a create) on the same project: both would otherwise pass the exists-check in
  # auto_set_current_if_none/1 and one would hit the partial unique index —
  # which, inside a transaction, aborts the whole transaction no matter how Ecto
  # reports it. An `estimations` INSERT takes FOR KEY SHARE on its parent
  # `projects` row, which FOR UPDATE conflicts with, so if the restore commits
  # first the concurrent create fails with "another estimation is already
  # current" — it does not make the create benign, only serialised against this
  # restore. Holding FOR UPDATE briefly blocks inserts of any `projects` child
  # for that project, deliberately (FOR NO KEY UPDATE would drop the create
  # serialisation). The changeset still carries the constraint as defense in
  # depth. A missing project means its estimations are gone too: `:not_found`.
  defp lock_project(project_id) do
    case Repo.one(from(p in Project, where: p.id == ^project_id, lock: "FOR UPDATE")) do
      nil -> {:error, :not_found}
      project -> {:ok, project}
    end
  end

  # Called inside restore_estimation/1's transaction, after lock_project/1.
  defp auto_set_current_if_none(%Estimation{} = estimation) do
    has_current =
      from(e in Estimation,
        where:
          e.project_id == ^estimation.project_id and
            e.is_current == true and
            is_nil(e.deleted_at)
      )
      |> Repo.exists?()

    if has_current do
      {:ok, :unchanged}
    else
      Repo.update(Estimation.set_current_changeset(estimation))
    end
  end
end
