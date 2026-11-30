defmodule Mix.Tasks.Search.ReindexTest do
  # async: false — swaps the global Mix shell to capture the task's output.
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.Search.SearchIndex
  alias Mix.Tasks.Search.Reindex

  setup do
    prev_shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(prev_shell) end)

    %{user: owner_a, organization: org_a} =
      user_with_organization_fixture(%{}, %{name: "Org Alpha"})

    %{user: owner_b, organization: org_b} =
      user_with_organization_fixture(%{}, %{name: "Org Beta"})

    for {org, owner, tag} <- [{org_a, owner_a, "alpha"}, {org_b, owner_b, "beta"}] do
      customer = customer_fixture(org, %{"name" => "Customer #{tag}"})
      project = project_fixture(customer, owner, %{"name" => "Project #{tag}"})
      estimation_fixture(project, %{name: "Estimation #{tag}"})
    end

    Repo.delete_all(SearchIndex)
    %{org_a: org_a, org_b: org_b}
  end

  defp titles(org),
    do:
      Repo.all(
        from(s in SearchIndex,
          where: s.organization_id == ^org.id,
          select: s.title,
          order_by: s.title
        )
      )

  test "without arguments it rebuilds the emptied index of every organization and reports progress",
       %{org_a: org_a, org_b: org_b} do
    assert Repo.aggregate(SearchIndex, :count) == 0

    Reindex.run([])

    assert titles(org_a) == ["Customer alpha", "Estimation alpha", "Project alpha"]
    assert titles(org_b) == ["Customer beta", "Estimation beta", "Project beta"]

    assert_received {:mix_shell, :info, ["Reindexing 2 organization(s)..."]}
    assert_received {:mix_shell, :info, ["[1/2] Reindexing " <> _]}
    assert_received {:mix_shell, :info, ["[2/2] Reindexing " <> _]}
    assert_received {:mix_shell, :info, ["Done!"]}
  end

  test "--org rebuilds one organization and leaves the others empty", %{
    org_a: org_a,
    org_b: org_b
  } do
    Reindex.run(["--org", org_a.id])

    assert titles(org_a) == ["Customer alpha", "Estimation alpha", "Project alpha"]
    assert titles(org_b) == []

    assert_received {:mix_shell, :info, ["Reindexing organization " <> id]}
    assert id == "#{org_a.id}..."
    assert_received {:mix_shell, :info, ["Done!"]}
    refute_received {:mix_shell, :info, ["Reindexing 2 organization(s)..."]}
  end

  test "running it twice leaves no duplicate rows", %{
    org_a: org_a
  } do
    Reindex.run(["--org", org_a.id])
    Reindex.run(["--org", org_a.id])

    assert titles(org_a) == ["Customer alpha", "Estimation alpha", "Project alpha"]
  end
end
