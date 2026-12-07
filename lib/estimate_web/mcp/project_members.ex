defmodule EstimateWeb.MCP.ProjectMembers do
  @moduledoc """
  Shared steps for the project-member write tools. People are addressed by
  email and must already belong to the caller's organization.

  `project_collaborators` has no read RLS: callers pass only a `project_id` that
  `Authz.manage_gate/1` has already verified against the caller's org. Writes
  are re-checked by the context functions and the table's write policies.
  """

  alias Estimate.{Organizations, Portfolio}
  alias EstimateWeb.MCP.Serializers

  @doc "The org member behind `email`. Same answer for a foreign and an unknown address."
  def resolve_user(email, org_id) do
    case Organizations.get_member_by_email(org_id, email) do
      %{user: user} -> {:ok, user}
      nil -> {:error, :member_not_found}
    end
  end

  @doc """
  Like `resolve_user/2`, for removal only: when no org member has `email`, fall
  back to a collaborator of THIS project with that email (a user who left the
  organization but kept a leftover row). Never a system-wide e-mail lookup, and
  the same error for every miss, so it cannot probe for accounts. Callers have
  already passed `Authz.manage_gate/1` for `project_id`.
  """
  def resolve_removable_user(email, project_id, org_id) do
    with {:error, :member_not_found} <- resolve_user(email, org_id) do
      case Portfolio.get_collaborator_by_email(project_id, email) do
        %{user: user} -> {:ok, user}
        nil -> {:error, :member_not_found}
      end
    end
  end

  @doc "The target's collaborator row on the project; never the caller's own (mirrors the web's self-guards)."
  def fetch_other(project_id, user, %{user_id: caller_id}) do
    case Portfolio.get_collaborator(project_id, user.id) do
      nil -> {:error, :not_a_project_member}
      %{user_id: ^caller_id} -> {:error, :self_change}
      collab -> {:ok, collab}
    end
  end

  @doc "Success body for add/update: the member plus where to see them."
  def reply(org_id, project_id, user, role) do
    %{user: user, role: role}
    |> Serializers.member()
    |> Map.put(:project_id, project_id)
    |> Map.put(:url, Serializers.project_members_url(org_id, project_id))
  end
end
