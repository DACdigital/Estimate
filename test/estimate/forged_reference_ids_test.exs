defmodule Estimate.ForgedReferenceIdsTest do
  # Empty, malformed and foreign-organization ids in the customer / currency
  # references of the create and update paths are validation errors (an
  # ordinary {:error, changeset}), never exceptions.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, PortfolioFixtures}

  alias Estimate.{CRM, Portfolio}
  alias Estimate.CRM.Customer
  alias Estimate.Organizations.Currencies
  alias Estimate.Portfolio.Project

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{user: _, organization: other} = user_with_organization_fixture()

    %{
      owner: owner,
      org: org,
      customer: customer_fixture(org),
      foreign_customer: customer_fixture(other),
      foreign_currency: Currencies.get_currency_by_code(other.id, "USD")
    }
  end

  defp create(ctx, customer_id, attrs \\ %{}) do
    attrs = Map.merge(%{"name" => "P"}, attrs)
    Portfolio.create_project(attrs, customer_id, ctx.owner.id, ctx.org.id)
  end

  describe "Portfolio.create_project/4 customer id" do
    test "empty or nil customer id: can't be blank", ctx do
      for blank <- ["", nil] do
        assert {:error, cs} = create(ctx, blank)
        assert "can't be blank" in errors_on(cs).customer_id
      end

      assert Repo.aggregate(Project, :count) == 0
    end

    test "malformed customer id: is invalid", ctx do
      assert {:error, cs} = create(ctx, "not-a-uuid")
      assert "is invalid" in errors_on(cs).customer_id
      assert Repo.aggregate(Project, :count) == 0
    end

    test "another organization's customer and an unknown customer: does not belong", ctx do
      for id <- [ctx.foreign_customer.id, Ecto.UUID.generate()] do
        assert {:error, cs} = create(ctx, id)
        assert "does not belong to this organization" in errors_on(cs).customer_id
      end

      assert Repo.aggregate(Project, :count) == 0
    end

    test "the other fields' errors are reported together with the customer's", ctx do
      assert {:error, cs} = create(ctx, "", %{"name" => ""})
      errors = errors_on(cs)
      assert errors.customer_id == ["can't be blank"]
      assert errors.name == ["can't be blank"]
    end

    test "a valid customer still creates the project", ctx do
      assert {:ok, %Project{customer_id: id}} = create(ctx, ctx.customer.id)
      assert id == ctx.customer.id
    end
  end

  describe "currency references" do
    test "create_project: malformed currency id is invalid; foreign currency is refused", ctx do
      assert {:error, cs} = create(ctx, ctx.customer.id, %{"currency_id" => "not-a-uuid"})
      assert "is invalid" in errors_on(cs).currency_id

      assert {:error, cs} =
               create(ctx, ctx.customer.id, %{"currency_id" => ctx.foreign_currency.id})

      assert "does not belong to this organization" in errors_on(cs).currency_id
      assert Repo.aggregate(Project, :count) == 0
    end

    test "update_project: malformed / foreign currency and customer ids are errors", ctx do
      project = project_fixture(nil, ctx.owner)

      assert {:error, cs} = Portfolio.update_project(project, %{"currency_id" => "not-a-uuid"})
      assert "is invalid" in errors_on(cs).currency_id

      assert {:error, cs} =
               Portfolio.update_project(project, %{"currency_id" => ctx.foreign_currency.id})

      assert "does not belong to this organization" in errors_on(cs).currency_id

      assert {:error, cs} = Portfolio.update_project(project, %{"customer_id" => "not-a-uuid"})
      assert "is invalid" in errors_on(cs).customer_id

      assert {:error, cs} = Portfolio.update_project(project, %{"customer_id" => ""})
      assert "can't be blank" in errors_on(cs).customer_id

      assert {:error, cs} =
               Portfolio.update_project(project, %{"customer_id" => ctx.foreign_customer.id})

      assert "does not belong to this organization" in errors_on(cs).customer_id
      assert Repo.reload!(project).customer_id == project.customer_id
    end

    test "create_customer / update_customer: malformed and foreign default currency", ctx do
      attrs = %{"key" => "FRG", "name" => "Forged"}

      assert {:error, cs} =
               CRM.create_customer(
                 ctx.org.id,
                 Map.put(attrs, "default_currency_id", "not-a-uuid")
               )

      assert "is invalid" in errors_on(cs).default_currency_id

      assert {:error, cs} =
               CRM.create_customer(
                 ctx.org.id,
                 Map.put(attrs, "default_currency_id", ctx.foreign_currency.id)
               )

      assert "does not belong to this organization" in errors_on(cs).default_currency_id

      assert {:error, cs} =
               CRM.update_customer(ctx.customer, %{"default_currency_id" => "not-a-uuid"})

      assert "is invalid" in errors_on(cs).default_currency_id
      assert Repo.aggregate(Customer, :count) == 2
    end

    test "create_estimation: malformed and foreign currency ids are errors, nothing is created",
         ctx do
      project = project_fixture(nil, ctx.owner)
      base = %{"name" => "E", "project_id" => project.id}

      assert {:error, cs} =
               Estimate.EstimationEngine.create_estimation(
                 Map.put(base, "currency_id", "not-a-uuid")
               )

      assert "is invalid" in errors_on(cs).currency_id

      assert {:error, cs} =
               Estimate.EstimationEngine.create_estimation(
                 Map.put(base, "currency_id", ctx.foreign_currency.id)
               )

      assert "does not belong to this organization" in errors_on(cs).currency_id
      assert Estimate.EstimationEngine.list_estimations(project.id, ctx.org.id) == []

      own = Currencies.get_currency_by_code(ctx.org.id, "USD")

      assert {:ok, %{currency_id: id}} =
               Estimate.EstimationEngine.create_estimation(Map.put(base, "currency_id", own.id))

      assert id == own.id
    end

    test "update_estimation: malformed and foreign currency ids are errors", ctx do
      project = project_fixture(nil, ctx.owner)
      estimation = Estimate.EstimationEngineFixtures.estimation_fixture(project)

      assert {:error, cs} =
               Estimate.EstimationEngine.update_estimation(estimation, %{
                 "currency_id" => "not-a-uuid"
               })

      assert "is invalid" in errors_on(cs).currency_id

      assert {:error, cs} =
               Estimate.EstimationEngine.update_estimation(estimation, %{
                 "currency_id" => ctx.foreign_currency.id
               })

      assert "does not belong to this organization" in errors_on(cs).currency_id
    end
  end

  describe "CRM.get_customer/2" do
    test "finds the organization's customer; nil for foreign, unknown, empty and malformed ids",
         ctx do
      assert %Customer{} = CRM.get_customer(ctx.customer.id, ctx.org.id)
      assert CRM.get_customer(ctx.foreign_customer.id, ctx.org.id) == nil
      assert CRM.get_customer(Ecto.UUID.generate(), ctx.org.id) == nil
      assert CRM.get_customer("", ctx.org.id) == nil
      assert CRM.get_customer(nil, ctx.org.id) == nil
      assert CRM.get_customer("not-a-uuid", ctx.org.id) == nil
    end
  end
end
