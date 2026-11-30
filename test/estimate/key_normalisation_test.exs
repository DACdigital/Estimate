defmodule Estimate.KeyNormalisationTest do
  # Project keys and customer keys/countries are normalised (trimmed, upper-cased)
  # BEFORE their format is validated, so what a user types in lower case is accepted
  # and stored upper-case, while genuinely malformed values are still refused.
  use ExUnit.Case, async: true

  alias Estimate.CRM.Customer
  alias Estimate.Portfolio.Project

  defp project_cs(attrs),
    do:
      Project.changeset(
        %Project{},
        Map.merge(%{"name" => "P", "customer_id" => Ecto.UUID.generate()}, attrs)
      )

  defp customer_cs(attrs),
    do: Customer.changeset(%Customer{}, Map.merge(%{"key" => "ACME", "name" => "Acme"}, attrs))

  defp errors(changeset, field),
    do: for({^field, {msg, _}} <- changeset.errors, do: msg)

  describe "project key" do
    test "lower-case and padded keys are accepted and stored upper-case" do
      for {typed, stored} <- [{"web", "WEB"}, {" web ", "WEB"}, {"Web1", "WEB1"}, {"A1", "A1"}] do
        cs = project_cs(%{"key" => typed})
        assert cs.valid?, "#{inspect(typed)}: #{inspect(cs.errors)}"
        assert Ecto.Changeset.get_change(cs, :key) == stored
      end
    end

    test "malformed keys are refused with the field error" do
      for typed <- ["w-eb", "w eb", "we_b", "ż1"] do
        assert errors(project_cs(%{"key" => typed}), :key) ==
                 ["must be uppercase letters and numbers only"],
               inspect(typed)
      end

      assert "should be at least %{count} character(s)" in errors(
               project_cs(%{"key" => "a"}),
               :key
             )

      assert "should be at most %{count} character(s)" in errors(
               project_cs(%{"key" => String.duplicate("a", 11)}),
               :key
             )
    end

    test "no key at all is fine" do
      assert project_cs(%{}).valid?
      assert project_cs(%{"key" => "  "}).valid?
    end
  end

  describe "customer" do
    test "lower-case and padded country codes are accepted and stored upper-case" do
      for {typed, stored} <- [{"us", "US"}, {" de ", "DE"}, {"Pl", "PL"}] do
        cs = customer_cs(%{"country" => typed})
        assert cs.valid?, "#{inspect(typed)}: #{inspect(cs.errors)}"
        assert Ecto.Changeset.get_change(cs, :country) == stored
      end
    end

    test "malformed country codes are refused with the field error" do
      for typed <- ["USA", "u1", "u", "1a", "ż"] do
        assert errors(customer_cs(%{"country" => typed}), :country) ==
                 ["must be 2-letter ISO code (e.g., US, DE)"],
               inspect(typed)
      end
    end

    test "no country at all is fine" do
      assert customer_cs(%{}).valid?
      assert customer_cs(%{"country" => ""}).valid?
    end

    test "the key is trimmed and upper-cased before its length is checked" do
      cs = customer_cs(%{"key" => "  acme "})
      assert cs.valid?
      assert Ecto.Changeset.get_change(cs, :key) == "ACME"

      assert "should be at least %{count} character(s)" in errors(
               customer_cs(%{"key" => " a "}),
               :key
             )
    end
  end
end
