defmodule EstimateWeb.MCP.Read do
  @moduledoc """
  Shared reply plumbing for read tools: sets RLS scope, runs the lookup and
  renders a uniform Anubis response. `fun` returns the ready JSON-native
  success map; `fetch/3` additionally maps a missing or malformed id to a
  tool error carrying the entity-specific label.
  """

  alias Anubis.Server.Response
  alias EstimateWeb.MCP.Scope

  @doc "Lookup tool: a map renders as JSON, not-found (incl. bad ids) as `not_found_label`."
  def fetch(frame, not_found_label, fun)
      when is_binary(not_found_label) and is_function(fun, 1) do
    case Scope.fetch(frame, fun) do
      {:ok, {:error, :not_found}} -> {:reply, not_found(not_found_label), frame}
      {:ok, body} when is_map(body) -> {:reply, Response.json(Response.tool(), body), frame}
      {:error, :not_found} -> {:reply, not_found(not_found_label), frame}
    end
  end

  @doc "List tool: renders the map `fun` returns as JSON. No rescue."
  def list(frame, fun) when is_function(fun, 1) do
    body = Scope.with_scope(frame, fun)
    {:reply, Response.json(Response.tool(), body), frame}
  end

  defp not_found(label), do: Response.error(Response.tool(), label)
end
