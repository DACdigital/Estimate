defmodule EstimateWeb.HealthControllerTest do
  use EstimateWeb.ConnCase, async: false

  test "liveness reports status and revision", %{conn: conn} do
    conn = get(conn, ~p"/healthz")

    assert %{"status" => "ok", "revision" => revision} = json_response(conn, 200)
    assert is_binary(revision)
    assert revision != ""
  end

  test "readiness reports a reachable database", %{conn: conn} do
    conn = get(conn, ~p"/readyz")

    assert %{"status" => "ok", "checks" => %{"database" => "ok"}} = json_response(conn, 200)
  end

  describe "readiness when the database check fails" do
    setup do
      on_exit(fn -> Application.delete_env(:estimate, :readiness_check) end)
    end

    test "answers 503 with the error body", %{conn: conn} do
      Application.put_env(:estimate, :readiness_check, fn -> :error end)

      conn = get(conn, ~p"/readyz")

      assert %{"status" => "error", "checks" => %{"database" => "error"}} =
               json_response(conn, 503)
    end

    test "the default check maps an error result, a raise and an exit to :error" do
      alias EstimateWeb.HealthController

      assert :ok = HealthController.database_status(fn -> {:ok, :result} end)
      assert :error = HealthController.database_status(fn -> {:error, :closed} end)

      assert :error =
               HealthController.database_status(fn ->
                 raise DBConnection.ConnectionError, "connection not available"
               end)

      assert :error = HealthController.database_status(fn -> exit(:timeout) end)
    end

    test "the default check reaches the real database" do
      assert :ok = EstimateWeb.HealthController.database_check()
    end
  end
end
