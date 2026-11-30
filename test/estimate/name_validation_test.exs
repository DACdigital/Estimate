defmodule Estimate.NameValidationTest do
  use Estimate.DataCase, async: true

  alias Estimate.CRM.Customer
  alias Estimate.Portfolio.Project

  @long String.duplicate("x", 201)

  describe "Customer.changeset/2 name and key rules" do
    test "blank name" do
      cs = Customer.changeset(%Customer{}, %{key: "AB", name: ""})
      assert errors_on(cs) == %{name: ["can't be blank"]}
    end

    test "201-character name" do
      cs = Customer.changeset(%Customer{}, %{key: "AB", name: @long})
      assert errors_on(cs) == %{name: ["should be at most 200 character(s)"]}
    end

    test "missing key" do
      cs = Customer.changeset(%Customer{}, %{name: "Acme"})
      assert errors_on(cs) == %{key: ["can't be blank"]}
    end

    test "missing key and name" do
      cs = Customer.changeset(%Customer{}, %{})
      assert errors_on(cs) == %{key: ["can't be blank"], name: ["can't be blank"]}
    end
  end

  describe "Project.changeset/2 name and customer rules" do
    test "blank name" do
      cs = Project.changeset(%Project{}, %{name: "", customer_id: Ecto.UUID.generate()})
      assert errors_on(cs) == %{name: ["can't be blank"]}
    end

    test "201-character name" do
      cs = Project.changeset(%Project{}, %{name: @long, customer_id: Ecto.UUID.generate()})
      assert errors_on(cs) == %{name: ["should be at most 200 character(s)"]}
    end

    test "missing customer" do
      cs = Project.changeset(%Project{}, %{name: "P"})
      assert errors_on(cs) == %{customer_id: ["can't be blank"]}
    end

    test "missing name and customer" do
      cs = Project.changeset(%Project{}, %{})
      assert errors_on(cs) == %{name: ["can't be blank"], customer_id: ["can't be blank"]}
    end
  end
end
