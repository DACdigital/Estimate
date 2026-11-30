defmodule EstimateWeb.MCP.Tools.AddEstimationRole do
  @moduledoc "Add a role (with hourly rate + optional PM/QA/risk overheads) to an estimation. Task efforts reference roles by their abbreviation."

  use Anubis.Server.Component, type: :tool

  alias Estimate.EstimationEngine
  alias EstimateWeb.MCP.{Authz, Params, Serializers, Write}

  schema do
    field :estimation_id, :string, required: true
    field :name, :string, required: true

    field :abbreviation, :string,
      required: true,
      description: "1–5 chars, referenced by task efforts"

    field :hourly_rate, {:either, {:float, :integer}}
    field :pm_overhead, {:either, {:float, :integer}}, description: "0–100 (%)"
    field :qa_overhead, {:either, {:float, :integer}}, description: "0–100 (%)"
    field :risk_buffer, {:either, {:float, :integer}}, description: "0–100 (%)"
  end

  @impl true
  def execute(params, frame) do
    Write.execute(frame, Authz.edit_gate(:estimation, params.estimation_id), fn %{org_id: org_id} ->
      with {:ok, role} <- EstimationEngine.create_role(attrs(params)) do
        pid = EstimationEngine.get_estimation_project_id(params.estimation_id, org_id)

        {:ok,
         Serializers.estimation_role(role)
         |> Map.put(:url, Serializers.estimation_url(org_id, pid, params.estimation_id))}
      end
    end)
  end

  defp attrs(params) do
    %{
      "estimation_id" => params.estimation_id,
      "name" => params.name,
      "abbreviation" => params.abbreviation,
      "position" => 0
    }
    |> put_num("hourly_rate", params[:hourly_rate])
    |> put_num("pm_overhead", params[:pm_overhead])
    |> put_num("qa_overhead", params[:qa_overhead])
    |> put_num("risk_buffer", params[:risk_buffer])
  end

  # Omitted numeric fields must be left out of attrs entirely so the
  # `EstimationRole` schema's `default: Decimal.new(0)` applies on insert —
  # casting an explicit nil into a NOT NULL column crashes uncaught.
  defp put_num(map, _key, nil), do: map
  defp put_num(map, key, n), do: Map.put(map, key, to_string(Params.num(n)))
end
