defmodule EstimateWeb.CustomerLive.ShowAuthzTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.{AccountsFixtures, CRMFixtures}

  defp assigns(lv), do: :sys.get_state(lv.pid).socket.assigns

  test "non-admin member cannot open the delete confirmation", %{conn: conn} do
    %{user: owner, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org)
    member = user_fixture()
    _ = membership_fixture(member, org, "member")
    _ = owner

    {:ok, lv, _} = live(log_in_user(conn, member), ~p"/org/#{org.id}/customers/#{customer.id}")
    render_click(lv, "confirm_delete", %{})

    refute assigns(lv).deleting_customer
    assert render(lv) =~ "Not authorized"
  end

  test "the Edit link is shown to an admin and hidden from a plain member", %{conn: conn} do
    %{user: owner, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org)
    member = user_fixture()
    _ = membership_fixture(member, org, "member")
    path = ~p"/org/#{org.id}/customers/#{customer.id}"

    {:ok, admin_lv, _} = live(log_in_user(conn, owner), path)
    assert has_element?(admin_lv, "#edit-customer")

    {:ok, member_lv, _} = live(log_in_user(build_conn(), member), path)
    refute has_element?(member_lv, "#edit-customer")
  end

  test "org admin CAN open the delete confirmation (positive control)", %{conn: conn} do
    %{user: owner, organization: org} = user_with_organization_fixture()
    customer = customer_fixture(org)

    {:ok, lv, _} = live(log_in_user(conn, owner), ~p"/org/#{org.id}/customers/#{customer.id}")
    render_click(lv, "confirm_delete", %{})

    assert assigns(lv).deleting_customer == true
  end
end
