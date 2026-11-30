defmodule EstimateWeb.MCP.Tools.ListRoleTemplates do
  @moduledoc "List the organization's role templates with per-currency hourly rates."

  use Anubis.Server.Component, type: :tool

  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
  end

  @impl true
  def execute(_params, frame) do
    Read.list(frame, fn %{org_id: org_id} ->
      role_templates =
        org_id
        |> Estimate.Accounts.list_role_templates()
        |> Enum.map(&Serializers.role_template/1)

      %{role_templates: role_templates}
    end)
  end
end
