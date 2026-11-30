defmodule EstimateWeb.MCP.Tools.ListEstimations do
  @moduledoc "List a project's estimations (non-deleted). RLS hides projects the caller cannot see."

  use Anubis.Server.Component, type: :tool

  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
  end

  @impl true
  def execute(%{project_id: project_id}, frame) do
    Read.fetch(frame, "project not found", fn %{org_id: org_id} ->
      estimations = Estimate.EstimationEngine.list_estimations(project_id, org_id)
      %{estimations: Enum.map(estimations, &Serializers.estimation_summary/1)}
    end)
  end
end
