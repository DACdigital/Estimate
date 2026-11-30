defmodule Estimate.ExchangeRates.FrankfurterTest do
  use ExUnit.Case, async: true

  alias Estimate.ExchangeRates.Frankfurter

  test "200 with rates -> decimals keyed by code; request carries base and symbols" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      assert conn.host == "api.frankfurter.dev"
      assert conn.request_path == "/v1/latest"
      assert conn.query_string == "base=PLN&symbols=EUR,USD"
      Req.Test.json(conn, %{"rates" => %{"EUR" => 0.2345, "USD" => 0.25}})
    end)

    assert Frankfurter.fetch_rates("PLN", ["EUR", "USD"]) ==
             {:ok, %{"EUR" => Decimal.new("0.2345"), "USD" => Decimal.new("0.25")}}
  end

  test "non-200 -> error text with status and body" do
    Req.Test.stub(Estimate.HTTP, fn conn ->
      conn |> Plug.Conn.put_status(422) |> Req.Test.json(%{"message" => "bad base"})
    end)

    assert Frankfurter.fetch_rates("XXX", ["EUR"]) ==
             {:error, ~s(Frankfurter 422: %{"message" => "bad base"})}
  end

  test "transport failure -> {:error, text}" do
    Req.Test.stub(Estimate.HTTP, &Req.Test.transport_error(&1, :timeout))
    assert {:error, reason} = Frankfurter.fetch_rates("PLN", ["EUR"])
    assert reason =~ "timeout"
  end

  test "no targets -> empty map without any request" do
    Req.Test.stub(Estimate.HTTP, fn _ -> flunk("no request expected") end)
    assert Frankfurter.fetch_rates("PLN", []) == {:ok, %{}}
  end
end
