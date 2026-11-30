defmodule Estimate.CRMContextTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, EstimationEngineFixtures, PortfolioFixtures}

  alias Estimate.{CRM, Search}
  alias Estimate.CRM.Customer
  alias Estimate.EstimationEngine.Estimation
  alias Estimate.Organizations.Currencies
  alias Estimate.Portfolio.Project

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{owner: owner, org: org}
  end

  describe "create_customer/2" do
    test "stores the customer in the org with an upper-cased key and indexes it", %{org: org} do
      assert {:ok, customer} =
               CRM.create_customer(org.id, %{
                 "key" => "ACMEX",
                 "name" => "Quillbrook Ltd",
                 "country" => "DE",
                 "website_url" => "https://quillbrook.example"
               })

      assert {customer.organization_id, customer.key, customer.country} == {org.id, "ACMEX", "DE"}

      assert [%{type: "customer", id: id, title: "Quillbrook Ltd", subtitle: "ACMEX"}] =
               Search.search(org_owner_scope(org), "Quillbrook")

      assert id == customer.id
    end

    test "an organization id in the attributes cannot move the customer", %{org: org} do
      %{organization: other} = user_with_organization_fixture()

      assert {:ok, customer} =
               CRM.create_customer(org.id, %{
                 "key" => "AB",
                 "name" => "N",
                 "organization_id" => other.id
               })

      assert customer.organization_id == org.id
    end

    test "invalid input returns the changeset and indexes nothing", %{org: org} do
      assert {:error, changeset} =
               CRM.create_customer(org.id, %{
                 "key" => "X",
                 "name" => "",
                 "country" => "Germany",
                 "website_url" => "ftp://nope"
               })

      assert %{
               key: [_],
               name: [_],
               country: ["must be 2-letter ISO code (e.g., US, DE)"],
               website_url: ["must start with http:// or https://"]
             } = errors_on(changeset)

      assert Repo.aggregate(Customer, :count) == 0
      assert Repo.aggregate(Estimate.Search.SearchIndex, :count) == 0
    end

    test "keys are unique per organization, not globally", %{org: org} do
      assert {:ok, _} = CRM.create_customer(org.id, %{"key" => "DUP", "name" => "One"})
      assert {:error, changeset} = CRM.create_customer(org.id, %{"key" => "DUP", "name" => "Two"})
      assert %{key: ["has already been taken"]} = errors_on(changeset)

      %{organization: other} = user_with_organization_fixture()
      assert {:ok, _} = CRM.create_customer(other.id, %{"key" => "DUP", "name" => "Three"})
    end

    test "a default currency of another organization is refused", %{org: org} do
      %{organization: other} = user_with_organization_fixture()
      foreign = Currencies.get_currency_by_code(other.id, "USD")

      assert {:error, changeset} =
               CRM.create_customer(org.id, %{
                 "key" => "CUR",
                 "name" => "N",
                 "default_currency_id" => foreign.id
               })

      assert %{default_currency_id: [_]} = errors_on(changeset)

      own = Currencies.get_currency_by_code(org.id, "USD")

      assert {:ok, ok} =
               CRM.create_customer(org.id, %{
                 "key" => "CUR",
                 "name" => "N",
                 "default_currency_id" => own.id
               })

      assert ok.default_currency_id == own.id
    end
  end

  describe "update_customer/2" do
    test "updates and re-indexes under the new name", %{org: org} do
      customer = customer_fixture(org, %{"name" => "Before"})

      assert {:ok, updated} =
               CRM.update_customer(customer, %{"name" => "Pelicanry", "description" => "d"})

      assert {updated.name, updated.description} == {"Pelicanry", "d"}

      assert [%{id: id}] = Search.search(org_owner_scope(org), "Pelicanry")
      assert id == customer.id
      assert Search.search(org_owner_scope(org), "Before") == []
    end

    test "clearing the country keeps nil; an invalid change is refused and not indexed", %{
      org: org
    } do
      customer = customer_fixture(org, %{"name" => "Keepname", "country" => "PL"})

      assert {:ok, cleared} = CRM.update_customer(customer, %{"country" => nil})
      assert cleared.country == nil

      assert {:error, changeset} = CRM.update_customer(cleared, %{"name" => ""})
      assert %{name: [_]} = errors_on(changeset)
      assert Repo.get!(Customer, customer.id).name == "Keepname"
    end

    test "a default currency of another organization is refused", %{org: org} do
      customer = customer_fixture(org)
      %{organization: other} = user_with_organization_fixture()
      foreign = Currencies.get_currency_by_code(other.id, "USD")

      assert {:error, changeset} =
               CRM.update_customer(customer, %{"default_currency_id" => foreign.id})

      assert %{default_currency_id: [_]} = errors_on(changeset)
    end
  end

  describe "delete_customer/1 and deletion_impact/1" do
    test "impact counts projects and their estimations", %{org: org, owner: owner} do
      customer = customer_fixture(org)
      p1 = project_fixture(customer, owner)
      p2 = project_fixture(customer, owner)
      estimation_fixture(p1)
      estimation_fixture(p1)
      estimation_fixture(p2)
      _other_customer_project = project_fixture(customer_fixture(org), owner)

      assert CRM.deletion_impact(customer) == %{project_count: 2, estimation_count: 3}

      assert CRM.deletion_impact(customer_fixture(org)) == %{
               project_count: 0,
               estimation_count: 0
             }
    end

    test "deleting removes the customer, its projects and estimations and all their search entries",
         %{org: org, owner: owner} do
      customer = customer_fixture(org, %{"name" => "Marmotland"})
      project = project_fixture(customer, owner, %{"name" => "Marmotproject"})
      estimation = estimation_fixture(project, %{name: "Marmotplan"})

      survivor = customer_fixture(org, %{"name" => "Marmotsurvivor"})

      assert length(Search.search(org_owner_scope(org), "Marmot", limit: 10)) == 4

      assert {:ok, %Customer{}} = CRM.delete_customer(customer)

      refute Repo.get(Customer, customer.id)
      refute Repo.get(Project, project.id)
      refute Repo.get(Estimation, estimation.id)

      assert [%{id: id, type: "customer"}] =
               Search.search(org_owner_scope(org), "Marmot", limit: 10)

      assert id == survivor.id
    end
  end

  describe "listing and lookups" do
    test "watchtower :missing_description lists customers without a description; unknown values are ignored",
         %{org: org} do
      blank = customer_fixture(org, %{"name" => "Blank", "description" => ""})
      nil_desc = customer_fixture(org, %{"name" => "NilDesc"})
      _described = customer_fixture(org, %{"name" => "Described", "description" => "x"})

      assert CRM.list_customers(org.id, watchtower: :missing_description)
             |> Enum.map(& &1.id)
             |> Enum.sort() ==
               Enum.sort([blank.id, nil_desc.id])

      assert length(CRM.list_customers(org.id, watchtower: :something_else)) == 3
      assert CRM.count_customers_missing_description(org.id) == 2
    end

    test "get_customer!/2 preloads the default currency and is scoped to the org", %{org: org} do
      usd = Currencies.get_currency_by_code(org.id, "USD")
      customer = customer_fixture(org, %{"default_currency_id" => usd.id})
      %{organization: other} = user_with_organization_fixture()

      assert %{default_currency: %{code: "USD"}} = CRM.get_customer!(customer.id, org.id)
      assert_raise Ecto.NoResultsError, fn -> CRM.get_customer!(customer.id, other.id) end
    end

    test "under row-level security another organization's customers are invisible", %{org: org} do
      customer = customer_fixture(org)
      %{user: stranger, organization: other} = user_with_organization_fixture()
      _theirs = customer_fixture(other, %{"name" => "Theirs"})

      Repo.assume_app_role()
      Repo.put_org_id(other.id)
      Repo.put_user_id(stranger.id)

      assert CRM.list_customers(other.id) |> Enum.map(& &1.name) == ["Theirs"]
      assert CRM.list_customers(org.id) == []
      assert_raise Ecto.NoResultsError, fn -> CRM.get_customer!(customer.id, org.id) end
    end

    test "change_customer/2 builds a changeset without writing", %{org: org} do
      customer = customer_fixture(org, %{"name" => "Same"})
      changeset = CRM.change_customer(customer, %{"name" => ""})

      refute changeset.valid?
      assert Repo.get!(Customer, customer.id).name == "Same"
    end
  end
end
