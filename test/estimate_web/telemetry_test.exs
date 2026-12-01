defmodule EstimateWeb.TelemetryTest do
  use ExUnit.Case, async: true

  test "metrics/0 lists the endpoint, router, database and VM measurements by name" do
    metrics = EstimateWeb.Telemetry.metrics()
    names = Enum.map(metrics, &Enum.join(&1.name, "."))

    assert Enum.all?(metrics, &is_struct/1)

    for expected <- [
          "phoenix.endpoint.stop.duration",
          "phoenix.router_dispatch.stop.duration",
          "estimate.repo.query.total_time",
          "vm.memory.total"
        ] do
      assert expected in names
    end

    # route-tagged router metrics keep the route label so slow routes are attributable
    router =
      Enum.find(metrics, &(Enum.join(&1.name, ".") == "phoenix.router_dispatch.stop.duration"))

    assert router.tags == [:route]
  end

  test "the supervisor runs the telemetry poller that feeds the VM metrics" do
    children = Supervisor.which_children(EstimateWeb.Telemetry)

    assert [{_id, pid, :worker, _}] = children
    assert is_pid(pid)
  end
end
