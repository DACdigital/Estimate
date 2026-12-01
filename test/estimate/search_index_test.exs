defmodule Estimate.SearchIndexTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{CRM, EstimationEngine, Portfolio, Search}
  alias Estimate.EstimationEngine.Estimation
  alias Estimate.Portfolio.Project
  alias Estimate.Search.SearchIndex

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{owner: owner, org: org}
  end

  defp index_rows(org),
    do:
      Repo.all(
        from(s in SearchIndex,
          where: s.organization_id == ^org.id,
          order_by: [s.searchable_type, s.title],
          select: {s.searchable_type, s.title}
        )
      )

  describe "indexing on writes" do
    test "customer, project and estimation each get one row with title, subtitle and path ids",
         %{org: org, owner: owner} do
      customer = customer_fixture(org, %{"name" => "Gryphonia", "key" => "GRY"})
      project = project_fixture(customer, owner, %{"name" => "Hippogriff"})
      estimation = estimation_fixture(project, %{name: "Chimera plan"})

      assert index_rows(org) == [
               {"customer", "Gryphonia"},
               {"estimation", "Chimera plan"},
               {"project", "Hippogriff"}
             ]

      by_type = Map.new(Repo.all(SearchIndex), &{&1.searchable_type, &1})

      assert by_type["customer"].subtitle == "GRY"
      assert by_type["customer"].path_ids == %{"customer_id" => customer.id}
      assert by_type["project"].subtitle == "Gryphonia"

      assert by_type["project"].path_ids == %{
               "customer_id" => customer.id,
               "project_id" => project.id
             }

      assert by_type["estimation"].subtitle == "Gryphonia / Hippogriff"

      assert by_type["estimation"].path_ids ==
               %{
                 "customer_id" => customer.id,
                 "project_id" => project.id,
                 "estimation_id" => estimation.id
               }
    end

    test "indexing the same entity again replaces its row instead of adding one", %{org: org} do
      customer = customer_fixture(org, %{"name" => "Original"})
      renamed = %{customer | name: "Renamed"}

      assert {:ok, _} = Search.index_customer(renamed)
      assert {:ok, _} = Search.index_customer(renamed)

      assert index_rows(org) == [{"customer", "Renamed"}]
    end

    test "an estimation is findable by the names of its epics and tasks", %{
      org: org,
      owner: owner
    } do
      estimation = estimation_fixture(project_fixture(nil, owner), %{name: "Plain"})
      epic = epic_fixture(estimation, %{name: "Kraken epic"})
      {:ok, _} = EstimationEngine.create_task(%{"name" => "Leviathan task", "epic_id" => epic.id})

      assert [%{type: "estimation", id: id}] = Search.search(org_owner_scope(org), "Leviathan")
      assert id == estimation.id
    end

    test "index_project/1 and index_estimation/1 look the parent up when it is not loaded",
         %{org: org, owner: owner} do
      customer = customer_fixture(org, %{"name" => "Parentco"})
      project = project_fixture(customer, owner, %{"name" => "Childproject"})
      estimation = estimation_fixture(project, %{name: "Grandchild"})
      Repo.delete_all(SearchIndex)

      assert {:ok, _} = Search.index_project(%{Repo.get!(Project, project.id) | customer: nil})

      assert {:ok, _} =
               Search.index_estimation(%{Repo.get!(Estimation, estimation.id) | project: nil})

      assert index_rows(org) == [{"estimation", "Grandchild"}, {"project", "Childproject"}]
      assert Repo.get_by!(SearchIndex, searchable_type: "project").subtitle == "Parentco"
    end

    test "an estimation whose project has no customer loaded is still indexed",
         %{org: org, owner: owner} do
      customer = customer_fixture(org, %{"name" => "Lazyco"})
      project = project_fixture(customer, owner, %{"name" => "Lazyproject"})
      estimation = estimation_fixture(project, %{name: "Lazyplan"})
      Repo.delete_all(SearchIndex)

      unloaded = Repo.get!(Project, project.id)
      assert %Ecto.Association.NotLoaded{} = unloaded.customer

      assert {:ok, _} =
               Search.index_estimation(%{
                 Repo.get!(Estimation, estimation.id)
                 | project: unloaded
               })

      row = Repo.get_by!(SearchIndex, searchable_type: "estimation")

      assert {row.title, row.subtitle, row.organization_id} ==
               {"Lazyplan", "Lazyco / Lazyproject", org.id}

      assert row.project_id == project.id
    end

    test "a missing parent is reported, not raised", %{org: org, owner: owner} do
      project = project_fixture(nil, owner)
      estimation = estimation_fixture(project)
      Repo.delete_all(SearchIndex)

      ghost_project = %{
        Repo.get!(Project, project.id)
        | customer: nil,
          customer_id: Ecto.UUID.generate()
      }

      ghost_estimation = %{
        Repo.get!(Estimation, estimation.id)
        | project: nil,
          project_id: Ecto.UUID.generate()
      }

      assert Search.index_project(ghost_project) == {:error, :customer_not_found}
      assert Search.index_estimation(ghost_estimation) == {:error, :project_not_found}
      assert index_rows(org) == []
    end
  end

  describe "removal" do
    test "remove_index/2 removes only that entity", %{org: org} do
      keep = customer_fixture(org, %{"name" => "Keeper"})
      drop = customer_fixture(org, %{"name" => "Dropper"})

      assert Search.remove_index("customer", drop.id) == :ok
      assert Search.remove_index("customer", Ecto.UUID.generate()) == :ok

      assert index_rows(org) == [{"customer", "Keeper"}]
      assert keep.id
    end

    test "deleting a project removes its row and its estimations' rows, not other projects'",
         %{owner: owner, org: org} do
      customer = customer_fixture(org, %{"name" => "Cust"})
      p1 = project_fixture(customer, owner, %{"name" => "P1"})
      p2 = project_fixture(customer, owner, %{"name" => "P2"})
      estimation_fixture(p1, %{name: "E1"})
      estimation_fixture(p2, %{name: "E2"})

      assert {:ok, _} = Portfolio.delete_project(p1)

      assert index_rows(org) == [
               {"customer", "Cust"},
               {"estimation", "E2"},
               {"project", "P2"}
             ]
    end

    test "deleting a customer removes its row and its projects' and estimations' rows",
         %{owner: owner, org: org} do
      gone = customer_fixture(org, %{"name" => "Gone"})
      stays = customer_fixture(org, %{"name" => "Stays"})
      estimation_fixture(project_fixture(gone, owner, %{"name" => "GP"}), %{name: "GE"})
      estimation_fixture(project_fixture(stays, owner, %{"name" => "SP"}), %{name: "SE"})

      assert {:ok, _} = CRM.delete_customer(gone)

      assert index_rows(org) ==
               [
                 {"customer", "Stays"},
                 {"estimation", "SE"},
                 {"project", "SP"}
               ]
    end
  end

  defp project_hits(scope, query),
    do: scope |> Search.search(query, types: ["project"]) |> Enum.map(& &1.id)

  describe "search/3" do
    setup %{org: org, owner: owner} do
      customer = customer_fixture(org, %{"name" => "Zymurgy Corp", "key" => "ZYM"})
      project = project_fixture(customer, owner, %{"name" => "Zymurgy Portal"})
      estimation = estimation_fixture(project, %{name: "Zymurgy Estimate"})
      %{customer: customer, project: project, estimation: estimation}
    end

    test "finds every entity type, each result carrying type, id, title, subtitle, path_ids and rank",
         %{org: org, customer: customer, project: project, estimation: estimation} do
      results = Search.search(org_owner_scope(org), "Zymurgy")

      assert results |> Enum.map(& &1.type) |> Enum.sort() == [
               "customer",
               "estimation",
               "project"
             ]

      assert results |> Enum.map(& &1.id) |> Enum.sort() ==
               Enum.sort([customer.id, project.id, estimation.id])

      est = Enum.find(results, &(&1.type == "estimation"))
      assert est.title == "Zymurgy Estimate"
      assert est.subtitle == "Zymurgy Corp / Zymurgy Portal"
      assert est.path_ids["estimation_id"] == estimation.id
      assert is_float(est.rank) and est.rank > 0
    end

    test "types filter narrows the result; an empty list does not", %{org: org} do
      assert Search.search(org_owner_scope(org), "Zymurgy", types: ["project"])
             |> Enum.map(& &1.type) == [
               "project"
             ]

      assert Search.search(org_owner_scope(org), "Zymurgy", types: ["project", "customer"])
             |> Enum.map(& &1.type)
             |> Enum.sort() ==
               ["customer", "project"]

      assert length(Search.search(org_owner_scope(org), "Zymurgy", types: [])) == 3

      assert Search.search(org_owner_scope(org), "Zymurgy", types: ["estimation"]) |> length() ==
               1
    end

    test "limit caps the number of results, 8 by default", %{org: org, owner: owner} do
      assert length(Search.search(org_owner_scope(org), "Zymurgy", limit: 2)) == 2
      assert length(Search.search(org_owner_scope(org), "Zymurgy", limit: 1)) == 1

      customer = customer_fixture(org, %{"name" => "Many"})
      for i <- 1..10, do: project_fixture(customer, owner, %{"name" => "Zymurgy extra #{i}"})
      assert length(Search.search(org_owner_scope(org), "Zymurgy")) == 8
      assert length(Search.search(org_owner_scope(org), "Zymurgy", limit: 20)) == 13
    end

    test "matches word prefixes, trims the query and ignores a query shorter than 2 characters",
         %{org: org} do
      assert length(Search.search(org_owner_scope(org), "zymur", types: ["customer"])) == 1

      assert length(Search.search(org_owner_scope(org), "   Zymurgy   ", types: ["customer"])) ==
               1

      assert Search.search(org_owner_scope(org), "z") == []
      assert Search.search(org_owner_scope(org), " z ") == []
      assert Search.search(org_owner_scope(org), "") == []
    end

    test "a query without letters or digits finds nothing, not everything containing \"empty\"",
         %{org: org} do
      customer_fixture(org, %{"name" => "Empty Nest Holdings", "key" => "EMP"})
      scope = org_owner_scope(org)

      # the control: the word itself does find the entity
      assert [%{title: "Empty Nest Holdings"}] =
               Search.search(scope, "empty", types: ["customer"])

      for query <- ["!!", "--", "...", "&|!", "   ", "()", "'' ''", "::*", "!!  ??"] do
        assert Search.search(scope, query) == [], "query #{inspect(query)}"
      end
    end

    test "tsquery operators in a query are neutralised and the words still search", %{org: org} do
      scope = org_owner_scope(org)

      assert [%{type: "customer"}] =
               Search.search(scope, "foo & !zymurgy:*", types: ["customer"]) |> Enum.take(1)

      assert [] = Search.search(scope, "foo & !bar:*", types: ["customer"])
      assert [%{type: "customer"}] = Search.search(scope, "(zymurgy)", types: ["customer"])
      assert [%{type: "customer"}] = Search.search(scope, "zy'mur<->gy|", types: ["customer"])
    end

    test "words in any script are searchable: a Polish name by its exact name and by a prefix",
         %{org: org, owner: owner, customer: customer} do
      project = project_fixture(customer, owner, %{"name" => "Zażółć gęślą jaźń"})
      lodz = project_fixture(customer, owner, %{"name" => "Łódź Fabryczna"})
      scope = org_owner_scope(org)

      for query <- ["Zażółć gęślą jaźń", "zażółć", "Zażó", "gęślą", "jaź"] do
        assert project.id in project_hits(scope, query), "query #{inspect(query)}"
      end

      for query <- ["Łódź Fabryczna", "łódź", "Łód", "fabry"] do
        assert lodz.id in project_hits(scope, query), "query #{inspect(query)}"
      end

      refute lodz.id in project_hits(scope, "Zażółć")

      # stripping every non-ASCII letter used to leave "d:*", which matches any word
      # starting with d
      decoy = project_fixture(customer, owner, %{"name" => "Dobrodzień Wschodni"})
      refute decoy.id in project_hits(scope, "łódź")
      refute decoy.id in project_hits(scope, "Zażółć")
    end

    test "control characters in a query do not raise; the remaining words are searched",
         %{org: org} do
      scope = org_owner_scope(org)

      for query <- [
            "Zymurgy\0Corp",
            "Zymurgy\0",
            "\0Zymurgy",
            "Zymurgy\x01\x1f Corp",
            "Zymurgy\tCorp",
            "Zymurgy\nCorp"
          ] do
        assert [%{type: "customer"}] = Search.search(scope, query, types: ["customer"]),
               "query #{inspect(query)}"
      end

      assert Search.search(scope, "\0\0\0") == []
    end

    test "a query that is not valid UTF-8 finds nothing and does not raise", %{org: org} do
      scope = org_owner_scope(org)

      assert Search.search(scope, <<"Zymurgy", 0xFF, 0xFE>>) == []
      assert Search.search(scope, <<0xC3, 0x28, "Zymurgy">>) == []
      # the same words, valid, do find the customer
      assert [%{type: "customer"}] = Search.search(scope, "Zymurgy", types: ["customer"])
    end

    test "a stop-word-only query does not raise", %{org: org} do
      assert is_list(Search.search(org_owner_scope(org), "the"))
      assert is_list(Search.search(org_owner_scope(org), "the and of"))
    end

    test "punctuation separates words instead of gluing them together",
         %{org: org, owner: owner, customer: customer} do
      project = project_fixture(customer, owner, %{"name" => "Foxtrot Quebec lanes"})
      scope = org_owner_scope(org)

      for query <- ["foxtrot/quebec", "foxtrot,quebec", "foxtrot_quebec", "(foxtrot)-(quebec)"] do
        assert project.id in project_hits(scope, query), "query #{inspect(query)}"
      end
    end

    test "decomposed (NFD) text finds the precomposed (NFC) name", %{
      org: org,
      owner: owner,
      customer: customer
    } do
      project = project_fixture(customer, owner, %{"name" => "Zażółć gęślą jaźń"})
      scope = org_owner_scope(org)
      nfd = :unicode.characters_to_nfd_binary("zażółć")
      refute nfd == "zażółć"

      for query <- [
            nfd,
            :unicode.characters_to_nfd_binary("Zażółć gęślą jaźń"),
            String.slice(nfd, 0, 4)
          ] do
        assert project.id in project_hits(scope, query), "query #{inspect(query)}"
      end
    end

    test "long customer and project names still index the estimation, subtitle cut to the column",
         %{org: org, owner: owner} do
      customer = customer_fixture(org, %{"name" => "C" <> String.duplicate("c", 199)})
      project = project_fixture(customer, owner, %{"name" => "P" <> String.duplicate("p", 199)})
      estimation = estimation_fixture(project, %{name: "Longnamed plan"})

      row = Repo.get_by!(SearchIndex, searchable_type: "estimation", searchable_id: estimation.id)
      assert String.length(row.subtitle) == 255
      assert String.starts_with?(row.subtitle, "Ccc")

      assert estimation.id in Enum.map(Search.search(org_owner_scope(org), "Longnamed"), & &1.id)
    end

    test "a customer without a key is indexed with no subtitle", %{org: org} do
      customer = customer_fixture(org, %{"name" => "Keyless Holdings"})

      assert {:ok, _} = Search.index_customer(%{customer | key: nil})

      row = Repo.get_by!(SearchIndex, searchable_type: "customer", searchable_id: customer.id)
      assert row.subtitle == nil
      assert row.title == "Keyless Holdings"

      assert [%{subtitle: nil, title: "Keyless Holdings"}] =
               Search.search(org_owner_scope(org), "Keyless", types: ["customer"])
    end

    test "an over-long title is cut to the column, not an exception", %{org: org, owner: owner} do
      customer = customer_fixture(org, %{"name" => "Titlecutter"})
      project = project_fixture(customer, owner, %{"name" => "Plain"})
      estimation = estimation_fixture(project, %{name: "Plan"})

      # stored names are capped at 200, so index with an over-long name directly
      assert {:ok, _} =
               Search.index_estimation(%{
                 Repo.get!(Estimation, estimation.id)
                 | name: String.duplicate("t", 300),
                   project: Repo.preload(project, :customer)
               })

      row = Repo.get_by!(SearchIndex, searchable_type: "estimation", searchable_id: estimation.id)
      assert String.length(row.title) == 255
    end

    test "tolerates a typo through trigram similarity", %{org: org} do
      assert [%{type: "customer"}] =
               Search.search(org_owner_scope(org), "Zymurgi Corp", types: ["customer"])
    end

    test "a very long query does not raise and still matches", %{org: org} do
      oversized = "Zymurgy" <> String.duplicate(" ", 250) <> "unmatchableword"

      assert [%{type: "customer"}] =
               Search.search(org_owner_scope(org), oversized, types: ["customer"])
    end

    test "shows no soft-deleted estimation", %{org: org, estimation: estimation} do
      {:ok, _} = EstimationEngine.soft_delete_estimation(estimation)

      assert Search.search(org_owner_scope(org), "Zymurgy") |> Enum.map(& &1.type) |> Enum.sort() ==
               [
                 "customer",
                 "project"
               ]
    end
  end

  describe "organization isolation under row-level security" do
    test "an org's search only returns its own entities, whichever org id is asked for", %{
      org: org,
      owner: owner
    } do
      customer_fixture(org, %{"name" => "Twinname Inc"})

      project_fixture(customer_fixture(org, %{"name" => "Mine"}), owner, %{
        "name" => "Twinname project"
      })

      %{user: other_owner, organization: other} = user_with_organization_fixture()
      customer_fixture(other, %{"name" => "Twinname Other"})
      project_fixture(nil, other_owner, %{"name" => "Twinname elsewhere"})

      Repo.assume_app_role()
      Repo.put_org_id(org.id)
      Repo.put_user_id(owner.id)

      mine = Search.search(org_owner_scope(org), "Twinname")
      assert mine |> Enum.map(& &1.title) |> Enum.sort() == ["Twinname Inc", "Twinname project"]

      # RLS also hides the other org when its id is passed explicitly
      assert Search.search(org_owner_scope(other), "Twinname") == []
    end
  end

  describe "reindex_all/1" do
    test "rebuilds an emptied index for one organization only, without soft-deleted estimations",
         %{org: org, owner: owner} do
      customer = customer_fixture(org, %{"name" => "Rebuildco"})
      project = project_fixture(customer, owner, %{"name" => "Rebuildproject"})
      estimation_fixture(project, %{name: "Rebuildplan"})
      trashed = estimation_fixture(project, %{name: "Rebuildtrash"})
      {:ok, _} = EstimationEngine.soft_delete_estimation(trashed)

      %{user: other_owner, organization: other} = user_with_organization_fixture()

      _ =
        project_fixture(customer_fixture(other, %{"name" => "Otherorg"}), other_owner, %{
          "name" => "Otherproject"
        })

      Repo.delete_all(SearchIndex)
      assert Search.search(org_owner_scope(org), "Rebuild") == []

      assert Search.reindex_all(org.id) == :ok

      assert index_rows(org) ==
               [
                 {"customer", "Rebuildco"},
                 {"estimation", "Rebuildplan"},
                 {"project", "Rebuildproject"}
               ]

      assert index_rows(other) == []
    end

    # A release node (`bin/estimate rpc "Estimate.Search.reindex_all()"`) has no request, no
    # organization and the restricted role: the function itself must do the work as the owner.
    test "works with no organization context under the restricted role, for one or all organizations",
         %{org: org} do
      customer_fixture(org, %{"name" => "Rpccustomer"})
      %{user: other_owner, organization: other} = user_with_organization_fixture()
      project_fixture(customer_fixture(other, %{"name" => "Rpcother"}), other_owner)
      Repo.delete_all(SearchIndex)

      Repo.assume_app_role()

      assert Search.reindex_all(org.id) == :ok
      assert Repo.without_rls(fn -> index_rows(org) end) == [{"customer", "Rpccustomer"}]
      assert Repo.without_rls(fn -> index_rows(other) end) == []

      assert Search.reindex_all() == :ok
      assert [{"customer", "Rpcother"} | _] = Repo.without_rls(fn -> index_rows(other) end)
      assert Repo.without_rls(fn -> index_rows(org) end) == [{"customer", "Rpccustomer"}]
    end

    test "re-running it does not duplicate rows", %{org: org} do
      customer_fixture(org, %{"name" => "Idempotent"})
      assert Search.reindex_all(org.id) == :ok
      assert Search.reindex_all(org.id) == :ok
      assert index_rows(org) == [{"customer", "Idempotent"}]
    end
  end

  describe "SearchIndex schema" do
    test "types/0 and the changeset's type check" do
      assert SearchIndex.types() == ~w(customer project estimation)

      changeset =
        SearchIndex.changeset(%SearchIndex{}, %{
          organization_id: Ecto.UUID.generate(),
          searchable_type: "invoice",
          searchable_id: Ecto.UUID.generate(),
          title: "t",
          content: "c"
        })

      assert %{searchable_type: ["is invalid"]} = errors_on(changeset)

      assert %{title: ["can't be blank"], content: ["can't be blank"]} =
               errors_on(SearchIndex.changeset(%SearchIndex{}, %{searchable_type: "customer"}))
               |> Map.take([:title, :content])
    end
  end
end
