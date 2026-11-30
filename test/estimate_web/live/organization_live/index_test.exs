defmodule EstimateWeb.OrganizationLive.IndexTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts.Invite
  alias Estimate.Organizations
  alias Estimate.Repo

  defp join_form(lv, code), do: form(lv, ~s(form[phx-submit="join_with_code"]), code: code)
  defp org_form(lv, name), do: form(lv, "#org-form", organization: %{name: name})
  defp assigns(lv), do: :sys.get_state(lv.pid).socket.assigns

  describe "list" do
    test "shows each of the user's orgs with their role, and none of anyone else's", %{conn: conn} do
      %{user: user, organization: owned} = user_with_organization_fixture()
      %{organization: foreign} = user_with_organization_fixture()
      joined = organization_fixture(%{name: "Joined Org"})
      membership_fixture(user, joined, "admin")

      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations")

      assert has_element?(lv, ~s(a[href="/org/#{owned.id}"]), "owner")
      assert has_element?(lv, ~s(a[href="/org/#{joined.id}"]), "admin")
      refute has_element?(lv, ~s(a[href="/org/#{foreign.id}"]))
      refute render(lv) =~ "not a member of any organization"
    end

    test "a user without organizations sees the empty state", %{conn: conn} do
      {:ok, lv, html} = live(log_in_user(conn, user_fixture()), ~p"/organizations")

      assert html =~ "not a member of any organization yet"
      refute has_element?(lv, ~s(a[href^="/org/"]))
    end

    test "choosing an org opens that org's dashboard with it as the context", %{conn: conn} do
      %{user: user, organization: first} = user_with_organization_fixture()
      second = organization_fixture(%{name: "Second Org"})
      membership_fixture(user, second, "member")

      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations")

      {:ok, dash, html} =
        lv
        |> element(~s(a[href="/org/#{second.id}"]))
        |> render_click()
        |> follow_redirect(conn |> log_in_user(user))

      assert html =~ "Dashboard"
      assert assigns(dash).org_id == second.id
      assert assigns(dash).current_membership.role == "member"
      refute assigns(dash).org_id == first.id
    end

    test "an org the user does not belong to cannot be entered by URL", %{conn: conn} do
      %{organization: foreign} = user_with_organization_fixture()
      outsider = user_fixture()

      assert {:error, {kind, %{to: to}}} =
               live(log_in_user(conn, outsider), ~p"/org/#{foreign.id}")

      assert kind in [:redirect, :live_redirect]
      refute to == ~p"/org/#{foreign.id}"
    end
  end

  describe "create organization" do
    test "valid name creates the org with the user as owner and opens it", %{conn: conn} do
      user = user_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations/new")
      assert has_element?(lv, "#new-org-modal")

      lv |> org_form("Brand New Org") |> render_submit()

      assert [{org, "owner"}] = Organizations.list_user_organizations(user.id)
      assert org.name == "Brand New Org"
      flash = assert_redirect(lv, ~p"/org/#{org.id}")
      assert flash["info"] =~ "Organization created"
    end

    test "too short and blank names are refused with an error and create nothing",
         %{conn: conn} do
      user = user_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations/new")

      html = lv |> org_form("x") |> render_submit()
      assert html =~ "should be at least 2 character"

      html = lv |> org_form("") |> render_submit()
      assert html =~ "can&#39;t be blank"

      assert Organizations.list_user_organizations(user.id) == []
    end

    test "live validation shows the error before submit", %{conn: conn} do
      {:ok, lv, _} = live(log_in_user(conn, user_fixture()), ~p"/organizations/new")

      html = lv |> org_form("x") |> render_change()

      assert html =~ "should be at least 2 character"
    end

    test "the modal exists only on /organizations/new", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())

      {:ok, lv, _} = live(conn, ~p"/organizations")
      refute has_element?(lv, "#new-org-modal")

      lv |> element(~s(a[href="/organizations/new"])) |> render_click()
      assert_patch(lv, ~p"/organizations/new")
      assert has_element?(lv, "#new-org-modal")
    end
  end

  describe "join with code" do
    setup do
      %{user: inviter, organization: org} = user_with_organization_fixture()
      {:ok, invite} = Organizations.create_invite_code(org.id, "admin", inviter.id)
      %{org: org, invite: invite}
    end

    test "a valid code joins with the invited role and opens the org",
         %{conn: conn, org: org, invite: invite} do
      user = user_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations")

      lv |> join_form(invite.code) |> render_submit()

      flash = assert_redirect(lv, ~p"/org/#{org.id}")
      assert flash["info"] =~ "Joined #{org.name}"
      assert Organizations.get_user_membership(user.id, org.id).role == "admin"
      assert Repo.get!(Invite, invite.id).accepted_at
    end

    test "an unknown code is refused, keeps the typed code and creates no membership",
         %{conn: conn, org: org} do
      user = user_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations")

      html = lv |> join_form("NOPE2345") |> render_submit()

      assert html =~ "Invalid or expired invite code"
      assert has_element?(lv, ~s(input[name="code"][value="NOPE2345"]))
      refute Organizations.get_user_membership(user.id, org.id)
    end

    test "an expired code is refused", %{conn: conn, org: org, invite: invite} do
      past = DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.truncate(:second)
      invite |> Ecto.Changeset.change(expires_at: past) |> Repo.update!()
      user = user_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations")

      html = lv |> join_form(invite.code) |> render_submit()

      assert html =~ "Invalid or expired invite code"
      refute Organizations.get_user_membership(user.id, org.id)
    end

    test "a code bound to another e-mail is refused with a generic error",
         %{conn: conn, org: org, invite: invite} do
      invite |> Ecto.Changeset.change(email: "someone-else@example.com") |> Repo.update!()
      user = user_fixture()
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations")

      html = lv |> join_form(invite.code) |> render_submit()

      assert html =~ "Could not join with this code"
      assert has_element?(lv, ~s(input[name="code"][value="#{invite.code}"]))
      refute Organizations.get_user_membership(user.id, org.id)
      refute Repo.get!(Invite, invite.id).accepted_at
    end

    test "joining an org you are already in keeps your role and does not consume the code",
         %{conn: conn, org: org, invite: invite} do
      user = user_fixture()
      membership_fixture(user, org, "member")
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/organizations")

      lv |> join_form(invite.code) |> render_submit()

      flash = assert_redirect(lv, ~p"/org/#{org.id}")
      assert flash["info"] =~ "already a member"
      assert Organizations.get_user_membership(user.id, org.id).role == "member"
      refute Repo.get!(Invite, invite.id).accepted_at
    end
  end
end
