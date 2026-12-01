defmodule EstimateWeb.HealthController do
  use EstimateWeb, :controller
  alias Ecto.Adapters.SQL

  def liveness(conn, _params) do
    conn
    |> put_status(200)
    |> json(%{status: "ok", revision: Estimate.BuildInfo.git_sha() || "unknown"})
  end

  def readiness(conn, _params) do
    {status, label} =
      case readiness_check().() do
        :ok -> {200, "ok"}
        :error -> {503, "error"}
      end

    conn
    |> put_status(status)
    |> json(%{status: label, checks: %{database: label}})
  end

  # The test seam: a 0-arity function returning :ok | :error.
  defp readiness_check do
    Application.get_env(:estimate, :readiness_check, &database_check/0)
  end

  def database_check, do: database_status(&query_database/0)

  @doc false
  # An error result and a raised exception (checkout timeout, dropped connection) both mean
  # "not ready".
  def database_status(query_fun) do
    case query_fun.() do
      {:ok, _} -> :ok
      _error -> :error
    end
  rescue
    _exception -> :error
  catch
    :exit, _reason -> :error
  end

  defp query_database, do: SQL.query(Estimate.Repo, "SELECT 1", [], timeout: 2_000)
end
