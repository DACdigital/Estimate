defmodule EstimateWeb.SettingsLive.IndexTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures
  import Estimate.PortfolioFixtures

  alias Estimate.Accounts.{Membership, Organization}
  alias Estimate.Organizations
  alias Estimate.Repo

  setup :register_and_log_in_org_owner

  defp settings_path(org), do: ~p"/org/#{org.id}/settings"

  defp member_conn(org, role \\ "member") do
    member = user_fixture()
    membership = membership_fixture(member, org, role)
    %{member: member, membership: membership, member_conn: log_in_user(build_conn(), member)}
  end

  describe "organization name (admin)" do
    test "renames the organization", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, settings_path(org))

      html =
        lv
        |> form("#org-form", %{"organization" => %{"name" => "Renamed Org"}})
        |> render_submit()

      assert html =~ "Organization updated successfully"
      assert Repo.reload!(org).name == "Renamed Org"
      assert has_element?(lv, "input[name='organization[name]'][value='Renamed Org']")
    end

    test "validate shows the error live; an invalid save changes nothing", %{
      conn: conn,
      org: org
    } do
      {:ok, lv, _} = live(conn, settings_path(org))

      html = lv |> form("#org-form", %{"organization" => %{"name" => "x"}}) |> render_change()
      assert html =~ "should be at least 2 character"

      html = lv |> form("#org-form", %{"organization" => %{"name" => "x"}}) |> render_submit()
      assert html =~ "should be at least 2 character"
      refute html =~ "Organization updated successfully"
      assert Repo.reload!(org).name == org.name
    end
  end

  describe "organization name length hint" do
    test "the hint states the limit the validation enforces", %{conn: conn, org: org} do
      max = Organization.name_max_length()
      {:ok, lv, _} = live(conn, settings_path(org))

      assert has_element?(lv, "#org-name-hint", "#{max} characters at maximum")

      ok_name = String.duplicate("a", max)
      lv |> form("#org-form", %{"organization" => %{"name" => ok_name}}) |> render_submit()
      assert Repo.reload!(org).name == ok_name

      too_long = ok_name <> "a"

      html =
        lv |> form("#org-form", %{"organization" => %{"name" => too_long}}) |> render_submit()

      assert html =~ "should be at most #{max} character"
      assert Repo.reload!(org).name == ok_name
    end

    test "the limit is 100 (not the 32 the hint used to claim)" do
      assert Organization.name_max_length() == 100
    end
  end

  describe "security settings (admin)" do
    test "enabling 2FA enforcement sets the grace period and deadlines for members without 2FA",
         %{conn: conn, org: org} do
      %{member: member} = member_conn(org)
      {:ok, lv, html} = live(conn, settings_path(org))
      refute html =~ "Grace period (days)"

      lv
      |> element("input[type=checkbox][name='security[enforce_2fa]']")
      |> render_change(%{"security" => %{"enforce_2fa" => "true"}})

      assert has_element?(lv, "input[name='security[enforce_2fa_grace_period_days]']")

      html =
        lv
        |> form("#security-settings-form", %{
          "security" => %{"enforce_2fa" => "true", "enforce_2fa_grace_period_days" => "14"}
        })
        |> render_submit()

      assert html =~ "Security settings saved"
      # owner + member, neither has 2FA
      assert html =~ "members don&#39;t"

      saved = Repo.reload!(org)
      assert saved.enforce_2fa
      assert saved.enforce_2fa_grace_period_days == 14

      m = Repo.get_by!(Membership, user_id: member.id, organization_id: org.id)
      assert m.totp_required_by
      assert DateTime.diff(m.totp_required_by, DateTime.utc_now(), :day) in 13..14
    end

    test "the warning counts only members without 2FA and singularises", %{conn: conn, org: org} do
      %{user: with_totp} = user_with_totp_fixture()
      membership_fixture(with_totp, org, "member")
      {:ok, _} = Organizations.update_security_settings(org, %{"enforce_2fa" => "true"})

      {:ok, _lv, html} = live(conn, settings_path(org))

      # only the owner lacks 2FA
      assert html =~ "member doesn&#39;t"
      refute html =~ "members don&#39;t"
    end

    test "disabling enforcement clears the deadlines", %{conn: conn, org: org} do
      %{member: member} = member_conn(org)
      {:ok, org} = Organizations.update_security_settings(org, %{"enforce_2fa" => "true"})
      assert Repo.get_by!(Membership, user_id: member.id).totp_required_by

      {:ok, lv, _} = live(conn, settings_path(org))

      lv
      |> element("input[type=checkbox][name='security[enforce_2fa]']")
      |> render_change(%{"security" => %{"enforce_2fa" => "false"}})

      refute has_element?(lv, "input[name='security[enforce_2fa_grace_period_days]']")

      html =
        lv
        |> form("#security-settings-form", %{"security" => %{"enforce_2fa" => "false"}})
        |> render_submit()

      assert html =~ "Security settings saved"
      refute Repo.reload!(org).enforce_2fa
      assert Repo.get_by!(Membership, user_id: member.id).totp_required_by == nil
    end

    test "an out-of-range grace period is refused and nothing is stored", %{
      conn: conn,
      org: org
    } do
      {:ok, org} = Organizations.update_security_settings(org, %{"enforce_2fa" => "true"})
      before_days = Repo.reload!(org).enforce_2fa_grace_period_days
      {:ok, lv, _} = live(conn, settings_path(org))

      html =
        lv
        |> form("#security-settings-form", %{
          "security" => %{"enforce_2fa" => "true", "enforce_2fa_grace_period_days" => "500"}
        })
        |> render_submit()

      assert html =~ "Could not save settings"
      assert Repo.reload!(org).enforce_2fa_grace_period_days == before_days
    end
  end

  describe "plain member" do
    test "sees a read-only name field, no Save, no security card, and no admin links in the rail",
         %{org: org} do
      %{member_conn: conn} = member_conn(org)
      {:ok, lv, _} = live(conn, settings_path(org))

      assert has_element?(lv, "input[name='organization[name]'][disabled]")
      refute has_element?(lv, "#org-form button[type=submit]")
      refute has_element?(lv, "#security-settings-form")

      for admin_only <- ["trash", "ai", "email"] do
        refute has_element?(lv, ~s(#settings-rail a[href="#{settings_path(org)}/#{admin_only}"]))
      end

      assert has_element?(lv, ~s(#settings-rail a[href="#{settings_path(org)}/members"]))
    end

    test "a forged rename is refused and the name is unchanged", %{org: org} do
      %{member_conn: conn} = member_conn(org)
      {:ok, lv, _} = live(conn, settings_path(org))

      html = render_submit(lv, "save", %{"organization" => %{"name" => "Hijacked"}})

      assert html =~ "Not authorized"
      assert Repo.reload!(org).name == org.name
    end

    test "forged security settings are refused and enforcement stays off", %{org: org} do
      %{member_conn: conn, member: member} = member_conn(org)
      {:ok, lv, _} = live(conn, settings_path(org))

      html =
        render_submit(lv, "save_security_settings", %{
          "security" => %{"enforce_2fa" => "true", "enforce_2fa_grace_period_days" => "1"}
        })

      assert html =~ "Not authorized"
      refute Repo.reload!(org).enforce_2fa

      assert Repo.get_by!(Membership, user_id: member.id, organization_id: org.id).totp_required_by ==
               nil
    end
  end

  describe "leave organization" do
    test "cancelling the confirmation keeps the membership", %{org: org} do
      %{member_conn: conn, member: member} = member_conn(org)
      {:ok, lv, _} = live(conn, settings_path(org))

      lv |> element("button", "Leave organization") |> render_click()
      assert has_element?(lv, "#leave-org-modal")

      render_click(lv, "cancel_leave", %{})
      refute has_element?(lv, "#leave-org-modal")
      assert Organizations.get_user_membership(member.id, org.id)
    end

    test "confirming leaves, flashes and redirects to the organizations list", %{org: org} do
      %{member_conn: conn, member: member} = member_conn(org)
      {:ok, lv, _} = live(conn, settings_path(org))

      lv |> element("button", "Leave organization") |> render_click()

      result =
        lv |> element("#leave-org-modal button[phx-click=leave_organization]") |> render_click()

      assert {:error, {:live_redirect, %{to: "/organizations"}}} = result
      {:ok, _lv, html} = follow_redirect(result, conn)
      assert html =~ "You left the organization"
      refute Organizations.get_user_membership(member.id, org.id)
    end

    test "sole owner of the org is refused with the transfer flash and the modal closes", %{
      conn: conn,
      org: org,
      user: owner
    } do
      {:ok, lv, _} = live(conn, settings_path(org))
      render_click(lv, "confirm_leave", %{})
      assert has_element?(lv, "#leave-org-modal")

      html = render_click(lv, "leave_organization", %{})

      assert html =~ "Transfer ownership before leaving."
      refute has_element?(lv, "#leave-org-modal")
      assert Organizations.get_user_membership(owner.id, org.id)
    end

    test "sole project owner is refused with the projects flash and the modal closes", %{org: org} do
      %{member_conn: conn, member: member} = member_conn(org)
      _project = project_fixture(nil, member)
      {:ok, lv, _} = live(conn, settings_path(org))
      render_click(lv, "confirm_leave", %{})

      html = render_click(lv, "leave_organization", %{})

      assert html =~ "Transfer your projects before leaving."
      refute has_element?(lv, "#leave-org-modal")
      assert Organizations.get_user_membership(member.id, org.id)
    end

    test "a member who was already removed is reloaded out of the page instead of leaving again",
         %{
           org: org
         } do
      %{member_conn: member_conn, membership: membership} = member_conn(org)
      {:ok, lv, _} = live(member_conn, settings_path(org))
      render_click(lv, "confirm_leave", %{})

      # an admin removes them while the page is open (the push is lost: the
      # per-event check is what is under test)
      Estimate.AccessHelpers.remove_member_silently(membership)

      render_click(lv, "leave_organization", %{})

      {path, flash} = assert_redirect(lv)
      assert path == settings_path(org)
      assert flash["info"] == "Your access has changed — the page was reloaded."
    end
  end
end
