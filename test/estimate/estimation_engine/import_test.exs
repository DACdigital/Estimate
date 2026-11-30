defmodule Estimate.EstimationEngine.ImportTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, PortfolioFixtures}

  alias Estimate.{EstimationEngine, Search, Templates}
  alias Estimate.EstimationEngine.{Epic, Estimation, EstimationRole, JsonImport, Task}
  alias Estimate.Search.SearchIndex

  @json """
  {
    "estimation": "Shop",
    "description": "Web shop",
    "epics": [
      {"name": "Front", "description": "UI work", "tasks": [
        {"name": "Login Zebrafish", "description": "form", "priority": "should"},
        {"name": "Cart", "priority": "wont"},
        {"name": "Checkout"}
      ]},
      {"name": "Back", "tasks": [
        {"name": "API", "priority": "could"},
        {"name": "Auth", "priority": "must"}
      ]}
    ]
  }
  """

  @roles [
    %{
      name: "Developer",
      abbreviation: "DEV",
      hourly_rate: Decimal.new(90),
      pm_overhead: Decimal.new(10),
      qa_overhead: nil,
      risk_buffer: Decimal.new(5)
    },
    %{
      name: "Tester",
      abbreviation: "QA",
      hourly_rate: nil,
      pm_overhead: nil,
      qa_overhead: nil,
      risk_buffer: nil
    }
  ]

  setup do
    %{user: user, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, user)
    {:ok, parsed} = JsonImport.parse_and_validate(@json)

    attrs = %{
      "name" => "Imported",
      "project_id" => project.id,
      "organization_id" => org.id
    }

    %{org: org, project: project, parsed: parsed, attrs: attrs}
  end

  defp counts do
    %{
      estimations: Repo.aggregate(Estimation, :count),
      roles: Repo.aggregate(EstimationRole, :count),
      epics: Repo.aggregate(Epic, :count),
      tasks: Repo.aggregate(Task, :count),
      search: Repo.aggregate(SearchIndex, :count)
    }
  end

  describe "create_estimation_from_json/3" do
    test "persists the exact tree: positions, priorities, descriptions, roles",
         %{org: org, parsed: parsed, attrs: attrs} do
      assert {:ok, estimation} =
               EstimationEngine.create_estimation_from_json(attrs, parsed, @roles)

      loaded = EstimationEngine.get_estimation!(estimation.id, org.id)
      assert loaded.name == "Imported"

      assert Enum.map(loaded.epics, &{&1.name, &1.description, &1.position}) == [
               {"Front", "UI work", 0},
               {"Back", nil, 1}
             ]

      [front, back] = loaded.epics

      assert Enum.map(front.tasks, &{&1.name, &1.description, &1.position, &1.priority}) == [
               {"Login Zebrafish", "form", 0, "should"},
               {"Cart", nil, 1, "wont"},
               # a task without a priority in the document is a "must"
               {"Checkout", nil, 2, "must"}
             ]

      assert Enum.map(back.tasks, &{&1.name, &1.position, &1.priority}) == [
               {"API", 0, "could"},
               {"Auth", 1, "must"}
             ]

      # no estimates are created by an import
      assert Enum.all?(Enum.flat_map(loaded.epics, & &1.tasks), &(&1.estimates == []))

      # roles come from role_attrs, by position; nil numbers become 0
      assert [dev, qa] = loaded.roles
      assert {dev.name, dev.abbreviation, dev.position} == {"Developer", "DEV", 0}
      assert Decimal.equal?(dev.hourly_rate, 90)
      assert Decimal.equal?(dev.pm_overhead, 10)
      assert Decimal.equal?(dev.qa_overhead, 0)
      assert Decimal.equal?(dev.risk_buffer, 5)
      assert {qa.abbreviation, qa.position} == {"QA", 1}
      assert Decimal.equal?(qa.hourly_rate, 0)
    end

    test "the first estimation of a project becomes current, a second does not",
         %{parsed: parsed, attrs: attrs} do
      # project_fixture creates no estimation
      assert {:ok, first} = EstimationEngine.create_estimation_from_json(attrs, parsed, @roles)
      assert first.is_current

      assert {:ok, second} =
               EstimationEngine.create_estimation_from_json(
                 Map.put(attrs, "name", "Second"),
                 parsed,
                 @roles
               )

      refute second.is_current
    end

    test "the imported tasks are searchable", %{org: org, parsed: parsed, attrs: attrs} do
      assert {:ok, estimation} =
               EstimationEngine.create_estimation_from_json(attrs, parsed, @roles)

      assert [%{type: "estimation", id: id}] = Search.search(org_owner_scope(org), "Zebrafish")
      assert id == estimation.id
    end

    test "a task that cannot be saved rolls back everything, including earlier epics and roles",
         %{parsed: parsed, attrs: attrs} do
      # bypass JsonImport: second epic's second task has no name
      broken =
        update_in(parsed, [:epics, Access.at(1), :tasks], fn tasks ->
          tasks ++ [%{name: "", description: nil, priority: "must"}]
        end)

      before = counts()

      assert {:error, %Ecto.Changeset{} = changeset} =
               EstimationEngine.create_estimation_from_json(attrs, broken, @roles)

      assert %{name: [_]} = errors_on(changeset)
      assert counts() == before
    end

    test "an epic that cannot be saved rolls back the estimation and its roles",
         %{parsed: parsed, attrs: attrs} do
      broken = put_in(parsed, [:epics, Access.at(0), :name], "")
      before = counts()

      assert {:error, %Ecto.Changeset{} = changeset} =
               EstimationEngine.create_estimation_from_json(attrs, broken, @roles)

      assert %{name: [_]} = errors_on(changeset)
      assert counts() == before
    end

    test "an invalid estimation (no name) fails before any role or epic is inserted",
         %{parsed: parsed, attrs: attrs} do
      before = counts()

      assert {:error, changeset} =
               EstimationEngine.create_estimation_from_json(
                 Map.delete(attrs, "name"),
                 parsed,
                 @roles
               )

      assert %{name: ["can't be blank"]} = errors_on(changeset)
      assert counts() == before
    end

    test "an invalid role rolls back the estimation", %{parsed: parsed, attrs: attrs} do
      bad_roles = [%{hd(@roles) | abbreviation: "TOOLONG"}]
      before = counts()

      assert {:error, changeset} =
               EstimationEngine.create_estimation_from_json(attrs, parsed, bad_roles)

      assert %{abbreviation: [_]} = errors_on(changeset)
      assert counts() == before
    end
  end

  describe "what JsonImport validates is what can be saved" do
    # One boundary per test: the document is accepted by JsonImport exactly when
    # create_estimation_from_json/3 can persist it (names count characters).
    defp import_doc(epic_name, task_name, ctx) do
      json =
        Jason.encode!(%{"epics" => [%{"name" => epic_name, "tasks" => [%{"name" => task_name}]}]})

      with {:ok, parsed} <- JsonImport.parse_and_validate(json) do
        EstimationEngine.create_estimation_from_json(ctx.attrs, parsed, @roles)
      end
    end

    for {label, char, len} <- [{"ASCII", "n", 200}, {"multi-byte", "ż", 200}] do
      test "an epic name of #{len} #{label} characters validates and saves", ctx do
        name = String.duplicate(unquote(char), unquote(len))
        assert {:ok, estimation} = import_doc(name, "T", ctx)

        assert [%{name: ^name}] =
                 Repo.all(from(e in Epic, where: e.estimation_id == ^estimation.id))
      end

      test "an epic name of #{len + 1} #{label} characters is refused by validation, not at save",
           ctx do
        before = counts()

        assert {:error, "Epic #1 name exceeds 200 characters"} =
                 import_doc(String.duplicate(unquote(char), unquote(len) + 1), "T", ctx)

        assert counts() == before
      end
    end

    for {label, char} <- [{"ASCII", "n"}, {"multi-byte", "ż"}] do
      test "a task name of 255 #{label} characters validates and saves", ctx do
        name = String.duplicate(unquote(char), 255)
        assert {:ok, estimation} = import_doc("E", name, ctx)

        assert [%{name: ^name}] =
                 Repo.all(
                   from(t in Task,
                     join: e in Epic,
                     on: t.epic_id == e.id,
                     where: e.estimation_id == ^estimation.id
                   )
                 )
      end

      test "a task name of 256 #{label} characters is refused by validation, not at save", ctx do
        before = counts()

        assert {:error, "Epic #1, task #1 name exceeds 255 characters"} =
                 import_doc("E", String.duplicate(unquote(char), 256), ctx)

        assert counts() == before
      end
    end

    test "a non-string epic name or description is refused by validation, not at save", ctx do
      before = counts()

      for epic <- [
            %{"name" => 123, "tasks" => [%{"name" => "T"}]},
            %{"name" => "E", "description" => 5, "tasks" => [%{"name" => "T"}]},
            %{"name" => "E", "tasks" => [%{"name" => "T", "description" => ["x"]}]}
          ] do
        assert {:error, message} =
                 JsonImport.parse_and_validate(Jason.encode!(%{"epics" => [epic]}))

        assert message =~ ~s(must be a string)
      end

      assert ctx.attrs["project_id"]
      assert counts() == before
    end
  end

  describe "create_estimation_from_templates/2" do
    test "creates the estimation with only the given roles", %{org: org, attrs: attrs} do
      assert {:ok, estimation} = EstimationEngine.create_estimation_from_templates(attrs, @roles)

      loaded = EstimationEngine.get_estimation!(estimation.id, org.id)
      assert Enum.map(loaded.roles, & &1.abbreviation) == ["DEV", "QA"]
      assert loaded.epics == []
    end

    test "a failing role leaves nothing behind", %{attrs: attrs} do
      before = counts()
      bad = [%{hd(@roles) | name: nil}]

      assert {:error, changeset} = EstimationEngine.create_estimation_from_templates(attrs, bad)
      assert %{name: ["can't be blank"]} = errors_on(changeset)
      assert counts() == before
    end
  end

  describe "create_estimation_from_estimation_template/3" do
    setup %{org: org, parsed: parsed} do
      {:ok, template} = Templates.create_template_from_json(org.id, %{}, parsed)
      %{template: template}
    end

    test "copies the template's epics and tasks with their positions and priorities",
         %{org: org, attrs: attrs, template: template} do
      assert {:ok, estimation} =
               EstimationEngine.create_estimation_from_estimation_template(
                 attrs,
                 template.id,
                 @roles
               )

      loaded = EstimationEngine.get_estimation!(estimation.id, org.id)

      assert Enum.map(loaded.epics, &{&1.name, &1.description, &1.position}) == [
               {"Front", "UI work", 0},
               {"Back", nil, 1}
             ]

      assert loaded.epics
             |> Enum.map(fn e -> Enum.map(e.tasks, &{&1.name, &1.position, &1.priority}) end) == [
               [{"Login Zebrafish", 0, "should"}, {"Cart", 1, "wont"}, {"Checkout", 2, "must"}],
               [{"API", 0, "could"}, {"Auth", 1, "must"}]
             ]

      assert Enum.map(loaded.roles, & &1.abbreviation) == ["DEV", "QA"]
    end

    test "a template of another organization is not found and nothing is created",
         %{attrs: attrs} do
      %{organization: other_org} = user_with_organization_fixture()
      other_template = Estimate.TemplatesFixtures.template_fixture(other_org)
      before = counts()

      assert_raise Ecto.NoResultsError, fn ->
        EstimationEngine.create_estimation_from_estimation_template(
          attrs,
          other_template.id,
          @roles
        )
      end

      assert counts() == before
    end
  end
end
