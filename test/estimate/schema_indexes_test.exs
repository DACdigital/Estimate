defmodule Estimate.SchemaIndexesTest do
  use Estimate.DataCase, async: true

  alias Ecto.Adapters.SQL
  alias Estimate.Repo

  defp index_defs(table) do
    %{rows: rows} =
      SQL.query!(
        Repo,
        "SELECT indexdef FROM pg_indexes WHERE schemaname = 'public' AND tablename = $1",
        [table]
      )

    List.flatten(rows)
  end

  for table <- ~w(oauth_codes oauth_tokens) do
    test "#{table} has an index on client_id (FK lookups and client deletes)" do
      assert Enum.any?(index_defs(unquote(table)), &String.contains?(&1, "(client_id)"))
    end
  end
end
