defmodule EstimateWeb.MCP.Tools.ListProjectMembers do
  @moduledoc "List who has access to a project and with which role (owner / editor / viewer). Visible to org admins and to the project's own members."

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Response
  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, Scope, Serializers}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
  end

  @impl true
  def execute(%{project_id: project_id}, frame) do
    result =
      Scope.with_scope(frame, fn claims ->
        with {:ok, pid} <- Authz.ensure_project(project_id, claims.org_id),
             :ok <- Authz.require_can_view_project(pid, claims) do
          {:ok, Portfolio.list_collaborators(pid)}
        end
      end)

    case result do
      {:ok, collaborators} ->
        members =
          collaborators
          |> Enum.sort_by(
            &{&1.role != "owner", String.downcase(&1.user.name || ""), &1.user.email}
          )
          |> Enum.map(&Serializers.member/1)

        {:reply, Response.json(Response.tool(), %{project_id: project_id, members: members}),
         frame}

      {:error, :not_found} ->
        {:reply, Response.error(Response.tool(), "project not found"), frame}
    end
  end
end
