defmodule EstimateWeb.SettingsLive.CurrenciesTest do
  use EstimateWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Estimate.{PortfolioFixtures, EstimationEngineFixtures}
  alias Estimate.Organizations.Currencies
  alias Estimate.Repo

  setup :register_and_log_in_org_owner

  test "update_field refuses non-whitelisted fields", %{conn: conn, org: org} do
    [_main, eur | _] = Currencies.list_currencies(org.id)
    {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

    html =
      render_click(lv, "update_field", %{"id" => eur.id, "field" => "is_main", "value" => "true"})

    assert html =~ "Not authorized"
    refute Repo.reload!(eur).is_main

    html =
      render_click(lv, "update_field", %{
        "id" => eur.id,
        "field" => "exchange_rate",
        "value" => "0"
      })

    assert html =~ "Not authorized"
  end

  test "update_field still edits a whitelisted field", %{conn: conn, org: org} do
    [_main, eur | _] = Currencies.list_currencies(org.id)
    {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
    render_click(lv, "update_field", %{"id" => eur.id, "field" => "name", "value" => "Euro (EU)"})
    assert Repo.reload!(eur).name == "Euro (EU)"
  end

  test "deleting a currency in use flashes the reason", %{conn: conn, org: org, user: owner} do
    [_main, eur | _] = Currencies.list_currencies(org.id)
    project = project_fixture(nil, owner)
    _ = estimation_fixture(project, %{"currency_id" => eur.id})
    {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
    render_click(lv, "confirm_delete", %{"id" => eur.id})
    html = render_click(lv, "delete_currency", %{})
    assert html =~ "is used by estimations"
    assert Repo.get(Estimate.Accounts.Currency, eur.id)
  end

  defp by_code(org, code),
    do: Enum.find(Currencies.list_currencies(org.id), &(&1.code == code))

  defp allow_http(lv), do: Req.Test.allow(Estimate.HTTP, self(), lv.pid)

  defp stub_rates(rates),
    do: Req.Test.stub(Estimate.HTTP, &Req.Test.json(&1, %{"rates" => rates}))

  defp new_currency(overrides \\ %{}) do
    Map.merge(
      %{
        "code" => "CHF",
        "name" => "Swiss Franc",
        "symbol" => "Fr",
        "symbol_position" => "suffix",
        "exchange_rate" => "0.95"
      },
      overrides
    )
  end

  defp snapshot(org) do
    Enum.map(
      Currencies.list_currencies(org.id),
      &{&1.id, &1.code, &1.name, &1.symbol, &1.symbol_position, &1.exchange_rate, &1.is_main}
    )
  end

  describe "admin: add currency" do
    test "adds a currency with the submitted attributes and resets the form", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      html =
        lv
        |> form("form[phx-submit=add_currency]", %{"currency" => new_currency()})
        |> render_submit()

      assert html =~ "Currency added"
      chf = by_code(org, "CHF")
      assert chf.name == "Swiss Franc"
      assert chf.symbol == "Fr"
      assert chf.symbol_position == "suffix"
      assert Decimal.equal?(chf.exchange_rate, Decimal.new("0.95"))
      refute chf.is_main
      assert has_element?(lv, "input[value=CHF]")
      assert has_element?(lv, "input[name='currency[code]'][value='']")
    end

    test "lower-case codes are stored upper-cased", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
      render_submit(lv, "add_currency", %{"currency" => new_currency(%{"code" => "chf"})})
      assert by_code(org, "CHF")
    end

    test "a duplicate code is refused with the hint and the list is unchanged", %{
      conn: conn,
      org: org
    } do
      before = snapshot(org)
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      html = render_submit(lv, "add_currency", %{"currency" => new_currency(%{"code" => "EUR"})})

      assert html =~ "Could not add currency. Check code is unique and 3 characters."
      assert snapshot(org) == before
    end

    test "a code that is not 3 characters is refused", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      html =
        render_submit(lv, "add_currency", %{"currency" => new_currency(%{"code" => "TOOLONG"})})

      assert html =~ "Could not add currency"
      refute by_code(org, "TOOLONG")
    end

    test "a forged is_main with a non-1.0 rate cannot create a second main currency", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      html =
        render_submit(lv, "add_currency", %{
          "currency" => new_currency(%{"is_main" => "true", "exchange_rate" => "3"})
        })

      assert html =~ "Could not add currency"
      refute by_code(org, "CHF")
      assert [%{code: "USD"}] = Enum.filter(Currencies.list_currencies(org.id), & &1.is_main)
    end
  end

  describe "admin: edit currency" do
    test "toggle_position flips prefix and suffix", %{conn: conn, org: org} do
      eur = by_code(org, "EUR")
      assert eur.symbol_position == "prefix"
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
      toggle = "button[phx-click=toggle_position][phx-value-id='#{eur.id}']"

      lv |> element(toggle) |> render_click()
      assert Repo.reload!(eur).symbol_position == "suffix"

      lv |> element(toggle) |> render_click()
      assert Repo.reload!(eur).symbol_position == "prefix"
    end

    test "update_field edits code (upper-cased) and symbol", %{conn: conn, org: org} do
      eur = by_code(org, "EUR")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      render_blur(lv, "update_field", %{"id" => eur.id, "field" => "code", "value" => "eux"})
      render_blur(lv, "update_field", %{"id" => eur.id, "field" => "symbol", "value" => "E!"})

      reloaded = Repo.reload!(eur)
      assert reloaded.code == "EUX"
      assert reloaded.symbol == "E!"
    end

    test "update_field with an invalid value flashes the field and keeps the old value", %{
      conn: conn,
      org: org
    } do
      eur = by_code(org, "EUR")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      html =
        render_blur(lv, "update_field", %{"id" => eur.id, "field" => "code", "value" => "EU"})

      assert html =~ "Could not update code"
      assert Repo.reload!(eur).code == "EUR"
    end

    test "update_rate stores a valid rate", %{conn: conn, org: org} do
      eur = by_code(org, "EUR")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      render_blur(lv, "update_rate", %{"id" => eur.id, "value" => "0.8765"})

      assert Decimal.equal?(Repo.reload!(eur).exchange_rate, Decimal.new("0.8765"))
    end

    test "update_rate refuses zero, negative and non-numeric rates", %{conn: conn, org: org} do
      eur = by_code(org, "EUR")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      for {value, message} <- [
            {"0", "Rate must be positive"},
            {"-2", "Rate must be positive"},
            {"abc", "Invalid rate"}
          ] do
        assert render_blur(lv, "update_rate", %{"id" => eur.id, "value" => value}) =~ message
      end

      assert Decimal.equal?(Repo.reload!(eur).exchange_rate, eur.exchange_rate)
    end

    test "a forged rate for the main currency is refused", %{conn: conn, org: org} do
      usd = by_code(org, "USD")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      html = render_blur(lv, "update_rate", %{"id" => usd.id, "value" => "5"})

      assert html =~ "Could not update rate"
      assert Decimal.equal?(Repo.reload!(usd).exchange_rate, Decimal.new(1))
    end

    for {event, extra} <- [
          {"set_main", %{}},
          {"update_field", %{"field" => "name", "value" => "Hacked"}},
          {"toggle_position", %{}},
          {"update_rate", %{"value" => "9"}},
          {"confirm_delete", %{}}
        ] do
      for {label, kind} <- [{"another organization's", :foreign}, {"a malformed", :malformed}] do
        test "#{event} with #{label} currency id answers Currency not found", %{
          conn: conn,
          org: org
        } do
          %{organization: other} = Estimate.AccountsFixtures.user_with_organization_fixture()
          foreign = by_code(other, "EUR")
          id = if unquote(kind) == :foreign, do: foreign.id, else: "not-a-uuid"
          mine = by_code(org, "EUR")
          {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

          render_click(lv, unquote(event), Map.put(unquote(Macro.escape(extra)), "id", id))

          assert has_element?(lv, "#flash-error", "Currency not found")
          refute has_element?(lv, "#delete-currency-modal")
          assert Repo.reload!(foreign) == foreign
          assert Repo.reload!(mine) == mine

          # the view is still usable
          render_click(lv, "toggle_position", %{"id" => mine.id})
          refute Repo.reload!(mine).symbol_position == mine.symbol_position
        end
      end
    end

    test "deleting a currency another admin already deleted answers Currency not found", %{
      conn: conn,
      org: org
    } do
      eur = by_code(org, "EUR")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")

      render_click(lv, "confirm_delete", %{"id" => eur.id})
      Repo.delete!(eur)
      render_click(lv, "delete_currency", %{})

      assert has_element?(lv, "#flash-error", "Currency not found")
      refute has_element?(lv, "[phx-value-id='#{eur.id}']")
      refute has_element?(lv, "#delete-currency-modal")
    end
  end

  describe "admin: main currency and rates" do
    test "set_main promotes the currency, rebases the rates and refreshes them", %{
      conn: conn,
      org: org
    } do
      eur = by_code(org, "EUR")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
      allow_http(lv)
      stub_rates(%{"USD" => 1.1, "GBP" => 0.85, "PLN" => 4.3})

      html =
        lv |> element("button[phx-click=set_main][phx-value-id='#{eur.id}']") |> render_click()

      assert html =~ "EUR is now main · rates refreshed"
      assert by_code(org, "EUR").is_main
      refute by_code(org, "USD").is_main
      assert Decimal.equal?(by_code(org, "EUR").exchange_rate, Decimal.new(1))
      assert Decimal.equal?(by_code(org, "USD").exchange_rate, Decimal.new("1.1"))
      assert Repo.reload!(org).rates_fetched_at
      assert html =~ "Rate to EUR"
    end

    test "set_main still switches when the provider is down, without the refreshed suffix", %{
      conn: conn,
      org: org
    } do
      eur = by_code(org, "EUR")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
      allow_http(lv)
      Req.Test.stub(Estimate.HTTP, &Plug.Conn.send_resp(&1, 503, "down"))

      html =
        lv |> element("button[phx-click=set_main][phx-value-id='#{eur.id}']") |> render_click()

      assert html =~ "EUR is now main"
      refute html =~ "rates refreshed"
      assert by_code(org, "EUR").is_main
      # rebased locally: USD = 1.0 / 0.92
      assert Decimal.compare(by_code(org, "USD").exchange_rate, Decimal.new("1.08")) == :gt
    end

    test "refresh_rates updates the non-main rates and reports the count", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
      allow_http(lv)
      stub_rates(%{"EUR" => 0.5, "GBP" => 0.25})

      html = lv |> element("button[phx-click=refresh_rates]") |> render_click()

      assert html =~ "2 rate(s) updated"
      assert Decimal.equal?(by_code(org, "EUR").exchange_rate, Decimal.new("0.5"))
      assert Decimal.equal?(by_code(org, "GBP").exchange_rate, Decimal.new("0.25"))
      # PLN was not in the answer: untouched
      assert Decimal.equal?(by_code(org, "PLN").exchange_rate, Decimal.new("4.0"))
      assert Repo.reload!(org).rates_fetched_at
    end

    test "refresh_rates failure flashes the provider error and changes nothing", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
      allow_http(lv)
      Req.Test.stub(Estimate.HTTP, &Plug.Conn.send_resp(&1, 500, "boom"))

      html = lv |> element("button[phx-click=refresh_rates]") |> render_click()

      assert html =~ "Could not fetch rates: Frankfurter 500"
      assert Decimal.equal?(by_code(org, "EUR").exchange_rate, Decimal.new("0.92"))
      assert Repo.reload!(org).rates_fetched_at == nil
    end
  end

  describe "admin: delete currency" do
    test "confirm then delete removes the currency; cancel keeps it", %{conn: conn, org: org} do
      gbp = by_code(org, "GBP")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
      confirm = "button[phx-click=confirm_delete][phx-value-id='#{gbp.id}']"

      lv |> element(confirm) |> render_click()
      assert has_element?(lv, "#delete-currency-modal")
      render_click(lv, "cancel_delete", %{})
      refute has_element?(lv, "#delete-currency-modal")
      assert by_code(org, "GBP")

      lv |> element(confirm) |> render_click()
      html = render_click(lv, "delete_currency", %{})

      assert html =~ "Currency deleted"
      refute by_code(org, "GBP")
      refute has_element?(lv, "#delete-currency-modal")
    end

    test "the main currency has no delete control and a forged delete is refused", %{
      conn: conn,
      org: org
    } do
      usd = by_code(org, "USD")
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings/currencies")
      refute has_element?(lv, "button[phx-click=confirm_delete][phx-value-id='#{usd.id}']")

      render_click(lv, "confirm_delete", %{"id" => usd.id})
      html = render_click(lv, "delete_currency", %{})

      assert html =~ "Cannot delete main currency"
      assert by_code(org, "USD")
    end
  end

  describe "plain member" do
    setup %{org: org} do
      member = Estimate.AccountsFixtures.user_fixture()
      Estimate.AccountsFixtures.membership_fixture(member, org, "member")

      {:ok, lv, _html} =
        live(log_in_user(build_conn(), member), ~p"/org/#{org.id}/settings/currencies")

      %{lv: lv}
    end

    test "sees a read-only table: no add form, refresh bar, set-main or delete controls", %{
      lv: lv,
      org: org
    } do
      eur = by_code(org, "EUR")
      refute has_element?(lv, "form[phx-submit=add_currency]")
      refute has_element?(lv, "button[phx-click=refresh_rates]")
      refute has_element?(lv, "button[phx-click=set_main]")
      refute has_element?(lv, "button[phx-click=confirm_delete]")
      assert has_element?(lv, "input[phx-value-id='#{eur.id}'][disabled]")
      assert has_element?(lv, "button[phx-click=toggle_position][disabled]")
    end

    test "every forged mutation is refused and nothing changes", %{lv: lv, org: org} do
      eur = by_code(org, "EUR")
      before = snapshot(org)

      forged = [
        {"set_main", %{"id" => eur.id}},
        {"refresh_rates", %{}},
        {"update_field", %{"id" => eur.id, "field" => "name", "value" => "Hacked"}},
        {"toggle_position", %{"id" => eur.id}},
        {"update_rate", %{"id" => eur.id, "value" => "9"}},
        {"add_currency", %{"currency" => new_currency()}}
      ]

      for {event, payload} <- forged do
        render_click(lv, "lv:clear-flash", %{"key" => "error"})

        assert render_click(lv, event, payload) =~ "Not authorized",
               "#{event} must be admin-gated"
      end

      # delete: opening the confirmation is refused too, and so is the delete itself
      render_click(lv, "lv:clear-flash", %{"key" => "error"})
      assert render_click(lv, "confirm_delete", %{"id" => eur.id}) =~ "Not authorized"
      assert :sys.get_state(lv.pid).socket.assigns.deleting_currency == nil
      refute has_element?(lv, "#delete-currency-modal")
      render_click(lv, "lv:clear-flash", %{"key" => "error"})
      assert render_click(lv, "delete_currency", %{}) =~ "Not authorized"

      assert snapshot(org) == before
    end
  end
end
