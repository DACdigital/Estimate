defmodule EstimateWeb.MCP.ParamsTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Organizations.Currencies
  alias EstimateWeb.MCP.Params

  describe "attrs/2" do
    test "takes only the listed keys and stringifies them" do
      assert Params.attrs(%{id: "x", name: "N", description: "D", other: 1}, [
               :name,
               :description
             ]) ==
               %{"name" => "N", "description" => "D"}
    end

    test "keeps an explicit nil, omits an absent key" do
      assert Params.attrs(%{name: "N", description: nil}, [:name, :description, :priority]) ==
               %{"name" => "N", "description" => nil}
    end
  end

  describe "currency_change/3" do
    setup do
      %{organization: org} = user_with_organization_fixture()
      currency = Currencies.get_currency_by_code(org.id, "EUR")
      %{org: org, currency: currency}
    end

    test "absent key changes nothing", %{org: org} do
      assert Params.currency_change(%{name: "N"}, org.id, "currency_id") == {:ok, %{}}
    end

    test "blank or nil clears the currency under the given attr key", %{org: org} do
      assert Params.currency_change(%{currency: ""}, org.id, "currency_id") ==
               {:ok, %{"currency_id" => nil}}

      assert Params.currency_change(%{currency: nil}, org.id, "default_currency_id") ==
               {:ok, %{"default_currency_id" => nil}}
    end

    test "a known code resolves to its id; an unknown code is an error text", %{
      org: org,
      currency: currency
    } do
      assert Params.currency_change(%{currency: currency.code}, org.id, "currency_id") ==
               {:ok, %{"currency_id" => currency.id}}

      assert Params.currency_change(%{currency: "XYZ"}, org.id, "currency_id") ==
               {:error, "unknown currency code: XYZ"}
    end
  end

  describe "num/1" do
    test "whole floats become integers; fractions and integers are untouched" do
      assert Params.num(100.0) === 100
      assert Params.num(7.5) === 7.5
      assert Params.num(8) === 8
      assert to_string(Params.num(100.0)) == "100"
    end
  end
end
