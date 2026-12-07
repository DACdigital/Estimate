defmodule EstimateWeb.MCP.Authz do
  @moduledoc """
  Authorization for MCP tools. RLS scopes rows to the org only,
  so these gates add the app's role + project-collaborator rules, mirroring
  the web app. All functions run inside `Scope.with_scope/2` (RLS context set).
  """

  alias Estimate.Accounts.Membership
  alias Estimate.{EstimationEngine, Organizations, Portfolio}
  alias Estimate.MCP.OAuth.Scopes
  alias Estimate.Portfolio.ProjectCollaborator

  def require_write_enabled(%{org_id: org_id}) do
    if Organizations.mcp_write_enabled?(org_id), do: :ok, else: {:error, :write_disabled}
  end

  def require_write_scope(%{scopes: scopes}) do
    if Scopes.write?(scopes), do: :ok, else: {:error, :insufficient_scope}
  end

  def require_org_admin(%{role: role}) do
    if role in Membership.admin_roles(), do: :ok, else: {:error, :unauthorized}
  end

  def require_org_admin(_), do: {:error, :unauthorized}

  def require_can_edit_project(project_id, %{role: role, user_id: user_id}) do
    cond do
      role in Membership.admin_roles() -> :ok
      collaborator_role(project_id, user_id) in ProjectCollaborator.edit_roles() -> :ok
      true -> {:error, :unauthorized}
    end
  end

  @doc """
  Org admins and project owners may manage a project's collaborators — the
  web's `:can_manage_collaborators`. `project_collaborators` has no read RLS, so
  the caller must have verified `project_id` against its org first (`ensure_project/2`).
  """
  def require_can_manage_project(project_id, %{role: role, user_id: user_id}) do
    cond do
      role in Membership.admin_roles() -> :ok
      collaborator_role(project_id, user_id) == "owner" -> :ok
      true -> {:error, :unauthorized}
    end
  end

  @doc """
  Read visibility of a project's collaborators: org admins and any collaborator.
  Everyone else gets `:not_found`, the same answer as for a missing project.
  `project_collaborators` has no read RLS, so the caller must have verified
  `project_id` against its org first (`ensure_project/2`).
  """
  def require_can_view_project(project_id, %{role: role, user_id: user_id}) do
    if role in Membership.admin_roles() or collaborator_role(project_id, user_id) != nil,
      do: :ok,
      else: {:error, :not_found}
  end

  @doc "Gate for the project-member write tools: the project is in the caller's org and the caller may manage it."
  def manage_gate(project_id) do
    fn claims ->
      with {:ok, pid} <- ensure_project(project_id, claims.org_id) do
        require_can_manage_project(pid, claims)
      end
    end
  end

  @doc """
  Gate for the edit tools: `id` (of `kind`: `:project | :estimation | :epic | :role | :task`)
  resolves to a project in the caller's org and the caller may edit it.
  Returns `fn claims -> :ok | {:error, :not_found | :unauthorized}`.
  """
  def edit_gate(kind, id) do
    fn claims ->
      with {:ok, pid} <- project_id_for(kind, id, claims.org_id) do
        require_can_edit_project(pid, claims)
      end
    end
  end

  def ensure_project(project_id, org_id), do: project_id_for(:project, project_id, org_id)

  def project_id_for(kind, id, org_id) do
    case do_resolve(kind, id, org_id) do
      nil -> {:error, :not_found}
      project_id -> {:ok, project_id}
    end
  rescue
    Ecto.NoResultsError -> {:error, :not_found}
    Ecto.Query.CastError -> {:error, :not_found}
  end

  defp do_resolve(:project, id, org_id),
    do: if(Portfolio.project_in_org?(id, org_id), do: id)

  defp do_resolve(:estimation, id, org_id),
    do: EstimationEngine.get_estimation_project_id(id, org_id)

  defp do_resolve(:epic, id, org_id),
    do:
      EstimationEngine.get_estimation_project_id(
        EstimationEngine.get_epic!(id, org_id).estimation_id,
        org_id
      )

  defp do_resolve(:role, id, org_id),
    do:
      EstimationEngine.get_estimation_project_id(
        EstimationEngine.get_role!(id, org_id).estimation_id,
        org_id
      )

  defp do_resolve(:task, id, org_id) do
    epic_id = EstimationEngine.get_task!(id, org_id).epic_id

    EstimationEngine.get_estimation_project_id(
      EstimationEngine.get_epic!(epic_id, org_id).estimation_id,
      org_id
    )
  end

  defp collaborator_role(project_id, user_id) do
    case Portfolio.get_collaborator(project_id, user_id) do
      %{role: role} -> role
      _ -> nil
    end
  end
end
