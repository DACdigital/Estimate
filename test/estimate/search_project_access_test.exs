defmodule Estimate.SearchProjectAccessTest do
  # Search must never disclose a project (or its estimations, or — through
  # keyword matching — their epic/task names) to an organization member who is
  # neither an organization admin nor a collaborator on that project. Customers
  # stay visible to every member. Two layers, each tested on its own:
  #   * application: Search.search/3 filters by the caller's scope (table-owner
  #     connection, so RLS is not in force);
  #   * database: the search_index SELECT policy (request-shape RLS context).
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{CRM, EstimationEngine, Portfolio, Search}
  alias Estimate.EstimationEngine.Estimation
  alias Estimate.Portfolio.Project
  alias Estimate.Search.SearchIndex

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()

    admin = user_fixture()
    _ = membership_fixture(admin, org, "admin")
    member = user_fixture()
    _ = membership_fixture(member, org, "member")

    customer = customer_fixture(org, %{"key" => "QVX", "name" => "Quorvex Holdings"})

    p1 = project_fixture(customer, owner, %{"name" => "Brindlewick portal"})
    {:ok, _} = Portfolio.add_collaborator(p1.id, member.id, "editor")
    e1 = estimation_fixture(p1, %{name: "Brindlewick baseline"})

    p2 = project_fixture(customer, owner, %{"name" => "Saltmarrow migration"})
    e2 = estimation_fixture(p2, %{name: "Saltmarrow plan"})
    epic = epic_fixture(e2, %{name: "Hidden epic"})
    _ = task_fixture(epic, %{name: "Vexillotron rollout"})

    %{user: other_owner, organization: other_org} = user_with_organization_fixture()

    %{
      org: org,
      owner: owner,
      admin: admin,
      member: member,
      customer: customer,
      p1: p1,
      e1: e1,
      p2: p2,
      e2: e2,
      other_org: other_org,
      other_owner: other_owner
    }
  end

  defp scope(user, org, role), do: %{org_id: org.id, user_id: user.id, role: role}

  defp hit_ids(scope, query),
    do: scope |> Search.search(query, limit: 50) |> MapSet.new(&{&1.type, &1.id})

  defp rows_visible_to(org, user) do
    setup_rls(org.id, user.id)
    Repo.all(from(s in SearchIndex, select: {s.searchable_type, s.searchable_id}))
  end

  # The request shape: estimate_app role on the connection, org/user only in
  # the process dictionary (as OrgAuth / MCP.Scope leave them).
  defp act_as(org, user) do
    Repo.assume_app_role()
    Repo.put_org_id(org.id)
    Repo.put_user_id(user.id)
  end

  defp index_title(type, id) do
    Repo.without_rls(fn ->
      Repo.one(
        from(s in SearchIndex,
          where: s.searchable_type == ^type and s.searchable_id == ^id,
          select: s.title
        )
      )
    end)
  end

  describe "application layer (table owner, no RLS)" do
    test "a plain member finds neither a non-collaborated project nor its estimations", ctx do
      m = scope(ctx.member, ctx.org, "member")
      a = scope(ctx.admin, ctx.org, "admin")

      assert hit_ids(m, "Saltmarrow") == MapSet.new()

      assert hit_ids(a, "Saltmarrow") ==
               MapSet.new([{"project", ctx.p2.id}, {"estimation", ctx.e2.id}])
    end

    test "a hidden estimation's task names are no content oracle for a plain member", ctx do
      assert hit_ids(scope(ctx.member, ctx.org, "member"), "Vexillotron") == MapSet.new()

      assert hit_ids(scope(ctx.admin, ctx.org, "admin"), "Vexillotron") ==
               MapSet.new([{"estimation", ctx.e2.id}])
    end

    test "a collaborator finds their project and its estimations", ctx do
      assert hit_ids(scope(ctx.member, ctx.org, "member"), "Brindlewick") ==
               MapSet.new([{"project", ctx.p1.id}, {"estimation", ctx.e1.id}])
    end

    test "customers stay visible to every member; admins and owners see every project", ctx do
      collaborated = [
        {"customer", ctx.customer.id},
        {"project", ctx.p1.id},
        {"estimation", ctx.e1.id}
      ]

      everything = collaborated ++ [{"project", ctx.p2.id}, {"estimation", ctx.e2.id}]

      assert hit_ids(scope(ctx.member, ctx.org, "member"), "Quorvex") == MapSet.new(collaborated)
      assert hit_ids(scope(ctx.admin, ctx.org, "admin"), "Quorvex") == MapSet.new(everything)
      assert hit_ids(scope(ctx.owner, ctx.org, "owner"), "Quorvex") == MapSet.new(everything)
    end

    test "another organization's member finds nothing of this organization", ctx do
      other = scope(ctx.other_owner, ctx.other_org, "owner")

      assert hit_ids(other, "Quorvex") == MapSet.new()
      assert hit_ids(other, "Vexillotron") == MapSet.new()
    end
  end

  describe "database layer (RLS only, no application filter)" do
    test "a plain member's raw read of search_index omits non-collaborated projects", ctx do
      seen = MapSet.new(rows_visible_to(ctx.org, ctx.member))

      assert {"customer", ctx.customer.id} in seen
      assert {"project", ctx.p1.id} in seen
      assert {"estimation", ctx.e1.id} in seen
      refute {"project", ctx.p2.id} in seen
      refute {"estimation", ctx.e2.id} in seen
    end

    test "an admin's raw read sees every row of the organization and none of another", ctx do
      seen = MapSet.new(rows_visible_to(ctx.org, ctx.admin))

      assert seen ==
               MapSet.new([
                 {"customer", ctx.customer.id},
                 {"project", ctx.p1.id},
                 {"estimation", ctx.e1.id},
                 {"project", ctx.p2.id},
                 {"estimation", ctx.e2.id}
               ])
    end
  end

  describe "deletes leave no index rows behind (RLS, request shape)" do
    defp index_rows_of(ids) do
      Repo.without_rls(fn ->
        Repo.all(
          from(s in SearchIndex,
            where: s.searchable_id in ^ids,
            select: {s.searchable_type, s.searchable_id}
          )
        )
      end)
    end

    test "a plain member who owns a project deletes it with its estimations' rows", ctx do
      project = project_fixture(ctx.customer, ctx.member, %{"name" => "Driftmoor"})
      estimation = estimation_fixture(project, %{name: "Driftmoor sizing"})
      ids = [project.id, estimation.id]

      assert MapSet.new(index_rows_of(ids)) ==
               MapSet.new([{"project", project.id}, {"estimation", estimation.id}])

      act_as(ctx.org, ctx.member)
      assert {:ok, _} = Portfolio.delete_project(Portfolio.get_project!(project.id, ctx.org.id))

      assert index_rows_of(ids) == []
    end

    test "an admin's customer delete removes the rows of its cascaded projects", ctx do
      ids = [ctx.customer.id, ctx.p1.id, ctx.e1.id, ctx.p2.id, ctx.e2.id]
      assert length(index_rows_of(ids)) == 5

      act_as(ctx.org, ctx.admin)
      customer = CRM.get_customer!(ctx.customer.id, ctx.org.id)
      assert {:ok, _} = CRM.delete_customer(customer)

      assert index_rows_of(ids) == []
    end
  end

  describe "index writers under RLS (request shape)" do
    test "a collaborator's project and estimation edits update their existing rows", ctx do
      act_as(ctx.org, ctx.member)

      p1 = Portfolio.get_project!(ctx.p1.id, ctx.org.id)
      assert {:ok, _} = Portfolio.update_project(p1, %{"name" => "Brindlewick renamed"})

      e1 = Repo.ensure_org_context(fn -> Repo.get!(Estimation, ctx.e1.id) end)
      assert {:ok, _} = EstimationEngine.update_estimation(e1, %{"name" => "Brindlewick v2"})

      assert index_title("project", ctx.p1.id) == "Brindlewick renamed"
      assert index_title("estimation", ctx.e1.id) == "Brindlewick v2"
    end

    test "a plain member's new project, estimation and task are indexed", ctx do
      # A fresh INSERT … ON CONFLICT DO UPDATE row must pass the SELECT policy
      # too: the creator is already the project's owner collaborator by then.
      act_as(ctx.org, ctx.member)

      assert {:ok, project} =
               Portfolio.create_project(
                 %{"name" => "Fernhollow"},
                 ctx.customer.id,
                 ctx.member.id,
                 ctx.org.id
               )

      assert {:ok, estimation} =
               EstimationEngine.create_estimation(%{
                 "name" => "Fernhollow sizing",
                 "project_id" => project.id
               })

      {:ok, epic} =
        EstimationEngine.create_epic(%{"name" => "Intake", "estimation_id" => estimation.id})

      {:ok, _} = EstimationEngine.create_task(%{"name" => "Quillon audit", "epic_id" => epic.id})

      assert index_title("project", project.id) == "Fernhollow"
      assert index_title("estimation", estimation.id) == "Fernhollow sizing"

      assert hit_ids(scope(ctx.member, ctx.org, "member"), "Quillon") ==
               MapSet.new([{"estimation", estimation.id}])
    end

    test "a plain member's new customer is indexed", ctx do
      act_as(ctx.org, ctx.member)

      assert {:ok, customer} =
               CRM.create_customer(ctx.org.id, %{"key" => "NWC", "name" => "Newcomb Freight"})

      assert index_title("customer", customer.id) == "Newcomb Freight"
    end

    test "an admin's edit of a project they do not collaborate on updates its row", ctx do
      act_as(ctx.org, ctx.admin)

      p2 = Portfolio.get_project!(ctx.p2.id, ctx.org.id)
      assert {:ok, _} = Portfolio.update_project(p2, %{"name" => "Saltmarrow renamed"})

      assert index_title("project", ctx.p2.id) == "Saltmarrow renamed"
    end

    test "a member removed from a project stops seeing its rows", ctx do
      collab = Portfolio.get_collaborator(ctx.p1.id, ctx.member.id)
      assert {:ok, _} = Portfolio.remove_collaborator(collab)

      seen = MapSet.new(rows_visible_to(ctx.org, ctx.member))

      assert {"customer", ctx.customer.id} in seen
      refute {"project", ctx.p1.id} in seen
      refute {"estimation", ctx.e1.id} in seen
    end

    test "unfiltered UPDATE and DELETE by a plain member never reach hidden rows", ctx do
      # No WHERE on table columns, so the SELECT policy does not filter these
      # statements: only the UPDATE/DELETE policies stand between the member and
      # the hidden project's rows.
      act_as(ctx.org, ctx.member)

      Repo.ensure_org_context(fn ->
        Repo.update_all(SearchIndex, set: [title: "Defaced"])
        Repo.delete_all(SearchIndex)
      end)

      assert index_title("project", ctx.p2.id) == "Saltmarrow migration"
      assert index_title("estimation", ctx.e2.id) == "Saltmarrow plan"
      assert index_title("project", ctx.p1.id) == nil
    end

    test "a plain member cannot plant a row under a project they cannot see", ctx do
      act_as(ctx.org, ctx.member)

      planted =
        SearchIndex.changeset(%SearchIndex{}, %{
          organization_id: ctx.org.id,
          searchable_type: "estimation",
          searchable_id: Ecto.UUID.generate(),
          project_id: ctx.p2.id,
          title: "Planted",
          content: "Planted"
        })

      error =
        assert_raise Postgrex.Error, fn ->
          Repo.ensure_org_context(fn -> Repo.insert(planted) end)
        end

      assert error.postgres.code == :insufficient_privilege
      assert index_title("estimation", planted.changes.searchable_id) == nil
    end

    test "a member without access cannot overwrite a project's row through the upsert", ctx do
      # A stale write: the member loaded the project, then lost access.
      p2 = Repo.preload(Repo.get!(Project, ctx.p2.id), :customer)
      act_as(ctx.org, ctx.member)

      error =
        assert_raise Postgrex.Error, ~r/row-level security/, fn ->
          Search.index_project(%{p2 | name: "Defaced"})
        end

      assert error.postgres.code == :insufficient_privilege

      assert index_title("project", ctx.p2.id) == "Saltmarrow migration"
    end
  end
end
