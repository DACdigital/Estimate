defmodule Estimate.EstimationEngine.RestoreLockTest do
  # Not async: a global telemetry handler captures every Repo query.
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, PortfolioFixtures, EstimationEngineFixtures}

  alias Estimate.{EstimationEngine, Portfolio}

  # Lock order: project row, then its estimation rows (delete_project/1's cascade
  # goes in that order). The Ecto sandbox gives a single connection, so real
  # contention cannot be exercised; this asserts the statement order inside the
  # transaction.
  setup do
    %{user: owner} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    estimation = estimation_fixture(project)
    {:ok, trashed} = EstimationEngine.soft_delete_estimation(Repo.reload!(estimation))
    %{project: project, trashed: trashed}
  end

  test "locks the project row before the estimation row", %{trashed: trashed} do
    statements =
      capture_sql(fn -> assert {:ok, _} = EstimationEngine.restore_estimation(trashed) end)

    begin = Enum.find_index(statements, &(&1 =~ ~r/^begin/i))
    commit = Enum.find_index(statements, &(&1 =~ ~r/^commit/i))

    project_lock =
      Enum.find_index(statements, &(&1 =~ ~s(FROM "projects") and &1 =~ "FOR UPDATE"))

    estimation_lock =
      Enum.find_index(statements, &(&1 =~ ~s(FROM "estimations") and &1 =~ "FOR UPDATE"))

    assert begin && project_lock && estimation_lock && commit
    assert begin < project_lock and project_lock < estimation_lock and estimation_lock < commit
  end

  test "restoring the only estimation still makes it current", %{trashed: trashed} do
    assert {:ok, restored} = EstimationEngine.restore_estimation(trashed)
    assert Repo.reload!(restored).is_current
  end

  test "a project deleted meanwhile answers :not_found and writes nothing", %{
    project: project,
    trashed: trashed
  } do
    assert {:ok, _} = Portfolio.delete_project(project)

    assert {:error, :not_found} = EstimationEngine.restore_estimation(trashed)
    refute Repo.get(EstimationEngine.Estimation, trashed.id)
  end

  defp capture_sql(fun) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:estimate, :repo, :query],
      fn _event, _measurements, %{query: sql}, _config -> send(test_pid, {:sql, sql}) end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler_id)
    end

    drain([])
  end

  defp drain(acc) do
    receive do
      {:sql, sql} -> drain([sql | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
