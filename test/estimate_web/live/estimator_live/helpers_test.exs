defmodule EstimateWeb.EstimatorLive.HelpersTest do
  # EstimatorLive.Helpers: the JSON export of the hand-computed estimation of
  # Estimate.ExactEstimationFixtures (38h base, 3220 base cost; DEV 24h, QA 9h, PM 2h,
  # UX 3h; see CalculatorExactTest) and the small pure helpers.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, PortfolioFixtures}
  import Estimate.ExactEstimationFixtures

  alias Estimate.EstimationEngine.Calculator
  alias EstimateWeb.EstimatorLive.Helpers

  setup do
    %{user: owner} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    est = exact_estimation(project)
    %{est: %{est | currency: %{code: "EUR"}}}
  end

  defp export(est, display_roles \\ nil) do
    Helpers.build_json_export(
      est,
      display_roles || est.roles,
      %{name: "Acme"},
      %{name: "Portal"}
    )
    |> Jason.decode!()
  end

  describe "build_json_export/4" do
    test "document header, roles and grand totals", %{est: est} do
      doc = export(est)

      assert doc["customer"] == "Acme"
      assert doc["project"] == "Portal"
      assert doc["estimation"] == est.name
      assert doc["currency"] == "EUR"

      assert doc["roles"] == [
               %{"abbreviation" => "DEV", "hourly_rate" => 100, "name" => "DEV"},
               %{"abbreviation" => "QA", "hourly_rate" => 80, "name" => "QA"},
               %{"abbreviation" => "PM", "hourly_rate" => 50, "name" => "PM"},
               %{"abbreviation" => "UX", "hourly_rate" => 0, "name" => "UX"}
             ]

      # 10+4+6+2+3+8+5 = 38h ; base cost 3220 ; per role hours DEV 24, QA 9, PM 2, UX 3
      assert doc["total_hours"] == 38
      assert doc["total_cost"] == 3220
      assert doc["total_efforts"] == %{"DEV" => 24, "QA" => 9, "PM" => 2, "UX" => 3}
    end

    test "a missing currency falls back to USD", %{est: est} do
      assert export(%{est | currency: nil})["currency"] == "USD"
    end

    test "epics carry their subtotals and tasks their efforts, hours and cost", %{est: est} do
      [auth, billing] = export(est)["epics"]

      # Auth: 25h, DEV 16 QA 4 PM 2 UX 3, cost 2020
      assert auth["name"] == "Auth"
      assert auth["subtotal_hours"] == 25
      assert auth["subtotal_cost"] == 2020
      assert auth["subtotal_efforts"] == %{"DEV" => 16, "QA" => 4, "PM" => 2, "UX" => 3}
      assert auth["description"] == nil

      # Billing: 13h, DEV 8 QA 5, cost 1200
      assert billing["subtotal_hours"] == 13
      assert billing["subtotal_cost"] == 1200
      assert billing["subtotal_efforts"] == %{"DEV" => 8, "QA" => 5}

      [t1, t2] = auth["tasks"]
      # T1: DEV 10 + QA 4 = 14h ; 10*100 + 4*80 = 1320
      assert %{"name" => "T1", "priority" => "must", "total_hours" => 14, "total_cost" => 1320} =
               t1

      assert t1["efforts"] == %{"DEV" => 10, "QA" => 4}
      # T2: 6 + 2 + 3 = 11h ; 600 + 100 + 0 = 700
      assert %{"priority" => "should", "total_hours" => 11, "total_cost" => 700} = t2
      assert t2["efforts"] == %{"DEV" => 6, "PM" => 2, "UX" => 3}

      [t3, t4, t5] = billing["tasks"]
      assert t3["efforts"] == %{"DEV" => 8}
      # T4's zero-hour DEV estimate is left out of the efforts
      assert t4["efforts"] == %{"QA" => 5}
      assert %{"total_hours" => 5, "total_cost" => 400} = t4
      # T5 has no estimates at all
      assert t5["efforts"] == %{}
      assert %{"total_hours" => 0, "total_cost" => 0} = t5
    end

    test "all-in display roles export the all-in rate and price the totals with it", %{est: est} do
      all_in = Calculator.roles_with_all_in_rates(est.roles)
      doc = export(est, all_in)

      # 100*1.2 = 120, 80*1.3 = 104, 50, 0
      assert Enum.map(doc["roles"], & &1["hourly_rate"]) == [120, 104, 50, 0]
      # 24*120 + 9*104 + 2*50 = 2880 + 936 + 100
      assert doc["total_cost"] == 3916
      # hours do not change
      assert doc["total_hours"] == 38
    end

    test "an estimate of a role that is not part of the estimation is left out of the efforts",
         %{est: est} do
      without_dev = %{est | roles: Enum.reject(est.roles, &(&1.name == "DEV"))}
      doc = export(without_dev)

      [auth, _billing] = doc["epics"]
      [t1, _t2] = auth["tasks"]
      assert t1["efforts"] == %{"QA" => 4}
      assert Enum.map(doc["roles"], & &1["abbreviation"]) == ["QA", "PM", "UX"]
      assert doc["total_efforts"] == %{"QA" => 9, "PM" => 2, "UX" => 3}
    end

    test "descriptions are exported only when non-empty", %{est: est} do
      [auth, billing] = est.epics
      with_text = %{auth | description: "Login and sessions"}
      with_blank = %{billing | description: ""}
      doc = export(%{est | epics: [with_text, with_blank]})

      [a, b] = doc["epics"]
      assert a["description"] == "Login and sessions"
      assert b["description"] == nil
    end
  end

  describe "parse_decimal/1" do
    test "parses clean numbers, tolerates trailing whitespace, rejects garbage" do
      assert Decimal.equal?(Helpers.parse_decimal("12.5"), Decimal.new("12.5"))
      assert Decimal.equal?(Helpers.parse_decimal("12.5  "), Decimal.new("12.5"))
      assert Helpers.parse_decimal("12abc") == Decimal.new(0)
      assert Helpers.parse_decimal("abc") == Decimal.new(0)
      assert Helpers.parse_decimal("") == Decimal.new(0)
    end

    test "integers pass through, anything else is zero" do
      assert Decimal.equal?(Helpers.parse_decimal(7), Decimal.new(7))
      assert Helpers.parse_decimal(nil) == Decimal.new(0)
      assert Helpers.parse_decimal(:atom) == Decimal.new(0)
    end
  end

  describe "display_roles/2" do
    test "the toggle chooses raw or all-in hourly rates", %{est: est} do
      assert Helpers.display_roles(est.roles, false) == est.roles

      rates =
        est.roles |> Helpers.display_roles(true) |> Enum.map(&Decimal.to_integer(&1.hourly_rate))

      assert rates == [120, 104, 50, 0]
    end
  end

  describe "format_rate/2" do
    test "no currency means a dollar prefix" do
      assert Helpers.format_rate(Decimal.new(120), nil) == "$120/h"
    end

    test "the currency's symbol position decides" do
      assert Helpers.format_rate(120, %{symbol: "$", symbol_position: "prefix"}) == "$120/h"
      assert Helpers.format_rate(120, %{symbol: "€", symbol_position: "suffix"}) == "120€/h"
    end
  end

  describe "priorities" do
    test "label, class and description per MoSCoW priority" do
      assert Helpers.priority_label("must") == "Must"
      assert Helpers.priority_label("should") == "Should"
      assert Helpers.priority_label("could") == "Could"
      assert Helpers.priority_label("wont") == "Won't"

      assert Helpers.priority_class("must") =~ "text-error"
      assert Helpers.priority_class("should") =~ "text-warning"
      assert Helpers.priority_class("could") =~ "text-info"
      assert Helpers.priority_class("wont") =~ "text-base-content/60"

      assert Helpers.priority_description("must") == "Critical for launch. Non-negotiable."

      assert Helpers.priority_description("should") ==
               "Important but not vital. Include if possible."

      assert Helpers.priority_description("could") == "Nice to have. Include if time permits."
      assert Helpers.priority_description("wont") == "Out of scope for this release."
    end

    test "an unknown or missing priority is treated as must" do
      for p <- [nil, "", "urgent"] do
        assert Helpers.priority_label(p) == Helpers.priority_label("must")
        assert Helpers.priority_class(p) == Helpers.priority_class("must")
        assert Helpers.priority_description(p) == Helpers.priority_description("must")
      end
    end
  end
end
