defmodule EstimateWeb.EstimatorLive.Totals do
  @moduledoc """
  Every number the estimator footer and cost-breakdown panel show, computed
  once per change (never at render). `base_cost`/`role_hours`/`total_hours`
  feed the table footer and use display roles (all-in when toggled); the
  `breakdown` map feeds `cost_breakdown/1` and uses raw roles, exactly as the
  pre-streams templates did.
  """
  import EstimateWeb.EstimatorLive.Helpers, only: [display_roles: 2]

  defstruct empty?: true,
            total_hours: Decimal.new(0),
            base_cost: Decimal.new(0),
            role_hours: %{},
            breakdown: %{}

  @spec compute([map()], [map()], boolean()) :: %__MODULE__{}
  def compute(epics, roles, show_all_in_rates) do
    dr = display_roles(roles, show_all_in_rates)
    {total_hours, base_cost, role_hours} = sums(epics, roles, dr)

    %__MODULE__{
      empty?: epics == [],
      total_hours: total_hours,
      base_cost: base_cost,
      role_hours: role_hours,
      breakdown: breakdown(roles, role_hours, total_hours)
    }
  end

  # One pass over every estimate. Each sum takes the same Decimal operations,
  # in the same order, as the Calculator function it replaces, so the results
  # are identical (value and scale):
  #
  #   * total_hours: `Calculator.calc_total_hours/1` (every estimate)
  #   * base_cost: `Calculator.calc_base_cost/2` with display roles (estimates
  #     whose role is in the list)
  #   * role_hours: `Calculator.role_hours/2` per role (the first estimate of
  #     that role in each task)
  #
  # The Calculator functions walk the whole grid once per number (about
  # twenty walks with the breakdown); at 1,000 tasks that was ~45 ms per edit.
  defp sums(epics, roles, display_roles) do
    rates = Map.new(display_roles, &{&1.id, &1.hourly_rate})
    zero = Decimal.new(0)
    role_hours = Map.new(roles, &{&1.id, zero})

    for epic <- epics, task <- epic.tasks, reduce: {zero, zero, role_hours} do
      acc -> add_task(task.estimates, rates, acc, MapSet.new())
    end
  end

  defp add_task([], _rates, acc, _seen), do: acc

  defp add_task([est | rest], rates, {hours, cost, by_role}, seen) do
    role_id = est.estimation_role_id
    hours = Decimal.add(hours, est.hours)

    cost =
      case rates do
        %{^role_id => rate} -> Decimal.add(cost, Decimal.mult(est.hours, rate))
        _ -> cost
      end

    {by_role, seen} =
      case by_role do
        %{^role_id => sum} ->
          if MapSet.member?(seen, role_id),
            do: {by_role, seen},
            else: {%{by_role | role_id => Decimal.add(sum, est.hours)}, MapSet.put(seen, role_id)}

        _ ->
          {by_role, seen}
      end

    add_task(rest, rates, {hours, cost, by_role}, seen)
  end

  # Everything in the breakdown is per-role hours times role fields — the same
  # expressions `Calculator.role_base_cost/2`, `role_*_overhead/2`,
  # `total_*/2` and `weighted_avg_overhead/3` evaluate, fed from `role_hours`.
  defp breakdown(roles, role_hours, total_hours) do
    per_role =
      Enum.map(roles, fn role ->
        hours = Map.fetch!(role_hours, role.id)
        base = Decimal.mult(hours, role.hourly_rate)

        %{
          role: role,
          hours: hours,
          base: base,
          pm: percent_of(base, role.pm_overhead),
          qa: percent_of(base, role.qa_overhead),
          risk: percent_of(base, role.risk_buffer)
        }
      end)

    base_cost = sum(per_role, :base)
    pm = sum(per_role, :pm)
    qa = sum(per_role, :qa)
    risk = sum(per_role, :risk)

    %{
      grand_total: base_cost |> Decimal.add(pm) |> Decimal.add(qa) |> Decimal.add(risk),
      base_cost: base_cost,
      total_hours: total_hours,
      pm: pm,
      qa: qa,
      risk: risk,
      avg_pm: weighted_avg(pm, base_cost),
      avg_qa: weighted_avg(qa, base_cost),
      avg_risk: weighted_avg(risk, base_cost),
      roles:
        for r <- per_role, Decimal.compare(r.hours, 0) == :gt do
          Map.put(
            r,
            :total,
            r.base |> Decimal.add(r.pm) |> Decimal.add(r.qa) |> Decimal.add(r.risk)
          )
        end
    }
  end

  defp percent_of(base, percent), do: Decimal.mult(base, Decimal.div(percent, 100))

  defp sum(per_role, key),
    do: Enum.reduce(per_role, Decimal.new(0), &Decimal.add(&2, Map.fetch!(&1, key)))

  # Calculator.weighted_avg_overhead/3
  defp weighted_avg(overhead, base_cost) do
    if Decimal.compare(base_cost, 0) == :eq do
      Decimal.new(0)
    else
      overhead
      |> Decimal.div(base_cost)
      |> Decimal.mult(100)
      |> Estimate.SafeDecimal.round(1)
    end
  end
end
