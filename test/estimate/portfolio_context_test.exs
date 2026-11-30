defmodule Estimate.PortfolioContextTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{Accounts, EstimationEngine, Portfolio, Search}
  alias Estimate.EstimationEngine.EstimationRole
  alias Estimate.Organizations.Currencies
  alias Estimate.Portfolio.{Project, ProjectCollaborator, ProjectRole}

  defp assume_request_context(org, user) do
    Repo.assume_app_role()
    Repo.put_org_id(org.id)
    Repo.put_user_id(user.id)
  end

  defp ids(projects), do: projects |> Enum.map(& &1.id) |> Enum.sort()

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    alpha = customer_fixture(org, %{"name" => "Alpha"})
    beta = customer_fixture(org, %{"name" => "Beta"})

    p1 =
      project_fixture(alpha, owner, %{
        "name" => "P1",
        "short_description" => "s",
        "detailed_description" => "d"
      })

    p2 = project_fixture(beta, owner, %{"name" => "P2", "status" => "archived"})

    member = user_fixture()
    _ = membership_fixture(member, org, "member")
    {:ok, _} = Portfolio.add_collaborator(p1.id, member.id, "viewer")

    %{org: org, owner: owner, member: member, alpha: alpha, beta: beta, p1: p1, p2: p2}
  end

  describe "list_projects/2" do
    test "lists the organization's projects with customer and currency loaded; other orgs excluded",
         ctx do
      %{org: org, p1: p1, p2: p2} = ctx
      %{user: other_owner} = user_with_organization_fixture()
      _foreign = project_fixture(nil, other_owner)

      projects = Portfolio.list_projects(org.id)

      assert ids(projects) == ids([p1, p2])
      assert Enum.all?(projects, &is_struct(&1.customer, Estimate.CRM.Customer))
      refute Enum.any?(projects, &match?(%Ecto.Association.NotLoaded{}, &1.currency))
    end

    test "status filter", %{org: org, p1: p1, p2: p2} do
      assert ids(Portfolio.list_projects(org.id, status: "archived")) == [p2.id]
      assert ids(Portfolio.list_projects(org.id, status: "active")) == [p1.id]
      assert Portfolio.list_projects(org.id, status: "completed") == []
    end

    test "watchtower :missing_descriptions keeps projects missing either description; unknown value is ignored",
         ctx do
      %{org: org, owner: owner, alpha: alpha, p1: p1, p2: p2} = ctx
      only_short = project_fixture(alpha, owner, %{"name" => "S", "short_description" => "s"})

      blank_detail =
        project_fixture(alpha, owner, %{
          "name" => "B",
          "short_description" => "s",
          "detailed_description" => ""
        })

      missing = Portfolio.list_projects(org.id, watchtower: :missing_descriptions)
      assert ids(missing) == ids([p2, only_short, blank_detail])
      refute p1.id in Enum.map(missing, & &1.id)

      assert length(Portfolio.list_projects(org.id, watchtower: :something_else)) == 4
      assert Portfolio.count_projects_missing_descriptions(org.id) == 3
    end
  end

  describe "role-aware listing" do
    test "owners and admins see every project; a plain member only their collaborations", ctx do
      %{org: org, owner: owner, member: member, p1: p1, p2: p2} = ctx

      assert ids(Portfolio.list_projects(org.id, owner.id, "owner")) == ids([p1, p2])
      assert ids(Portfolio.list_projects(org.id, owner.id, "admin")) == ids([p1, p2])
      assert ids(Portfolio.list_projects(org.id, member.id, "member")) == [p1.id]
      assert ids(Portfolio.list_projects(org.id, member.id, "member", status: "archived")) == []

      assert ids(Portfolio.list_projects(org.id, owner.id, "admin", status: "archived")) ==
               [p2.id]
    end

    test "list_user_projects/3 honours status and watchtower", ctx do
      %{org: org, owner: owner, p1: p1, p2: p2} = ctx

      assert ids(Portfolio.list_user_projects(owner.id, org.id)) == ids([p1, p2])
      assert ids(Portfolio.list_user_projects(owner.id, org.id, status: "archived")) == [p2.id]

      assert ids(
               Portfolio.list_user_projects(owner.id, org.id, watchtower: :missing_descriptions)
             ) ==
               [p2.id]

      assert length(Portfolio.list_user_projects(owner.id, org.id, watchtower: :other)) == 2
    end

    test "list_customer_projects/4: admins see the customer's projects, members only collaborations",
         ctx do
      %{org: org, owner: owner, member: member, alpha: alpha, beta: beta, p1: p1, p2: p2} = ctx
      another_alpha = project_fixture(alpha, owner, %{"name" => "Another"})

      assert ids(Portfolio.list_customer_projects(alpha.id, org.id, owner.id, "owner")) ==
               ids([p1, another_alpha])

      assert ids(Portfolio.list_customer_projects(beta.id, org.id, owner.id, "admin")) == [p2.id]

      assert ids(Portfolio.list_customer_projects(alpha.id, org.id, member.id, "member")) == [
               p1.id
             ]

      assert Portfolio.list_customer_projects(beta.id, org.id, member.id, "member") == []
    end

    test "under row-level security a plain member never sees a project they do not collaborate on, even through the admin listing",
         ctx do
      %{org: org, member: member, p1: p1} = ctx

      assume_request_context(org, member)

      assert ids(Portfolio.list_projects(org.id)) == [p1.id]
      assert ids(Portfolio.list_projects(org.id, member.id, "owner")) == [p1.id]
      assert Portfolio.count_projects_missing_descriptions(org.id) == 0
    end

    test "under row-level security an org admin sees every project of the org, and only that org",
         ctx do
      %{org: org, p1: p1, p2: p2} = ctx
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")
      %{user: other_owner} = user_with_organization_fixture()
      _foreign = project_fixture(nil, other_owner)

      assume_request_context(org, admin)

      assert ids(Portfolio.list_projects(org.id, admin.id, "admin")) == ids([p1, p2])
      assert Portfolio.count_projects_missing_descriptions(org.id) == 1
    end
  end

  describe "fetching one project" do
    test "get_project!/2 preloads collaborators; another org's id raises", ctx do
      %{org: org, p1: p1} = ctx
      %{organization: other_org} = user_with_organization_fixture()

      project = Portfolio.get_project!(p1.id, org.id)
      assert project.customer.name == "Alpha"
      assert length(project.collaborators) == 2

      assert_raise Ecto.NoResultsError, fn -> Portfolio.get_project!(p1.id, other_org.id) end
    end

    test "get_project_with_roles!/2 and reload_project_with_roles/1 load the copied roles", ctx do
      %{org: org, p1: p1} = ctx

      with_roles = Portfolio.get_project_with_roles!(p1.id, org.id)
      assert length(with_roles.roles) == 8

      reloaded = Portfolio.reload_project_with_roles(p1)

      assert Enum.map(reloaded.roles, & &1.id) |> Enum.sort() ==
               Enum.map(with_roles.roles, & &1.id) |> Enum.sort()

      assert reloaded.customer.name == "Alpha"
    end

    test "get_project_for_user!/2 requires a collaboration", ctx do
      %{p1: p1, p2: p2, member: member} = ctx

      assert %Project{id: id, collaborators: [_, _]} =
               Portfolio.get_project_for_user!(p1.id, member.id)

      assert id == p1.id

      assert_raise Ecto.NoResultsError, fn ->
        Portfolio.get_project_for_user!(p2.id, member.id)
      end
    end
  end

  describe "create_project/4" do
    test "makes the creator an owner collaborator and copies the org's role templates at the project currency's rates",
         ctx do
      %{org: org, owner: owner, alpha: alpha} = ctx
      usd = Currencies.get_currency_by_code(org.id, "USD")

      {:ok, project} =
        Portfolio.create_project(
          %{"name" => "Priced", "currency_id" => usd.id},
          alpha.id,
          owner.id,
          org.id
        )

      assert %ProjectCollaborator{role: "owner"} =
               Portfolio.get_collaborator(project.id, owner.id)

      roles = Portfolio.list_project_roles(project.id)
      assert length(roles) == 8
      # default templates: BA 100 USD, pm 15 / qa 10 / risk 10; Mobile Developer 120, 20/15/15
      ba = Enum.find(roles, &(&1.abbreviation == "BA"))

      assert {Decimal.to_integer(ba.hourly_rate), Decimal.to_integer(ba.pm_overhead),
              Decimal.to_integer(ba.qa_overhead), Decimal.to_integer(ba.risk_buffer)} ==
               {100, 15, 10, 10}

      mo = Enum.find(roles, &(&1.abbreviation == "MO"))
      assert {Decimal.to_integer(mo.hourly_rate), Decimal.to_integer(mo.pm_overhead)} == {120, 20}
    end

    test "a currency without template rates prices the copied roles at 0", ctx do
      %{org: org, owner: owner, alpha: alpha} = ctx

      eur = Currencies.get_currency_by_code(org.id, "EUR")

      {:ok, project} =
        Portfolio.create_project(
          %{"name" => "Euro", "currency_id" => eur.id},
          alpha.id,
          owner.id,
          org.id
        )

      roles = Portfolio.list_project_roles(project.id)
      assert length(roles) == 8
      assert Enum.all?(roles, &Decimal.equal?(&1.hourly_rate, 0))
    end

    test "inherits the customer's default currency when none (or a blank one) is given", ctx do
      %{org: org, owner: owner} = ctx
      usd = Currencies.get_currency_by_code(org.id, "USD")
      customer = customer_fixture(org, %{"default_currency_id" => usd.id})

      {:ok, none} = Portfolio.create_project(%{"name" => "NoCur"}, customer.id, owner.id, org.id)
      assert none.currency_id == usd.id

      {:ok, blank} =
        Portfolio.create_project(
          %{"name" => "Blank", "currency_id" => ""},
          customer.id,
          owner.id,
          org.id
        )

      assert blank.currency_id == usd.id
    end

    test "an explicit currency is kept over the customer's default", ctx do
      %{org: org, owner: owner} = ctx
      usd = Currencies.get_currency_by_code(org.id, "USD")

      eur = Currencies.get_currency_by_code(org.id, "EUR")

      customer = customer_fixture(org, %{"default_currency_id" => usd.id})

      {:ok, project} =
        Portfolio.create_project(
          %{"name" => "Explicit", "currency_id" => eur.id},
          customer.id,
          owner.id,
          org.id
        )

      assert project.currency_id == eur.id
    end

    test "without a customer default and without a currency the project has none", ctx do
      %{org: org, owner: owner, alpha: alpha} = ctx
      {:ok, project} = Portfolio.create_project(%{"name" => "Bare"}, alpha.id, owner.id, org.id)
      assert project.currency_id == nil
    end

    test "a currency of another organization is refused and nothing is left behind", ctx do
      %{org: org, owner: owner, alpha: alpha} = ctx
      %{organization: other_org} = user_with_organization_fixture()
      foreign = Currencies.get_currency_by_code(other_org.id, "USD")
      projects_before = Repo.aggregate(Project, :count)
      collaborators_before = Repo.aggregate(ProjectCollaborator, :count)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Portfolio.create_project(
                 %{"name" => "Smuggled", "currency_id" => foreign.id},
                 alpha.id,
                 owner.id,
                 org.id
               )

      assert %{currency_id: [_]} = errors_on(changeset)
      assert Repo.aggregate(Project, :count) == projects_before
      assert Repo.aggregate(ProjectCollaborator, :count) == collaborators_before
    end

    test "a customer of another organization is refused with a customer_id error", ctx do
      %{org: org, owner: owner} = ctx
      %{organization: other_org} = user_with_organization_fixture()
      foreign_customer = customer_fixture(other_org)

      assert {:error, changeset} =
               Portfolio.create_project(%{"name" => "X"}, foreign_customer.id, owner.id, org.id)

      assert %{customer_id: ["does not belong to this organization"]} = errors_on(changeset)
    end

    test "invalid attributes return the changeset", ctx do
      %{org: org, owner: owner, alpha: alpha} = ctx

      assert {:error, changeset} =
               Portfolio.create_project(
                 %{"name" => "K", "key" => "lower case!"},
                 alpha.id,
                 owner.id,
                 org.id
               )

      assert %{key: [_ | _]} = errors_on(changeset)
    end

    test "the new project is searchable by name", ctx do
      %{org: org, owner: owner, alpha: alpha} = ctx

      {:ok, project} =
        Portfolio.create_project(%{"name" => "Quokkaworks"}, alpha.id, owner.id, org.id)

      assert [%{type: "project", id: id, subtitle: "Alpha"}] =
               Search.search(org_owner_scope(org), "Quokkaworks")

      assert id == project.id
    end
  end

  describe "update_project/2" do
    test "updates fields and re-indexes under the new name", %{org: org, p1: p1} do
      assert [] == Search.search(org_owner_scope(org), "Narwhalry")

      assert {:ok, updated} =
               Portfolio.update_project(p1, %{"name" => "Narwhalry", "status" => "completed"})

      assert {updated.name, updated.status} == {"Narwhalry", "completed"}
      assert is_struct(updated.customer, Estimate.CRM.Customer)

      assert [%{id: id}] = Search.search(org_owner_scope(org), "Narwhalry")
      assert id == p1.id
      assert Repo.get!(Project, p1.id).status == "completed"
    end

    test "invalid input returns the changeset and changes nothing", %{org: org, p1: p1} do
      assert {:error, changeset} =
               Portfolio.update_project(p1, %{"status" => "bogus", "name" => ""})

      assert %{status: [_], name: [_]} = errors_on(changeset)
      assert Repo.get!(Project, p1.id).name == "P1"
      assert Search.search(org_owner_scope(org), "P1") |> Enum.map(& &1.title) == ["P1"]
    end

    test "a customer or currency of another organization is refused", %{p1: p1} do
      %{organization: other_org} = user_with_organization_fixture()
      foreign_customer = customer_fixture(other_org)
      foreign_currency = Currencies.get_currency_by_code(other_org.id, "USD")

      assert {:error, c1} = Portfolio.update_project(p1, %{"customer_id" => foreign_customer.id})
      assert %{customer_id: [_]} = errors_on(c1)
      assert {:error, c2} = Portfolio.update_project(p1, %{"currency_id" => foreign_currency.id})
      assert %{currency_id: [_]} = errors_on(c2)
      assert Repo.get!(Project, p1.id).customer_id == p1.customer_id
    end
  end

  describe "delete_project/1 and deletion_impact/1" do
    test "impact counts estimations, their tasks and collaborators", %{p1: p1} do
      est = estimation_fixture(p1)
      epic = epic_fixture(est)
      task_fixture(epic)
      task_fixture(epic)
      other_est = estimation_fixture(p1)
      EstimationEngine.soft_delete_estimation(other_est)

      # soft-deleted estimations still count: they go with the project
      assert Portfolio.deletion_impact(p1) ==
               %{estimation_count: 2, task_count: 2, collaborator_count: 2}
    end

    test "deleting removes the project, its collaborators, roles, estimations and their search entries",
         %{org: org, p1: p1} do
      est = estimation_fixture(p1, %{"name" => "Pangolinesque"})
      assert [%{type: "estimation"}] = Search.search(org_owner_scope(org), "Pangolinesque")

      assert {:ok, %Project{}} = Portfolio.delete_project(p1)

      refute Repo.get(Project, p1.id)
      refute Repo.get(EstimationEngine.Estimation, est.id)

      assert Repo.aggregate(from(c in ProjectCollaborator, where: c.project_id == ^p1.id), :count) ==
               0

      assert Repo.aggregate(from(r in ProjectRole, where: r.project_id == ^p1.id), :count) == 0
      assert Search.search(org_owner_scope(org), "Pangolinesque") == []
      assert Search.search(org_owner_scope(org), "P1", types: ["project"]) == []
    end
  end

  describe "list_sole_owned_projects/2" do
    test "projects where the user is the only owner, with estimation counts, ordered by name",
         ctx do
      %{org: org, owner: owner, member: member, alpha: alpha, p1: p1, p2: p2} = ctx
      estimation_fixture(p1)
      estimation_fixture(p1)

      # co-owned: member becomes an owner of p2 -> not sole any more
      {:ok, _} = Portfolio.add_collaborator(p2.id, member.id, "owner")
      zeta = project_fixture(alpha, owner, %{"name" => "Zeta"})

      result = Portfolio.list_sole_owned_projects(owner.id, org.id)

      assert Enum.map(result, fn {p, n} -> {p.name, n} end) == [{"P1", 2}, {"Zeta", 0}]
      assert {%Project{customer: %{name: "Alpha"}}, _} = hd(result)
      assert zeta.id in Enum.map(result, fn {p, _} -> p.id end)

      # the member is an owner of p2 together with the owner, and a viewer of p1
      assert Portfolio.list_sole_owned_projects(member.id, org.id) == []
    end

    test "is scoped to the organization", %{org: org, owner: owner} do
      %{organization: other_org} = user_with_organization_fixture()
      assert Portfolio.list_sole_owned_projects(owner.id, other_org.id) == []
      assert length(Portfolio.list_sole_owned_projects(owner.id, org.id)) == 2
    end
  end

  describe "add_collaborator/3 default role" do
    test "defaults to viewer and requires an org membership", %{org: org, p2: p2} do
      newbie = user_fixture()
      assert {:error, :not_a_member} = Portfolio.add_collaborator(p2.id, newbie.id)
      assert {:error, :not_a_member} = Portfolio.add_collaborator(Ecto.UUID.generate(), newbie.id)

      _ = membership_fixture(newbie, org)

      assert {:ok, %ProjectCollaborator{role: "viewer"}} =
               Portfolio.add_collaborator(p2.id, newbie.id)
    end
  end

  describe "project roles" do
    setup %{p1: p1} do
      Repo.delete_all(from(r in ProjectRole, where: r.project_id == ^p1.id))
      :ok
    end

    test "create_project_role/2 stores it upper-cased and rejects a duplicate abbreviation", %{
      p1: p1
    } do
      assert {:ok, role} =
               Portfolio.create_project_role(p1.id, %{
                 "name" => "Architect",
                 "abbreviation" => "ar",
                 "hourly_rate" => "150"
               })

      assert {role.abbreviation, Decimal.to_integer(role.hourly_rate), role.project_id} ==
               {"AR", 150, p1.id}

      assert {:error, changeset} =
               Portfolio.create_project_role(p1.id, %{"name" => "Other", "abbreviation" => "AR"})

      assert %{project_id: [_]} = errors_on(changeset)
    end

    test "list_project_roles/1 orders by position then name; list_project_roles_by_ids/1 filters",
         %{p1: p1} do
      {:ok, c} =
        Portfolio.create_project_role(p1.id, %{
          "name" => "C",
          "abbreviation" => "C",
          "position" => 1
        })

      {:ok, b} =
        Portfolio.create_project_role(p1.id, %{
          "name" => "B",
          "abbreviation" => "B",
          "position" => 1
        })

      {:ok, a} =
        Portfolio.create_project_role(p1.id, %{
          "name" => "A",
          "abbreviation" => "A",
          "position" => 2
        })

      {:ok, z} =
        Portfolio.create_project_role(p1.id, %{
          "name" => "Z",
          "abbreviation" => "Z",
          "position" => 0
        })

      assert Enum.map(Portfolio.list_project_roles(p1.id), & &1.name) == ["Z", "B", "C", "A"]

      assert Enum.map(Portfolio.list_project_roles_by_ids([a.id, z.id, c.id]), & &1.name) == [
               "Z",
               "C",
               "A"
             ]

      assert Portfolio.list_project_roles_by_ids([]) == []
      refute b.id in Enum.map(Portfolio.list_project_roles_by_ids([a.id]), & &1.id)
    end

    test "get_project_role!/2 is scoped to the organization", %{org: org, p1: p1} do
      %{organization: other_org} = user_with_organization_fixture()
      {:ok, role} = Portfolio.create_project_role(p1.id, %{"name" => "A", "abbreviation" => "A"})

      assert Portfolio.get_project_role!(role.id, org.id).id == role.id

      assert_raise Ecto.NoResultsError, fn ->
        Portfolio.get_project_role!(role.id, other_org.id)
      end
    end

    test "update_project_role/2 pushes the new values to every linked estimation role only", %{
      p1: p1
    } do
      {:ok, role} =
        Portfolio.create_project_role(p1.id, %{
          "name" => "Dev",
          "abbreviation" => "DV",
          "hourly_rate" => "100"
        })

      {:ok, other} =
        Portfolio.create_project_role(p1.id, %{
          "name" => "Ops",
          "abbreviation" => "OP",
          "hourly_rate" => "70"
        })

      {:ok, estimation} =
        EstimationEngine.create_estimation_with_roles(
          %{"name" => "Linked", "project_id" => p1.id},
          [role.id, other.id]
        )

      assert {:ok, updated} =
               Portfolio.update_project_role(role, %{
                 "name" => "Developer",
                 "abbreviation" => "dev",
                 "hourly_rate" => "130",
                 "pm_overhead" => "12",
                 "qa_overhead" => "8",
                 "risk_buffer" => "4"
               })

      assert updated.abbreviation == "DEV"

      linked =
        Repo.get_by!(EstimationRole, estimation_id: estimation.id, project_role_id: role.id)

      assert {linked.name, linked.abbreviation} == {"Developer", "DEV"}

      assert {Decimal.to_integer(linked.hourly_rate), Decimal.to_integer(linked.pm_overhead),
              Decimal.to_integer(linked.qa_overhead), Decimal.to_integer(linked.risk_buffer)} ==
               {130, 12, 8, 4}

      untouched =
        Repo.get_by!(EstimationRole, estimation_id: estimation.id, project_role_id: other.id)

      assert {untouched.name, Decimal.to_integer(untouched.hourly_rate)} == {"Ops", 70}
    end

    test "an invalid update returns the changeset and leaves linked estimation roles alone", %{
      p1: p1
    } do
      {:ok, role} =
        Portfolio.create_project_role(p1.id, %{
          "name" => "Dev",
          "abbreviation" => "DV",
          "hourly_rate" => "100"
        })

      {:ok, estimation} =
        EstimationEngine.create_estimation_with_roles(
          %{"name" => "Linked", "project_id" => p1.id},
          [role.id]
        )

      assert {:error, changeset} =
               Portfolio.update_project_role(role, %{"hourly_rate" => "-5", "name" => "Changed"})

      assert %{hourly_rate: [_]} = errors_on(changeset)

      linked =
        Repo.get_by!(EstimationRole, estimation_id: estimation.id, project_role_id: role.id)

      assert {linked.name, Decimal.to_integer(linked.hourly_rate)} == {"Dev", 100}
    end

    test "delete_project_role/1 removes it; estimation roles keep their copy, unlinked", %{p1: p1} do
      {:ok, role} =
        Portfolio.create_project_role(p1.id, %{"name" => "Dev", "abbreviation" => "DV"})

      {:ok, estimation} =
        EstimationEngine.create_estimation_with_roles(
          %{"name" => "Linked", "project_id" => p1.id},
          [role.id]
        )

      assert {:ok, _} = Portfolio.delete_project_role(role)

      assert Portfolio.list_project_roles(p1.id) == []
      kept = Repo.get_by!(EstimationRole, estimation_id: estimation.id, abbreviation: "DV")
      assert kept.project_role_id == nil
    end

    test "change_project_role/2 validates without writing", %{p1: p1} do
      changeset =
        Portfolio.change_project_role(%ProjectRole{}, %{
          "abbreviation" => "TOOLONG",
          "project_id" => p1.id
        })

      refute changeset.valid?
      assert %{abbreviation: [_], name: ["can't be blank"]} = errors_on(changeset)
    end

    test "copy_roles_from_templates/2 copies name, abbreviation, position, overheads and the rate in the project's currency",
         %{org: org, p1: p1} do
      usd = Currencies.get_currency_by_code(org.id, "USD")

      p1 =
        Repo.get!(Project, p1.id) |> Ecto.Changeset.change(currency_id: usd.id) |> Repo.update!()

      assert :ok = Portfolio.copy_roles_from_templates(p1, org.id)

      roles = Portfolio.list_project_roles(p1.id)
      templates = Accounts.list_role_templates(org.id)

      assert Enum.map(roles, &{&1.name, &1.abbreviation, &1.position}) ==
               Enum.map(templates, &{&1.name, &1.abbreviation, &1.position})

      assert Enum.map(roles, &Decimal.to_integer(&1.hourly_rate)) ==
               Enum.map(templates, fn t ->
                 [rate] = t.rates
                 Decimal.to_integer(rate.hourly_rate)
               end)
    end

    test "copy_roles_from_templates/2 prices a template at 0 when it has no rate in the currency, and surfaces a duplicate",
         %{org: org, p1: p1} do
      eur = Currencies.get_currency_by_code(org.id, "EUR")

      p1 =
        Repo.get!(Project, p1.id) |> Ecto.Changeset.change(currency_id: eur.id) |> Repo.update!()

      assert :ok = Portfolio.copy_roles_from_templates(p1, org.id)
      assert Enum.all?(Portfolio.list_project_roles(p1.id), &Decimal.equal?(&1.hourly_rate, 0))

      # second copy collides on (project, abbreviation)
      assert {:error, changeset} = Portfolio.copy_roles_from_templates(p1, org.id)
      assert %{project_id: [_]} = errors_on(changeset)
    end
  end

  describe "Project schema" do
    test "statuses/0 and composite_key/1" do
      assert Project.statuses() == ~w(active archived completed)
      assert Project.composite_key(%Project{key: "WEB", customer: %{key: "ACME"}}) == "ACME-WEB"
      assert Project.composite_key(%Project{key: nil, customer: %{key: "ACME"}}) == nil
      assert Project.composite_key(%Project{key: "WEB", customer: nil}) == nil
    end

    test "changeset keeps an upper-case key, a cleared key nil, validates url and status" do
      upcased =
        Project.changeset(%Project{}, %{
          "name" => "N",
          "customer_id" => Ecto.UUID.generate(),
          "key" => "WEB2"
        })

      assert upcased.changes.key == "WEB2"
      assert upcased.valid?

      # clearing a key keeps nil (the upcase step must not crash on it)
      cleared = Project.changeset(%Project{key: "ABC"}, %{"key" => nil})
      assert cleared.changes == %{key: nil}

      missing =
        Project.changeset(%Project{}, %{"name" => "N", "customer_id" => Ecto.UUID.generate()})

      assert missing.valid?
      refute Map.has_key?(missing.changes, :key)

      bad =
        Project.changeset(%Project{}, %{
          "name" => "N",
          "customer_id" => Ecto.UUID.generate(),
          "key" => "X",
          "repository_url" => "ftp://x",
          "status" => "paused"
        })

      assert %{key: [_], repository_url: ["must start with http:// or https://"], status: [_]} =
               errors_on(bad)
    end
  end
end
