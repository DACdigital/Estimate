defmodule EstimateWeb.MCP.Tools.ListTemplates do
  @moduledoc "List the organization's estimation templates."

  use Anubis.Server.Component, type: :tool

  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
    field :limit, :integer, min: 1, max: 200, default: 50
  end

  @impl true
  def execute(params, frame) do
    Read.list(frame, fn %{org_id: org_id} ->
      templates =
        org_id
        |> Estimate.Templates.list_estimation_templates()
        |> Enum.take(params.limit)
        |> Enum.map(&Serializers.template_summary/1)

      %{templates: templates}
    end)
  end
end
