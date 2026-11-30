defmodule EstimateWeb.ForgedReferenceIdsLiveTest do
  # A forged event (an empty or non-UUID customer / currency id the select
  # boxes can never send) shows an error under the field and creates nothing.
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.CRMFixtures

  alias Estimate.{CRM, Repo}
  alias Estimate.Portfolio.Project

  setup :register_and_log_in_org_owner

  defp projects, do: Repo.without_rls(fn -> Repo.all(Project) end)

  describe "project form" do
    test "an empty customer id shows 'can't be blank' under the customer field", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/projects/new")

      render_submit(lv, "save", %{"project" => %{"customer_id" => "", "name" => "No customer"}})

      assert has_element?(lv, "#project_customer_id-errors", "can't be blank")
      assert projects() == []
    end

    test "a non-UUID customer id shows 'is invalid'", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/projects/new")

      render_submit(lv, "save", %{
        "project" => %{"customer_id" => "not-a-uuid", "name" => "Forged"}
      })

      assert has_element?(lv, "#project_customer_id-errors", "is invalid")
      assert projects() == []
    end

    test "a non-UUID currency id shows 'is invalid' and the form still works afterwards", %{
      conn: conn,
      org: org
    } do
      customer = customer_fixture(org)
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/projects/new")

      render_submit(lv, "save", %{
        "project" => %{
          "customer_id" => customer.id,
          "name" => "Forged currency",
          "currency_id" => "not-a-uuid"
        }
      })

      assert has_element?(lv, "#project_currency_id-errors", "is invalid")
      assert projects() == []

      render_submit(lv, "save", %{
        "project" => %{"customer_id" => customer.id, "name" => "Fine now", "currency_id" => ""}
      })

      assert [%Project{name: "Fine now"}] = projects()
    end
  end

  describe "customer form" do
    test "a non-UUID default currency id shows 'is invalid' and creates nothing", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/customers/new")

      render_submit(lv, "save", %{
        "customer" => %{"key" => "FRG", "name" => "Forged", "default_currency_id" => "nope"}
      })

      assert has_element?(lv, "#customer_default_currency_id-errors", "is invalid")
      assert CRM.list_customers(org.id) == []
    end

    test "editing: a non-UUID default currency id is refused, the customer is unchanged", %{
      conn: conn,
      org: org
    } do
      customer = customer_fixture(org, %{"name" => "Original"})
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/customers/#{customer.id}/edit")

      render_submit(lv, "save", %{
        "customer" => %{"name" => "Renamed", "default_currency_id" => "nope"}
      })

      assert has_element?(lv, "#customer_default_currency_id-errors", "is invalid")
      assert CRM.get_customer!(customer.id, org.id).name == "Original"
    end
  end
end
