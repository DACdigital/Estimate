defmodule EstimateWeb.MCP.Tools.UpdateProjectMember do
  @moduledoc "Change a project member's role (org admin or project owner). You cannot change your own role, and a project always keeps at least one owner."

  use Anubis.Server.Component, type: :tool

  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, ProjectMembers, Write}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
    field :email, :string, required: true, description: "Email of the project member"
    field :role, :enum, values: ["owner", "editor", "viewer"], required: true
  end

  @impl true
  def execute(params, frame) do
    Write.execute(frame, Authz.manage_gate(params.project_id), fn %{org_id: org_id} = claims ->
      with {:ok, user} <- ProjectMembers.resolve_user(params.email, org_id),
           {:ok, collab} <- ProjectMembers.fetch_other(params.project_id, user, claims),
           {:ok, updated} <- Portfolio.update_collaborator_role(collab, params.role) do
        {:ok, ProjectMembers.reply(org_id, params.project_id, user, updated.role)}
      end
    end)
  end
end
