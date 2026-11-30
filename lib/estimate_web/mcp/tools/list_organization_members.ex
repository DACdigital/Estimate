defmodule EstimateWeb.MCP.Tools.ListOrganizationMembers do
  @moduledoc "List the organization's members (name, email, organization role). Use an email with add_project_member to grant project access."

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Response
  alias EstimateWeb.MCP.{Scope, Serializers}

  schema do
  end

  @impl true
  def execute(_params, frame) do
    members =
      Scope.with_scope(frame, fn %{org_id: org_id} ->
        Estimate.Organizations.list_organization_members(org_id)
      end)
      |> Enum.sort_by(&{String.downcase(&1.user.name || ""), &1.user.email})
      |> Enum.map(&Serializers.member/1)

    {:reply, Response.json(Response.tool(), %{members: members}), frame}
  end
end
