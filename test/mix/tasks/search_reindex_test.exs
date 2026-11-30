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

  describe "as it runs in production: the app role, no organization context" do
    # The rows are read back as the table owner; the task itself runs with the
    # connection switched to estimate_app and nothing pinned, so RLS hides every
    # source row from any code that has not left RLS.
    defp index_rows do
      Repo.without_rls(fn ->
        Repo.all(from(s in SearchIndex, select: {s.title, s.searchable_type, s.project_id}))
      end)
    end

    defp rows_of(org) do
      Repo.without_rls(fn ->
        Repo.all(
          from(s in SearchIndex,
            where: s.organization_id == ^org.id,
            select: {s.title, s.searchable_type, s.project_id},
            order_by: s.title
          )
        )
      end)
    end

    test "without arguments it rebuilds every organization, rows carrying their project id",
         %{org_a: org_a, org_b: org_b} do
      Repo.assume_app_role()
      Reindex.run([])

      for {org, tag} <- [{org_a, "alpha"}, {org_b, "beta"}] do
        project_id =
          Repo.without_rls(fn ->
            Repo.one!(
              from(p in Estimate.Portfolio.Project,
                where: p.name == ^"Project #{tag}",
                select: p.id
              )
            )
          end)

        assert rows_of(org) == [
                 {"Customer #{tag}", "customer", nil},
                 {"Estimation #{tag}", "estimation", project_id},
                 {"Project #{tag}", "project", project_id}
               ]
      end

      assert_received {:mix_shell, :info, ["Reindexing 2 organization(s)..."]}
      assert_received {:mix_shell, :info, ["Done!"]}
    end

    test "--org rebuilds only that organization", %{org_a: org_a, org_b: org_b} do
      Repo.assume_app_role()
      Reindex.run(["--org", org_b.id])

      assert rows_of(org_a) == []

      assert Enum.map(rows_of(org_b), &elem(&1, 0)) ==
               ["Customer beta", "Estimation beta", "Project beta"]

      assert length(index_rows()) == 3
    end
  end

  test "running it twice leaves no duplicate rows", %{
    org_a: org_a
  } do
    Reindex.run(["--org", org_a.id])
    Reindex.run(["--org", org_a.id])

    assert titles(org_a) == ["Customer alpha", "Estimation alpha", "Project alpha"]
  end
end
