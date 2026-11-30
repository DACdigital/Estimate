defmodule EstimateWeb.InviteLive.AcceptTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.Invite
  alias Estimate.Organizations
  alias Estimate.Repo

  @password "a_valid_password!"

  setup do
    %{user: inviter, organization: org} = user_with_organization_fixture()
    %{inviter: inviter, org: org}
  end

  defp expire(invite) do
    past = DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.truncate(:second)
    invite |> Ecto.Changeset.change(expires_at: past) |> Repo.update!()
  end

  defp register_form(lv, attrs),
    do: form(lv, ~s(form[phx-submit="register_and_accept"]), user: attrs)

  describe "logged-out visitor" do
    test "sees the registration form with the invite's e-mail pre-filled and read-only",
         %{conn: conn, inviter: inviter, org: org} do
      invite = invite_fixture(org, inviter, %{email: "invited@example.com", role: "member"})

      {:ok, lv, html} = live(conn, ~p"/invites/#{invite.token}")

      assert html =~ "Join #{org.name}"
      assert has_element?(lv, ~s(#registration_form input[name="user[email]"][readonly]))
      assert has_element?(lv, ~s(input[name="user[email]"][value="invited@example.com"]))
      refute has_element?(lv, ~s(button[phx-click="accept_invite"]))
    end

    test "registering joins with the invited role and marks the invite accepted",
         %{conn: conn, inviter: inviter, org: org} do
      invite = invite_fixture(org, inviter, %{email: "invited@example.com", role: "admin"})
      {:ok, lv, _} = live(conn, ~p"/invites/#{invite.token}")

      lv
      |> register_form(%{name: "Newbie", email: "invited@example.com", password: @password})
      |> render_submit()

      assert_redirect(lv, ~p"/users/log_in")
      user = Accounts.get_user_by_email("invited@example.com")
      assert Organizations.get_user_membership(user.id, org.id).role == "admin"
      assert Repo.get!(Invite, invite.id).accepted_at
    end

    test "an invite without an e-mail lets the visitor choose theirs and leaves it editable",
         %{conn: conn, inviter: inviter, org: org} do
      {:ok, invite} =
        %Invite{}
        |> Invite.code_changeset(%{
          organization_id: org.id,
          role: "member",
          invited_by_id: inviter.id
        })
        |> Repo.insert()

      {:ok, lv, _} = live(conn, ~p"/invites/#{invite.token}")
      refute has_element?(lv, ~s(input[name="user[email]"][readonly]))

      lv
      |> register_form(%{name: "Free", email: "chosen@example.com", password: @password})
      |> render_submit()

      user = Accounts.get_user_by_email("chosen@example.com")
      assert Organizations.get_user_membership(user.id, org.id)
    end

    test "invalid fields are shown on change and on submit; nothing is created",
         %{conn: conn, inviter: inviter, org: org} do
      invite = invite_fixture(org, inviter, %{email: "invited@example.com"})
      {:ok, lv, _} = live(conn, ~p"/invites/#{invite.token}")

      html =
        lv
        |> register_form(%{name: "", email: "invited@example.com", password: "short"})
        |> render_change()

      assert html =~ "should be at least"

      html =
        lv
        |> register_form(%{name: "N", email: "invited@example.com", password: "short"})
        |> render_submit()

      assert html =~ "should be at least"
      refute Accounts.get_user_by_email("invited@example.com")
      refute Repo.get!(Invite, invite.id).accepted_at
    end

    test "an account that already exists for the invited e-mail is refused, invite stays open",
         %{conn: conn, inviter: inviter, org: org} do
      existing = user_fixture()
      invite = invite_fixture(org, inviter, %{email: existing.email})
      {:ok, lv, _} = live(conn, ~p"/invites/#{invite.token}")

      html =
        lv
        |> register_form(%{name: "Dup", email: existing.email, password: @password})
        |> render_submit()

      assert html =~ "has already been taken"
      refute Organizations.get_user_membership(existing.id, org.id)
      refute Repo.get!(Invite, invite.id).accepted_at
    end

    test "an invite that expires between page load and submit rolls the new user back",
         %{conn: conn, inviter: inviter, org: org} do
      invite = invite_fixture(org, inviter, %{email: "late@example.com"})
      {:ok, lv, _} = live(conn, ~p"/invites/#{invite.token}")
      expire(invite)

      lv
      |> register_form(%{name: "Late", email: "late@example.com", password: @password})
      |> render_submit()

      flash = assert_redirect(lv, ~p"/")
      assert flash["error"] =~ "Could not accept invitation"
      refute Accounts.get_user_by_email("late@example.com")
    end

    test "the sign-in link carries the invite URL as return_to",
         %{conn: conn, inviter: inviter, org: org} do
      invite = invite_fixture(org, inviter)
      {:ok, lv, _} = live(conn, ~p"/invites/#{invite.token}")

      return_to = URI.encode_www_form("/invites/#{invite.token}")
      assert has_element?(lv, ~s(a[href="/users/log_in?return_to=#{return_to}"]))
    end
  end

  describe "logged-in user" do
    test "matching e-mail accepts, becomes member with the invited role and lands in the org",
         %{conn: conn, inviter: inviter, org: org} do
      user = user_fixture()
      invite = invite_fixture(org, inviter, %{email: user.email, role: "admin"})
      {:ok, lv, html} = live(log_in_user(conn, user), ~p"/invites/#{invite.token}")

      assert html =~ user.email
      refute has_element?(lv, ~s(form[phx-submit="register_and_accept"]))

      lv |> element("button", "Accept Invitation") |> render_click()

      flash = assert_redirect(lv, ~p"/org/#{org.id}")
      assert flash["info"] =~ "Joined #{org.name}"
      assert Organizations.get_user_membership(user.id, org.id).role == "admin"
      assert Repo.get!(Invite, invite.id).accepted_at
    end

    test "an e-mail-less invite can be accepted by any signed-in user",
         %{conn: conn, inviter: inviter, org: org} do
      user = user_fixture()
      {:ok, invite} = Organizations.create_invite_code(org.id, "member", inviter.id)
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/invites/#{invite.token}")

      lv |> element("button", "Accept Invitation") |> render_click()

      assert_redirect(lv, ~p"/org/#{org.id}")
      assert Organizations.get_user_membership(user.id, org.id)
    end

    test "mismatching e-mail is refused with a flash and no membership",
         %{conn: conn, inviter: inviter, org: org} do
      outsider = user_fixture()
      invite = invite_fixture(org, inviter, %{email: "someone-else@example.com"})
      {:ok, lv, _} = live(log_in_user(conn, outsider), ~p"/invites/#{invite.token}")

      html = lv |> element("button", "Accept Invitation") |> render_click()

      assert html =~ "different email address"
      refute Organizations.get_user_membership(outsider.id, org.id)
      refute Repo.get!(Invite, invite.id).accepted_at
    end

    test "already a member: friendly notice, role untouched, invite not consumed",
         %{conn: conn, inviter: inviter, org: org} do
      member = user_fixture()
      membership_fixture(member, org, "member")
      invite = invite_fixture(org, inviter, %{email: member.email, role: "admin"})
      {:ok, lv, _} = live(log_in_user(conn, member), ~p"/invites/#{invite.token}")

      lv |> element("button", "Accept Invitation") |> render_click()

      flash = assert_redirect(lv, ~p"/org/#{org.id}")
      assert flash["info"] =~ "already a member"
      assert Organizations.get_user_membership(member.id, org.id).role == "member"
      refute Repo.get!(Invite, invite.id).accepted_at
    end

    test "an invite that expires after page load is refused with a flash",
         %{conn: conn, inviter: inviter, org: org} do
      user = user_fixture()
      invite = invite_fixture(org, inviter, %{email: user.email})
      {:ok, lv, _} = live(log_in_user(conn, user), ~p"/invites/#{invite.token}")
      expire(invite)

      html = lv |> element("button", "Accept Invitation") |> render_click()

      assert html =~ "Could not accept invitation."
      refute Organizations.get_user_membership(user.id, org.id)
    end
  end

  describe "unusable links" do
    test "expired invite shows the invalid state with no form",
         %{conn: conn, inviter: inviter, org: org} do
      invite = invite_fixture(org, inviter) |> expire()
      {:ok, lv, html} = live(conn, ~p"/invites/#{invite.token}")

      assert html =~ "Invalid Invitation"
      refute has_element?(lv, "#registration_form")
    end

    test "already accepted invite shows the invalid state, even to a signed-in user",
         %{conn: conn, inviter: inviter, org: org} do
      user = user_fixture()
      invite = invite_fixture(org, inviter, %{email: user.email})
      {:ok, _} = Organizations.accept_invite(invite, user)

      {:ok, lv, html} = live(log_in_user(conn, user), ~p"/invites/#{invite.token}")

      assert html =~ "Invalid Invitation"
      refute has_element?(lv, ~s(button[phx-click="accept_invite"]))
    end

    test "unknown token shows the invalid state", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/invites/no-such-token")

      assert html =~ "Invalid Invitation"
      refute has_element?(lv, "#registration_form")
    end
  end
end
