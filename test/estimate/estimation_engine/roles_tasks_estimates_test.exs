defmodule Estimate.EstimationEngine.RolesTasksEstimatesTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{Accounts, EstimationEngine, Search}

  alias Estimate.EstimationEngine.{
    Epic,
    Estimates,
    Estimation,
    EstimationRole,
    Roles,
    Task,
    TaskEstimate
  }

  alias Estimate.Organizations.Currencies

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    estimation = estimation_fixture(project)
    epic = epic_fixture(estimation)
    %{org: org, owner: owner, project: project, estimation: estimation, epic: epic}
  end

  defp role_of(estimation, abbreviation),
    do: Repo.get_by!(EstimationRole, estimation_id: estimation.id, abbreviation: abbreviation)

  describe "roles" do
    test "create_role/1 with invalid attributes returns the changeset", %{estimation: estimation} do
      before = Repo.aggregate(EstimationRole, :count)

      assert {:error, changeset} =
               EstimationEngine.create_role(%{
                 "estimation_id" => estimation.id,
                 "name" => "X",
                 "abbreviation" => "TOOLONG"
               })

      assert %{abbreviation: [_]} = errors_on(changeset)
      assert Repo.aggregate(EstimationRole, :count) == before
    end

    test "update_role/2 changes the role; an invalid change is refused", %{estimation: estimation} do
      role = role_of(estimation, "BA")

      assert {:ok, updated} =
               EstimationEngine.update_role(role, %{"name" => "Analyst", "hourly_rate" => "111"})

      assert {updated.name, Decimal.to_integer(updated.hourly_rate)} == {"Analyst", 111}

      assert {:error, changeset} =
               EstimationEngine.update_role(updated, %{"pm_overhead" => "101"})

      assert %{pm_overhead: [_]} = errors_on(changeset)
      assert Decimal.to_integer(Repo.get!(EstimationRole, role.id).pm_overhead) == 15
    end

    test "delete_role/1 removes the role and its estimates", %{estimation: estimation, epic: epic} do
      role = role_of(estimation, "BA")
      task = task_fixture(epic)
      {:ok, _} = EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: Decimal.new(3)})

      assert {:ok, _} = EstimationEngine.delete_role(role)

      refute Repo.get(EstimationRole, role.id)
      assert Repo.aggregate(from(te in TaskEstimate, where: te.task_id == ^task.id), :count) == 0
    end

    test "reorder_roles/2 applies the given order; get_role!/2 is scoped to the organization",
         %{org: org, estimation: estimation} do
      roles = Repo.all(from(r in EstimationRole, where: r.estimation_id == ^estimation.id))
      reversed = roles |> Enum.sort_by(& &1.position, :desc) |> Enum.map(& &1.id)

      assert :ok = EstimationEngine.reorder_roles(estimation.id, reversed)

      loaded = EstimationEngine.get_estimation!(estimation.id, org.id)
      assert Enum.map(loaded.roles, & &1.id) == reversed

      %{organization: other_org} = user_with_organization_fixture()
      assert EstimationEngine.get_role!(hd(reversed), org.id).id == hd(reversed)

      assert_raise Ecto.NoResultsError, fn ->
        EstimationEngine.get_role!(hd(reversed), other_org.id)
      end
    end

    test "insert_roles_from_role_templates/3 prices templates in the given currency, 0 without a rate",
         %{org: org} do
      usd = Currencies.get_currency_by_code(org.id, "USD")
      eur = Currencies.get_currency_by_code(org.id, "EUR")
      templates = Accounts.list_role_templates(org.id) |> Enum.take(2)

      fresh = estimation_fixture()
      Repo.delete_all(from(r in EstimationRole, where: r.estimation_id == ^fresh.id))

      assert {:ok, [_, _]} = Roles.insert_roles_from_role_templates(fresh.id, templates, usd.id)

      roles =
        Repo.all(
          from(r in EstimationRole, where: r.estimation_id == ^fresh.id, order_by: r.position)
        )

      assert Enum.map(roles, &{&1.abbreviation, &1.position}) ==
               Enum.with_index(templates, fn t, i -> {t.abbreviation, i} end)

      assert Enum.map(roles, &Decimal.to_integer(&1.hourly_rate)) ==
               Enum.map(templates, fn t -> Decimal.to_integer(hd(t.rates).hourly_rate) end)

      assert Enum.map(roles, &Decimal.to_integer(&1.pm_overhead)) ==
               Enum.map(templates, &Decimal.to_integer(&1.pm_overhead))

      Repo.delete_all(from(r in EstimationRole, where: r.estimation_id == ^fresh.id))
      assert {:ok, [_, _]} = Roles.insert_roles_from_role_templates(fresh.id, templates, eur.id)

      assert Repo.all(
               from(r in EstimationRole,
                 where: r.estimation_id == ^fresh.id,
                 select: r.hourly_rate
               )
             )
             |> Enum.all?(&Decimal.equal?(&1, 0))
    end
  end

  describe "upsert_task_estimate/4" do
    setup %{epic: epic, estimation: estimation} do
      %{task: task_fixture(epic), role: role_of(estimation, "BA")}
    end

    test "creates a row, then updates the same row on the next call", %{task: task, role: role} do
      assert {:ok, created} =
               EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: Decimal.new(4)})

      assert Decimal.equal?(created.hours, 4)

      assert {:ok, updated} =
               EstimationEngine.upsert_task_estimate(task.id, role.id, %{
                 hours: Decimal.new("5.5")
               })

      assert updated.id == created.id
      assert Decimal.equal?(Repo.get!(TaskEstimate, created.id).hours, Decimal.new("5.5"))
      assert Repo.aggregate(from(te in TaskEstimate, where: te.task_id == ^task.id), :count) == 1
    end

    test "an invalid value is refused on create and on update and nothing changes",
         %{task: task, role: role} do
      assert {:error, changeset} =
               EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: Decimal.new(-1)})

      assert %{hours: [_]} = errors_on(changeset)
      assert Repo.aggregate(TaskEstimate, :count) == 0

      {:ok, created} =
        EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: Decimal.new(2)})

      assert {:error, update_changeset} =
               EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: Decimal.new(-1)})

      assert %{hours: [_]} = errors_on(update_changeset)
      assert Decimal.equal?(Repo.get!(TaskEstimate, created.id).hours, 2)
    end

    test "an explicit estimation id skips the lookup of the task's estimation",
         %{task: task, role: role, estimation: estimation} do
      assert {:ok, _} =
               EstimationEngine.upsert_task_estimate(
                 task.id,
                 role.id,
                 %{hours: Decimal.new(1)},
                 estimation.id
               )
    end
  end

  describe "tasks" do
    test "create_task/1 with an unknown priority is refused", %{epic: epic} do
      assert {:error, changeset} =
               EstimationEngine.create_task(%{
                 "name" => "T",
                 "epic_id" => epic.id,
                 "priority" => "later"
               })

      assert %{priority: [_]} = errors_on(changeset)
      assert Repo.aggregate(Task, :count) == 0
    end

    test "update_task/2: a renamed task is searchable under the new name, an invalid priority is refused",
         %{org: org, epic: epic} do
      task = task_fixture(epic, %{name: "Before"})

      assert {:ok, updated} =
               EstimationEngine.update_task(task, %{"name" => "Wombatics", "priority" => "could"})

      assert {updated.name, updated.priority} == {"Wombatics", "could"}
      assert [%{type: "estimation"}] = Search.search(org_owner_scope(org), "Wombatics")

      assert {:error, changeset} = EstimationEngine.update_task(updated, %{"priority" => "later"})
      assert %{priority: [_]} = errors_on(changeset)
      assert Repo.get!(Task, task.id).priority == "could"
    end

    test "update_task/2 without a name change does not touch the search index",
         %{org: org, epic: epic} do
      task = task_fixture(epic, %{name: "Stable"})
      assert [_] = Search.search(org_owner_scope(org), "Stable")
      Repo.delete_all(Estimate.Search.SearchIndex)

      assert {:ok, _} = EstimationEngine.update_task(task, %{"description" => "more detail"})
      assert Search.search(org_owner_scope(org), "Stable") == []
    end

    test "delete_task/1 removes the task and its words from the estimation's search entry",
         %{org: org, epic: epic} do
      task = task_fixture(epic, %{name: "Echidnaform"})
      {:ok, _} = EstimationEngine.update_task(task, %{"name" => "Echidnaform"})
      assert [_] = Search.search(org_owner_scope(org), "Echidnaform")

      assert {:ok, _} = EstimationEngine.delete_task(task)

      refute Repo.get(Task, task.id)
      assert Search.search(org_owner_scope(org), "Echidnaform") == []
    end

    test "get_task!/2 is scoped to the organization; reorder_tasks/2 applies the order",
         %{org: org, epic: epic} do
      %{organization: other_org} = user_with_organization_fixture()
      [a, b, c] = for n <- ~w(A B C), do: task_fixture(epic, %{name: n})

      assert EstimationEngine.get_task!(a.id, org.id).id == a.id
      assert_raise Ecto.NoResultsError, fn -> EstimationEngine.get_task!(a.id, other_org.id) end

      assert {:ok, [_, _, _]} = EstimationEngine.reorder_tasks(epic.id, [c.id, a.id, b.id])

      assert Repo.all(
               from(t in Task, where: t.epic_id == ^epic.id, order_by: t.position, select: t.name)
             ) ==
               ["C", "A", "B"]
    end
  end

  describe "epics" do
    test "an epic without an estimation is rejected by the changeset (no position lookup, no crash)" do
      assert {:error, changeset} = EstimationEngine.create_epic(%{"name" => "E"})

      assert %{estimation_id: ["can't be blank"]} = errors_on(changeset)
    end

    test "update_epic/2 refuses a blank name; delete_epic/1 removes its tasks", %{epic: epic} do
      task = task_fixture(epic)

      assert {:error, changeset} = EstimationEngine.update_epic(epic, %{"name" => ""})
      assert %{name: [_]} = errors_on(changeset)

      assert {:ok, _} = EstimationEngine.delete_epic(epic)
      refute Repo.get(Epic, epic.id)
      refute Repo.get(Task, task.id)
    end
  end

  describe "copy_estimation/4" do
    test "an invalid new name copies nothing", %{
      org: org,
      project: project,
      estimation: estimation
    } do
      before = {Repo.aggregate(Estimation, :count), Repo.aggregate(EstimationRole, :count)}

      assert {:error, changeset} =
               EstimationEngine.copy_estimation(estimation, "", project.id, org.id)

      assert %{name: ["can't be blank"]} = errors_on(changeset)

      assert {Repo.aggregate(Estimation, :count), Repo.aggregate(EstimationRole, :count)} ==
               before
    end

    test "copying into another project of the same organization",
         %{org: org, owner: owner, estimation: estimation} do
      target = project_fixture(nil, owner)

      assert {:ok, copy} = EstimationEngine.copy_estimation(estimation, "Copy", target.id, org.id)
      assert copy.project_id == target.id
      assert copy.name == "Copy"
      assert length(copy.roles) == 8
    end
  end

  describe "less common call shapes" do
    test "Estimates.upsert_task_estimate/3 works without an explicit estimation id", %{
      epic: epic,
      estimation: estimation
    } do
      task = task_fixture(epic)
      role = role_of(estimation, "BA")

      assert {:ok, estimate} =
               Estimates.upsert_task_estimate(task.id, role.id, %{
                 hours: Decimal.new(6)
               })

      assert Decimal.equal?(Repo.get!(TaskEstimate, estimate.id).hours, 6)
    end

    test "Task.priorities/0 is the MoSCoW list the changesets accept" do
      assert Task.priorities() == ~w(must should could wont)
    end

    test "copying an estimation whose stored role is outside the validated bounds fails as a whole",
         %{org: org, project: project, estimation: estimation, epic: epic} do
      task_fixture(epic)
      role = role_of(estimation, "BA")

      Repo.update_all(from(r in EstimationRole, where: r.id == ^role.id),
        set: [hourly_rate: Decimal.new("2000000000")]
      )

      before =
        {Repo.aggregate(Estimation, :count), Repo.aggregate(EstimationRole, :count),
         Repo.aggregate(Epic, :count), Repo.aggregate(Task, :count)}

      assert {:error, %Ecto.Changeset{} = changeset} =
               EstimationEngine.copy_estimation(estimation, "Copy", project.id, org.id)

      assert %{hourly_rate: [_]} = errors_on(changeset)

      assert {Repo.aggregate(Estimation, :count), Repo.aggregate(EstimationRole, :count),
              Repo.aggregate(Epic, :count), Repo.aggregate(Task, :count)} == before
    end
  end
end
