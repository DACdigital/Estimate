defmodule EstimateWeb.MCP.Tools.GetEstimation do
  @moduledoc "Fetch one estimation with the full epic → task → per-role hours tree plus calculated totals."

  use Anubis.Server.Component, type: :tool

  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
    field :id, :string, required: true, description: "Estimation UUID"
  end

  @impl true
  def execute(%{id: id}, frame) do
    Read.fetch(frame, "estimation not found", fn %{org_id: org_id} ->
      id |> Estimate.EstimationEngine.get_estimation!(org_id) |> Serializers.estimation_tree()
    end)
  end
end
