defmodule EstimateWeb.OrgAuthTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures

  alias Estimate.Accounts.User
  alias Estimate.{Organizations, Repo}
  alias EstimateWeb.OrgAuth

  defp bare_socket(assigns) do
    %Phoenix.LiveView.Socket{
      assigns: Map.merge(%{__changed__: %{}, flash: %{}, current_user: nil}, assigns)
    }
  end

  defp set_deadline(membership, deadline) do
    membership |> Ecto.Changeset.change(totp_required_by: deadline) |> Repo.update!()
  end

  defp days_from_now(days) do
    DateTime.utc_now() |> DateTime.add(days * 86_400, :second) |> DateTime.truncate(:second)
  end

  # Redirect target and flash text of a refused mount.
  defp refusal(conn, path) do
    result = live(conn, path)
    assert {:error, {:redirect, %{to: to}}} = result
    {:ok, followed} = follow_redirect(result, conn)
    {to, Phoenix.Flash.get(followed.assigns.flash, :error)}
  end

  describe "activity touch on org mount" do
    test "updates last activity synchronously during mount (no detached DB task)", %{conn: conn} do
      %{user: user, organization: org} = user_with_organization_fixture()
      assert is_nil(user.last_org_id)

      {:ok, _lv, _html} = live(log_in_user(conn, user), ~p"/org/#{org.id}")

      # With inline execution in the test env, the activity update has already
      # committed by the time mount returns — no reliance on a detached, unsandboxed
      # Task racing the SQL sandbox. A bare Task.start would leave this unset here.
      reloaded = Repo.get!(User, user.id)
      assert reloaded.last_org_id == org.id
      assert reloaded.last_active_at != nil
    end
  end

  # The compile-time route check is a runtime-callable hook; calling it makes
  # Phoenix warn about any ~p"..." in the module that no longer matches the router.
  test "every verified route in the module still exists in the router" do
    warnings =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        EstimateWeb.OrgAuth.__phoenix_verify_routes__(EstimateWeb.OrgAuth)
      end)

    assert warnings == ""
  end

  describe ":ensure_org_member" do
    test "a member mounts and gets the organization and membership assigned", %{conn: conn} do
      %{user: user, organization: org, membership: membership} = user_with_organization_fixture()

      {:ok, lv, _html} = live(log_in_user(conn, user), ~p"/org/#{org.id}")

      assigns = :sys.get_state(lv.pid).socket.assigns
      assert assigns.current_organization.id == org.id
      assert assigns.current_membership.id == membership.id
      assert assigns.org_id == org.id
      refute Map.has_key?(assigns, :totp_enforcement_deadline)
    end

    test "a user who is not a member of the organization is turned away", %{conn: conn} do
      %{organization: foreign_org} = user_with_organization_fixture()
      outsider = user_fixture()

      assert {"/organizations", "You don't have access to this organization."} ==
               refusal(log_in_user(conn, outsider), ~p"/org/#{foreign_org.id}")
    end

    test "membership of a different organization does not grant access", %{conn: conn} do
      %{user: user} = user_with_organization_fixture()
      %{organization: foreign_org} = user_with_organization_fixture()

      assert {"/organizations", "You don't have access to this organization."} ==
               refusal(log_in_user(conn, user), ~p"/org/#{foreign_org.id}/roles")
    end

    test "an organization id that does not exist is turned away", %{conn: conn} do
      user = user_fixture()

      assert {"/organizations", "You don't have access to this organization."} ==
               refusal(log_in_user(conn, user), ~p"/org/#{Ecto.UUID.generate()}")
    end

    test "an anonymous visitor never reaches the hook: bounced to log in", %{conn: conn} do
      %{organization: org} = user_with_organization_fixture()

      assert {:error, {:redirect, %{to: "/users/log_in"}}} = live(conn, ~p"/org/#{org.id}")
    end

    # The router always supplies org_id and an authenticated user, so this
    # defensive branch cannot be reached through a route.
    test "direct: a missing user or org id is refused with 'Organization not found.'" do
      assert {:halt, no_user} =
               OrgAuth.on_mount(
                 :ensure_org_member,
                 %{"org_id" => Ecto.UUID.generate()},
                 %{},
                 bare_socket(%{})
               )

      assert no_user.redirected == {:redirect, %{to: ~p"/organizations", status: 302}}
      assert no_user.assigns.flash == %{"error" => "Organization not found."}

      user = user_fixture()

      assert {:halt, no_org} =
               OrgAuth.on_mount(:ensure_org_member, %{}, %{}, bare_socket(%{current_user: user}))

      assert no_org.redirected == {:redirect, %{to: ~p"/organizations", status: 302}}
      assert no_org.assigns.flash == %{"error" => "Organization not found."}
    end
  end

  describe "organization-enforced two-factor deadline" do
    setup %{conn: conn} do
      %{user: owner, organization: org} = user_with_organization_fixture()
      member = user_fixture()
      membership = membership_fixture(member, org)
      %{conn: conn, org: org, owner: owner, member: member, membership: membership}
    end

    test "set_2fa_deadline_if_needed sets a deadline for enforcing orgs only", %{
      org: org,
      membership: membership
    } do
      assert {:ok, same} = Organizations.set_2fa_deadline_if_needed(membership, org)
      assert is_nil(same.totp_required_by)

      enforcing = %{org | enforce_2fa: true, enforce_2fa_grace_period_days: 7}

      assert {:ok, with_deadline} =
               Organizations.set_2fa_deadline_if_needed(membership, enforcing)

      assert DateTime.diff(with_deadline.totp_required_by, DateTime.utc_now(), :day) in 6..7
    end

    test "deadline in the future: member may enter and sees the banner", %{
      conn: conn,
      org: org,
      member: member,
      membership: membership
    } do
      deadline = days_from_now(5)
      set_deadline(membership, deadline)

      {:ok, lv, _html} = live(log_in_user(conn, member), ~p"/org/#{org.id}")

      assert :sys.get_state(lv.pid).socket.assigns.totp_enforcement_deadline == deadline
      assert has_element?(lv, "#totp-enforcement-banner")
    end

    test "deadline passed and no TOTP: refused, sent to 2FA setup", %{
      conn: conn,
      org: org,
      member: member,
      membership: membership
    } do
      set_deadline(membership, days_from_now(-1))

      assert {"/account/two-factor/setup",
              "Your organization requires two-factor authentication."} ==
               refusal(log_in_user(conn, member), ~p"/org/#{org.id}")
    end

    test "deadline passed on a deep link is refused the same way", %{
      conn: conn,
      org: org,
      member: member,
      membership: membership
    } do
      set_deadline(membership, days_from_now(-30))

      assert {"/account/two-factor/setup", _} =
               refusal(log_in_user(conn, member), ~p"/org/#{org.id}/roles")
    end

    test "deadline passed but TOTP enabled: allowed, no banner", %{conn: conn, org: org} do
      %{user: member} = user_with_totp_fixture()
      membership = membership_fixture(member, org)
      set_deadline(membership, days_from_now(-1))

      {:ok, lv, _html} = live(log_in_user(conn, member), ~p"/org/#{org.id}")

      refute Map.has_key?(:sys.get_state(lv.pid).socket.assigns, :totp_enforcement_deadline)
      refute has_element?(lv, "#totp-enforcement-banner")
    end

    test "no deadline at all: allowed, no banner", %{conn: conn, org: org, member: member} do
      {:ok, lv, _html} = live(log_in_user(conn, member), ~p"/org/#{org.id}")

      refute has_element?(lv, "#totp-enforcement-banner")
    end
  end

  # :load_org_if_present is not wired into the router, so it is exercised directly.
  describe ":load_org_if_present (direct)" do
    test "a member gets the organization context assigned" do
      %{user: user, organization: org, membership: membership} = user_with_organization_fixture()

      assert {:cont, socket} =
               OrgAuth.on_mount(
                 :load_org_if_present,
                 %{"org_id" => org.id},
                 %{},
                 bare_socket(%{current_user: user})
               )

      assert socket.assigns.current_organization.id == org.id
      assert socket.assigns.current_membership.id == membership.id
      assert socket.assigns.org_id == org.id
    end

    test "a non-member continues WITHOUT any organization assigned" do
      %{organization: org} = user_with_organization_fixture()
      outsider = user_fixture()

      assert {:cont, socket} =
               OrgAuth.on_mount(
                 :load_org_if_present,
                 %{"org_id" => org.id},
                 %{},
                 bare_socket(%{current_user: outsider})
               )

      refute Map.has_key?(socket.assigns, :current_organization)
      refute Map.has_key?(socket.assigns, :current_membership)
    end

    test "no org id or no user: continues untouched" do
      %{organization: org} = user_with_organization_fixture()

      assert {:cont, s1} =
               OrgAuth.on_mount(
                 :load_org_if_present,
                 %{},
                 %{},
                 bare_socket(%{current_user: user_fixture()})
               )

      refute Map.has_key?(s1.assigns, :current_organization)

      assert {:cont, s2} =
               OrgAuth.on_mount(
                 :load_org_if_present,
                 %{"org_id" => org.id},
                 %{},
                 bare_socket(%{})
               )

      refute Map.has_key?(s2.assigns, :current_organization)
    end
  end
end
