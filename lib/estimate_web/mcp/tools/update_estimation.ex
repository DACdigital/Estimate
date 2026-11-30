defmodule EstimateWeb.MCP.Tools.UpdateEstimation do
  @moduledoc "Update an estimation's name/description/currency (org admin or project owner/editor)."

  use Anubis.Server.Component, type: :tool

  alias Estimate.EstimationEngine
  alias EstimateWeb.MCP.{Authz, Params, Serializers, Write}

  schema do
    field :id, :string, required: true, description: "Estimation UUID"
    field :name, :string
    field :description, :string
    field :currency, :string, description: "Currency code"
  end

  @impl true
  def execute(params, frame) do
    Write.execute(frame, Authz.edit_gate(:estimation, params.id), fn %{org_id: org_id} ->
      est = EstimationEngine.get_estimation!(params.id, org_id)

      with {:ok, attrs} <- change_attrs(params, org_id),
           {:ok, _updated} <- EstimationEngine.update_estimation(est, attrs) do
        est = EstimationEngine.get_estimation!(params.id, org_id)

        {:ok,
         Serializers.estimation_tree(est)
         |> Map.put(:url, Serializers.estimation_url(org_id, est.project_id, est.id))}
      end
    end)
  end

  defp change_attrs(params, org_id) do
    with {:ok, currency} <- Params.currency_change(params, org_id, "currency_id") do
      {:ok, Map.merge(Params.attrs(params, [:name, :description]), currency)}
    end
  end
end
