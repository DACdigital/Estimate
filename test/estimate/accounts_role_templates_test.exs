defmodule Estimate.AccountsRoleTemplatesTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.{RoleTemplate, RoleTemplateRate}
  alias Estimate.Organizations.Currencies

  # Organizations come seeded with 8 default role templates (positions 0..7),
  # each with a rate in the main currency (USD).
  setup do
    %{organization: org} = user_with_organization_fixture()
    %{organization: other} = user_with_organization_fixture()
    %{org: org, other: other, usd: Currencies.get_currency_by_code(org.id, "USD")}
  end

  defp attrs(extra \\ %{}),
    do: Map.merge(%{"name" => "Data Engineer", "abbreviation" => "de"}, extra)

  describe "list_role_templates/1 and list_role_templates_by_ids/1" do
    test "ordered by position, rates and currencies preloaded", %{org: org} do
      templates = Accounts.list_role_templates(org.id)
      assert Enum.map(templates, & &1.position) == Enum.to_list(0..7)
      assert Enum.all?(templates, fn t -> match?([%{currency: %{code: "USD"}}], t.rates) end)
    end

    test "list_role_templates_by_ids/1 returns only the requested ids, in position order", %{
      org: org
    } do
      [a, b, c | _] = Accounts.list_role_templates(org.id)

      assert Accounts.list_role_templates_by_ids([c.id, a.id]) |> Enum.map(& &1.id) == [
               a.id,
               c.id
             ]

      refute b.id in (Accounts.list_role_templates_by_ids([a.id]) |> Enum.map(& &1.id))
      assert Accounts.list_role_templates_by_ids([]) == []
    end

    test "list_role_templates/1 is scoped to the organization", %{org: org, other: other} do
      ids = Accounts.list_role_templates(org.id) |> MapSet.new(& &1.id)
      other_ids = Accounts.list_role_templates(other.id) |> MapSet.new(& &1.id)
      assert MapSet.disjoint?(ids, other_ids)
    end
  end

  describe "get_role_template!/2" do
    test "returns the template with rates; wrong organization raises", %{org: org, other: other} do
      [t | _] = Accounts.list_role_templates(org.id)
      got = Accounts.get_role_template!(t.id, org.id)
      assert got.id == t.id
      assert [%{currency: %{code: "USD"}}] = got.rates

      assert_raise Ecto.NoResultsError, fn -> Accounts.get_role_template!(t.id, other.id) end
    end

    test "under row-level security another organization's template is invisible", %{
      org: org,
      other: other
    } do
      [t | _] = Accounts.list_role_templates(org.id)
      Repo.assume_app_role()
      Repo.put_org_id(other.id)

      assert_raise Ecto.NoResultsError, fn -> Accounts.get_role_template!(t.id, org.id) end
      assert Accounts.list_role_templates(org.id) == []
      assert Accounts.list_role_templates_by_ids([t.id]) == []
    end
  end

  describe "create_role_template/2" do
    test "appends at the next position, upcases the abbreviation, starts with no rates", %{
      org: org
    } do
      assert {:ok, t} = Accounts.create_role_template(org.id, attrs(%{"pm_overhead" => "12.5"}))

      assert t.position == 8
      assert t.abbreviation == "DE"
      assert t.pm_overhead == Decimal.new("12.5")
      assert t.rates == []
      assert t.organization_id == org.id

      assert {:ok, t2} =
               Accounts.create_role_template(org.id, attrs(%{"abbreviation" => "dx"}))

      assert t2.position == 9
    end

    test "the first template of an empty organization gets position 0" do
      org = organization_fixture()
      assert {:ok, t} = Accounts.create_role_template(org.id, attrs())
      assert t.position == 0
    end

    test "a caller cannot choose the organization or position through attrs", %{
      org: org,
      other: other
    } do
      assert {:ok, t} =
               Accounts.create_role_template(
                 org.id,
                 attrs(%{"organization_id" => other.id, "position" => "99"})
               )

      assert t.organization_id == org.id
      assert t.position == 8
    end

    test "rejects invalid data and a duplicate abbreviation", %{org: org} do
      assert {:error, cs} =
               Accounts.create_role_template(org.id, %{"name" => "", "abbreviation" => "toolong"})

      assert %{name: [_], abbreviation: [_]} = errors_on(cs)

      assert {:error, cs} =
               Accounts.create_role_template(
                 org.id,
                 attrs(%{"abbreviation" => "ba"})
               )

      assert errors_on(cs)
             |> Map.values()
             |> List.flatten()
             |> Enum.any?(&(&1 =~ "already been taken"))

      assert {:error, cs} =
               Accounts.create_role_template(org.id, attrs(%{"risk_buffer" => "101"}))

      assert %{risk_buffer: [_]} = errors_on(cs)
    end
  end

  describe "update_role_template/2, delete_role_template/1, change_role_template/2" do
    setup %{org: org} do
      [t | _] = Accounts.list_role_templates(org.id)
      %{t: t}
    end

    test "update persists and returns fresh rates", %{t: t} do
      assert {:ok, updated} =
               Accounts.update_role_template(t, %{"name" => "Renamed", "qa_overhead" => "7"})

      assert updated.name == "Renamed"
      assert updated.qa_overhead == Decimal.new("7")
      assert [%{currency: %{code: "USD"}}] = updated.rates
      assert Accounts.get_role_template!(t.id, t.organization_id).name == "Renamed"
    end

    test "update rejects invalid data and does not persist it", %{t: t} do
      assert {:error, cs} = Accounts.update_role_template(t, %{"name" => ""})
      assert %{name: ["can't be blank"]} = errors_on(cs)
      assert Accounts.get_role_template!(t.id, t.organization_id).name == t.name
    end

    test "delete removes the template and its rates", %{t: t} do
      [%RoleTemplateRate{id: rate_id}] = t.rates
      assert {:ok, %RoleTemplate{}} = Accounts.delete_role_template(t)

      assert Repo.get(RoleTemplate, t.id) == nil
      assert Repo.get(RoleTemplateRate, rate_id) == nil
    end

    test "change_role_template carries the attrs and does not write", %{t: t} do
      cs = Accounts.change_role_template(t, %{"name" => "Draft"})
      assert cs.changes == %{name: "Draft"}
      assert Repo.get!(RoleTemplate, t.id).name == t.name
      assert Accounts.change_role_template(t).changes == %{}
    end
  end

  describe "role template rates" do
    setup %{org: org} do
      {:ok, t} = Accounts.create_role_template(org.id, attrs())
      eur = Currencies.get_currency_by_code(org.id, "EUR")
      %{t: t, eur: eur}
    end

    test "create / get / get! / update / delete", %{org: org, other: other, t: t, eur: eur} do
      assert {:ok, rate} = Accounts.create_role_template_rate(org.id, t.id, eur.id, "99.5")
      assert rate.hourly_rate == Decimal.new("99.5")

      assert Accounts.get_role_template_rate(t.id, eur.id).id == rate.id
      assert Accounts.get_role_template_rate!(rate.id, org.id).id == rate.id

      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_role_template_rate!(rate.id, other.id)
      end

      assert {:ok, updated} = Accounts.update_role_template_rate(rate, %{"hourly_rate" => "120"})
      assert updated.hourly_rate == Decimal.new("120")
      assert Accounts.get_role_template_rate(t.id, eur.id).hourly_rate == Decimal.new("120")

      assert {:ok, _} = Accounts.delete_role_template_rate(updated)
      assert Accounts.get_role_template_rate(t.id, eur.id) == nil
    end

    test "get_role_template_rate/2 is nil when no rate exists", %{t: t, eur: eur} do
      assert Accounts.get_role_template_rate(t.id, eur.id) == nil
    end

    test "a second rate for the same template and currency is rejected", %{
      org: org,
      t: t,
      eur: eur
    } do
      assert {:ok, _} = Accounts.create_role_template_rate(org.id, t.id, eur.id, "10")
      assert {:error, cs} = Accounts.create_role_template_rate(org.id, t.id, eur.id, "20")

      assert errors_on(cs)
             |> Map.values()
             |> List.flatten()
             |> Enum.any?(&(&1 =~ "already been taken"))

      assert Accounts.get_role_template_rate(t.id, eur.id).hourly_rate == Decimal.new("10")
    end

    test "a template or a currency of another organization is not found", %{
      org: org,
      other: other,
      t: t,
      eur: eur
    } do
      {:ok, foreign_t} = Accounts.create_role_template(other.id, attrs())
      foreign_eur = Currencies.get_currency_by_code(other.id, "EUR")

      assert {:error, :not_found} =
               Accounts.create_role_template_rate(org.id, foreign_t.id, eur.id, "10")

      assert {:error, :not_found} =
               Accounts.create_role_template_rate(org.id, t.id, foreign_eur.id, "10")

      assert {:error, :not_found} =
               Accounts.create_role_template_rate(org.id, "not-a-uuid", eur.id, "10")

      assert Accounts.get_role_template_rate(t.id, foreign_eur.id) == nil
      assert Accounts.get_role_template_rate(foreign_t.id, eur.id) == nil
    end

    test "rejects a negative or absurd rate", %{org: org, t: t, eur: eur} do
      assert {:error, cs} = Accounts.create_role_template_rate(org.id, t.id, eur.id, "-1")
      assert %{hourly_rate: [_]} = errors_on(cs)
      assert {:error, cs} = Accounts.create_role_template_rate(org.id, t.id, eur.id, "1000000000")
      assert %{hourly_rate: [_]} = errors_on(cs)
    end

    test "update rejects an invalid rate and keeps the old one", %{org: org, t: t, eur: eur} do
      {:ok, rate} = Accounts.create_role_template_rate(org.id, t.id, eur.id, "10")
      assert {:error, cs} = Accounts.update_role_template_rate(rate, %{"hourly_rate" => "-5"})
      assert %{hourly_rate: [_]} = errors_on(cs)
      assert Accounts.get_role_template_rate(t.id, eur.id).hourly_rate == Decimal.new("10")
    end

    test "under row-level security another organization's rate is invisible", %{
      org: org,
      other: other,
      t: t,
      eur: eur
    } do
      {:ok, rate} = Accounts.create_role_template_rate(org.id, t.id, eur.id, "10")
      Repo.assume_app_role()
      Repo.put_org_id(other.id)

      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_role_template_rate!(rate.id, org.id)
      end

      assert Accounts.get_role_template_rate(t.id, eur.id) == nil
    end
  end
end
