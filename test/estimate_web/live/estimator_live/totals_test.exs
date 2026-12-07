defmodule EstimateWeb.EstimatorLive.TotalsTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, PortfolioFixtures, EstimationEngineFixtures}

  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.Calculator
  alias EstimateWeb.EstimatorLive.Totals
  import EstimateWeb.EstimatorLive.Helpers, only: [display_roles: 2]

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    est = estimation_fixture(project)
    e1 = epic_fixture(est, %{name: "E1", position: 0})
    t1 = task_fixture(e1, %{name: "T1", position: 0})
    t2 = task_fixture(e1, %{name: "T2", position: 1})
    est = EstimationEngine.get_estimation!(est.id, org.id)
    [r1, r2 | _] = est.roles

    {:ok, _} =
      EstimationEngine.update_role(r1, %{
        hourly_rate: Decimal.new(100),
        pm_overhead: Decimal.new(10),
        qa_overhead: Decimal.new(5),
        risk_buffer: Decimal.new(0)
      })

    {:ok, _} =
      EstimationEngine.update_role(r2, %{
        hourly_rate: Decimal.new(50),
        pm_overhead: Decimal.new(0),
        qa_overhead: Decimal.new(0),
        risk_buffer: Decimal.new(20)
      })

    {:ok, _} =
      EstimationEngine.upsert_task_estimate(t1.id, r1.id, %{hours: Decimal.new(4)}, est.id)

    {:ok, _} =
      EstimationEngine.upsert_task_estimate(t2.id, r2.id, %{hours: Decimal.new(2)}, est.id)

    est = EstimationEngine.get_estimation!(est.id, org.id)
    %{est: est, epics: est.epics, roles: est.roles, r1: r1, r2: r2}
  end

  defp eq(a, b), do: assert(Decimal.equal?(a, b), "expected #{a} == #{b}")

  test "footer numbers equal the Calculator calls the table makes", %{epics: epics, roles: roles} do
    for all_in <- [false, true] do
      t = Totals.compute(epics, roles, all_in)
      dr = display_roles(roles, all_in)
      refute t.empty?
      eq(t.total_hours, Calculator.calc_total_hours(epics))
      eq(t.base_cost, Calculator.calc_base_cost(epics, dr))
      for role <- roles, do: eq(t.role_hours[role.id], Calculator.role_hours(epics, role.id))
    end
  end

  test "breakdown numbers equal the Calculator calls cost_breakdown makes", %{
    epics: epics,
    roles: roles,
    r1: r1,
    r2: r2
  } do
    b = Totals.compute(epics, roles, false).breakdown
    eq(b.grand_total, Calculator.grand_total_with_overhead(epics, roles))
    eq(b.base_cost, Calculator.total_base_cost(epics, roles))
    eq(b.total_hours, Calculator.calc_total_hours(epics))
    eq(b.pm, Calculator.total_pm_overhead(epics, roles))
    eq(b.qa, Calculator.total_qa_overhead(epics, roles))
    eq(b.risk, Calculator.total_risk_buffer(epics, roles))
    eq(b.avg_pm, Calculator.weighted_avg_overhead(epics, roles, &Calculator.role_pm_overhead/2))
    eq(b.avg_qa, Calculator.weighted_avg_overhead(epics, roles, &Calculator.role_qa_overhead/2))
    eq(b.avg_risk, Calculator.weighted_avg_overhead(epics, roles, &Calculator.role_risk_buffer/2))

    assert Enum.map(b.roles, & &1.role.id) == [r1.id, r2.id]

    for row <- b.roles do
      role = row.role
      eq(row.hours, Calculator.role_hours(epics, role.id))
      eq(row.base, Calculator.role_base_cost(epics, role))
      eq(row.pm, Calculator.role_pm_overhead(epics, role))
      eq(row.qa, Calculator.role_qa_overhead(epics, role))
      eq(row.risk, Calculator.role_risk_buffer(epics, role))

      eq(
        row.total,
        row.base |> Decimal.add(row.pm) |> Decimal.add(row.qa) |> Decimal.add(row.risk)
      )
    end
  end

  test "roles with zero hours are excluded from the breakdown rows; empty epics give empty? totals",
       %{epics: epics, roles: roles} do
    b = Totals.compute(epics, roles, false).breakdown
    assert length(b.roles) == 2

    t = Totals.compute([], roles, false)
    assert t.empty?
    eq(t.total_hours, Decimal.new(0))
    assert t.breakdown.roles == []
  end

  test "breakdown uses raw roles regardless of the all-in toggle", %{epics: epics, roles: roles} do
    off = Totals.compute(epics, roles, false).breakdown
    on = Totals.compute(epics, roles, true).breakdown

    for key <- [
          :grand_total,
          :base_cost,
          :total_hours,
          :pm,
          :qa,
          :risk,
          :avg_pm,
          :avg_qa,
          :avg_risk
        ] do
      eq(Map.fetch!(on, key), Map.fetch!(off, key))
    end

    assert Enum.map(on.roles, & &1.role.id) == Enum.map(off.roles, & &1.role.id)

    for {r_on, r_off} <- Enum.zip(on.roles, off.roles),
        key <- [:hours, :base, :pm, :qa, :risk, :total] do
      eq(Map.fetch!(r_on, key), Map.fetch!(r_off, key))
    end

    # and the footer base_cost DOES change with the toggle (display roles), proving the two paths differ
    refute Decimal.equal?(
             Totals.compute(epics, roles, true).base_cost,
             Totals.compute(epics, roles, false).base_cost
           )
  end

  describe "single pass" do
    # The pre-F3 composition of Calculator calls, kept here as the reference.
    defp reference(epics, roles, all_in) do
      dr = display_roles(roles, all_in)
      role_hours = Map.new(roles, &{&1.id, Calculator.role_hours(epics, &1.id)})
      base_cost = Calculator.total_base_cost(epics, roles)
      pm = Calculator.total_pm_overhead(epics, roles)
      qa = Calculator.total_qa_overhead(epics, roles)
      risk = Calculator.total_risk_buffer(epics, roles)

      %Totals{
        empty?: epics == [],
        total_hours: Calculator.calc_total_hours(epics),
        base_cost: Calculator.calc_base_cost(epics, dr),
        role_hours: role_hours,
        breakdown: %{
          grand_total: base_cost |> Decimal.add(pm) |> Decimal.add(qa) |> Decimal.add(risk),
          base_cost: base_cost,
          total_hours: Calculator.calc_total_hours(epics),
          pm: pm,
          qa: qa,
          risk: risk,
          avg_pm: Calculator.weighted_avg_overhead(epics, roles, &Calculator.role_pm_overhead/2),
          avg_qa: Calculator.weighted_avg_overhead(epics, roles, &Calculator.role_qa_overhead/2),
          avg_risk:
            Calculator.weighted_avg_overhead(epics, roles, &Calculator.role_risk_buffer/2),
          roles:
            for role <- roles,
                hours = Map.fetch!(role_hours, role.id),
                Decimal.compare(hours, 0) == :gt do
              base = Calculator.role_base_cost(epics, role)
              role_pm = Calculator.role_pm_overhead(epics, role)
              role_qa = Calculator.role_qa_overhead(epics, role)
              role_risk = Calculator.role_risk_buffer(epics, role)

              %{
                role: role,
                hours: hours,
                base: base,
                pm: role_pm,
                qa: role_qa,
                risk: role_risk,
                total:
                  base |> Decimal.add(role_pm) |> Decimal.add(role_qa) |> Decimal.add(role_risk)
              }
            end
        }
      }
    end

    defp dec(choices), do: choices |> Enum.random() |> Decimal.new()

    defp random_grid(seed) do
      :rand.seed(:exsss, {seed, seed * 7, seed * 13})

      roles =
        for i <- 1..4 do
          %{
            id: "role-#{i}",
            hourly_rate: dec(["100", "87.50", "120.125", "0"]),
            pm_overhead: dec(["0", "10", "12.5"]),
            qa_overhead: dec(["0", "5", "7.25"]),
            risk_buffer: dec(["0", "20", "3.3"])
          }
        end

      epics =
        for e <- 1..Enum.random(0..5)//1 do
          %{
            id: "epic-#{e}",
            tasks:
              for t <- 1..Enum.random(0..6)//1 do
                # "role-x" is not an estimation role; a repeated role id
                # exercises role_hours' first-match rule
                ids = Enum.take_random(["role-1", "role-2", "role-3", "role-4", "role-x"], 3)
                ids = if rem(t, 4) == 0, do: ids ++ [hd(ids)], else: ids

                %{
                  id: "task-#{e}-#{t}",
                  estimates:
                    for id <- ids do
                      %{
                        estimation_role_id: id,
                        hours: dec(["0", "1", "2.5", "0.25", "8.00", "3.125"])
                      }
                    end
                }
              end
          }
        end

      {epics, roles}
    end

    test "equals the Calculator composition exactly (value and scale)" do
      for seed <- 1..200, all_in <- [false, true] do
        {epics, roles} = random_grid(seed)

        assert Totals.compute(epics, roles, all_in) == reference(epics, roles, all_in),
               "seed #{seed}, all_in #{all_in}"
      end
    end

    test "equals the reference on a loaded estimation too", %{epics: epics, roles: roles} do
      for all_in <- [false, true],
          do: assert(Totals.compute(epics, roles, all_in) == reference(epics, roles, all_in))
    end
  end
end
