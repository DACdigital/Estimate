defmodule Estimate.ExchangeRatesTest do
  use ExUnit.Case, async: true

  alias Estimate.ExchangeRates

  test "fetch_rates/2 delegates to the default provider (Frankfurter) with base and targets" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      assert conn.query_string == "base=PLN&symbols=EUR,USD"
      Req.Test.json(conn, %{"rates" => %{"EUR" => 0.23, "USD" => 0.25}})
    end)

    assert ExchangeRates.fetch_rates("PLN", ["EUR", "USD"]) ==
             {:ok, %{"EUR" => Decimal.new("0.23"), "USD" => Decimal.new("0.25")}}
  end

  test "provider errors come back as {:error, reason}" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"message" => "down"})
    end)

    assert {:error, "Frankfurter 500:" <> _} = ExchangeRates.fetch_rates("PLN", ["EUR"])
  end
end
