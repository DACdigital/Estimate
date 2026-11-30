defmodule Estimate.TemplatesContextTest do
  use Estimate.DataCase, async: true

  import Estimate.{
    AccountsFixtures,
    EstimationEngineFixtures,
    PortfolioFixtures,
    TemplatesFixtures
  }

  alias Estimate.{EstimationEngine, Templates}

  alias Estimate.Templates.{
    EstimationTemplate,
    EstimationTemplateEpic,
    EstimationTemplateTask
  }

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{owner: owner, org: org}
  end

  defp epic!(template, name, position),
    do:
      Repo.insert!(%EstimationTemplateEpic{
        name: name,
        position: position,
        estimation_template_id: template.id
      })

  defp task!(epic, name, position, priority \\ "must"),
    do:
      Repo.insert!(%EstimationTemplateTask{
        name: name,
        position: position,
        priority: priority,
        estimation_template_epic_id: epic.id
      })

  describe "templates" do
    test "create_estimation_template/2 stores it in the organization; a blank name is refused", %{
      org: org
    } do
      assert {:ok, template} =
               Templates.create_estimation_template(org.id, %{
                 "name" => "Web shop",
                 "description" => "d"
               })

      assert {template.organization_id, template.name, template.description} ==
               {org.id, "Web shop", "d"}

      assert {:error, changeset} = Templates.create_estimation_template(org.id, %{"name" => ""})
      assert %{name: [_]} = errors_on(changeset)
      assert Repo.aggregate(EstimationTemplate, :count) == 1
    end

    test "an organization id smuggled in the attributes is overridden", %{org: org} do
      %{organization: other} = user_with_organization_fixture()

      assert {:ok, template} =
               Templates.create_estimation_template(org.id, %{
                 "name" => "T",
                 "organization_id" => other.id
               })

      assert template.organization_id == org.id
    end

    test "update_estimation_template/2 and delete_estimation_template/1", %{org: org} do
      template = template_fixture(org, %{"name" => "Old"})
      epic = epic!(template, "E", 0)
      task = task!(epic, "T", 0)

      assert {:ok, updated} = Templates.update_estimation_template(template, %{"name" => "New"})
      assert updated.name == "New"

      assert {:error, changeset} = Templates.update_estimation_template(updated, %{"name" => ""})
      assert %{name: [_]} = errors_on(changeset)
      assert Repo.get!(EstimationTemplate, template.id).name == "New"

      assert {:ok, _} = Templates.delete_estimation_template(updated)
      refute Repo.get(EstimationTemplate, template.id)
      refute Repo.get(EstimationTemplateEpic, epic.id)
      refute Repo.get(EstimationTemplateTask, task.id)
    end

    test "list_estimation_templates/1: last updated first, scoped to the org, epics and tasks preloaded",
         %{org: org} do
      older = template_fixture(org, %{"name" => "Older"})
      newer = template_fixture(org, %{"name" => "Newer"})
      _foreign = template_fixture(nil, %{"name" => "Foreign"})
      epic = epic!(older, "E", 0)
      task!(epic, "T", 0)

      Repo.update_all(from(t in EstimationTemplate, where: t.id == ^older.id),
        set: [updated_at: ~N[2026-01-01 00:00:00]]
      )

      Repo.update_all(from(t in EstimationTemplate, where: t.id == ^newer.id),
        set: [updated_at: ~N[2026-02-01 00:00:00]]
      )

      assert [%{name: "Newer", epics: []}, %{name: "Older", epics: [%{tasks: [%{name: "T"}]}]}] =
               Templates.list_estimation_templates(org.id)
    end

    test "get_estimation_template!/2 orders epics and tasks by position; another org's id raises",
         %{org: org} do
      template = template_fixture(org)
      second = epic!(template, "Second", 1)
      first = epic!(template, "First", 0)
      task!(first, "b", 1)
      task!(first, "a", 0)
      %{organization: other} = user_with_organization_fixture()

      loaded = Templates.get_estimation_template!(template.id, org.id)
      assert Enum.map(loaded.epics, & &1.name) == ["First", "Second"]
      assert Enum.map(hd(loaded.epics).tasks, & &1.name) == ["a", "b"]
      assert hd(tl(loaded.epics)).id == second.id

      assert_raise Ecto.NoResultsError, fn ->
        Templates.get_estimation_template!(template.id, other.id)
      end
    end

    test "under row-level security a template is invisible to another organization", %{org: org} do
      template = template_fixture(org, %{"name" => "Mine"})
      %{user: stranger, organization: other} = user_with_organization_fixture()

      Repo.assume_app_role()
      Repo.put_org_id(other.id)
      Repo.put_user_id(stranger.id)

      assert Templates.list_estimation_templates(other.id) == []
      assert Templates.list_estimation_templates(org.id) == []

      assert_raise Ecto.NoResultsError, fn ->
        Templates.get_estimation_template!(template.id, org.id)
      end
    end
  end

  describe "template epics and tasks" do
    setup %{org: org} do
      template = template_fixture(org)
      %{template: template}
    end

    test "epic create / update / delete; a blank name is refused", %{template: template} do
      assert {:ok, epic} =
               Templates.create_template_epic(%{
                 "name" => "Front",
                 "description" => "ui",
                 "position" => 3,
                 "estimation_template_id" => template.id
               })

      assert {epic.name, epic.position} == {"Front", 3}

      assert {:ok, renamed} = Templates.update_template_epic(epic, %{"name" => "Back"})
      assert renamed.name == "Back"

      assert {:error, changeset} = Templates.update_template_epic(renamed, %{"name" => ""})
      assert %{name: [_]} = errors_on(changeset)

      assert {:error, changeset} = Templates.create_template_epic(%{"name" => "x"})
      assert %{estimation_template_id: ["can't be blank"]} = errors_on(changeset)

      assert {:ok, _} = Templates.delete_template_epic(renamed)
      refute Repo.get(EstimationTemplateEpic, epic.id)
    end

    test "task create / update / delete with priority validation", %{template: template} do
      epic = epic!(template, "E", 0)

      assert {:ok, task} =
               Templates.create_template_task(%{
                 "name" => "T",
                 "estimation_template_epic_id" => epic.id
               })

      assert {task.priority, task.position} == {"must", 0}

      assert {:ok, updated} =
               Templates.update_template_task(task, %{"priority" => "wont", "name" => "T2"})

      assert {updated.priority, updated.name} == {"wont", "T2"}

      assert {:error, changeset} =
               Templates.update_template_task(updated, %{"priority" => "later"})

      assert %{priority: [_]} = errors_on(changeset)
      assert Repo.get!(EstimationTemplateTask, task.id).priority == "wont"

      assert {:error, changeset} =
               Templates.create_template_task(%{
                 "name" => "",
                 "estimation_template_epic_id" => epic.id
               })

      assert %{name: [_]} = errors_on(changeset)

      assert {:ok, _} = Templates.delete_template_task(updated)
      refute Repo.get(EstimationTemplateTask, task.id)
    end

    test "priorities/0 lists the MoSCoW values" do
      assert EstimationTemplateTask.priorities() == ~w(must should could wont)
    end
  end

  describe "create_template_from_json/3" do
    @parsed %{
      estimation: "From JSON",
      description: "json description",
      currency: nil,
      epics: [
        %{
          name: "Front",
          description: "ui",
          tasks: [
            %{name: "Login", description: "form", priority: "should"},
            %{name: "Cart", description: nil, priority: "wont"}
          ]
        },
        %{
          name: "Back",
          description: nil,
          tasks: [%{name: "API", description: nil, priority: "must"}]
        }
      ]
    }

    test "stores epics and tasks in document order with their priorities", %{org: org} do
      assert {:ok, template} = Templates.create_template_from_json(org.id, %{}, @parsed)
      assert {template.name, template.description} == {"From JSON", "json description"}

      loaded = Templates.get_estimation_template!(template.id, org.id)

      assert Enum.map(loaded.epics, &{&1.name, &1.description, &1.position}) ==
               [{"Front", "ui", 0}, {"Back", nil, 1}]

      assert Enum.map(loaded.epics, fn e ->
               Enum.map(e.tasks, &{&1.name, &1.description, &1.position, &1.priority})
             end) ==
               [
                 [{"Login", "form", 0, "should"}, {"Cart", nil, 1, "wont"}],
                 [{"API", nil, 0, "must"}]
               ]
    end

    test "name and description: form attrs win over the document, then a default name", %{
      org: org
    } do
      assert {:ok, named} =
               Templates.create_template_from_json(
                 org.id,
                 %{"name" => "Typed", "description" => "typed d"},
                 @parsed
               )

      assert {named.name, named.description} == {"Typed", "typed d"}

      anonymous = %{@parsed | estimation: nil, description: nil}
      assert {:ok, fallback} = Templates.create_template_from_json(org.id, %{}, anonymous)
      assert {fallback.name, fallback.description} == {"Imported Template", nil}
    end

    test "a task that cannot be saved leaves no template, epics or tasks behind", %{org: org} do
      broken =
        put_in(@parsed, [:epics, Access.at(1), :tasks], [
          %{name: "ok", description: nil, priority: "must"},
          %{name: "", description: nil, priority: "must"}
        ])

      before =
        {Repo.aggregate(EstimationTemplate, :count),
         Repo.aggregate(EstimationTemplateEpic, :count),
         Repo.aggregate(EstimationTemplateTask, :count)}

      assert {:error, %Ecto.Changeset{} = changeset} =
               Templates.create_template_from_json(org.id, %{}, broken)

      assert %{name: [_]} = errors_on(changeset)

      assert {Repo.aggregate(EstimationTemplate, :count),
              Repo.aggregate(EstimationTemplateEpic, :count),
              Repo.aggregate(EstimationTemplateTask, :count)} == before
    end

    test "a blank template name fails before anything is stored", %{org: org} do
      assert {:error, changeset} =
               Templates.create_template_from_json(org.id, %{"name" => ""}, @parsed)

      assert %{name: [_]} = errors_on(changeset)
      assert Repo.aggregate(EstimationTemplateEpic, :count) == 0
    end
  end

  describe "create_from_estimation/3" do
    test "turns an estimation's epics and tasks into a template, keeping priorities and order", %{
      org: org,
      owner: owner
    } do
      estimation = estimation_fixture(project_fixture(nil, owner), %{description: "plan"})
      front = epic_fixture(estimation, %{name: "Front", description: "ui"})
      back = epic_fixture(estimation, %{name: "Back"})
      task_fixture(front, %{name: "Login", description: "form", priority: "should"})
      task_fixture(front, %{name: "Cart", priority: "wont"})
      task_fixture(back, %{name: "API", priority: "could"})
      loaded = EstimationEngine.get_estimation!(estimation.id, org.id)

      assert {:ok, template} = Templates.create_from_estimation(org.id, "Saved", loaded)
      assert {template.name, template.description} == {"Saved", "plan"}

      copy = Templates.get_estimation_template!(template.id, org.id)

      assert Enum.map(copy.epics, &{&1.name, &1.description, &1.position}) == [
               {"Front", "ui", 0},
               {"Back", nil, 1}
             ]

      assert Enum.map(copy.epics, fn e ->
               Enum.map(e.tasks, &{&1.name, &1.description, &1.position, &1.priority})
             end) ==
               [
                 [{"Login", "form", 0, "should"}, {"Cart", nil, 1, "wont"}],
                 [{"API", nil, 0, "could"}]
               ]
    end

    test "a blank name stores nothing", %{org: org, owner: owner} do
      estimation = estimation_fixture(project_fixture(nil, owner))
      epic = epic_fixture(estimation)
      task_fixture(epic)
      loaded = EstimationEngine.get_estimation!(estimation.id, org.id)

      assert {:error, changeset} = Templates.create_from_estimation(org.id, "", loaded)
      assert %{name: [_]} = errors_on(changeset)
      assert Repo.aggregate(EstimationTemplate, :count) == 0
      assert Repo.aggregate(EstimationTemplateEpic, :count) == 0
    end
  end

  describe "template task name limit" do
    test "255 characters are stored, 256 are a field error (the column is varchar(255))",
         %{org: org} do
      template = template_fixture(org)
      epic = epic!(template, "E", 0)
      attrs = fn name -> %{"name" => name, "estimation_template_epic_id" => epic.id} end

      assert {:ok, task} = Templates.create_template_task(attrs.(String.duplicate("ż", 255)))
      assert String.length(Repo.get!(EstimationTemplateTask, task.id).name) == 255

      assert {:error, changeset} =
               Templates.create_template_task(attrs.(String.duplicate("ż", 256)))

      assert %{name: [_]} = errors_on(changeset)

      assert {:error, changeset} =
               Templates.update_template_task(task, %{"name" => String.duplicate("n", 256)})

      assert %{name: [_]} = errors_on(changeset)
      assert String.length(Repo.get!(EstimationTemplateTask, task.id).name) == 255
    end
  end
end
