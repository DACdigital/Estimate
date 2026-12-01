defmodule EstimateWeb.SettingsLive.MembersPanelsTest do
  # Drives the members page through its rendered controls (tabs, row buttons,
  # forms) rather than by event name, plus the SMTP delivery paths of invites.
  # async: false — the SMTP stub is configured through global Application env.
  use EstimateWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures
  import Estimate.PortfolioFixtures

  alias Estimate.Accounts.{Invite, JoinRequest, Membership}
  alias Estimate.Organizations
  alias Estimate.Repo
  alias Estimate.TestSupport.SMTPAdapterStub

  setup :register_and_log_in_org_owner

  defp members_path(org), do: ~p"/org/#{org.id}/settings/members"

  defp open_tab(lv, tab), do: lv |> element("button[phx-value-tab=#{tab}]") |> render_click()

  defp add_member(org, role \\ "member", attrs \\ %{}) do
    user = user_fixture(attrs)
    %{user: user, membership: membership_fixture(user, org, role)}
  end

  defp member_view(org, role \\ "member") do
    %{user: user} = add_member(org, role)
    {:ok, lv, _} = live(log_in_user(build_conn(), user), members_path(org))
    lv
  end

  defp smtp_org(org) do
    {:ok, org} =
      Organizations.update_smtp_settings(org, %{
        "smtp_host" => "smtp.example.test",
        "smtp_username" => "mailer",
        "smtp_password" => "pw",
        "smtp_from_email" => "noreply@example.test"
      })

    org
  end

  describe "invite by e-mail through the org's SMTP relay" do
    setup %{org: org} do
      SMTPAdapterStub.stub({:ok, "queued"})
      %{org: smtp_org(org)}
    end

    test "delivers the invitation and flashes success", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, members_path(org))

      html =
        lv
        |> form("#invite-form", %{"invite" => %{"email" => "new@example.test", "role" => "admin"}})
        |> render_submit()

      assert html =~ "Invitation sent via email!"
      assert_receive {:smtp_delivery, %Swoosh.Email{} = email, config}
      assert [{_, "new@example.test"}] = email.to
      assert config[:relay] == "smtp.example.test"

      invite = Repo.get_by!(Invite, email: "new@example.test")
      assert invite.role == "admin"
      # the e-mail carries the invitation link for exactly this invite
      assert email.html_body =~ invite.token
    end

    test "a failing relay keeps the invite, resets the form and reports the failure", %{
      conn: conn,
      org: org
    } do
      SMTPAdapterStub.stub({:error, :no_relay})
      {:ok, lv, _} = live(conn, members_path(org))

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          lv
          |> form("#invite-form", %{
            "invite" => %{"email" => "later@example.test", "role" => "member"}
          })
          |> render_submit()
        end)

      assert log =~ "Invite e-mail failed: :no_relay"
      html = render(lv)
      refute html =~ "Invitation sent via email!"
      assert has_element?(lv, "#flash-error", "could not be sent")
      assert has_element?(lv, "#flash-error", Estimate.Mailer.describe_error(:no_relay))
      assert has_element?(lv, "#flash-error", "Invitation created")
      assert has_element?(lv, "#invite-form input[name='invite[email]'][value='']")
      assert Repo.get_by!(Invite, email: "later@example.test")
      assert_receive {:smtp_delivery, _, _}
    end

    test "after the password is removed an invitation is only created, with the not-configured flash",
         %{conn: conn, org: org} do
      {:ok, _} = org |> Repo.reload!() |> Organizations.clear_smtp_password()
      {:ok, lv, _} = live(conn, members_path(org))

      html =
        lv
        |> form("#invite-form", %{
          "invite" => %{"email" => "nomail@example.test", "role" => "member"}
        })
        |> render_submit()

      assert html =~ "Invite created — copy link to share"
      refute html =~ "Invitation sent via email!"
      assert Repo.get_by!(Invite, email: "nomail@example.test")
      refute_received {:smtp_delivery, _, _}
    end
  end

  describe "invite by e-mail from a tab opened before the password was removed" do
    test "creates the invite only; nothing is sent and the flash is the mail-error one",
         %{conn: conn, org: org} do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = smtp_org(org)
      {:ok, lv, _} = live(conn, members_path(org))

      # removed behind the open tab's back: its current_organization still says "configured"
      {:ok, _} = org |> Repo.reload!() |> Organizations.clear_smtp_password()

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          lv
          |> form("#invite-form", %{
            "invite" => %{"email" => "stale@example.test", "role" => "member"}
          })
          |> render_submit()
        end)

      assert log =~ "Invite e-mail failed: :no_credentials"

      refute_received {:smtp_delivery, _, _}
      assert Repo.get_by!(Invite, email: "stale@example.test")
      # the stale struct still claims SMTP is configured, so the flow takes its mail-error path
      assert has_element?(
               lv,
               "#flash-error",
               "Invitation created, but the e-mail could not be sent"
             )

      assert has_element?(lv, "#flash-error", Estimate.Mailer.describe_error(:no_credentials))
    end
  end

  describe "invitations tab" do
    setup %{org: org, user: owner} do
      email_invite = invite_fixture(org, owner, %{email: "pending@example.test", role: "admin"})
      {:ok, code_invite} = Organizations.create_invite_code(org.id, "member", owner.id)
      %{email_invite: email_invite, code_invite: code_invite}
    end

    test "lists e-mail and code invites with role and expiry", %{
      conn: conn,
      org: org,
      code_invite: code_invite
    } do
      {:ok, lv, _} = live(conn, members_path(org))
      html = open_tab(lv, "invites")

      assert html =~ "pending@example.test"
      assert html =~ code_invite.code
      assert html =~ "Expires"
      assert html =~ "admin"
      refute html =~ "No pending invitations"
    end

    test "Copy Code and Copy Link push the matching clipboard text", %{
      conn: conn,
      org: org,
      email_invite: email_invite,
      code_invite: code_invite
    } do
      {:ok, lv, _} = live(conn, members_path(org))
      open_tab(lv, "invites")

      lv
      |> element("button[phx-click=copy_invite_code][phx-value-code='#{code_invite.code}']")
      |> render_click()

      assert_push_event(lv, "copy_to_clipboard", %{text: text})
      assert text == code_invite.code

      lv
      |> element("button[phx-click=copy_invite_link][phx-value-token='#{email_invite.token}']")
      |> render_click()

      assert_push_event(lv, "copy_to_clipboard", %{text: link})
      assert link == url(~p"/invites/#{email_invite.token}")
    end

    test "Cancel asks for confirmation and then revokes only that invite", %{
      conn: conn,
      org: org,
      email_invite: email_invite,
      code_invite: code_invite
    } do
      {:ok, lv, _} = live(conn, members_path(org))
      open_tab(lv, "invites")

      html =
        lv
        |> element("button[phx-click=confirm_cancel_invite][phx-value-id='#{email_invite.id}']")
        |> render_click()

      assert has_element?(lv, "#cancel-invite-modal")
      assert html =~ "pending@example.test"

      html =
        lv |> element("#cancel-invite-modal button[phx-click=cancel_invite]") |> render_click()

      assert html =~ "Invitation cancelled"
      refute Repo.get(Invite, email_invite.id)
      assert Repo.get(Invite, code_invite.id)
      refute html =~ "pending@example.test"
    end

    test "a member sees the invites but none of the admin buttons", %{org: org} do
      lv = member_view(org)
      html = open_tab(lv, "invites")

      assert html =~ "pending@example.test"
      refute has_element?(lv, "button[phx-click=confirm_cancel_invite]")
      refute has_element?(lv, "button[phx-click=copy_invite_code]")
      refute has_element?(lv, "button[phx-click=copy_invite_link]")
    end

    test "forged copy payloads that are not strings copy nothing", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, members_path(org))

      html = render_click(lv, "copy_invite_code", %{"code" => 123})
      refute html =~ "Code copied"
      html = render_click(lv, "copy_invite_link", %{"token" => ["x"]})
      refute html =~ "Link copied"
    end

    test "a member's forged cancel does not delete the invite", %{
      org: org,
      email_invite: email_invite
    } do
      lv = member_view(org)
      render_click(lv, "confirm_cancel_invite", %{"id" => email_invite.id})

      html = render_click(lv, "cancel_invite", %{})

      assert html =~ "Not authorized"
      assert Repo.get(Invite, email_invite.id)
    end
  end

  describe "join requests tab" do
    setup %{org: org} do
      requester = user_fixture(%{name: "Reggie Requester"})
      {:ok, request} = Organizations.create_join_request(requester.id, org.id)
      %{requester: requester, request: request}
    end

    test "lists the requester; Approve makes them a member", %{
      conn: conn,
      org: org,
      requester: requester,
      request: request
    } do
      {:ok, lv, _} = live(conn, members_path(org))
      html = open_tab(lv, "requests")
      assert html =~ "Reggie Requester"
      assert html =~ requester.email

      html =
        lv
        |> element("button[phx-click=approve_request][phx-value-id='#{request.id}']")
        |> render_click()

      assert html =~ "Request approved!"
      assert Organizations.get_user_membership(requester.id, org.id)
      assert Repo.reload!(request).status == "approved"
      assert html =~ "No pending join requests"
    end

    test "Reject refuses them without adding a membership", %{
      conn: conn,
      org: org,
      requester: requester,
      request: request
    } do
      {:ok, lv, _} = live(conn, members_path(org))
      open_tab(lv, "requests")

      html =
        lv
        |> element("button[phx-click=reject_request][phx-value-id='#{request.id}']")
        |> render_click()

      assert html =~ "Request rejected"
      refute Organizations.get_user_membership(requester.id, org.id)
      assert Repo.reload!(request).status == "rejected"
      assert html =~ "No pending join requests"
    end

    test "approving a request that was already processed elsewhere is refused", %{
      conn: conn,
      org: org,
      request: request
    } do
      {:ok, lv, _} = live(conn, members_path(org))
      open_tab(lv, "requests")
      # another admin approved it while this page was open
      {:ok, _} =
        Organizations.approve_join_request(
          request,
          hd(Organizations.list_organization_members(org.id)).user_id
        )

      html =
        lv
        |> element("button[phx-click=approve_request][phx-value-id='#{request.id}']")
        |> render_click()

      assert html =~ "This request was already handled"
    end

    test "an admin sees the tab with its count badge and the list", %{org: org, request: request} do
      lv = member_view(org, "admin")

      assert has_element?(lv, "#members-tab-requests")
      assert has_element?(lv, "#join-requests-count", "1")

      open_tab(lv, "requests")
      assert has_element?(lv, "#join-requests-list #join-request-#{request.id}")
      assert has_element?(lv, "#join-request-#{request.id}", "Reggie Requester")
    end

    test "a plain member gets no join-requests tab, badge or list", %{org: org} do
      lv = member_view(org)

      refute has_element?(lv, "#members-tab-requests")
      refute has_element?(lv, "button[phx-value-tab=requests]")
      refute has_element?(lv, "#join-requests-count")

      # a forged tab switch does not open the list either
      render_click(lv, "switch_tab", %{"tab" => "requests"})
      refute has_element?(lv, "#join-requests-list")
      refute render(lv) =~ "Reggie Requester"
    end

    test "a plain member's page load issues no join_requests query", %{org: org} do
      %{user: user} = add_member(org)
      conn = log_in_user(build_conn(), user)

      statements = capture_sql(fn -> {:ok, _lv, _} = live(conn, members_path(org)) end)

      assert Enum.any?(statements, &(&1 =~ ~s(FROM "memberships")))
      refute Enum.any?(statements, &(&1 =~ "join_requests"))
    end

    test "an admin's page load does query join_requests (the probe above is not vacuous)",
         %{org: org} do
      %{user: user} = add_member(org, "admin")
      conn = log_in_user(build_conn(), user)

      statements = capture_sql(fn -> {:ok, _lv, _} = live(conn, members_path(org)) end)

      assert Enum.any?(statements, &(&1 =~ ~s(FROM "join_requests")))
    end

    test "a member's forged approve does not create a membership", %{
      org: org,
      requester: requester,
      request: request
    } do
      lv = member_view(org)

      html = render_click(lv, "approve_request", %{"id" => request.id})

      assert html =~ "Not authorized"
      refute Organizations.get_user_membership(requester.id, org.id)
      assert Repo.get!(JoinRequest, request.id).status == "pending"
    end
  end

  describe "roster controls" do
    test "the role select changes a member's role", %{conn: conn, org: org} do
      %{membership: m} = add_member(org)
      {:ok, lv, _} = live(conn, members_path(org))

      lv |> element("#member-#{m.id} form") |> render_change(%{"id" => m.id, "role" => "admin"})

      assert Repo.reload!(m).role == "admin"
    end

    test "a plain member sees no role select, remove or transfer controls", %{org: org} do
      %{membership: m} = add_member(org)
      lv = member_view(org)

      refute has_element?(lv, "#member-#{m.id} form")
      refute has_element?(lv, "#member-#{m.id} button[phx-click=confirm_remove_member]")
      refute has_element?(lv, "#member-#{m.id} button[phx-click=confirm_transfer_ownership]")
    end

    test "the owner transfers ownership through the Make owner button", %{
      conn: conn,
      org: org,
      user: owner
    } do
      %{user: heir, membership: m} = add_member(org, "admin")
      {:ok, lv, _} = live(conn, members_path(org))

      lv
      |> element("#member-#{m.id} button[phx-click=confirm_transfer_ownership]")
      |> render_click()

      assert has_element?(lv, "#transfer-ownership-modal")

      html =
        lv
        |> element("#transfer-ownership-modal button[phx-click=transfer_ownership]")
        |> render_click()

      assert html =~ "Ownership transferred"
      assert Repo.get_by!(Membership, user_id: heir.id, organization_id: org.id).role == "owner"
      assert Repo.get_by!(Membership, user_id: owner.id, organization_id: org.id).role == "admin"
    end

    test "cancelling the transfer dialog changes nothing", %{conn: conn, org: org, user: owner} do
      %{membership: m} = add_member(org)
      {:ok, lv, _} = live(conn, members_path(org))

      lv
      |> element("#member-#{m.id} button[phx-click=confirm_transfer_ownership]")
      |> render_click()

      render_click(lv, "cancel_transfer_ownership", %{})

      refute has_element?(lv, "#transfer-ownership-modal")
      assert Repo.get_by!(Membership, user_id: owner.id, organization_id: org.id).role == "owner"
    end

    test "transfer to an unknown member id is refused; transfer with no target is a no-op", %{
      conn: conn,
      org: org,
      user: owner
    } do
      {:ok, lv, _} = live(conn, members_path(org))

      assert render_click(lv, "confirm_transfer_ownership", %{"id" => Ecto.UUID.generate()}) =~
               "Member not found"

      render_click(lv, "transfer_ownership", %{})

      assert Repo.get_by!(Membership, user_id: owner.id, organization_id: org.id).role == "owner"
    end

    test "transfer to a member who left meanwhile is refused and the owner stays owner", %{
      conn: conn,
      org: org,
      user: owner
    } do
      %{membership: m} = add_member(org)
      {:ok, lv, _} = live(conn, members_path(org))

      lv
      |> element("#member-#{m.id} button[phx-click=confirm_transfer_ownership]")
      |> render_click()

      {:ok, _} = Organizations.delete_membership(m)

      html =
        lv
        |> element("#transfer-ownership-modal button[phx-click=transfer_ownership]")
        |> render_click()

      assert html =~ "Could not transfer ownership"
      assert Repo.get_by!(Membership, user_id: owner.id, organization_id: org.id).role == "owner"
    end

    test "an admin's forged transfer confirmation is refused", %{org: org} do
      %{membership: m} = add_member(org)
      lv = member_view(org, "admin")

      assert render_click(lv, "confirm_transfer_ownership", %{"id" => m.id}) =~ "Not authorized"
      refute has_element?(lv, "#transfer-ownership-modal")
    end
  end

  describe "removal when the reassignment target is gone" do
    test "removal is refused with 'Invalid reassignment' and nobody is removed", %{
      conn: conn,
      org: org,
      user: owner
    } do
      %{user: leaving, membership: leaving_m} = add_member(org)
      # sorts first by name, so the dialog pre-assigns the leaver's project to it
      %{membership: target_m} = add_member(org, "admin", %{name: "Aaa Target"})
      project = project_fixture(nil, leaving)
      {:ok, lv, _} = live(conn, members_path(org))

      lv
      |> element("#member-#{leaving_m.id} button[phx-click=confirm_remove_member]")
      |> render_click()

      assert :sys.get_state(lv.pid).socket.assigns.reassignments == %{
               project.id => target_m.user_id
             }

      # the pre-assigned member leaves while the dialog is open
      {:ok, _} = Organizations.delete_membership(target_m)

      html = render_click(lv, "remove_member", %{})

      assert html =~ "Invalid reassignment"
      assert Organizations.get_user_membership(leaving.id, org.id)
      assert Organizations.get_user_membership(owner.id, org.id)
    end
  end

  describe "removal from a stale members page" do
    test "a member who became owner meanwhile is not removed; the list refreshes", %{
      org: org,
      user: owner
    } do
      %{user: target, membership: target_m} = add_member(org)
      %{user: admin} = add_member(org, "admin")
      {:ok, lv, _} = live(log_in_user(build_conn(), admin), members_path(org))

      lv
      |> element("#member-#{target_m.id} button[phx-click=confirm_remove_member]")
      |> render_click()

      assert {:ok, _} = Organizations.transfer_ownership(org.id, owner.id, target.id)

      html = render_click(lv, "remove_member", %{})

      assert html =~ "An owner cannot be removed"
      assert %Membership{role: "owner"} = Organizations.get_user_membership(target.id, org.id)
      assert Organizations.count_owners(org.id) == 1
      assert has_element?(lv, "#member-#{target_m.id}")
    end
  end

  # async: false module, so a global telemetry handler sees only this test's queries.
  defp capture_sql(fun) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:estimate, :repo, :query],
      fn _event, _measurements, %{query: sql}, _config -> send(test_pid, {:sql, sql}) end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler_id)
    end

    drain_sql([])
  end

  defp drain_sql(acc) do
    receive do
      {:sql, sql} -> drain_sql([sql | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
