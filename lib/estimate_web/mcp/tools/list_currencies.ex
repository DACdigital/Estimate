defmodule EstimateWeb.MCP.Tools.ListCurrencies do
  @moduledoc "List the organization's currencies with exchange rates (main currency first)."

  use Anubis.Server.Component, type: :tool

  alias Estimate.Organizations.Currencies
  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
  end

  @impl true
  def execute(_params, frame) do
    Read.list(frame, fn %{org_id: org_id} ->
      currencies =
        org_id
        |> Currencies.list_currencies()
        |> Enum.map(&Serializers.currency/1)

      %{currencies: currencies}
    end)
  end
end
