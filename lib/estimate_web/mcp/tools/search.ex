defmodule EstimateWeb.MCP.Tools.Search do
  @moduledoc "Full-text search across customers, projects and estimations the caller can see."

  use Anubis.Server.Component, type: :tool

  alias EstimateWeb.MCP.{Read, Serializers}

  schema do
    field :query, :string, required: true, min_length: 2, max_length: 200
    field :limit, :integer, min: 1, max: 50, default: 8

    field :types, {:list, :string},
      description: ~s(Optional filter: any of "customer", "project", "estimation")
  end

  @impl true
  def execute(params, frame) do
    opts =
      [limit: params.limit] ++
        case params[:types] do
          nil -> []
          types -> [types: types]
        end

    Read.list(frame, fn %{org_id: org_id} ->
      results = Estimate.Search.search(org_id, params.query, opts)
      %{results: Enum.map(results, &Serializers.search_hit/1)}
    end)
  end
end
