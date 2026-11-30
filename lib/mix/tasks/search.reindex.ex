defmodule Mix.Tasks.Search.Reindex do
  @moduledoc """
  Reindexes all searchable entities for all organizations.

  ## Usage

      mix search.reindex
      mix search.reindex --org ORG_ID
  """
  use Mix.Task

  @shortdoc "Reindex all entities for search"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _, _} = OptionParser.parse(args, strict: [org: :string])

    case opts[:org] do
      nil ->
        reindex_all_orgs()

      org_id ->
        reindex_org(org_id)
    end
  end

  defp reindex_all_orgs do
    alias Estimate.Accounts.Organization
    alias Estimate.Repo

    orgs = system(fn -> Repo.all(Organization) end)
    total = length(orgs)

    Mix.shell().info("Reindexing #{total} organization(s)...")

    Enum.with_index(orgs, 1)
    |> Enum.each(fn {org, idx} ->
      Mix.shell().info("[#{idx}/#{total}] Reindexing #{org.name}...")
      reindex(org.id)
    end)

    Mix.shell().info("Done!")
  end

  defp reindex(org_id), do: system(fn -> Estimate.Search.reindex_all(org_id) end)

  # An operator task, not a request: it has no organization or user, so under the
  # `estimate_app` role row-level security would hide every source row. Run it as the
  # table owner, the way other system work does.
  defp system(fun), do: Estimate.Repo.without_rls(fun)

  defp reindex_org(org_id) do
    Mix.shell().info("Reindexing organization #{org_id}...")
    reindex(org_id)
    Mix.shell().info("Done!")
  end
end
