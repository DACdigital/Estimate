defmodule Estimate.EstimationEngine.ReindexAsyncTest do
  # async: false — flips the global :env flag that makes reindexing synchronous in
  # tests, and stops/restarts the app-wide Estimate.TaskSupervisor.
  use Estimate.DataCase, async: false

  import ExUnit.CaptureLog
  import Estimate.{AccountsFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.EstimationEngine
  alias Estimate.Search
  alias Estimate.Search.SearchIndex

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    estimation = estimation_fixture(project_fixture(nil, owner), %{name: "Asyncable"})
    Repo.delete_all(SearchIndex)

    prev = Application.get_env(:estimate, :env)
    Application.put_env(:estimate, :env, :prod)
    on_exit(fn -> Application.put_env(:estimate, :env, prev) end)

    %{org: org, estimation: estimation}
  end

  defp await_children do
    for pid <- Task.Supervisor.children(Estimate.TaskSupervisor) do
      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      end
    end
  end

  test "outside the test env the reindex runs in a supervised task and indexes the estimation",
       %{org: org, estimation: estimation} do
    assert Search.search(org_owner_scope(org), "Asyncable") == []

    EstimationEngine.reindex_estimation_async(estimation.id)
    await_children()

    assert [%{type: "estimation", id: id}] = Search.search(org_owner_scope(org), "Asyncable")
    assert id == estimation.id
  end

  test "when the task supervisor is down it logs a warning instead of raising",
       %{org: org, estimation: estimation} do
    :ok = Supervisor.terminate_child(Estimate.Supervisor, Estimate.TaskSupervisor)
    on_exit(fn -> Supervisor.restart_child(Estimate.Supervisor, Estimate.TaskSupervisor) end)

    log =
      capture_log(fn ->
        assert EstimationEngine.reindex_estimation_async(estimation.id) == :ok
      end)

    assert log =~ "Search reindex skipped"
    assert Search.search(org_owner_scope(org), "Asyncable") == []
  end
end
