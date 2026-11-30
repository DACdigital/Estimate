defmodule EstimateWeb.MCP.Tools.GetCustomer do
  @moduledoc "Fetch one customer by id."

  use Anubis.Server.Component, type: :tool

  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
    field :id, :string, required: true, description: "Customer UUID"
  end

  @impl true
  def execute(%{id: id}, frame) do
    Read.fetch(frame, "customer not found", fn %{org_id: org_id} ->
      id |> Estimate.CRM.get_customer!(org_id) |> Serializers.customer()
    end)
  end
end
