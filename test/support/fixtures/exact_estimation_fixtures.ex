defmodule Estimate.ExactEstimationFixtures do
  @moduledoc """
  The hand-computed estimation shared by the dashboard / cost-breakdown tests
  (same inputs as `Estimate.EstimationEngine.CalculatorExactTest`).

      roles (rate / pm% / qa% / risk%)         multiplier
        DEV  100 / 10 /  5 / 5                  1.20
        QA    80 /  0 / 25 / 5                  1.30
        PM    50 /  0 /  0 / 0                  1.00
        UX     0 / 10 /  0 / 0                  1.10 (zero rate)

      Epic A "Auth":    T1 (must)   DEV 10h, QA 4h
                        T2 (should) DEV 6h, PM 2h, UX 3h
      Epic B "Billing": T3 (could)  DEV 8h
                        T4 (wont)   QA 5h, DEV 0h
                        T5 (must)   no estimates

  Totals: 38h base, 3220 base cost, 3916 with overheads.
  """
  import Ecto.Query, only: [from: 2]
  import Estimate.EstimationEngineFixtures

  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.EstimationRole
  alias Estimate.Repo

  @doc "Adds the exact roles/epics/tasks to a fresh estimation of `project` and returns it fully loaded."
  def exact_estimation(project, attrs \\ %{}) do
    estimation = estimation_fixture(project, attrs)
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

    task.(epic_a, "T1", "must", %{dev.id => 10, qa.id => 4})
    task.(epic_a, "T2", "should", %{dev.id => 6, pm.id => 2, ux.id => 3})
    task.(epic_b, "T3", "could", %{dev.id => 8})
    task.(epic_b, "T4", "wont", %{qa.id => 5, dev.id => 0})
    task.(epic_b, "T5", "must", %{})

    EstimationEngine.get_estimation!(estimation.id, estimation.organization_id)
  end
end
