defmodule EstimateWeb.UserLive.RegistrationTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.Invite
  alias Estimate.Accounts.Organization
  alias Estimate.Organizations
  alias Estimate.Repo

  @user %{name: "Reg User", email: "reg-user@example.com", password: "a_valid_password!"}

  defp toggle_invite(lv),
    do: lv |> element(~s(input[phx-click="toggle_invite_code"])) |> render_click()

  defp submit(lv, attrs), do: lv |> form("#registration_form", attrs) |> render_submit()

  describe "with a new organization" do
    test "creates the user as owner of a new org and arms the login auto-POST", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/users/register")

      form = form(lv, "#registration_form", user: @user, organization: %{name: "Fresh Org"})

      html = render_submit(form)
      assert html =~ "phx-trigger-action"

      conn = follow_trigger_action(form, conn)
      assert get_session(conn, :user_token)

      user = Accounts.get_user_by_email(@user.email)

      assert [{%Organization{name: "Fresh Org"}, "owner"}] =
               Organizations.list_user_organizations(user.id)
    end

    test "duplicate e-mail is refused on the e-mail field and creates no second org",
         %{conn: conn} do
      existing = user_fixture()
      orgs_before = Repo.aggregate(Organization, :count)
      {:ok, lv, _} = live(conn, ~p"/users/register")

      html =
        submit(lv,
          user: %{@user | email: existing.email},
          organization: %{name: "Dup Org"}
        )

      assert html =~ "has already been taken"
      assert html =~ "Oops, something went wrong"
      refute html =~ "phx-trigger-action"
      assert Repo.aggregate(Organization, :count) == orgs_before
    end

    test "invalid user fields show a per-field error and persist nothing", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/users/register")

      html =
        submit(lv,
          user: %{name: "X", email: "not-an-email", password: "short"},
          organization: %{name: "Some Org"}
        )

      assert html =~ "must have the @ sign and no spaces"
      assert html =~ "should be at least"
      refute Accounts.get_user_by_email("not-an-email")
    end

    test "blank organization name is refused and the user is not created", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/users/register")

      html = submit(lv, user: @user, organization: %{name: ""})

      assert html =~ "can&#39;t be blank"
      assert html =~ "Oops, something went wrong"
      refute Accounts.get_user_by_email(@user.email)
    end

    test "live validation shows e-mail and organization errors before submit", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/users/register")

      html =
        lv
        |> form("#registration_form",
          user: %{name: "X", email: "bad", password: "pw"},
          organization: %{name: ""}
        )
        |> render_change()

      assert html =~ "must have the @ sign and no spaces"
      assert html =~ "can&#39;t be blank"
      refute Accounts.get_user_by_email("bad")
    end
  end

  describe "with an invite code" do
    setup do
      %{user: inviter, organization: org} = user_with_organization_fixture()
      {:ok, invite} = Organizations.create_invite_code(org.id, "admin", inviter.id)
      %{inviter: inviter, org: org, invite: invite}
    end

    test "toggle swaps the organization-name field for the code field and back", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/users/register")
      assert has_element?(lv, ~s(input[name="organization[name]"]))
      refute has_element?(lv, ~s(input[name="invite_code"]))

      toggle_invite(lv)
      assert has_element?(lv, ~s(input[name="invite_code"]))
      refute has_element?(lv, ~s(input[name="organization[name]"]))

      toggle_invite(lv)
      assert has_element?(lv, ~s(input[name="organization[name]"]))
    end

    test "a valid code creates the user with the invited role and no new org",
         %{conn: conn, org: org, invite: invite} do
      {:ok, lv, _} = live(conn, ~p"/users/register")
      toggle_invite(lv)

      html = submit(lv, user: @user, invite_code: invite.code)
      assert html =~ "phx-trigger-action"

      user = Accounts.get_user_by_email(@user.email)
      assert Organizations.get_user_membership(user.id, org.id).role == "admin"

      assert [{%Organization{id: org_id}, "admin"}] =
               Organizations.list_user_organizations(user.id)

      assert org_id == org.id
      assert Repo.get!(Invite, invite.id).accepted_at
    end

    test "the code is matched case-insensitively", %{conn: conn, org: org, invite: invite} do
      {:ok, lv, _} = live(conn, ~p"/users/register")
      toggle_invite(lv)

      submit(lv, user: @user, invite_code: String.downcase(invite.code))

      user = Accounts.get_user_by_email(@user.email)
      assert Organizations.get_user_membership(user.id, org.id)
    end

    test "an unknown code shows the error, keeps the typed code and creates no user",
         %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/users/register")
      toggle_invite(lv)

      html = submit(lv, user: @user, invite_code: "ZZZZZZZZ")

      assert html =~ "Invalid or expired invite code"
      assert has_element?(lv, ~s(input[name="invite_code"][value="ZZZZZZZZ"]))
      refute Accounts.get_user_by_email(@user.email)
    end

    test "an expired code is refused and creates no user", %{conn: conn, invite: invite} do
      past = DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.truncate(:second)
      invite |> Ecto.Changeset.change(expires_at: past) |> Repo.update!()

      {:ok, lv, _} = live(conn, ~p"/users/register")
      toggle_invite(lv)
      html = submit(lv, user: @user, invite_code: invite.code)

      assert html =~ "Invalid or expired invite code"
      refute Accounts.get_user_by_email(@user.email)
    end

    test "an already-used code is refused", %{conn: conn, org: org, invite: invite} do
      other = user_fixture()
      {:ok, _} = Organizations.accept_invite(invite, other)

      {:ok, lv, _} = live(conn, ~p"/users/register")
      toggle_invite(lv)
      html = submit(lv, user: @user, invite_code: invite.code)

      assert html =~ "Invalid or expired invite code"
      refute Accounts.get_user_by_email(@user.email)
      # inviter (owner) + `other`
      assert length(Organizations.list_organization_members(org.id)) == 2
    end

    test "a code bound to another e-mail cannot be redeemed by a new account: rolled back",
         %{conn: conn, invite: invite} do
      invite |> Ecto.Changeset.change(email: "someone-else@example.com") |> Repo.update!()

      {:ok, lv, _} = live(conn, ~p"/users/register")
      toggle_invite(lv)
      html = submit(lv, user: @user, invite_code: invite.code)

      assert html =~ "Could not join organization"
      refute Accounts.get_user_by_email(@user.email)
      refute Repo.get!(Invite, invite.id).accepted_at
    end

    test "invalid user fields with a valid code show field errors and leave the code unused",
         %{conn: conn, invite: invite} do
      {:ok, lv, _} = live(conn, ~p"/users/register")
      toggle_invite(lv)

      html = submit(lv, user: %{@user | email: "nope"}, invite_code: invite.code)

      assert html =~ "must have the @ sign and no spaces"
      refute Repo.get!(Invite, invite.id).accepted_at
    end

    test "live validation keeps the typed code in the field", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/users/register")
      toggle_invite(lv)

      lv
      |> form("#registration_form",
        user: %{name: "N", email: "n@example.com", password: "xxxxxxxxxx"},
        invite_code: "ABCD2345"
      )
      |> render_change()

      assert has_element?(lv, ~s(input[name="invite_code"][value="ABCD2345"]))
    end
  end
end
