defmodule Estimate.EstimationEngine.CopyTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{EstimationEngine, Portfolio, Search}
  alias Estimate.EstimationEngine.EstimationRole
  alias Estimate.Search.SearchIndex

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org, %{"key" => "CPY", "name" => "Copyfield Ltd"})
    project = project_fixture(customer, owner, %{"name" => "Source project"})

    {:ok, project_role} =
      Portfolio.create_project_role(project.id, %{
        "name" => "Wizard",
        "abbreviation" => "WZ",
        "hourly_rate" => "90"
      })

    {:ok, estimation} =
      EstimationEngine.create_estimation_with_roles(
        %{
          "name" => "Source estimation",
          "project_id" => project.id,
          "organization_id" => org.id
        },
        [project_role.id]
      )

    epic = epic_fixture(estimation)

    for {priority, i} <- Enum.with_index(~w(must should could wont)) do
      task_fixture(epic, %{"name" => "Task #{priority}", "priority" => priority, "position" => i})
    end

    source = EstimationEngine.get_estimation!(estimation.id, org.id)

    %{
      org: org,
      owner: owner,
      customer: customer,
      project: project,
      project_role: project_role,
      source: source
    }
  end

  defp priorities(estimation) do
    estimation.epics
    |> Enum.flat_map(& &1.tasks)
    |> Map.new(&{&1.name, &1.priority})
  end

  describe "copy_estimation/4 keeps task priorities" do
    test "within the same project: all four priorities and the project-role link",
         %{org: org, project: project, project_role: project_role, source: source} do
      assert {:ok, copy} = EstimationEngine.copy_estimation(source, "Copy", project.id, org.id)

      assert priorities(copy) == %{
               "Task must" => "must",
               "Task should" => "should",
               "Task could" => "could",
               "Task wont" => "wont"
             }

      assert priorities(copy) == priorities(source)
      assert [%{project_role_id: linked}] = copy.roles
      assert linked == project_role.id
    end

    test "into another project: priorities kept, no link to the other project's role",
         %{org: org, owner: owner, customer: customer, source: source} do
      target = project_fixture(customer, owner, %{"name" => "Target project"})

      assert {:ok, copy} = EstimationEngine.copy_estimation(source, "Copy", target.id, org.id)

      assert copy.project_id == target.id
      assert priorities(copy) == priorities(source)
      assert [%{project_role_id: nil, abbreviation: "WZ"}] = copy.roles
    end
  end

  describe "copy_estimation/4 indexes the copy for search" do
    defp act_as(org, user) do
      Repo.assume_app_role()
      Repo.put_org_id(org.id)
      Repo.put_user_id(user.id)
    end

    defp found?(scope, query, id),
      do: Enum.any?(Search.search(scope, query), &(&1.type == "estimation" and &1.id == id))

    test "the copy is found by name by the copying collaborator and by an admin, not by an outsider",
         %{org: org, owner: owner, project: project, source: source} do
      editor = user_fixture()
      _ = membership_fixture(editor, org, "member")
      outsider = user_fixture()
      _ = membership_fixture(outsider, org, "member")

      {:ok, _} = Portfolio.add_collaborator(project.id, editor.id, "editor")

      act_as(org, editor)

      assert {:ok, copy} =
               EstimationEngine.copy_estimation(source, "Zorblatt copy", project.id, org.id)

      scope = fn user, role -> %{org_id: org.id, user_id: user.id, role: role} end

      assert found?(scope.(editor, "member"), "Zorblatt", copy.id)
      assert found?(scope.(owner, "owner"), "Zorblatt", copy.id)
      refute found?(scope.(outsider, "member"), "Zorblatt", copy.id)

      # the row carries the target project, so the RLS read policy applies to it
      project_id =
        Repo.without_rls(fn ->
          Repo.one(
            from(s in SearchIndex, where: s.searchable_id == ^copy.id, select: s.project_id)
          )
        end)

      assert project_id == project.id
    end
  end

  test "a failed copy leaves no role behind", %{org: org, project: project, source: source} do
    before = Repo.aggregate(EstimationRole, :count)
    assert {:error, _} = EstimationEngine.copy_estimation(source, "", project.id, org.id)
    assert Repo.aggregate(EstimationRole, :count) == before
  end
end
