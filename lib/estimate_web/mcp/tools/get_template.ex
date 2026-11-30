defmodule EstimateWeb.MCP.Tools.GetTemplate do
  @moduledoc "Fetch one estimation template with its epics and tasks."

  use Anubis.Server.Component, type: :tool

  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
    field :id, :string, required: true, description: "Template UUID"
  end

  @impl true
  def execute(%{id: id}, frame) do
    Read.fetch(frame, "template not found", fn %{org_id: org_id} ->
      id |> Estimate.Templates.get_estimation_template!(org_id) |> Serializers.template_tree()
    end)
  end
end
