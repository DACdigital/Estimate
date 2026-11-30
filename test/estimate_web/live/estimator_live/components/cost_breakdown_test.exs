defmodule EstimateWeb.EstimatorLive.Components.CostBreakdownTest do
  # The estimator's cost-breakdown panel for the hand-computed estimation of
  # Estimate.ExactEstimationFixtures (38h, base 3220, pm 240, qa 300, risk 156,
  # grand total 3916; see CalculatorExactTest for the arithmetic). Percentages are
  # stored with 2 decimals (10 -> "10.00").
  use Estimate.DataCase, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]
  import Estimate.{AccountsFixtures, PortfolioFixtures}
  import Estimate.ExactEstimationFixtures

  alias EstimateWeb.EstimatorLive.Components.CostBreakdown
  alias EstimateWeb.EstimatorLive.Totals

  @usd %{code: "USD", symbol: "$", symbol_position: "prefix"}
  @eur %{code: "EUR", symbol: "€", symbol_position: "suffix"}

  setup do
    %{user: owner} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    est = exact_estimation(project)
    %{est: est, totals: Totals.compute(est.epics, est.roles, false)}
  end

  defp render_panel(totals, show?, currency \\ @usd) do
    render_component(&CostBreakdown.cost_breakdown/1,
      totals: totals,
      currency: currency,
      show_breakdown: show?
    )
    |> LazyHTML.from_fragment()
  end

  defp squish(lazy), do: lazy |> LazyHTML.text() |> String.split() |> Enum.join(" ")

  defp rows(doc, selector) do
    doc
    |> LazyHTML.query(selector)
    |> Enum.map(fn row -> row |> LazyHTML.query("td") |> Enum.map(&squish/1) end)
  end

  describe "collapsed" do
    test "shows only the grand total and a way to expand", %{totals: totals} do
      doc = render_panel(totals, false)

      assert squish(doc) == "Total with overheads $3,916.00"
      assert doc |> LazyHTML.query("[phx-click=toggle_breakdown]") |> Enum.count() == 1
      assert doc |> LazyHTML.query(".hero-chevron-down") |> Enum.count() == 1
      assert doc |> LazyHTML.query("table") |> Enum.count() == 0
    end

    test "a suffix currency puts the symbol after the amount", %{totals: totals} do
      assert totals |> render_panel(false, @eur) |> squish() == "Total with overheads 3,916.00€"
    end

    test "an estimation without epics shows a dash instead of money" do
      empty = Totals.compute([], [], false)
      assert empty |> render_panel(false) |> squish() == "Total with overheads -"
    end
  end

  describe "expanded" do
    test "the five cards carry the exact figures", %{totals: totals} do
      text = totals |> render_panel(true) |> squish()

      assert text =~ "Cost Breakdown"
      # base: 38 whole hours, 3220
      assert text =~ "Base Cost $3,220.00 38 hours"
      # weighted average overhead = overhead / base: 240/3220 = 7.5 %, 300/3220 = 9.3 %,
      # 156/3220 = 4.8 %
      assert text =~ "PM Overhead $240.00 ~7.5%"
      assert text =~ "QA Overhead $300.00 ~9.3%"
      assert text =~ "Risk Buffer $156.00 ~4.8%"
      # 3220 + 240 + 300 + 156
      assert text =~ "Grand Total $3,916.00 incl. overheads"
    end

    test "one row per role that has hours, with the role's percentages and exact amounts",
         %{totals: totals} do
      doc = render_panel(totals, true)

      assert rows(doc, "tbody tr") == [
               # DEV 24h at 100: 2400; 10 % = 240, 5 % = 120, 5 % = 120 -> 2880
               [
                 "DEV",
                 "24",
                 "$2,400.00",
                 "10.00% $240.00",
                 "5.00% $120.00",
                 "5.00% $120.00",
                 "$2,880.00"
               ],
               # QA 9h at 80: 720; 0 %, 25 % = 180, 5 % = 36 -> 936
               ["QA", "9", "$720.00", "0.00% -", "25.00% $180.00", "5.00% $36.00", "$936.00"],
               # PM 2h at 50: 100, no overheads
               ["PM", "2", "$100.00", "0.00% -", "0.00% -", "0.00% -", "$100.00"],
               # UX 3h at rate 0: hours but no money, even its 10 % pm overhead is 0
               ["UX", "3", "-", "10.00% -", "0.00% -", "0.00% -", "-"]
             ]
    end

    test "the footer row equals the cards", %{totals: totals} do
      doc = render_panel(totals, true)

      assert rows(doc, "tfoot tr") == [
               ["Total", "38", "$3,220.00", "$240.00", "$300.00", "$156.00", "$3,916.00"]
             ]
    end

    test "a role without hours gets no row", %{est: est} do
      {:ok, _} =
        Estimate.EstimationEngine.create_role(%{
          "estimation_id" => est.id,
          "name" => "Idle",
          "abbreviation" => "IDL",
          "hourly_rate" => "10"
        })

      loaded = Estimate.EstimationEngine.get_estimation!(est.id, est.organization_id)
      doc = loaded.epics |> Totals.compute(loaded.roles, false) |> render_panel(true)

      assert doc |> LazyHTML.query("tbody tr") |> Enum.count() == 4
      refute squish(doc) =~ "Idle"
    end

    test "the header collapses it again and a suffix currency formats every amount", %{
      totals: totals
    } do
      doc = render_panel(totals, true, @eur)

      assert doc |> LazyHTML.query(".hero-chevron-up") |> Enum.count() == 1
      assert doc |> LazyHTML.query("[phx-click=toggle_breakdown]") |> Enum.count() == 1
      assert squish(doc) =~ "Grand Total 3,916.00€"

      assert rows(doc, "tfoot tr") == [
               ["Total", "38", "3,220.00€", "240.00€", "300.00€", "156.00€", "3,916.00€"]
             ]
    end

    test "an estimation without epics shows zero figures and no role rows" do
      doc = [] |> Totals.compute([], false) |> render_panel(true)

      assert squish(doc) =~ "Base Cost - 0 hours"
      assert squish(doc) =~ "PM Overhead - ~0%"
      assert squish(doc) =~ "Grand Total - incl. overheads"
      assert doc |> LazyHTML.query("tbody tr") |> Enum.count() == 0
      assert rows(doc, "tfoot tr") == [["Total", "", "-", "-", "-", "-", "-"]]
    end
  end
end
