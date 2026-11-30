defmodule EstimateWeb.MCP.Tools.ListProjectMembers do
  @moduledoc "List who has access to a project and with which role (owner / editor / viewer). Visible to org admins and to the project's own members."

  use Anubis.Server.Component, type: :tool

  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, Read, Serializers}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
  end

  @impl true
  def execute(%{project_id: project_id}, frame) do
    Read.fetch(frame, "project not found", fn claims ->
      with {:ok, pid} <- Authz.ensure_project(project_id, claims.org_id),
           :ok <- Authz.require_can_view_project(pid, claims) do
        members =
          pid
          |> Portfolio.list_collaborators()
          |> Enum.sort_by(
            &{&1.role != "owner", String.downcase(&1.user.name || ""), &1.user.email}
          )
          |> Enum.map(&Serializers.member/1)

        %{project_id: project_id, members: members}
      end
    end)
  end
end
