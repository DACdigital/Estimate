defmodule Estimate.Portfolio do
  @moduledoc """
  The Portfolio context for managing projects and collaborators.

  ## Who is acting: the process context

  Functions here take no "acting user" argument. Row-level security and the
  collaborator checks read the acting organization and user from the calling
  process's dictionary (`:rls_org_id` / `:rls_user_id`, set by
  `Repo.put_org_id/1` and `Repo.put_user_id/1`); `Repo.ensure_org_context/1`
  copies them into the transaction's settings. LiveViews and MCP requests set
  them before calling in.

  This matters for `add_collaborator/3`, `update_collaborator_role/2` and
  `remove_collaborator/1`: with both ids set, the acting user is re-authorized
  under lock and a refusal is `{:error, :unauthorized}`. Without them (system
  code, a task that did not inherit the context, tests running as the table
  owner) there is no acting user and that re-check is skipped; only the RLS
  write policies of `project_collaborators` still apply (production
  connections always run as the app role; with no user context they refuse
  every collaborator write). A caller that runs on behalf of a user in a
  different process must set the context there first. Conversely, ids left in
  the dictionary by an earlier request in the same process are used as is.
  """

  import Ecto.Query
  alias Estimate.AccessEvents
  alias Estimate.Accounts
  alias Estimate.Accounts.Currency
  alias Estimate.ChangesetHelpers
  alias Estimate.CRM
  alias Estimate.CRM.Customer
  alias Estimate.Portfolio.{Project, ProjectCollaborator, ProjectRole}
  alias Estimate.Repo
  alias Estimate.Search

  @dialyzer :no_opaque

  def list_projects(org_id, opts \\ []) do
    status = Keyword.get(opts, :status)
    watchtower = Keyword.get(opts, :watchtower)

    Repo.ensure_org_context(fn ->
      from(p in Project,
        where: p.organization_id == ^org_id,
        preload: [:customer, :currency],
        order_by: [desc: p.updated_at]
      )
      |> maybe_filter_status(status)
      |> maybe_filter_watchtower(watchtower)
      |> Repo.all()
    end)
  end

  @doc """
  Role-aware project listing. Admins/owners see all projects,
  regular members see only projects they collaborate on.
  """
  def list_projects(org_id, user_id, role) when is_binary(role) do
    list_projects(org_id, user_id, role, [])
  end

  def list_projects(org_id, _user_id, role, opts) when role in ["owner", "admin"] do
    list_projects(org_id, opts)
  end

  def list_projects(org_id, user_id, _role, opts) do
    list_user_projects(user_id, org_id, opts)
  end

  def list_user_projects(user_id, org_id, opts \\ []) do
    status = Keyword.get(opts, :status)
    watchtower = Keyword.get(opts, :watchtower)

    Repo.ensure_org_context(fn ->
      from(p in Project,
        join: pc in ProjectCollaborator,
        on: pc.project_id == p.id,
        where: pc.user_id == ^user_id and p.organization_id == ^org_id,
        preload: [:customer, :currency],
        order_by: [desc: p.updated_at]
      )
      |> maybe_filter_status(status)
      |> maybe_filter_watchtower(watchtower)
      |> Repo.all()
    end)
  end

  @doc """
  Projects the user collaborates on with an editing role, latest first. Org
  admins may edit every project: use `list_projects/3` for them.
  """
  def list_user_edit_projects(user_id, org_id) do
    Repo.ensure_org_context(fn ->
      from(p in Project,
        join: pc in ProjectCollaborator,
        on: pc.project_id == p.id,
        where:
          pc.user_id == ^user_id and p.organization_id == ^org_id and
            pc.role in ^ProjectCollaborator.edit_roles(),
        preload: [:customer],
        order_by: [desc: p.updated_at]
      )
      |> Repo.all()
    end)
  end

  defp maybe_filter_status(query, nil), do: query
  defp maybe_filter_status(query, status), do: from(p in query, where: p.status == ^status)

  defp maybe_filter_watchtower(query, nil), do: query

  defp maybe_filter_watchtower(query, :missing_descriptions) do
    where_missing_descriptions(query)
  end

  defp maybe_filter_watchtower(query, _), do: query

  defp where_missing_descriptions(query) do
    from(p in query,
      where:
        is_nil(p.short_description) or p.short_description == "" or
          is_nil(p.detailed_description) or p.detailed_description == ""
    )
  end

  def count_projects_missing_descriptions(org_id) do
    Repo.ensure_org_context(fn ->
      from(p in Project, where: p.organization_id == ^org_id)
      |> where_missing_descriptions()
      |> Repo.aggregate(:count)
    end)
  end

  @doc """
  Role-aware project listing scoped to a customer.
  Admins/owners see all, members see only collaborated projects.
  """
  def list_customer_projects(customer_id, org_id, _user_id, role)
      when role in ["owner", "admin"] do
    Repo.ensure_org_context(fn ->
      from(p in Project,
        where: p.customer_id == ^customer_id and p.organization_id == ^org_id,
        order_by: [desc: p.updated_at]
      )
      |> Repo.all()
    end)
  end

  def list_customer_projects(customer_id, org_id, user_id, _role) do
    Repo.ensure_org_context(fn ->
      from(p in Project,
        join: pc in ProjectCollaborator,
        on: pc.project_id == p.id,
        where:
          p.customer_id == ^customer_id and
            p.organization_id == ^org_id and
            pc.user_id == ^user_id,
        order_by: [desc: p.updated_at]
      )
      |> Repo.all()
    end)
  end

  def get_project!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(p in Project,
        where: p.id == ^id and p.organization_id == ^org_id,
        preload: [:customer, :currency, :collaborators]
      )
      |> Repo.one!()
    end)
  end

  @doc """
  Whether `id` is a project of `org_id` (and visible under RLS). Same `where` as
  `get_project!/2` but no preloads. Raises `Ecto.Query.CastError` on a malformed id.
  """
  def project_in_org?(id, org_id) do
    Repo.ensure_org_context(fn ->
      Repo.exists?(from(p in Project, where: p.id == ^id and p.organization_id == ^org_id))
    end)
  end

  def get_project_with_roles!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(p in Project,
        where: p.id == ^id and p.organization_id == ^org_id,
        preload: [:customer, :currency, :roles]
      )
      |> Repo.one!()
    end)
  end

  def reload_project_with_roles(%Project{} = project) do
    Repo.ensure_org_context(fn ->
      Repo.preload(project, [:customer, :currency, :roles], force: true)
    end)
  end

  def get_project_for_user!(id, user_id) do
    Repo.ensure_org_context(fn ->
      from(p in Project,
        join: pc in ProjectCollaborator,
        on: pc.project_id == p.id,
        where: p.id == ^id and pc.user_id == ^user_id,
        preload: [:customer, :currency, collaborators: :user]
      )
      |> Repo.one!()
    end)
  end

  @doc """
  Creates a project and adds the creator as owner collaborator in a transaction.
  If currency_id is not provided, inherits from customer's default_currency.
  Also copies role templates from organization with rates for project's currency.
  """
  def create_project(attrs, customer_id, user_id, org_id) do
    Repo.ensure_org_context(fn ->
      case CRM.get_customer(customer_id, org_id) do
        nil -> {:error, customer_error_changeset(attrs, customer_id)}
        customer -> insert_project(attrs, customer, user_id, org_id)
      end
    end)
  end

  # An empty, malformed, unknown or foreign customer id is a validation error on
  # the form's customer field, next to whatever else is wrong with the input.
  defp customer_error_changeset(attrs, customer_id) do
    changeset = Project.changeset(%Project{}, Map.put(attrs, "customer_id", customer_id))

    changeset =
      if customer_id in [nil, ""] do
        changeset
      else
        Ecto.Changeset.add_error(changeset, :customer_id, customer_error(customer_id))
      end

    %{changeset | action: :insert}
  end

  defp customer_error(customer_id) do
    case Ecto.UUID.cast(customer_id) do
      {:ok, _} -> "does not belong to this organization"
      :error -> "is invalid"
    end
  end

  defp insert_project(attrs, customer, user_id, org_id) do
    attrs = maybe_inherit_currency(attrs, customer)

    Ecto.Multi.new()
    |> Ecto.Multi.insert(:project, fn _ ->
      %Project{}
      |> Project.changeset(Map.put(attrs, "customer_id", customer.id))
      # the customer is already known to belong to org_id (CRM.get_customer/2)
      |> ChangesetHelpers.validate_org_reference(:currency_id, Currency, org_id)
    end)
    |> Ecto.Multi.insert(:collaborator, fn %{project: project} ->
      ProjectCollaborator.changeset(%ProjectCollaborator{}, %{
        project_id: project.id,
        user_id: user_id,
        role: "owner"
      })
    end)
    |> Ecto.Multi.run(:roles, fn _repo, %{project: project} ->
      case copy_roles_from_templates(project, customer.organization_id) do
        :ok -> {:ok, :copied}
        {:error, changeset} -> {:error, changeset}
      end
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{project: project}} ->
        project = Repo.preload(project, [:customer, :currency, :roles])
        Search.index_project(project)
        {:ok, project}

      {:error, _op, changeset, _} ->
        {:error, changeset}
    end
  end

  defp maybe_inherit_currency(attrs, customer) do
    currency_id = attrs["currency_id"] || attrs[:currency_id]

    if (is_nil(currency_id) or currency_id == "") and not is_nil(customer.default_currency_id) do
      Map.put(attrs, "currency_id", customer.default_currency_id)
    else
      attrs
    end
  end

  def update_project(%Project{} = project, attrs) do
    Repo.ensure_org_context(fn ->
      project
      |> Project.changeset(attrs)
      |> ChangesetHelpers.validate_org_reference(:customer_id, Customer, project.organization_id)
      |> ChangesetHelpers.validate_org_reference(:currency_id, Currency, project.organization_id)
      |> Repo.update()
      |> case do
        {:ok, project} ->
          project = Repo.preload(project, [:customer, :currency], force: true)
          Search.index_project(project)
          {:ok, project}

        error ->
          error
      end
    end)
  end

  def delete_project(%Project{} = project) do
    # One DELETE: the project row is locked first, then the cascade reaches its
    # estimation rows (the lock order other transactions follow, see
    # Estimations.restore_estimation/1). The project's and its estimations' search_index rows go with it
    # (foreign key ON DELETE CASCADE, not subject to RLS).
    Repo.ensure_org_context(fn -> Repo.delete(project) end)
  end

  def deletion_impact(%Project{} = project) do
    Repo.ensure_org_context(fn ->
      estimation_count =
        from(e in Estimate.EstimationEngine.Estimation,
          where: e.project_id == ^project.id
        )
        |> Repo.aggregate(:count)

      task_count =
        from(t in Estimate.EstimationEngine.Task,
          join: ep in Estimate.EstimationEngine.Epic,
          on: t.epic_id == ep.id,
          join: e in Estimate.EstimationEngine.Estimation,
          on: ep.estimation_id == e.id,
          where: e.project_id == ^project.id
        )
        |> Repo.aggregate(:count)

      collaborator_count =
        from(pc in ProjectCollaborator, where: pc.project_id == ^project.id)
        |> Repo.aggregate(:count)

      %{
        estimation_count: estimation_count,
        task_count: task_count,
        collaborator_count: collaborator_count
      }
    end)
  end

  def change_project(%Project{} = project, attrs \\ %{}) do
    Project.changeset(project, attrs)
  end

  @doc """
  Projects in org where user is the only owner (no other collaborator with role="owner").
  Returns `[{project, estimation_count}]` with `:customer` preloaded.
  """
  def list_sole_owned_projects(user_id, org_id) do
    Repo.ensure_org_context(fn ->
      co_owner_exists =
        from(pc2 in ProjectCollaborator,
          where:
            pc2.project_id == parent_as(:project).id and
              pc2.role == "owner" and
              pc2.user_id != ^user_id
        )

      results =
        from(p in Project,
          as: :project,
          join: pc in ProjectCollaborator,
          on: pc.project_id == p.id,
          where:
            p.organization_id == ^org_id and
              pc.user_id == ^user_id and
              pc.role == "owner" and
              not exists(co_owner_exists),
          left_join: e in assoc(p, :estimations),
          group_by: p.id,
          select: {p, count(e.id)},
          order_by: [asc: p.name]
        )
        |> Repo.all()

      projects = Enum.map(results, fn {p, _} -> p end) |> Repo.preload(:customer)
      project_map = Map.new(projects, &{&1.id, &1})

      Enum.map(results, fn {p, count} -> {Map.fetch!(project_map, p.id), count} end)
    end)
  end

  @doc """
  Locks (`FOR UPDATE`, stable order) the owner rows of every project in `org_id`
  that `user_id` owns and returns the locked collaborator row ids. Call inside a
  transaction before deciding whether the user is a project's last owner, so the
  decision cannot race `update_collaborator_role/2` / `remove_collaborator/1`.

  Runs under the org context like `list_sole_owned_projects/2`: the join on
  `projects` is subject to row-level security.
  """
  def lock_owner_rows_of_projects_owned_by(user_id, org_id) do
    Repo.ensure_org_context(fn ->
      owned_project_ids =
        from(pc in ProjectCollaborator,
          join: p in Project,
          on: p.id == pc.project_id,
          where: pc.user_id == ^user_id and pc.role == "owner" and p.organization_id == ^org_id,
          select: pc.project_id
        )

      from(pc in ProjectCollaborator,
        where: pc.role == "owner" and pc.project_id in subquery(owned_project_ids),
        order_by: pc.id,
        select: pc.id,
        lock: "FOR UPDATE"
      )
      |> Repo.all()
    end)
  end

  ## Collaborator permissions

  def can_change_role?(can_manage, current_user, collab) do
    can_manage && collab.user_id != current_user.id
  end

  def can_remove_collaborator?(can_manage, current_user, _current_collaborator, collab) do
    if collab.user_id == current_user.id do
      false
    else
      can_manage
    end
  end

  ## Collaborators

  @doc """
  Adds `user_id` (a member of the project's organization) to the project.
  Returns `{:error, :not_a_member}` for a non-member or an unknown project and,
  inside a request (org and user context set), `{:error, :unauthorized}` when the
  acting user may not manage the project's collaborators (any more).
  """
  def add_collaborator(project_id, user_id, role \\ "viewer") do
    Repo.ensure_org_context(fn ->
      # The memberships (target and acting user) are read FOR SHARE in the same
      # transaction as the insert: they conflict with the FOR UPDATE a
      # concurrent removal takes, and with a concurrent org-role change, so
      # either we see the change, or it waits until we have committed.
      Repo.transaction(fn ->
        org_id =
          from(p in Project, where: p.id == ^project_id, select: p.organization_id) |> Repo.one()

        if org_id && user_id in lock_memberships_for_share(org_id, [user_id | actor_ids()]) do
          _ = lock_owner_ids(project_id, "FOR SHARE")
          authorize_manager!(project_id)

          attrs = %{project_id: project_id, user_id: user_id, role: role}

          case %ProjectCollaborator{} |> ProjectCollaborator.changeset(attrs) |> Repo.insert() do
            {:ok, collaborator} -> collaborator
            {:error, changeset} -> Repo.rollback(changeset)
          end
        else
          Repo.rollback(:not_a_member)
        end
      end)
    end)
    |> AccessEvents.broadcast_on_ok(&[&1.user_id])
  end

  # FOR SHARE, ordered by id, on the `user_ids` memberships of `org_id`; returns
  # the user ids that really are members.
  defp lock_memberships_for_share(org_id, user_ids) do
    castable = user_ids |> Enum.uniq() |> Enum.filter(&match?({:ok, _}, Ecto.UUID.cast(&1)))

    from(m in Estimate.Accounts.Membership,
      where: m.organization_id == ^org_id and m.user_id in ^castable,
      order_by: m.id,
      select: m.user_id,
      lock: "FOR SHARE"
    )
    |> Repo.all()
  end

  # The acting user of the current request (LiveView or MCP: both put the ids
  # into the process dictionary), as a list: [] outside a request.
  defp actor_ids do
    case {Process.get(:rls_org_id), Process.get(:rls_user_id)} do
      {org_id, user_id} when is_binary(org_id) and is_binary(user_id) -> [user_id]
      _ -> []
    end
  end

  # Re-checks, inside the transaction and AFTER the acting user's membership and
  # the project's owner rows are locked, that the acting user may still manage
  # the project's collaborators. Callers check `can_manage_collaborators` (web)
  # or `Authz.manage_gate/1` (MCP) earlier, outside any lock; an owner demoted
  # or an admin downgraded in between would otherwise get one more change
  # through. Same SQL function as the RLS write policies, so the two agree; the
  # explicit check turns a refusal into `:unauthorized` instead of a row the
  # policy silently skips. Without a request context (system code, tests running
  # as the table owner) there is no acting user to check.
  defp authorize_manager!(project_id) do
    if actor_ids() != [] do
      %{rows: [[allowed?]]} =
        Repo.query!("SELECT can_manage_project_collaborators($1::uuid)", [
          Ecto.UUID.dump!(project_id)
        ])

      unless allowed?, do: Repo.rollback(:unauthorized)
    end

    :ok
  end

  @doc """
  Changes a collaborator's role. Returns `{:error, :last_owner}` when that would
  leave the project without an owner, `{:error, :not_found}` when the
  collaborator no longer exists, and `{:error, :unauthorized}` when the acting
  user (request context) may no longer manage the project's collaborators.
  """
  def update_collaborator_role(%ProjectCollaborator{} = collab, role) do
    Repo.ensure_org_context(fn ->
      guard_last_owner(collab, role != "owner", fn fresh ->
        fresh
        |> ProjectCollaborator.changeset(%{role: role})
        |> Repo.update()
      end)
    end)
    |> AccessEvents.broadcast_on_ok(&[&1.user_id])
  end

  @doc """
  Removes a collaborator. Returns `{:error, :last_owner}` when that would leave
  the project without an owner, `{:error, :not_found}` when the collaborator no
  longer exists, and `{:error, :unauthorized}` when the acting user (request
  context) may no longer manage the project's collaborators.
  """
  def remove_collaborator(%ProjectCollaborator{} = collab) do
    Repo.ensure_org_context(fn ->
      guard_last_owner(collab, true, &Repo.delete/1)
    end)
    |> AccessEvents.broadcast_on_ok(&[&1.user_id])
  end

  # Runs `write` unless it would strip the project of its last owner. The owner
  # rows are locked first, so concurrent demotions/removals serialize and the
  # second one sees the first one's result. The target row is then re-read
  # `FOR UPDATE`: a row deleted by a concurrent caller is `:not_found` (not a
  # stale-struct crash) and `write` receives the fresh row. Reads the database,
  # not `collab.role`, so a stale struct cannot slip through.
  # Do not call inside an outer `Repo.transaction/1`: a rollback here would
  # abort the outer transaction too.
  # The acting user's membership is locked (FOR SHARE) before the owner rows, in
  # the global lock order, and the acting user is re-authorized once both are
  # held (authorize_manager!/1).
  defp guard_last_owner(%ProjectCollaborator{} = collab, loses_owner?, write) do
    Repo.transaction(fn ->
      lock_actor_membership()
      owner_ids = lock_owner_ids(collab.project_id, "FOR UPDATE")
      authorize_manager!(collab.project_id)

      case Repo.one(
             from(pc in ProjectCollaborator, where: pc.id == ^collab.id, lock: "FOR UPDATE")
           ) do
        nil ->
          Repo.rollback(:not_found)

        fresh ->
          if loses_owner? and owner_ids == [fresh.id] do
            Repo.rollback(:last_owner)
          else
            case write.(fresh) do
              {:ok, result} -> result
              {:error, reason} -> Repo.rollback(reason)
            end
          end
      end
    end)
  end

  # Locks the project's owner rows in a stable order (deterministic lock order
  # avoids deadlocks between concurrent callers) and returns their ids. Lock
  # order everywhere: join-request rows, membership rows, project-collaborator
  # rows; project row, then its estimation rows; every multi-row lock ORDER BY id.
  # Under RLS, FOR UPDATE / FOR SHARE also apply the UPDATE policy: a caller who
  # does not manage the project locks (and gets) nothing.
  defp lock_owner_ids(project_id, "FOR UPDATE") do
    from(pc in ProjectCollaborator,
      where: pc.project_id == ^project_id and pc.role == "owner",
      order_by: pc.id,
      select: pc.id,
      lock: "FOR UPDATE"
    )
    |> Repo.all()
  end

  defp lock_owner_ids(project_id, "FOR SHARE") do
    from(pc in ProjectCollaborator,
      where: pc.project_id == ^project_id and pc.role == "owner",
      order_by: pc.id,
      select: pc.id,
      lock: "FOR SHARE"
    )
    |> Repo.all()
  end

  # The acting user's membership in the request's organization, FOR SHARE.
  defp lock_actor_membership do
    case actor_ids() do
      [] -> :ok
      ids -> _ = lock_memberships_for_share(Process.get(:rls_org_id), ids)
    end

    :ok
  end

  def get_collaborator(project_id, user_id) do
    Repo.ensure_org_context(fn ->
      Repo.get_by(ProjectCollaborator, project_id: project_id, user_id: user_id)
    end)
  end

  @doc """
  The collaborator of `project_id` whose user has `email` (trimmed; the column
  is citext, so case-insensitive). Scoped to the one project, never a
  system-wide lookup by e-mail.
  """
  def get_collaborator_by_email(project_id, email) when is_binary(email) do
    email = String.trim(email)

    Repo.ensure_org_context(fn ->
      from(pc in ProjectCollaborator,
        join: u in assoc(pc, :user),
        where: pc.project_id == ^project_id and u.email == ^email,
        preload: [user: u]
      )
      |> Repo.one()
    end)
  end

  def list_collaborators(project_id) do
    Repo.ensure_org_context(fn ->
      from(pc in ProjectCollaborator,
        where: pc.project_id == ^project_id,
        preload: [:user]
      )
      |> Repo.all()
    end)
  end

  def list_available_members(project_id, org_id) do
    Repo.ensure_org_context(fn ->
      existing_ids =
        from(pc in ProjectCollaborator, where: pc.project_id == ^project_id, select: pc.user_id)
        |> Repo.all()

      from(m in Estimate.Accounts.Membership,
        where: m.organization_id == ^org_id and m.user_id not in ^existing_ids,
        join: u in assoc(m, :user),
        preload: [:user],
        order_by: u.name
      )
      |> Repo.all()
    end)
  end

  ## Project Roles

  def list_project_roles(project_id) do
    Repo.ensure_org_context(fn ->
      from(pr in ProjectRole,
        where: pr.project_id == ^project_id,
        order_by: [asc: pr.position, asc: pr.name]
      )
      |> Repo.all()
    end)
  end

  def get_project_role!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(pr in ProjectRole,
        join: p in assoc(pr, :project),
        where: pr.id == ^id and p.organization_id == ^org_id
      )
      |> Repo.one!()
    end)
  end

  def list_project_roles_by_ids(role_ids) when is_list(role_ids) do
    Repo.ensure_org_context(fn ->
      from(pr in ProjectRole,
        where: pr.id in ^role_ids,
        order_by: [asc: pr.position, asc: pr.name]
      )
      |> Repo.all()
    end)
  end

  def create_project_role(project_id, attrs) do
    Repo.ensure_org_context(fn ->
      %ProjectRole{}
      |> ProjectRole.changeset(Map.put(attrs, "project_id", project_id))
      |> Repo.insert()
    end)
  end

  @doc """
  Updates a ProjectRole and syncs changes to all linked EstimationRoles.
  """
  def update_project_role(%ProjectRole{} = role, attrs) do
    Repo.ensure_org_context(fn ->
      Ecto.Multi.new()
      |> Ecto.Multi.update(:project_role, ProjectRole.changeset(role, attrs))
      |> Ecto.Multi.run(:sync_estimation_roles, fn _repo, %{project_role: updated_role} ->
        # Update all EstimationRoles that link to this ProjectRole
        from(er in Estimate.EstimationEngine.EstimationRole,
          where: er.project_role_id == ^updated_role.id
        )
        |> Repo.update_all(
          set: [
            name: updated_role.name,
            abbreviation: updated_role.abbreviation,
            hourly_rate: updated_role.hourly_rate,
            pm_overhead: updated_role.pm_overhead,
            qa_overhead: updated_role.qa_overhead,
            risk_buffer: updated_role.risk_buffer
          ]
        )

        {:ok, :synced}
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{project_role: role}} -> {:ok, role}
        {:error, :project_role, changeset, _} -> {:error, changeset}
      end
    end)
  end

  def delete_project_role(%ProjectRole{} = role) do
    Repo.ensure_org_context(fn ->
      Repo.delete(role)
    end)
  end

  def change_project_role(%ProjectRole{} = role, attrs \\ %{}) do
    ProjectRole.changeset(role, attrs)
  end

  @doc """
  Copies role templates from org to project, using rates for project's currency.
  Also copies PM overhead, QA overhead, and risk buffer percentages.
  """
  def copy_roles_from_templates(%Project{} = project, org_id) do
    Repo.ensure_org_context(fn ->
      templates = Accounts.list_role_templates(org_id)
      currency_id = project.currency_id

      with {:ok, _} <-
             Repo.insert_each(templates, fn template ->
               rate = Enum.find(template.rates, fn r -> r.currency_id == currency_id end)
               hourly_rate = if rate, do: rate.hourly_rate, else: Decimal.new(0)

               ProjectRole.changeset(%ProjectRole{}, %{
                 name: template.name,
                 abbreviation: template.abbreviation,
                 position: template.position,
                 hourly_rate: hourly_rate,
                 pm_overhead: template.pm_overhead || Decimal.new(0),
                 qa_overhead: template.qa_overhead || Decimal.new(0),
                 risk_buffer: template.risk_buffer || Decimal.new(0),
                 project_id: project.id
               })
             end) do
        :ok
      end
    end)
  end
end
