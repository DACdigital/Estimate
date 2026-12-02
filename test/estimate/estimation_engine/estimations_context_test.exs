defmodule Estimate.EstimationEngine.EstimationsContextTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{EstimationEngine, Portfolio, Search}
  alias Estimate.EstimationEngine.{Epic, Estimation, EstimationRole, Estimations}
  alias Estimate.Organizations.Currencies

  defp assume_request_context(org, user) do
    Repo.assume_app_role()
    Repo.put_org_id(org.id)
    Repo.put_user_id(user.id)
  end

  defp set_times(estimation, attrs),
    do: Repo.update_all(from(e in Estimation, where: e.id == ^estimation.id), set: attrs)

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    %{owner: owner, org: org, project: project}
  end

  describe "listing for an organization" do
    setup %{project: project} do
      est = fn name, inserted, updated ->
        e = estimation_fixture(project, %{name: name})
        set_times(e, inserted_at: inserted, updated_at: updated)
        e
      end

      # inserted order: a, b, c ; updated order: c, a, b ... (newest first below)
      a = est.("A", ~N[2026-01-01 10:00:00], ~N[2026-03-01 10:00:00])
      b = est.("B", ~N[2026-01-02 10:00:00], ~N[2026-02-01 10:00:00])
      c = est.("C", ~N[2026-01-03 10:00:00], ~N[2026-04-01 10:00:00])
      %{a: a, b: b, c: c}
    end

    test "recent = last updated first, newest = last inserted first", %{org: org} do
      assert Estimations.list_estimations_for_org(org.id) |> Enum.map(& &1.name) ==
               ["C", "A", "B"]

      assert Estimations.list_estimations_for_org(org.id, order_by: :inserted_at)
             |> Enum.map(& &1.name) == ["C", "B", "A"]
    end

    test "limit, defaulting to 5", %{org: org, project: project} do
      assert Estimations.list_estimations_for_org(org.id, limit: 2) |> Enum.map(& &1.name) ==
               ["C", "A"]

      assert length(
               Estimations.list_estimations_for_org(org.id, order_by: :inserted_at, limit: 1)
             ) ==
               1

      for i <- 1..4, do: estimation_fixture(project, %{name: "Extra #{i}"})
      assert length(Estimations.list_estimations_for_org(org.id)) == 5
    end

    test "equal timestamps keep one order, for both orderings and across calls",
         %{org: org, project: project} do
      same = ~N[2026-06-01 10:00:00]

      ids =
        for i <- 1..4 do
          e = estimation_fixture(project, %{name: "Tie #{i}"})
          set_times(e, inserted_at: same, updated_at: same)
          e.id
        end

      expected = ids |> Enum.sort(:desc)

      ties = fn opts ->
        org.id
        |> Estimations.list_estimations_for_org(opts)
        |> Enum.filter(&(&1.id in ids))
        |> Enum.map(& &1.id)
      end

      assert ties.(limit: 10) == expected
      assert ties.(order_by: :inserted_at, limit: 10) == expected
      assert ties.(limit: 10) == ties.(limit: 10)
    end

    test "base_totals/1: hours and base cost per estimation, zero-rate role and empty ones included",
         %{org: org, project: project} do
      full = estimation_fixture(project, %{name: "Full"})
      empty = estimation_fixture(project, %{name: "Empty"})
      task = task_fixture(epic_fixture(full))
      [paid, free | _] = EstimationEngine.get_estimation!(full.id, org.id).roles
      {:ok, _} = EstimationEngine.update_role(paid, %{"hourly_rate" => "100"})
      {:ok, _} = EstimationEngine.update_role(free, %{"hourly_rate" => "0"})
      {:ok, _} = EstimationEngine.upsert_task_estimate(task.id, paid.id, %{hours: "2.5"})
      {:ok, _} = EstimationEngine.upsert_task_estimate(task.id, free.id, %{hours: "4"})

      totals = EstimationEngine.base_totals([full.id, empty.id])

      assert Decimal.equal?(totals[full.id].hours, "6.5")
      assert Decimal.equal?(totals[full.id].cost, "250")
      assert Decimal.equal?(totals[empty.id].hours, 0)
      assert Decimal.equal?(totals[empty.id].cost, 0)
      assert EstimationEngine.base_totals([]) == %{}
    end

    test "excludes soft-deleted estimations and other organizations; loads project, customer and currency",
         %{org: org, a: a} do
      %{user: other_owner} = user_with_organization_fixture()
      _foreign = estimation_fixture(project_fixture(nil, other_owner), %{name: "Foreign"})
      {:ok, _} = EstimationEngine.soft_delete_estimation(a)

      [first | _] = listed = Estimations.list_estimations_for_org(org.id)
      assert Enum.map(listed, & &1.name) == ["C", "B"]
      assert first.project.customer.id
      refute match?(%Ecto.Association.NotLoaded{}, first.currency)

      assert EstimationEngine.count_estimations_for_org(org.id) == 2
    end

    test "under row-level security a plain member only sees estimations of projects they collaborate on",
         %{org: org, a: a} do
      member = user_fixture()
      _ = membership_fixture(member, org, "member")

      assume_request_context(org, member)

      # not a collaborator of the project holding A, B, C
      assert Estimations.list_estimations_for_org(org.id) == []
      assert EstimationEngine.count_estimations_for_org(org.id) == 0

      refute a.id in Enum.map(
               Estimations.list_estimations_for_org(org.id, order_by: :inserted_at),
               & &1.id
             )
    end
  end

  describe "list_estimations/2" do
    test "last updated first, scoped to project and organization, roles preloaded",
         %{org: org, project: project} do
      old = estimation_fixture(project, %{name: "Old"})
      set_times(old, updated_at: ~N[2026-01-01 00:00:00])
      _new = estimation_fixture(project, %{name: "New"})
      _other = estimation_fixture(project_fixture(), %{name: "Elsewhere"})

      list = EstimationEngine.list_estimations(project.id, org.id)
      assert Enum.map(list, & &1.name) == ["New", "Old"]
      assert Enum.all?(list, &(length(&1.roles) == 8))
      assert EstimationEngine.list_estimations(project.id, Ecto.UUID.generate()) == []
    end
  end

  describe "create_estimation/1 and create_estimation_with_roles/2" do
    test "an estimation without a name creates nothing, not even roles", %{project: project} do
      before = Repo.aggregate(EstimationRole, :count)

      assert {:error, changeset} =
               EstimationEngine.create_estimation(%{"project_id" => project.id})

      assert %{name: ["can't be blank"]} = errors_on(changeset)
      assert Repo.aggregate(EstimationRole, :count) == before
      assert Repo.aggregate(Estimation, :count) == 0
    end

    test "the first estimation of a project is current, the next ones are not",
         %{project: project} do
      first = estimation_fixture(project)
      second = estimation_fixture(project)

      assert first.is_current
      refute second.is_current
    end

    test "with_roles copies the chosen project roles, linked, in position/name order",
         %{org: org, project: project} do
      [r1, r2, r3 | _] = Portfolio.list_project_roles(project.id)
      # pass the ids in a different order: result follows the project's own order
      {:ok, estimation} =
        EstimationEngine.create_estimation_with_roles(
          %{"name" => "Chosen", "project_id" => project.id},
          [r3.id, r1.id]
        )

      loaded = EstimationEngine.get_estimation!(estimation.id, org.id)

      assert Enum.map(loaded.roles, &{&1.name, &1.position, &1.project_role_id}) == [
               {r1.name, 0, r1.id},
               {r3.name, 1, r3.id}
             ]

      refute Enum.any?(loaded.roles, &(&1.project_role_id == r2.id))

      assert Decimal.equal?(hd(loaded.roles).hourly_rate, r1.hourly_rate)
      assert Decimal.equal?(hd(loaded.roles).pm_overhead, r1.pm_overhead)
    end

    test "an unknown project is a changeset error on project_id, even with a valid currency",
         %{org: org} do
      usd = Currencies.get_currency_by_code(org.id, "USD")

      assert {:error, changeset} =
               EstimationEngine.create_estimation(%{
                 "name" => "Orphan",
                 "project_id" => Ecto.UUID.generate(),
                 "currency_id" => usd.id
               })

      assert %{project_id: [_]} = errors_on(changeset)
      assert Repo.aggregate(Estimation, :count) == 0
    end

    test "with_roles and an invalid estimation rolls back", %{project: project} do
      [r1 | _] = Portfolio.list_project_roles(project.id)

      assert {:error, _} =
               EstimationEngine.create_estimation_with_roles(
                 %{"name" => "", "project_id" => project.id},
                 [r1.id]
               )

      assert Repo.aggregate(Estimation, :count) == 0
    end
  end

  describe "update_estimation/2" do
    test "updates and re-indexes under the new name", %{org: org, project: project} do
      estimation = estimation_fixture(project, %{name: "Before"})
      assert Search.search(org_owner_scope(org), "Gnuhood") == []

      assert {:ok, updated} =
               EstimationEngine.update_estimation(estimation, %{"name" => "Gnuhood plan"})

      assert updated.name == "Gnuhood plan"
      assert [%{type: "estimation", id: id}] = Search.search(org_owner_scope(org), "Gnuhood")
      assert id == estimation.id
    end

    test "invalid input returns the changeset and keeps the old name", %{project: project} do
      estimation = estimation_fixture(project, %{name: "Keep"})

      assert {:error, changeset} = EstimationEngine.update_estimation(estimation, %{"name" => ""})
      assert %{name: [_]} = errors_on(changeset)
      assert Repo.get!(Estimation, estimation.id).name == "Keep"
    end

    test "a currency of another organization is refused", %{project: project} do
      estimation = estimation_fixture(project)
      %{organization: other_org} = user_with_organization_fixture()
      foreign = Currencies.get_currency_by_code(other_org.id, "USD")

      assert {:error, changeset} =
               EstimationEngine.update_estimation(estimation, %{"currency_id" => foreign.id})

      assert %{currency_id: [_]} = errors_on(changeset)
    end

    test "change_estimation/2 only builds a changeset", %{project: project} do
      estimation = estimation_fixture(project, %{name: "Same"})
      changeset = EstimationEngine.change_estimation(estimation, %{"name" => ""})

      refute changeset.valid?
      assert Repo.get!(Estimation, estimation.id).name == "Same"
    end
  end

  describe "trash: soft delete, restore, purge" do
    test "soft delete hides it, clears current and drops it from search and listings",
         %{org: org, project: project} do
      estimation = estimation_fixture(project, %{name: "Okapiform"})
      assert [_] = Search.search(org_owner_scope(org), "Okapiform")
      assert estimation.is_current

      assert {:ok, deleted} = EstimationEngine.soft_delete_estimation(estimation)
      assert deleted.deleted_at
      refute deleted.is_current

      assert Search.search(org_owner_scope(org), "Okapiform") == []
      assert EstimationEngine.list_estimations(project.id, org.id) == []

      assert_raise Ecto.NoResultsError, fn ->
        EstimationEngine.get_estimation!(estimation.id, org.id)
      end

      assert EstimationEngine.get_estimation_project_id(estimation.id, org.id) == nil
    end

    test "deleted estimations are listed newest-deleted first, per project and per organization",
         %{org: org, owner: owner, project: project} do
      older = estimation_fixture(project, %{name: "Older"})
      newer = estimation_fixture(project, %{name: "Newer"})
      kept = estimation_fixture(project, %{name: "Kept"})

      other_project = project_fixture(nil, owner)
      other_deleted = estimation_fixture(other_project, %{name: "Other"})

      for e <- [older, newer, other_deleted], do: EstimationEngine.soft_delete_estimation(e)
      set_times(older, deleted_at: ~U[2026-01-01 00:00:00Z])
      set_times(newer, deleted_at: ~U[2026-02-01 00:00:00Z])
      set_times(other_deleted, deleted_at: ~U[2026-03-01 00:00:00Z])

      assert EstimationEngine.list_deleted_estimations(project.id) |> Enum.map(& &1.name) == [
               "Newer",
               "Older"
             ]

      assert EstimationEngine.list_deleted_estimations_for_org(org.id) |> Enum.map(& &1.name) ==
               ["Other", "Newer", "Older"]

      [first, _] = EstimationEngine.list_deleted_estimations_for_org(org.id, 2)
      assert first.project.customer.id

      assert EstimationEngine.count_deleted_estimations_for_org(org.id) == 3
      refute kept.id in Enum.map(EstimationEngine.list_deleted_estimations(project.id), & &1.id)
    end

    test "restore brings it back, indexed, and makes it current when the project has none",
         %{org: org, project: project} do
      estimation = estimation_fixture(project, %{name: "Axolotline"})
      {:ok, deleted} = EstimationEngine.soft_delete_estimation(estimation)

      assert {:ok, restored} = EstimationEngine.restore_estimation(deleted)
      assert restored.deleted_at == nil
      assert Repo.get!(Estimation, estimation.id).is_current
      assert [%{id: id}] = Search.search(org_owner_scope(org), "Axolotline")
      assert id == estimation.id
    end

    test "restore leaves the current estimation alone when another one is current", %{
      project: project
    } do
      first = estimation_fixture(project, %{name: "First"})
      second = estimation_fixture(project, %{name: "Second"})
      {:ok, deleted} = EstimationEngine.soft_delete_estimation(second)

      assert {:ok, _} = EstimationEngine.restore_estimation(deleted)

      assert Repo.get!(Estimation, first.id).is_current
      refute Repo.get!(Estimation, second.id).is_current
    end

    test "restoring or purging an estimation that is not in the trash is refused", %{
      project: project
    } do
      estimation = estimation_fixture(project)

      assert EstimationEngine.restore_estimation(estimation) == {:error, :not_deleted}
      assert EstimationEngine.hard_delete_estimation(estimation) == {:error, :not_deleted}
      assert Repo.get(Estimation, estimation.id)
    end

    test "purging twice, or restoring then purging, answers :not_found for the stale struct", %{
      project: project
    } do
      {:ok, deleted} = EstimationEngine.soft_delete_estimation(estimation_fixture(project))

      assert {:ok, _} = EstimationEngine.hard_delete_estimation(deleted)
      assert EstimationEngine.hard_delete_estimation(deleted) == {:error, :not_found}
      assert EstimationEngine.restore_estimation(deleted) == {:error, :not_found}

      {:ok, deleted2} = EstimationEngine.soft_delete_estimation(estimation_fixture(project))
      assert {:ok, _} = EstimationEngine.restore_estimation(deleted2)
      assert EstimationEngine.hard_delete_estimation(deleted2) == {:error, :not_found}
      assert EstimationEngine.restore_estimation(deleted2) == {:error, :not_found}
      assert Repo.get!(Estimation, deleted2.id).deleted_at == nil
    end

    test "purge removes the estimation with everything under it and from search; a sibling stays intact",
         %{org: org, project: project} do
      estimation = estimation_fixture(project, %{name: "Tapirine"})
      sibling = estimation_fixture(project, %{name: "Sibling"})

      build = fn est ->
        epic = epic_fixture(est)
        task = task_fixture(epic)
        role = Repo.one!(from(r in EstimationRole, where: r.estimation_id == ^est.id, limit: 1))

        {:ok, _} =
          EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: Decimal.new(2)})

        {epic, task}
      end

      {epic, task} = build.(estimation)
      {sibling_epic, sibling_task} = build.(sibling)

      scoped = fn est_id ->
        %{
          roles:
            Repo.aggregate(from(r in EstimationRole, where: r.estimation_id == ^est_id), :count),
          epics: Repo.aggregate(from(e in Epic, where: e.estimation_id == ^est_id), :count),
          tasks:
            Repo.aggregate(
              from(t in Estimate.EstimationEngine.Task,
                join: e in Epic,
                on: e.id == t.epic_id,
                where: e.estimation_id == ^est_id
              ),
              :count
            ),
          estimates:
            Repo.aggregate(
              from(te in Estimate.EstimationEngine.TaskEstimate,
                join: t in Estimate.EstimationEngine.Task,
                on: t.id == te.task_id,
                join: e in Epic,
                on: e.id == t.epic_id,
                where: e.estimation_id == ^est_id
              ),
              :count
            )
        }
      end

      sibling_before = scoped.(sibling.id)
      assert %{roles: 8, epics: 1, tasks: 1, estimates: 1} = scoped.(estimation.id)
      assert sibling_before == %{roles: 8, epics: 1, tasks: 1, estimates: 1}

      {:ok, deleted} = EstimationEngine.soft_delete_estimation(estimation)
      assert {:ok, %Estimation{}} = EstimationEngine.hard_delete_estimation(deleted)

      refute Repo.get(Estimation, estimation.id)
      refute Repo.get(Epic, epic.id)
      refute Repo.get(Estimate.EstimationEngine.Task, task.id)
      assert scoped.(estimation.id) == %{roles: 0, epics: 0, tasks: 0, estimates: 0}
      assert Search.search(org_owner_scope(org), "Tapirine") == []
      assert EstimationEngine.list_deleted_estimations(project.id) == []

      # the sibling is untouched
      assert scoped.(sibling.id) == sibling_before
      assert Repo.get(Epic, sibling_epic.id)
      assert Repo.get(Estimate.EstimationEngine.Task, sibling_task.id)
      assert Repo.get!(Estimation, sibling.id).deleted_at == nil
    end

    test "trash is isolated per organization: lists, counts, restore and purge never cross",
         %{org: org_a, owner: owner_a, project: project_a} do
      %{user: owner_b, organization: org_b} = user_with_organization_fixture()
      project_b = project_fixture(nil, owner_b)

      trash = fn project, name ->
        {:ok, deleted} =
          EstimationEngine.soft_delete_estimation(estimation_fixture(project, %{name: name}))

        deleted
      end

      a = trash.(project_a, "TrashA")
      b = trash.(project_b, "TrashB")
      _ = owner_a

      assert EstimationEngine.list_deleted_estimations_for_org(org_a.id) |> Enum.map(& &1.id) == [
               a.id
             ]

      assert EstimationEngine.list_deleted_estimations_for_org(org_b.id) |> Enum.map(& &1.id) == [
               b.id
             ]

      assert EstimationEngine.count_deleted_estimations_for_org(org_a.id) == 1
      assert EstimationEngine.count_deleted_estimations_for_org(org_b.id) == 1

      assert EstimationEngine.list_deleted_estimations(project_a.id) |> Enum.map(& &1.id) == [
               a.id
             ]

      assert EstimationEngine.list_deleted_estimations(project_b.id) |> Enum.map(& &1.id) == [
               b.id
             ]

      # restore and purge in org A leave org B's trash alone
      {:ok, _} = EstimationEngine.restore_estimation(a)
      a2 = trash.(project_a, "TrashA2")
      {:ok, _} = EstimationEngine.hard_delete_estimation(a2)

      assert Repo.get!(Estimation, b.id).deleted_at

      assert EstimationEngine.list_deleted_estimations_for_org(org_b.id) |> Enum.map(& &1.id) == [
               b.id
             ]

      assert EstimationEngine.count_deleted_estimations_for_org(org_a.id) == 0

      # and the other way round
      {:ok, _} = EstimationEngine.hard_delete_estimation(b)
      refute Repo.get(Estimation, b.id)
      assert Repo.get!(Estimation, a.id).deleted_at == nil
    end
  end

  describe "reindex_estimation_async/1" do
    test "indexes the estimation's tasks; ignores a deleted or unknown estimation", %{
      org: org,
      project: project
    } do
      estimation = estimation_fixture(project, %{name: "Search me"})
      epic = epic_fixture(estimation)
      Repo.delete_all(Estimate.Search.SearchIndex)

      {:ok, _} = EstimationEngine.create_task(%{"name" => "Manatee", "epic_id" => epic.id})
      assert [%{type: "estimation"}] = Search.search(org_owner_scope(org), "Manatee")

      Repo.delete_all(Estimate.Search.SearchIndex)
      {:ok, _} = EstimationEngine.soft_delete_estimation(estimation)
      EstimationEngine.reindex_estimation_async(estimation.id)
      EstimationEngine.reindex_estimation_async(Ecto.UUID.generate())
      assert Repo.aggregate(Estimate.Search.SearchIndex, :count) == 0
    end
  end

  describe "default arguments of the Estimations module" do
    test "list_estimations_for_org/1 returns the 5 last updated",
         %{org: org, project: project} do
      for i <- 1..7 do
        e = estimation_fixture(project, %{name: "E#{i}"})
        set_times(e, updated_at: ~N[2026-01-01 00:00:00] |> NaiveDateTime.add(i, :day))
      end

      assert Estimations.list_estimations_for_org(org.id) |> Enum.map(& &1.name) ==
               ~w(E7 E6 E5 E4 E3)
    end

    test "list_deleted_estimations_for_org/1 returns at most 10; change_estimation/1 validates the estimation as is",
         %{org: org, project: project} do
      for i <- 1..12 do
        {:ok, _} =
          EstimationEngine.soft_delete_estimation(estimation_fixture(project, %{name: "D#{i}"}))
      end

      assert length(Estimations.list_deleted_estimations_for_org(org.id)) == 10
      assert EstimationEngine.count_deleted_estimations_for_org(org.id) == 12

      estimation = estimation_fixture(project)
      assert Estimations.change_estimation(estimation).valid?
      assert Estimations.change_estimation(%Estimation{}).errors[:name]
    end
  end
end
