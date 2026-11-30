defmodule EstimateWeb.ProjectLive.Components.EstimationDashboardTest do
  # Exact formatted figures of the dashboard for the hand-computed estimation of
  # Estimate.ExactEstimationFixtures (arithmetic below; same inputs as
  # CalculatorExactTest: 38h base, 3220 base cost, 3916 with overheads).
  #
  # Formats: money "$3,916.00" (zero = "-"); hours "<1dp>h" rounded half up
  # (zero = "0h").
  use Estimate.DataCase, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]
  import Estimate.{AccountsFixtures, PortfolioFixtures}
  import Estimate.ExactEstimationFixtures

  alias EstimateWeb.ProjectLive.Components.EstimationDashboard

  @usd %{code: "USD", symbol: "$", symbol_position: "prefix"}
  @eur %{code: "EUR", symbol: "€", symbol_position: "suffix"}

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    %{org: org, project: project, est: exact_estimation(project)}
  end

  defp render_dash(ctx, tab, opts \\ []) do
    render_component(&EstimationDashboard.estimation_dashboard/1,
      estimation: Keyword.get(opts, :estimation, ctx.est),
      currency: Keyword.get(opts, :currency, @usd),
      dashboard_tab: tab,
      org_id: ctx.org.id,
      project: ctx.project
    )
    |> LazyHTML.from_fragment()
  end

  defp squish(lazy), do: lazy |> LazyHTML.text() |> String.split() |> Enum.join(" ")

  defp text(doc, selector), do: doc |> LazyHTML.query(selector) |> squish()

  # one string per <td> of the (single) row matched by `selector`
  defp cells(doc, selector) do
    doc |> LazyHTML.query(selector <> " td") |> Enum.map(&squish/1)
  end

  defp role_id(est, name), do: Enum.find(est.roles, &(&1.name == name)).id
  defp epic_id(est, name), do: Enum.find(est.epics, &(&1.name == name)).id

  describe "summary cards (every tab)" do
    test "show the exact base, overhead and final figures", ctx do
      doc = render_dash(ctx, :by_role)

      # base: 38h, 3220
      assert text(doc, "#dash-card-base") == "Base 38.0h $3,220.00"
      # pm: DEV 24*10% = 2.4h / 240 ; UX 3*10% = 0.3h / 0  -> 2.7h, 240
      assert text(doc, "#dash-card-pm") == "PM Overhead 2.7h $240.00"
      # qa: DEV 24*5% = 1.2 ; QA 9*25% = 2.25 -> 3.45h (half up: 3.5h) ; 120 + 180 = 300
      assert text(doc, "#dash-card-qa") == "QA Overhead 3.5h $300.00"
      # risk: DEV 1.2 ; QA 9*5% = 0.45 -> 1.65h (half up: 1.7h) ; 120 + 36 = 156
      assert text(doc, "#dash-card-risk") == "Risk Buffer 1.7h $156.00"
      # 38 + 2.7 + 3.45 + 1.65 = 45.8h ; 3220 + 240 + 300 + 156 = 3916
      assert text(doc, "#dash-card-total") == "Final Total 45.8h $3,916.00"
    end

    test "the cards are identical on the other tabs and the header names the estimation and currency",
         ctx do
      by_role = render_dash(ctx, :by_role)

      for tab <- [:by_epic, :by_priority] do
        doc = render_dash(ctx, tab)

        for card <- ~w(base pm qa risk total) do
          assert text(doc, "#dash-card-#{card}") == text(by_role, "#dash-card-#{card}")
        end
      end

      assert text(by_role, "#dash-estimation-link") == ctx.est.name

      assert [href] = LazyHTML.attribute(LazyHTML.query(by_role, "#dash-estimation-link"), "href")

      assert href ==
               "/org/#{ctx.org.id}/projects/#{ctx.project.id}/estimations/#{ctx.est.id}/estimator"

      assert squish(by_role) =~ "Hours and costs with overhead calculations (USD)"
    end

    test "a suffix-position currency puts the symbol after the amount", ctx do
      doc = render_dash(ctx, :by_role, currency: @eur)

      assert text(doc, "#dash-card-total") == "Final Total 45.8h 3,916.00€"
      assert text(doc, "#dash-card-base") == "Base 38.0h 3,220.00€"
      assert squish(doc) =~ "calculations (EUR)"
    end

    test "no currency falls back to a dollar prefix and a dash in the header", ctx do
      doc = render_dash(ctx, :by_role, currency: nil)

      assert text(doc, "#dash-card-total") == "Final Total 45.8h $3,916.00"
      assert squish(doc) =~ "calculations (-)"
    end
  end

  describe "tab selector" do
    test "the active tab decides which table renders", ctx do
      by_role = render_dash(ctx, :by_role)
      assert LazyHTML.query(by_role, "#dash-role-total") |> Enum.count() == 1
      assert LazyHTML.query(by_role, "#dash-epic-total") |> Enum.count() == 0
      assert LazyHTML.query(by_role, "#dash-priority-total") |> Enum.count() == 0

      by_epic = render_dash(ctx, :by_epic)
      assert LazyHTML.query(by_epic, "#dash-epic-total") |> Enum.count() == 1
      assert LazyHTML.query(by_epic, "#dash-role-total") |> Enum.count() == 0

      by_priority = render_dash(ctx, :by_priority)
      assert LazyHTML.query(by_priority, "#dash-priority-total") |> Enum.count() == 1
      assert LazyHTML.query(by_priority, "#dash-epic-total") |> Enum.count() == 0
    end

    test "each tab button pushes set_dashboard_tab with its own tab key, the active one is marked",
         ctx do
      doc = render_dash(ctx, :by_epic)

      for tab <- ~w(by_role by_epic by_priority) do
        button = LazyHTML.query(doc, "#dash-tab-#{tab}")
        assert LazyHTML.attribute(button, "phx-click") == ["set_dashboard_tab"]
        assert LazyHTML.attribute(button, "phx-value-tab") == [tab]
      end

      [active] = LazyHTML.attribute(LazyHTML.query(doc, "#dash-tab-by_epic"), "class")
      [idle] = LazyHTML.attribute(LazyHTML.query(doc, "#dash-tab-by_role"), "class")
      assert active =~ "border-base-content "
      assert idle =~ "border-transparent"
    end
  end

  describe "by role" do
    test "one row per role with exact base, overhead and final figures", ctx do
      doc = render_dash(ctx, :by_role)

      # DEV 24h at 100: base 2400; pm 2.4h/240; qa 1.2h/120; risk 1.2h/120
      # final 24 + 2.4 + 1.2 + 1.2 = 28.8h ; 2400 + 240 + 120 + 120 = 2880
      assert cells(doc, "#dash-role-#{role_id(ctx.est, "DEV")}") ==
               [
                 "DEV (DEV)",
                 "$100.00/h",
                 "24.0h $2,400.00",
                 "2.4h $240.00",
                 "1.2h $120.00",
                 "1.2h $120.00",
                 "28.8h $2,880.00"
               ]

      # QA 9h at 80: base 720; pm 0 ("0h", "-"); qa 2.25h (2.3h)/180; risk 0.45h (0.5h)/36
      # final 9 + 2.25 + 0.45 = 11.7h ; 720 + 180 + 36 = 936
      assert cells(doc, "#dash-role-#{role_id(ctx.est, "QA")}") ==
               [
                 "QA (QA)",
                 "$80.00/h",
                 "9.0h $720.00",
                 "0h -",
                 "2.3h $180.00",
                 "0.5h $36.00",
                 "11.7h $936.00"
               ]

      # PM 2h at 50, no overheads: 100
      assert cells(doc, "#dash-role-#{role_id(ctx.est, "PM")}") ==
               [
                 "PM (PM)",
                 "$50.00/h",
                 "2.0h $100.00",
                 "0h -",
                 "0h -",
                 "0h -",
                 "2.0h $100.00"
               ]

      # UX 3h at rate 0: hours count, money is zero ("-"), pm 10% of 3h = 0.3h
      assert cells(doc, "#dash-role-#{role_id(ctx.est, "UX")}") ==
               [
                 "UX (UX)",
                 "-/h",
                 "3.0h -",
                 "0.3h -",
                 "0h -",
                 "0h -",
                 "3.3h -"
               ]
    end

    test "the total row equals the card totals", ctx do
      doc = render_dash(ctx, :by_role)

      assert cells(doc, "#dash-role-total") ==
               [
                 "Total",
                 "38.0h $3,220.00",
                 "2.7h $240.00",
                 "3.5h $300.00",
                 "1.7h $156.00",
                 "45.8h $3,916.00"
               ]
    end

    test "a role without any estimated hours has no row", ctx do
      {:ok, idle} =
        Estimate.EstimationEngine.create_role(%{
          "estimation_id" => ctx.est.id,
          "name" => "Idle",
          "abbreviation" => "IDL",
          "hourly_rate" => "10"
        })

      est = Estimate.EstimationEngine.get_estimation!(ctx.est.id, ctx.org.id)
      doc = render_dash(ctx, :by_role, estimation: est)

      assert LazyHTML.query(doc, "#dash-role-#{idle.id}") |> Enum.count() == 0
      assert LazyHTML.query(doc, "tbody tr") |> Enum.count() == 4
      # the totals are untouched by a role with no hours
      assert text(doc, "#dash-card-total") == "Final Total 45.8h $3,916.00"
    end
  end

  describe "by epic" do
    test "task count, base hours, base cost and cost with overhead per epic", ctx do
      doc = render_dash(ctx, :by_epic)

      # Auth: 2 tasks, 10+4+6+2+3 = 25h, base 2020, with overhead 2436
      assert cells(doc, "#dash-epic-#{epic_id(ctx.est, "Auth")}") ==
               ["Auth", "2", "25.0h", "$2,020.00", "$2,436.00"]

      # Billing: 3 tasks (T5 has no estimates), 8+5+0 = 13h, base 1200, with overhead 1480
      assert cells(doc, "#dash-epic-#{epic_id(ctx.est, "Billing")}") ==
               ["Billing", "3", "13.0h", "$1,200.00", "$1,480.00"]

      # totals: 5 tasks, 38h, 3220, 3916
      assert cells(doc, "#dash-epic-total") == ["Total", "5", "38.0h", "$3,220.00", "$3,916.00"]
    end
  end

  describe "by priority (MoSCoW)" do
    test "the four priorities with exact task counts, hours and cost with overhead", ctx do
      doc = render_dash(ctx, :by_priority)

      # must: T1 (14h) + T5 (0h) = 2 tasks, 14h; DEV 1000*1.2 + QA 320*1.3 = 1200 + 416 = 1616
      assert cells(doc, "#dash-priority-must") == ["Must", "2", "14.0h", "$1,616.00"]
      # should: T2 = 1 task, 11h; DEV 600*1.2 + PM 100 = 720 + 100 = 820
      assert cells(doc, "#dash-priority-should") == ["Should", "1", "11.0h", "$820.00"]
      # could: T3 = 1 task, 8h; DEV 800*1.2 = 960
      assert cells(doc, "#dash-priority-could") == ["Could", "1", "8.0h", "$960.00"]
      # wont: T4 = 1 task, 5h; QA 400*1.3 = 520
      assert cells(doc, "#dash-priority-wont") == ["Won't", "1", "5.0h", "$520.00"]

      # 2 + 1 + 1 + 1 = 5 tasks; 14 + 11 + 8 + 5 = 38h; 1616 + 820 + 960 + 520 = 3916
      assert cells(doc, "#dash-priority-total") == ["Total", "5", "38.0h", "$3,916.00"]
    end
  end

  describe "empty states" do
    setup ctx do
      empty = Estimate.EstimationEngineFixtures.estimation_fixture(ctx.project)
      %{empty: Estimate.EstimationEngine.get_estimation!(empty.id, ctx.org.id)}
    end

    test "an estimation without tasks shows zero hours and no money on every card", ctx do
      assert ctx.empty.epics == []
      doc = render_dash(ctx, :by_role, estimation: ctx.empty)

      assert text(doc, "#dash-card-base") == "Base 0h -"
      assert text(doc, "#dash-card-pm") == "PM Overhead 0h -"
      assert text(doc, "#dash-card-qa") == "QA Overhead 0h -"
      assert text(doc, "#dash-card-risk") == "Risk Buffer 0h -"
      assert text(doc, "#dash-card-total") == "Final Total 0h -"
    end

    test "the by-role table of an estimation without tasks has only the zero total row", ctx do
      doc = render_dash(ctx, :by_role, estimation: ctx.empty)

      assert LazyHTML.query(doc, "tbody tr") |> Enum.count() == 0

      assert cells(doc, "#dash-role-total") ==
               ["Total", "0h -", "0h -", "0h -", "0h -", "0h -"]
    end

    test "the by-epic table of an estimation without tasks has no epic rows", ctx do
      doc = render_dash(ctx, :by_epic, estimation: ctx.empty)

      assert LazyHTML.query(doc, "tbody tr") |> Enum.count() == 0
      assert cells(doc, "#dash-epic-total") == ["Total", "0", "0h", "-", "-"]
    end

    test "the by-priority table of an estimation without tasks lists all four with zeros", ctx do
      doc = render_dash(ctx, :by_priority, estimation: ctx.empty)

      for p <- ~w(must should could wont) do
        [label | rest] = cells(doc, "#dash-priority-#{p}")
        assert rest == ["0", "0h", "-"], "priority #{label}"
      end

      assert cells(doc, "#dash-priority-total") == ["Total", "0", "0h", "-"]
    end
  end

  test "an estimate of a role missing from the roles list adds hours but no cost to its priority row",
       ctx do
    # without DEV only QA, PM and UX are priced
    roles = Enum.reject(ctx.est.roles, &(&1.name == "DEV"))
    doc = render_dash(ctx, :by_priority, estimation: %{ctx.est | roles: roles})

    # must (T1): 14h; priced QA 4h: 320 * 1.3 = 416
    assert cells(doc, "#dash-priority-must") == ["Must", "2", "14.0h", "$416.00"]
    # should (T2): 11h; PM 100 * 1.0 = 100 (UX has rate 0)
    assert cells(doc, "#dash-priority-should") == ["Should", "1", "11.0h", "$100.00"]
    # could (T3): DEV only -> 8h, no cost
    assert cells(doc, "#dash-priority-could") == ["Could", "1", "8.0h", "-"]
    # wont (T4): QA 5h: 400 * 1.3 = 520
    assert cells(doc, "#dash-priority-wont") == ["Won't", "1", "5.0h", "$520.00"]
    # 416 + 100 + 0 + 520
    assert cells(doc, "#dash-priority-total") == ["Total", "5", "38.0h", "$1,036.00"]
  end

  test "a task without a priority counts as Must in the priority table", ctx do
    # the dashboard defaults a nil priority to "must"
    est = ctx.est
    [auth, billing] = est.epics
    [t1, t2] = auth.tasks
    nil_task = %{t1 | priority: nil}
    est = %{est | epics: [%{auth | tasks: [nil_task, t2]}, billing]}

    doc = render_dash(ctx, :by_priority, estimation: est)

    # must still holds T1 (now nil priority) and T5: unchanged
    assert cells(doc, "#dash-priority-must") == ["Must", "2", "14.0h", "$1,616.00"]
    assert cells(doc, "#dash-priority-total") == ["Total", "5", "38.0h", "$3,916.00"]
  end
end
