defmodule Estimate.CurrenciesContextTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Accounts.{Currency, Organization}
  alias Estimate.Organizations.Currencies

  # Every new organization is seeded with USD (main, 1.0), EUR 0.92, GBP 0.79, PLN 4.0.
  setup do
    %{organization: org} = user_with_organization_fixture()
    %{organization: other} = user_with_organization_fixture()
    %{org: org, other: other}
  end

  defp by_code(org_id, code), do: Currencies.get_currency_by_code(org_id, code)

  describe "queries" do
    test "list_currencies/1 puts the main currency first, then orders by code", %{org: org} do
      assert Currencies.list_currencies(org.id) |> Enum.map(& &1.code) ==
               ["USD", "EUR", "GBP", "PLN"]
    end

    test "list_currencies/1 never returns another organization's currencies", %{
      org: org,
      other: other
    } do
      ids = Currencies.list_currencies(org.id) |> Enum.map(& &1.id)
      other_ids = Currencies.list_currencies(other.id) |> Enum.map(& &1.id)
      assert MapSet.disjoint?(MapSet.new(ids), MapSet.new(other_ids))
    end

    test "get_currency!/2 finds by id inside the organization only", %{org: org, other: other} do
      eur = by_code(org.id, "EUR")
      assert Currencies.get_currency!(eur.id, org.id).code == "EUR"

      assert_raise Ecto.NoResultsError, fn -> Currencies.get_currency!(eur.id, other.id) end
    end

    test "get_main_currency/1 returns the one main currency", %{org: org} do
      assert %Currency{code: "USD", is_main: true} = Currencies.get_main_currency(org.id)
    end

    test "get_currency_by_code/2 ignores case and scopes to the organization", %{
      org: org,
      other: other
    } do
      assert %Currency{code: "EUR", organization_id: id} = by_code(org.id, "eur")
      assert id == org.id
      assert by_code(org.id, "XXX") == nil
      assert by_code(other.id, "eur").organization_id == other.id
    end

    test "queries obey row-level security: another org's id yields nothing under this org's context",
         %{org: org, other: other} do
      Repo.assume_app_role()
      Repo.put_org_id(org.id)

      assert length(Currencies.list_currencies(org.id)) == 4
      assert Currencies.list_currencies(other.id) == []
      assert by_code(other.id, "EUR") == nil
    end
  end

  describe "set_main_currency/1" do
    test "makes the currency main at 1.0 and rebases every other rate against it", %{org: org} do
      eur = by_code(org.id, "EUR")

      assert {:ok, %Currency{code: "EUR", is_main: true} = main} =
               Currencies.set_main_currency(eur)

      assert Decimal.equal?(main.exchange_rate, 1)

      assert %Currency{code: "EUR"} = Currencies.get_main_currency(org.id)
      assert Currencies.list_currencies(org.id) |> Enum.count(& &1.is_main) == 1

      # new rate = old rate / EUR's old rate (0.92), rounded to 6 places
      assert by_code(org.id, "USD").exchange_rate == Decimal.new("1.086957")
      assert by_code(org.id, "GBP").exchange_rate == Decimal.new("0.858696")
      assert by_code(org.id, "PLN").exchange_rate == Decimal.new("4.347826")
      refute by_code(org.id, "USD").is_main
    end

    test "other organizations are untouched", %{org: org, other: other} do
      before =
        Currencies.list_currencies(other.id) |> Enum.map(&{&1.code, &1.exchange_rate, &1.is_main})

      {:ok, _} = Currencies.set_main_currency(by_code(org.id, "PLN"))

      assert Currencies.list_currencies(other.id)
             |> Enum.map(&{&1.code, &1.exchange_rate, &1.is_main}) == before
    end

    test "a failure rolls the whole switch back", %{org: org} do
      eur = by_code(org.id, "EUR")

      assert {:error, %Ecto.Changeset{} = cs} =
               Currencies.set_main_currency(%{eur | symbol: nil})

      assert %{symbol: ["can't be blank"]} = errors_on(cs)
      assert %Currency{code: "USD"} = Currencies.get_main_currency(org.id)
      assert by_code(org.id, "PLN").exchange_rate == Decimal.new("4.0")
    end
  end

  describe "create_currency/2" do
    test "stores the code upcased under the organization", %{org: org} do
      assert {:ok, c} =
               Currencies.create_currency(org.id, %{
                 "code" => "chf",
                 "name" => "Swiss Franc",
                 "symbol" => "Fr",
                 "symbol_position" => "suffix",
                 "exchange_rate" => "0.88"
               })

      assert c.code == "CHF"
      assert c.symbol_position == "suffix"
      assert c.exchange_rate == Decimal.new("0.88")
      assert by_code(org.id, "CHF").id == c.id
    end

    test "a duplicate code in the same organization is an error on :organization_id", %{org: org} do
      assert {:error, cs} =
               Currencies.create_currency(org.id, %{
                 "code" => "eur",
                 "name" => "Again",
                 "symbol" => "E"
               })

      assert errors_on(cs)
             |> Map.values()
             |> List.flatten()
             |> Enum.any?(&(&1 =~ "has already been taken"))
    end

    test "the same code is fine in another organization", %{other: other} do
      assert by_code(other.id, "EUR")
    end

    test "rejects a non-positive rate, a bad code length and a bad symbol position", %{org: org} do
      assert {:error, cs} =
               Currencies.create_currency(org.id, %{
                 "code" => "TOOLONG",
                 "name" => "x",
                 "symbol" => "x",
                 "symbol_position" => "middle",
                 "exchange_rate" => "0"
               })

      errors = errors_on(cs)
      assert errors[:code]
      assert errors[:symbol_position]
      assert errors[:exchange_rate]
    end

    test "a main currency must have rate 1.0", %{org: org} do
      assert {:error, cs} =
               Currencies.create_currency(org.id, %{
                 "code" => "XXX",
                 "name" => "x",
                 "symbol" => "x",
                 "is_main" => "true",
                 "exchange_rate" => "2"
               })

      assert %{exchange_rate: ["must be 1.0 for main currency"]} = errors_on(cs)
    end
  end

  describe "update_currency/2 and change_currency/2" do
    test "update_currency changes the rate", %{org: org} do
      eur = by_code(org.id, "EUR")
      assert {:ok, c} = Currencies.update_currency(eur, %{"exchange_rate" => "0.95"})
      assert c.exchange_rate == Decimal.new("0.95")
      assert by_code(org.id, "EUR").exchange_rate == Decimal.new("0.95")
    end

    test "update_currency rejects invalid data and leaves the row alone", %{org: org} do
      eur = by_code(org.id, "EUR")

      assert {:error, cs} =
               Currencies.update_currency(eur, %{"exchange_rate" => "-1", "name" => ""})

      assert %{exchange_rate: [_], name: [_]} = errors_on(cs)
      assert by_code(org.id, "EUR").exchange_rate == Decimal.new("0.92")
    end

    test "change_currency returns a changeset carrying the attrs", %{org: org} do
      eur = by_code(org.id, "EUR")
      cs = Currencies.change_currency(eur, %{"name" => "Euros"})
      assert %Ecto.Changeset{valid?: true, changes: %{name: "Euros"}} = cs
      assert %Ecto.Changeset{changes: changes} = Currencies.change_currency(eur)
      assert changes == %{}
    end
  end

  describe "delete_currency/1" do
    test "deletes an unused currency", %{org: org} do
      gbp = by_code(org.id, "GBP")
      assert {:ok, %Currency{}} = Currencies.delete_currency(gbp)
      assert by_code(org.id, "GBP") == nil
    end

    test "refuses the main currency without touching it", %{org: org} do
      usd = by_code(org.id, "USD")
      assert {:error, :is_main_currency} = Currencies.delete_currency(usd)
      assert by_code(org.id, "USD")
    end
  end

  describe "fetch_and_apply_rates/1" do
    test "updates the rates the provider returned, leaves the rest, stamps the organization", %{
      org: org
    } do
      Req.Test.stub(Estimate.HTTP, fn conn ->
        # main currency is the base; the others are requested in code order
        assert conn.query_string == "base=USD&symbols=EUR,GBP,PLN"
        Req.Test.json(conn, %{"rates" => %{"EUR" => 0.5, "GBP" => 0.25, "XXX" => 9}})
      end)

      assert {:ok, %{fetched_at: %DateTime{} = at, updated_count: 2}} =
               Currencies.fetch_and_apply_rates(org.id)

      assert by_code(org.id, "EUR").exchange_rate == Decimal.new("0.5")
      assert by_code(org.id, "GBP").exchange_rate == Decimal.new("0.25")
      # PLN was not in the provider answer: untouched
      assert by_code(org.id, "PLN").exchange_rate == Decimal.new("4.0")
      assert by_code(org.id, "USD").exchange_rate == Decimal.new("1.0")
      assert Repo.get!(Organization, org.id).rates_fetched_at == at
    end

    test "other organizations' rates and stamp are untouched", %{org: org, other: other} do
      Req.Test.stub(Estimate.HTTP, &Req.Test.json(&1, %{"rates" => %{"EUR" => 0.5}}))

      assert {:ok, _} = Currencies.fetch_and_apply_rates(org.id)
      assert by_code(other.id, "EUR").exchange_rate == Decimal.new("0.92")
      assert Repo.get!(Organization, other.id).rates_fetched_at == nil
    end

    test "an empty provider answer still stamps the time and reports zero updates", %{org: org} do
      Req.Test.stub(Estimate.HTTP, &Req.Test.json(&1, %{"rates" => %{}}))

      assert {:ok, %{fetched_at: %DateTime{}, updated_count: 0}} =
               Currencies.fetch_and_apply_rates(org.id)

      assert Repo.get!(Organization, org.id).rates_fetched_at
    end

    test "a provider error is returned as-is and nothing changes", %{org: org} do
      Req.Test.stub(Estimate.HTTP, fn conn ->
        conn |> Plug.Conn.put_status(503) |> Req.Test.json(%{"message" => "down"})
      end)

      assert {:error, "Frankfurter 503:" <> _} = Currencies.fetch_and_apply_rates(org.id)
      assert by_code(org.id, "EUR").exchange_rate == Decimal.new("0.92")
      assert Repo.get!(Organization, org.id).rates_fetched_at == nil
    end

    test "a transport failure is an error tuple, not a raise", %{org: org} do
      Req.Test.stub(Estimate.HTTP, &Req.Test.transport_error(&1, :timeout))
      assert {:error, reason} = Currencies.fetch_and_apply_rates(org.id)
      assert is_binary(reason) and reason =~ "timeout"
    end

    test "with no target currencies the provider is not called and nothing is stamped", %{
      org: org
    } do
      Req.Test.stub(Estimate.HTTP, fn _ -> flunk("provider must not be called") end)

      for code <- ~w(EUR GBP PLN),
          do: {:ok, _} = Currencies.delete_currency(by_code(org.id, code))

      assert {:ok, %{fetched_at: nil, updated_count: 0}} =
               Currencies.fetch_and_apply_rates(org.id)

      assert Repo.get!(Organization, org.id).rates_fetched_at == nil
    end

    test "without a main currency the provider is not called either", %{org: org} do
      Req.Test.stub(Estimate.HTTP, fn _ -> flunk("provider must not be called") end)

      {_, _} =
        Repo.update_all(from(c in Currency, where: c.organization_id == ^org.id),
          set: [is_main: false]
        )

      assert {:ok, %{fetched_at: nil, updated_count: 0}} =
               Currencies.fetch_and_apply_rates(org.id)
    end
  end
end
