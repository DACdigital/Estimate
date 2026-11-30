defmodule Estimate.EstimationEngine.CalculatorExactTest do
  # Exact, hand-computed money results for a real (database-built) estimation,
  # including the priority filters the estimator UI offers (Rows.filtered_epics/2).
  #
  #   roles (rate / pm% / qa% / risk%)         multiplier
  #     DEV  100 / 10 /  5 / 5                  1.20
  #     QA    80 /  0 / 25 / 5                  1.30
  #     PM    50 /  0 /  0 / 0                  1.00
  #     UX     0 / 10 /  0 / 0                  1.10 (zero rate)
  #
  #   Epic A "Auth":    T1 (must)   DEV 10h, QA 4h
  #                     T2 (should) DEV 6h, PM 2h, UX 3h
  #   Epic B "Billing": T3 (could)  DEV 8h                (no QA estimate)
  #                     T4 (wont)   QA 5h, DEV 0h         (zero-hour estimate)
  #                     T5 (must)   no estimates at all
  use Estimate.DataCase, async: true

  import Estimate.EstimationEngineFixtures

  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.{Calculator, EstimationRole, TaskEstimate}
  alias EstimateWeb.EstimatorLive.Rows

  defp assert_dec(actual, expected) do
    assert Decimal.equal?(actual, Decimal.new(expected)),
           "expected #{expected}, got #{Decimal.to_string(actual)}"
  end

  setup do
    estimation = estimation_fixture()
    Repo.delete_all(from(r in EstimationRole, where: r.estimation_id == ^estimation.id))

    role = fn name, rate, pm, qa, risk ->
      {:ok, r} =
        EstimationEngine.create_role(%{
          "estimation_id" => estimation.id,
          "name" => name,
          "abbreviation" => name,
          "hourly_rate" => rate,
          "pm_overhead" => pm,
          "qa_overhead" => qa,
          "risk_buffer" => risk
        })

      r
    end

    dev = role.("DEV", "100", "10", "5", "5")
    qa = role.("QA", "80", "0", "25", "5")
    pm = role.("PM", "50", "0", "0", "0")
    ux = role.("UX", "0", "10", "0", "0")

    epic_a = epic_fixture(estimation, %{name: "Auth"})
    epic_b = epic_fixture(estimation, %{name: "Billing"})

    task = fn epic, name, priority, efforts ->
      {:ok, t} =
        EstimationEngine.create_task_with_estimates(
          epic.id,
          %{"name" => name, "priority" => priority},
          efforts
        )

      t
    end

    t1 = task.(epic_a, "T1", "must", %{dev.id => 10, qa.id => 4})
    t2 = task.(epic_a, "T2", "should", %{dev.id => 6, pm.id => 2, ux.id => 3})
    t3 = task.(epic_b, "T3", "could", %{dev.id => 8})
    t4 = task.(epic_b, "T4", "wont", %{qa.id => 5, dev.id => 0})
    t5 = task.(epic_b, "T5", "must", %{})

    loaded = EstimationEngine.get_estimation!(estimation.id, estimation.organization_id)

    %{
      est: loaded,
      epics: loaded.epics,
      roles: loaded.roles,
      dev: Enum.find(loaded.roles, &(&1.id == dev.id)),
      qa: Enum.find(loaded.roles, &(&1.id == qa.id)),
      pm: Enum.find(loaded.roles, &(&1.id == pm.id)),
      ux: Enum.find(loaded.roles, &(&1.id == ux.id)),
      epic_a: Enum.find(loaded.epics, &(&1.id == epic_a.id)),
      epic_b: Enum.find(loaded.epics, &(&1.id == epic_b.id)),
      tasks: %{t1: t1.id, t2: t2.id, t3: t3.id, t4: t4.id, t5: t5.id}
    }
  end

  defp task_of(epics, id), do: epics |> Enum.flat_map(& &1.tasks) |> Enum.find(&(&1.id == id))

  test "the fixture has the shape the arithmetic below assumes", %{epics: epics, roles: roles} do
    assert length(roles) == 4
    assert Enum.map(epics, & &1.name) == ["Auth", "Billing"]
    assert Enum.map(Enum.flat_map(epics, & &1.tasks), & &1.name) == ~w(T1 T2 T3 T4 T5)
  end

  describe "task level" do
    test "hours and base cost per task", %{epics: epics, roles: roles, tasks: ids} do
      t1 = task_of(epics, ids.t1)
      t2 = task_of(epics, ids.t2)
      t4 = task_of(epics, ids.t4)
      t5 = task_of(epics, ids.t5)

      # T1: 10 + 4 = 14h; 10*100 + 4*80 = 1000 + 320 = 1320
      assert_dec(Calculator.task_total_hours(t1), "14")
      assert_dec(Calculator.task_total_cost(t1, roles), "1320")
      # T2: 6 + 2 + 3 = 11h; 600 + 100 + 3*0 = 700 (zero rate adds hours, no cost)
      assert_dec(Calculator.task_total_hours(t2), "11")
      assert_dec(Calculator.task_total_cost(t2, roles), "700")
      # T4: 5 + 0 = 5h; 5*80 + 0*100 = 400
      assert_dec(Calculator.task_total_hours(t4), "5")
      assert_dec(Calculator.task_total_cost(t4, roles), "400")
      # T5: nothing estimated
      assert_dec(Calculator.task_total_hours(t5), "0")
      assert_dec(Calculator.task_total_cost(t5, roles), "0")
    end

    test "an estimate whose role is not in the given roles costs nothing but still counts hours",
         %{epics: epics, roles: roles, dev: dev, tasks: ids} do
      t1 = task_of(epics, ids.t1)
      without_dev = Enum.reject(roles, &(&1.id == dev.id))

      # only QA remains: 4 * 80 = 320; hours are unaffected: 14
      assert_dec(Calculator.task_total_cost(t1, without_dev), "320")
      assert_dec(Calculator.task_total_hours(t1), "14")
    end
  end

  describe "epic level" do
    test "hours, role hours, base cost and total with overhead", ctx do
      %{epic_a: a, epic_b: b, roles: roles, dev: dev, qa: qa, pm: pm} = ctx

      # A: 10+4+6+2+3 = 25h; B: 8+5+0 = 13h
      assert_dec(Calculator.epic_hours(a), "25")
      assert_dec(Calculator.epic_hours(b), "13")

      # DEV in A: 10+6 = 16; QA in B: 5; PM in B: none -> 0
      assert_dec(Calculator.epic_role_hours(a, dev.id), "16")
      assert_dec(Calculator.epic_role_hours(b, qa.id), "5")
      assert_dec(Calculator.epic_role_hours(b, pm.id), "0")

      # A base: 16*100 + 4*80 + 2*50 + 0 = 1600 + 320 + 100 = 2020
      # B base: 8*100 + 5*80 = 800 + 400 = 1200
      assert_dec(Calculator.epic_base_cost(a, roles), "2020")
      assert_dec(Calculator.epic_base_cost(b, roles), "1200")
      assert_dec(Calculator.epic_total_cost(a, roles), "2020")
      assert_dec(Calculator.epic_total_cost(b, roles), "1200")

      # A: DEV 1600*1.2 = 1920; QA 320*1.3 = 416; PM 100*1.0 = 100; UX 0  -> 2436
      # B: DEV 800*1.2 = 960;   QA 400*1.3 = 520                           -> 1480
      assert_dec(Calculator.epic_total_with_overhead(a, roles), "2436")
      assert_dec(Calculator.epic_total_with_overhead(b, roles), "1480")
    end

    test "epic_base_cost and epic_total_with_overhead skip an unknown role", ctx do
      %{epic_a: a, roles: roles, dev: dev} = ctx
      without_dev = Enum.reject(roles, &(&1.id == dev.id))

      # A without DEV: 4*80 + 2*50 = 420 ; with overhead 320*1.3 + 100 = 516
      assert_dec(Calculator.epic_base_cost(a, without_dev), "420")
      assert_dec(Calculator.epic_total_with_overhead(a, without_dev), "516")
    end
  end

  describe "grand totals" do
    test "hours, base cost and overhead cost / hours by overhead field", %{epics: e, roles: r} do
      # 25 + 13 + 0 = 38h
      assert_dec(Calculator.calc_total_hours(e), "38")
      # 2020 + 1200
      assert_dec(Calculator.calc_base_cost(e, r), "3220")

      # pm cost: DEV 2400*0.10 = 240 (QA/PM 0%, UX base 0)
      assert_dec(Calculator.calc_overhead_cost(e, r, :pm_overhead), "240")
      # qa cost: DEV 2400*0.05 = 120; QA 720*0.25 = 180 -> 300
      assert_dec(Calculator.calc_overhead_cost(e, r, :qa_overhead), "300")
      # risk cost: DEV 2400*0.05 = 120; QA 720*0.05 = 36 -> 156
      assert_dec(Calculator.calc_overhead_cost(e, r, :risk_buffer), "156")

      # pm hours: DEV 24*0.10 = 2.4; UX 3*0.10 = 0.3 -> 2.7
      assert_dec(Calculator.calc_overhead_hours(e, r, :pm_overhead), "2.7")
      # qa hours: DEV 24*0.05 = 1.2; QA 9*0.25 = 2.25 -> 3.45
      assert_dec(Calculator.calc_overhead_hours(e, r, :qa_overhead), "3.45")
      # risk hours: DEV 1.2; QA 9*0.05 = 0.45 -> 1.65
      assert_dec(Calculator.calc_overhead_hours(e, r, :risk_buffer), "1.65")

      # 38 + 2.7 + 3.45 + 1.65 = 45.8
      assert_dec(Calculator.calc_total_with_overhead_hours(e, r), "45.8")
      # 3220 + 240 + 300 + 156 = 3916 (= epic A 2436 + epic B 1480)
      assert_dec(Calculator.calc_total_with_overhead_cost(e, r), "3916")
    end

    test "overhead functions skip estimates of unknown roles", %{epics: e, roles: r, dev: dev} do
      without_dev = Enum.reject(r, &(&1.id == dev.id))

      # without DEV: base = 9*80 + 2*50 = 820
      assert_dec(Calculator.calc_base_cost(e, without_dev), "820")
      # pm overhead only UX (base 0) -> 0 ; hours 3*0.10 = 0.3
      assert_dec(Calculator.calc_overhead_cost(e, without_dev, :pm_overhead), "0")
      assert_dec(Calculator.calc_overhead_hours(e, without_dev, :pm_overhead), "0.3")
      # qa cost QA 720*0.25 = 180 ; risk cost 720*0.05 = 36
      assert_dec(Calculator.calc_overhead_cost(e, without_dev, :qa_overhead), "180")
      assert_dec(Calculator.calc_overhead_cost(e, without_dev, :risk_buffer), "36")
    end
  end

  describe "role level" do
    test "hours, base cost and each overhead component", ctx do
      %{epics: e, dev: dev, qa: qa, pm: pm, ux: ux} = ctx

      # DEV 24h, 2400: pm 240, qa 120, risk 120
      assert_dec(Calculator.role_hours(e, dev.id), "24")
      assert_dec(Calculator.role_base_cost(e, dev), "2400")
      assert_dec(Calculator.role_pm_overhead(e, dev), "240")
      assert_dec(Calculator.role_qa_overhead(e, dev), "120")
      assert_dec(Calculator.role_risk_buffer(e, dev), "120")

      # QA 9h, 720: pm 0, qa 180, risk 36
      assert_dec(Calculator.role_hours(e, qa.id), "9")
      assert_dec(Calculator.role_base_cost(e, qa), "720")
      assert_dec(Calculator.role_pm_overhead(e, qa), "0")
      assert_dec(Calculator.role_qa_overhead(e, qa), "180")
      assert_dec(Calculator.role_risk_buffer(e, qa), "36")

      # PM 2h, 100, no overhead
      assert_dec(Calculator.role_hours(e, pm.id), "2")
      assert_dec(Calculator.role_base_cost(e, pm), "100")
      assert_dec(Calculator.role_pm_overhead(e, pm), "0")

      # UX 3h at rate 0 -> base 0, so its 10% pm overhead is 0 too
      assert_dec(Calculator.role_hours(e, ux.id), "3")
      assert_dec(Calculator.role_base_cost(e, ux), "0")
      assert_dec(Calculator.role_pm_overhead(e, ux), "0")
    end

    test "role_overhead_hours/2 and role_overhead_cost/2 apply the percentage" do
      # 24h * 10% = 2.4 ; 2400 * 10% = 240 ; 7 * 12.5% = 0.875
      assert_dec(Calculator.role_overhead_hours(Decimal.new(24), Decimal.new(10)), "2.4")
      assert_dec(Calculator.role_overhead_cost(Decimal.new(2400), Decimal.new(10)), "240")
      assert_dec(Calculator.role_overhead_hours(Decimal.new(7), Decimal.new("12.5")), "0.875")
    end

    test "aggregates over all roles", %{epics: e, roles: r} do
      assert_dec(Calculator.total_base_cost(e, r), "3220")
      # pm: 240 + 0 + 0 + 0
      assert_dec(Calculator.total_pm_overhead(e, r), "240")
      # qa: 120 + 180
      assert_dec(Calculator.total_qa_overhead(e, r), "300")
      # risk: 120 + 36
      assert_dec(Calculator.total_risk_buffer(e, r), "156")
      # 3220 + 240 + 300 + 156 = 3916, equal to the per-estimate computation
      assert_dec(Calculator.grand_total_with_overhead(e, r), "3916")
    end
  end

  describe "all-in rates" do
    test "rate times 1 + pm + qa + risk, rounded to whole currency units", ctx do
      %{dev: dev, qa: qa, pm: pm, ux: ux} = ctx

      # 100 * 1.20 = 120 ; 80 * 1.30 = 104 ; 50 * 1.00 = 50 ; 0 * 1.10 = 0
      assert_dec(Calculator.all_in_rate(dev), "120")
      assert_dec(Calculator.all_in_rate(qa), "104")
      assert_dec(Calculator.all_in_rate(pm), "50")
      assert_dec(Calculator.all_in_rate(ux), "0")
    end

    test "rounds half up to 0 places; nil overheads count as 0" do
      role = fn rate, pm, qa, risk ->
        %{
          hourly_rate: Decimal.new(rate),
          pm_overhead: pm && Decimal.new(pm),
          qa_overhead: qa && Decimal.new(qa),
          risk_buffer: risk && Decimal.new(risk)
        }
      end

      # 50 * 1.01 = 50.50 -> 51 (half up; half-even would give 50)
      assert_dec(Calculator.all_in_rate(role.("50", "1", "0", "0")), "51")
      # 33 * 1.05 = 34.65 -> 35
      assert_dec(Calculator.all_in_rate(role.("33", "5", "0", "0")), "35")
      # 10 * 1.04 = 10.40 -> 10 (rounds down below half)
      assert_dec(Calculator.all_in_rate(role.("10", "1", "1", "2")), "10")
      # 40 with every overhead nil -> 40
      assert_dec(Calculator.all_in_rate(role.("40", nil, nil, nil)), "40")
      # each overhead contributes: 200 * (1 + .03 + .02 + .01) = 212
      assert_dec(Calculator.all_in_rate(role.("200", "3", "2", "1")), "212")
    end

    test "roles_with_all_in_rates/1 swaps only hourly_rate, keeps everything else", ctx do
      %{roles: roles, dev: dev} = ctx

      swapped = Calculator.roles_with_all_in_rates(roles)

      assert Enum.map(swapped, & &1.id) == Enum.map(roles, & &1.id)

      assert Enum.map(swapped, &Decimal.to_string(&1.hourly_rate)) ==
               ["120", "104", "50", "0"]

      swapped_dev = Enum.find(swapped, &(&1.id == dev.id))
      assert swapped_dev.name == "DEV"
      assert_dec(swapped_dev.pm_overhead, "10")
    end

    test "all-in roles price an estimation at the all-in rate and no overhead is double counted",
         ctx do
      %{epics: e, roles: roles} = ctx
      all_in = Calculator.roles_with_all_in_rates(roles)

      # 24*120 + 9*104 + 2*50 + 3*0 = 2880 + 936 + 100 = 3916
      assert_dec(Calculator.calc_base_cost(e, all_in), "3916")
    end
  end

  describe "has_overhead?/1 and weighted_avg_overhead/3" do
    test "has_overhead?/1", %{roles: roles, pm: pm} do
      assert Calculator.has_overhead?(roles)
      refute Calculator.has_overhead?([pm])
      refute Calculator.has_overhead?([])
    end

    test "weighted average overhead percentage, rounded half up to 1 place", %{
      epics: e,
      roles: r
    } do
      # pm: 240 / 3220 * 100 = 7.4534... -> 7.5
      assert_dec(Calculator.weighted_avg_overhead(e, r, &Calculator.role_pm_overhead/2), "7.5")
      # qa: 300 / 3220 * 100 = 9.3167... -> 9.3
      assert_dec(Calculator.weighted_avg_overhead(e, r, &Calculator.role_qa_overhead/2), "9.3")
      # risk: 156 / 3220 * 100 = 4.8447... -> 4.8
      assert_dec(
        Calculator.weighted_avg_overhead(e, r, &Calculator.role_risk_buffer/2),
        "4.8"
      )
    end

    test "weighted average is 0 when there is no base cost", %{epics: e, ux: ux} do
      # only the zero-rate role: base cost 0 -> no division
      assert_dec(Calculator.weighted_avg_overhead(e, [ux], &Calculator.role_pm_overhead/2), "0")
    end
  end

  describe "priority filters (Rows.filtered_epics/2 feeding the Calculator)" do
    defp filtered(est, priorities),
      do: Rows.filtered_epics(est, MapSet.new(priorities))

    defp totals(epics, roles) do
      {Calculator.calc_total_hours(epics), Calculator.calc_base_cost(epics, roles),
       Calculator.calc_total_with_overhead_cost(epics, roles)}
    end

    test "all four priorities enabled: nothing is filtered", %{est: est, roles: roles} do
      epics = filtered(est, ~w(must should could wont))
      assert epics == est.epics

      {hours, base, with_overhead} = totals(epics, roles)
      assert_dec(hours, "38")
      assert_dec(base, "3220")
      assert_dec(with_overhead, "3916")
    end

    test "must only: T1 and T5", %{est: est, roles: roles} do
      epics = filtered(est, ~w(must))
      assert Enum.map(epics, & &1.name) == ["Auth", "Billing"]
      assert Enum.map(Enum.flat_map(epics, & &1.tasks), & &1.name) == ["T1", "T5"]

      # T1 only counts: 14h, 1320 base, DEV 1000*1.2 + QA 320*1.3 = 1200 + 416 = 1616
      {hours, base, with_overhead} = totals(epics, roles)
      assert_dec(hours, "14")
      assert_dec(base, "1320")
      assert_dec(with_overhead, "1616")
    end

    test "should only: epic B has no should task and is dropped", %{est: est, roles: roles} do
      epics = filtered(est, ~w(should))
      assert Enum.map(epics, & &1.name) == ["Auth"]
      assert Enum.map(Enum.flat_map(epics, & &1.tasks), & &1.name) == ["T2"]

      # T2: 11h, 700 base, DEV 600*1.2 + PM 100 = 720 + 100 = 820
      {hours, base, with_overhead} = totals(epics, roles)
      assert_dec(hours, "11")
      assert_dec(base, "700")
      assert_dec(with_overhead, "820")
    end

    test "could + wont: epic A is dropped", %{est: est, roles: roles} do
      epics = filtered(est, ~w(could wont))
      assert Enum.map(epics, & &1.name) == ["Billing"]

      # B without T5: 13h, 1200 base, 960 + 520 = 1480
      {hours, base, with_overhead} = totals(epics, roles)
      assert_dec(hours, "13")
      assert_dec(base, "1200")
      assert_dec(with_overhead, "1480")
    end

    test "must + should", %{est: est, roles: roles} do
      epics = filtered(est, ~w(must should))
      assert Enum.map(Enum.flat_map(epics, & &1.tasks), & &1.name) == ["T1", "T2", "T5"]

      # A only: 25h, 2020 base, 2436
      {hours, base, with_overhead} = totals(epics, roles)
      assert_dec(hours, "25")
      assert_dec(base, "2020")
      assert_dec(with_overhead, "2436")
    end

    test "no priority enabled: no epics, all totals zero", %{est: est, roles: roles} do
      epics = filtered(est, [])
      assert epics == []

      {hours, base, with_overhead} = totals(epics, roles)
      assert_dec(hours, "0")
      assert_dec(base, "0")
      assert_dec(with_overhead, "0")
    end

    test "the four single-priority (MoSCoW) breakdowns add up to the unfiltered totals", ctx do
      %{est: est, roles: roles} = ctx

      by_priority =
        Map.new(~w(must should could wont), fn p ->
          {p, totals(filtered(est, [p]), roles)}
        end)

      # base: must 1320, should 700, could 800 (T3 = 8*100), wont 400 -> 3220
      # with overhead: 1616, 820, 960, 520 -> 3916
      {_, must_base, must_total} = by_priority["must"]
      {_, should_base, should_total} = by_priority["should"]
      {could_hours, could_base, could_total} = by_priority["could"]
      {wont_hours, wont_base, wont_total} = by_priority["wont"]

      assert_dec(must_base, "1320")
      assert_dec(should_base, "700")
      assert_dec(could_base, "800")
      assert_dec(wont_base, "400")
      assert_dec(must_total, "1616")
      assert_dec(should_total, "820")
      assert_dec(could_total, "960")
      assert_dec(wont_total, "520")
      assert_dec(could_hours, "8")
      assert_dec(wont_hours, "5")

      sum = fn values -> Enum.reduce(values, Decimal.new(0), &Decimal.add/2) end
      assert_dec(sum.([must_base, should_base, could_base, wont_base]), "3220")
      assert_dec(sum.([must_total, should_total, could_total, wont_total]), "3916")
    end
  end

  describe "empty estimation" do
    test "no epics, no roles: every total is zero and nothing raises" do
      assert_dec(Calculator.calc_total_hours([]), "0")
      assert_dec(Calculator.calc_base_cost([], []), "0")
      assert_dec(Calculator.calc_overhead_cost([], [], :pm_overhead), "0")
      assert_dec(Calculator.calc_overhead_hours([], [], :qa_overhead), "0")
      assert_dec(Calculator.calc_total_with_overhead_hours([], []), "0")
      assert_dec(Calculator.calc_total_with_overhead_cost([], []), "0")
      assert_dec(Calculator.total_base_cost([], []), "0")
      assert_dec(Calculator.grand_total_with_overhead([], []), "0")
      assert_dec(Calculator.weighted_avg_overhead([], [], &Calculator.role_pm_overhead/2), "0")
      assert Calculator.roles_with_all_in_rates([]) == []
      refute Calculator.has_overhead?([])
    end

    test "an estimation created by the context has default roles and zero totals" do
      est = estimation_fixture()
      loaded = EstimationEngine.get_estimation!(est.id, est.organization_id)

      assert loaded.epics == []
      assert loaded.roles != []
      assert_dec(Calculator.calc_total_hours(loaded.epics), "0")
      assert_dec(Calculator.grand_total_with_overhead(loaded.epics, loaded.roles), "0")
    end
  end

  describe "zero rate and zero hours" do
    test "a role with zero rate prices at zero but keeps its hours", ctx do
      %{epics: e, ux: ux} = ctx

      assert_dec(Calculator.role_hours(e, ux.id), "3")
      assert_dec(Calculator.role_base_cost(e, ux), "0")
      assert_dec(Calculator.total_base_cost(e, [ux]), "0")
      assert_dec(Calculator.grand_total_with_overhead(e, [ux]), "0")
    end

    test "a zero-hour estimate adds nothing to hours or cost", ctx do
      %{epics: e, epic_b: b, dev: dev} = ctx

      # T3 gives DEV 8h in B; T4's DEV 0h must not change that
      assert_dec(Calculator.epic_role_hours(b, dev.id), "8")
      assert_dec(Calculator.role_hours(e, dev.id), "24")
    end
  end

  describe "stored values beyond the changeset bounds" do
    # Hours / rates are validated < 1e6 / < 1e9, but the column accepts more: a row
    # written past the bounds must not make the totals raise.
    test "hours of 1E+40 on one estimate: totals are computed, not raised", ctx do
      %{est: est, dev: dev, tasks: ids} = ctx

      t3_estimate_id =
        Repo.one!(
          from(te in TaskEstimate,
            where: te.task_id == ^ids.t3 and te.estimation_role_id == ^dev.id,
            select: te.id
          )
        )

      Repo.update_all(from(te in TaskEstimate, where: te.id == ^t3_estimate_id),
        set: [hours: Decimal.new("1E+40")]
      )

      loaded = EstimationEngine.get_estimation!(est.id, est.organization_id)

      # 1E+40 + 16 other DEV hours: Decimal keeps 28 significant digits, so the
      # small part is below precision and the sum is 1E+40 exactly.
      assert_dec(Calculator.role_hours(loaded.epics, dev.id), "1E+40")
      assert_dec(Calculator.calc_total_hours(loaded.epics), "1E+40")
      # base cost of DEV: 1E+40 * 100 = 1E+42
      assert_dec(Calculator.role_base_cost(loaded.epics, dev), "1E+42")
      # with 20% overhead: 1E+42 * 1.2 = 1.2E+42 (other terms are below precision)
      assert_dec(
        Calculator.epic_total_with_overhead(Enum.at(loaded.epics, 1), loaded.roles),
        "1.2E+42"
      )
    end

    test "an hourly rate of 1E+40: all-in rate degrades to the unrounded value", ctx do
      %{est: est, dev: dev} = ctx

      Repo.update_all(from(r in EstimationRole, where: r.id == ^dev.id),
        set: [hourly_rate: Decimal.new("1E+40")]
      )

      loaded = EstimationEngine.get_estimation!(est.id, est.organization_id)
      loaded_dev = Enum.find(loaded.roles, &(&1.id == dev.id))

      # 1E+40 * 1.20 = 1.20E+40; rounding to 0 places is not representable in
      # 34 digits, SafeDecimal returns the value unchanged
      assert_dec(Calculator.all_in_rate(loaded_dev), "1.2E+40")

      swapped = Calculator.roles_with_all_in_rates(loaded.roles)
      assert_dec(Enum.find(swapped, &(&1.id == dev.id)).hourly_rate, "1.2E+40")
      # other roles are unaffected
      assert_dec(Enum.find(swapped, &(&1.name == "QA")).hourly_rate, "104")

      # weighted average: DEV dominates, pm share ~ 10% of base -> 10.0
      pct =
        Calculator.weighted_avg_overhead(
          loaded.epics,
          loaded.roles,
          &Calculator.role_pm_overhead/2
        )

      assert_dec(pct, "10")
    end
  end
end
