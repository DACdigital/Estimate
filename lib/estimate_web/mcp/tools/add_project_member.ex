defmodule EstimateWeb.MCP.Tools.AddProjectMember do
  @moduledoc "Give an existing organization member access to a project (org admin or project owner). Find emails with list_organization_members. Cannot invite people outside the organization."

  use Anubis.Server.Component, type: :tool

  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, ProjectMembers, Write}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
    field :email, :string, required: true, description: "Email of an existing organization member"

    field :role, :enum,
      values: ["owner", "editor", "viewer"],
      default: "viewer",
      description: "owner: manage access; editor: edit estimations; viewer: read-only"
  end

  @impl true
  def execute(params, frame) do
    role = params[:role] || "viewer"

    Write.execute(frame, Authz.manage_gate(params.project_id), fn %{org_id: org_id} ->
      with {:ok, user} <- ProjectMembers.resolve_user(params.email, org_id),
           :ok <- ensure_new(params.project_id, user),
           {:ok, _collab} <- Portfolio.add_collaborator(params.project_id, user.id, role) do
        {:ok, ProjectMembers.reply(org_id, params.project_id, user, role)}
      end
    end)
  end

  defp ensure_new(project_id, user) do
    if Portfolio.get_collaborator(project_id, user.id),
      do: {:error, :already_a_project_member},
      else: :ok
  end
end
