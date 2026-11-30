defmodule EstimateWeb.MCP.Tools.RemoveProjectMember do
  @moduledoc "Remove a member's access to a project (org admin or project owner). You cannot remove yourself, and a project always keeps at least one owner. Undo by adding the member again."

  use Anubis.Server.Component, type: :tool

  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, ProjectMembers, Write}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
    field :email, :string, required: true, description: "Email of the project member"
  end

  @impl true
  def execute(params, frame) do
    Write.execute(frame, Authz.manage_gate(params.project_id), fn %{org_id: org_id} = claims ->
      with {:ok, user} <-
             ProjectMembers.resolve_removable_user(params.email, params.project_id, org_id),
           {:ok, collab} <- ProjectMembers.fetch_other(params.project_id, user, claims),
           {:ok, _removed} <- Portfolio.remove_collaborator(collab) do
        {:ok,
         %{removed: true, project_id: params.project_id, user_id: user.id, email: user.email}}
      end
    end)
  end
end
