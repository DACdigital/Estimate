defmodule EstimateWeb.MCP.Tools.ListOrganizationMembers do
  @moduledoc "List the organization's members (name, email, organization role). Use an email with add_project_member to grant project access."

  use Anubis.Server.Component, type: :tool

  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
  end

  @impl true
  def execute(_params, frame) do
    Read.list(frame, fn %{org_id: org_id} ->
      members =
        org_id
        |> Estimate.Organizations.list_organization_members()
        |> Enum.sort_by(&{String.downcase(&1.user.name || ""), &1.user.email})
        |> Enum.map(&Serializers.member/1)

      %{members: members}
    end)
  end
end
