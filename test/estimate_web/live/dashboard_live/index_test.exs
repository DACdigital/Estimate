defmodule EstimateWeb.DashboardLive.IndexTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures

  describe "empty org" do
    setup :register_and_log_in_org_owner

    test "shows zero counts and the no-estimations notices", %{conn: conn, org: org} do
      {:ok, lv, html} = live(conn, ~p"/org/#{org.id}")

      assert has_element?(lv, ~s(a[href="/org/#{org.id}/customers"]), "0")
      assert has_element?(lv, ~s(a[href="/org/#{org.id}/projects"]), "0")
      assert length(String.split(html, "No estimations yet")) == 3
    end
  end

  describe "counts" do
    setup :register_and_log_in_org_owner

    test "customer count reflects this org only", %{conn: conn, org: org} do
      customer_fixture(org)
      customer_fixture(org)
      %{organization: other} = user_with_organization_fixture()
      customer_fixture(other)

      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}")

      assert has_element?(lv, ~s(a[href="/org/#{org.id}/customers"]), "2")
    end
  end

  describe "quality watchtower" do
    test "is shown to org admins", %{conn: conn} do
      %{user: owner, organization: org} = user_with_organization_fixture()

      {:ok, lv, _html} = live(log_in_user(conn, owner), ~p"/org/#{org.id}")

      assert has_element?(lv, "h2", "Quality Watchtower")
    end

    test "is hidden from plain members", %{conn: conn} do
      %{organization: org} = user_with_organization_fixture()
      member = user_fixture()
      membership_fixture(member, org, "member")

      {:ok, lv, _html} = live(log_in_user(conn, member), ~p"/org/#{org.id}")

      refute has_element?(lv, "h2", "Quality Watchtower")
      refute has_element?(lv, ~s(a[href="/org/#{org.id}/settings/members"]))
    end
  end
end
