defmodule Estimate.ApplicationTest do
  # async: false -- reconfigures the running endpoint.
  use ExUnit.Case, async: false

  test "the supervision tree runs the long-lived services the app depends on" do
    ids =
      Estimate.Supervisor
      |> Supervisor.which_children()
      |> Enum.map(fn {id, _pid, _type, _modules} -> id end)

    for expected <- [
          EstimateWeb.Telemetry,
          Estimate.Repo,
          Phoenix.PubSub.Supervisor,
          Estimate.TaskSupervisor,
          Estimate.RateLimit,
          Estimate.MCP.OAuth.Janitor,
          EstimateWeb.Endpoint,
          EstimateWeb.MCPServer
        ] do
      assert expected in ids
    end
  end

  test "config_change/3 re-applies the endpoint configuration and succeeds" do
    secret = EstimateWeb.Endpoint.config(:secret_key_base)
    current = Application.get_env(:estimate, EstimateWeb.Endpoint)

    assert Estimate.Application.config_change([{EstimateWeb.Endpoint, current}], [], []) == :ok
    assert EstimateWeb.Endpoint.config(:secret_key_base) == secret

    assert Estimate.Application.config_change([], [], []) == :ok
  end
end
