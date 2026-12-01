defmodule Estimate.JoinRequestsRlsTest do
  # join_requests carries one row-level-security policy: only admins (and
  # owners) of the current organization read or write its rows. Requester-side
  # functions (the requester is not a member yet, so no organization context
  # exists for them) run as the table owner with user id and organization id
  # fixed in the statement.
  #
  # Tests run as the table owner (RLS not in force) unless they switch: fixtures
  # are created first, then the connection assumes the estimate_app role.
  # "What really is in the table" is read back with Repo.without_rls/1.
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.{Accounts, Organizations}
  alias Estimate.Accounts.{JoinRequest, Membership}

  setup do
    %{user: owner_a, organization: a} = user_with_organization_fixture()
    admin_a = user_fixture()
    admin_membership = membership_fixture(admin_a, a, "admin")
    member_a = user_fixture()
    _ = membership_fixture(member_a, a, "member")

    %{user: owner_b, organization: b} = user_with_organization_fixture()

    requester = user_fixture()
    {:ok, request} = Organizations.create_join_request(requester.id, a.id)

    %{
      a: a,
      b: b,
      owner_a: owner_a,
      admin_a: admin_a,
      admin_membership: admin_membership,
      member_a: member_a,
      owner_b: owner_b,
      requester: requester,
      request: request
    }
  end

  # The request shape: estimate_app role on the connection, org/user only in
  # the process dictionary (as OrgAuth leaves them); context functions must
  # set the session variables themselves.
  defp act_as(org, user) do
    Repo.assume_app_role()
    Repo.put_org_id(org.id)
    Repo.put_user_id(user.id)
  end

  defp stored(%JoinRequest{id: id}), do: Repo.without_rls(fn -> Repo.get(JoinRequest, id) end)

  defp stored_pending(user_id, org_id) do
    Repo.without_rls(fn ->
      Repo.all(
        from(jr in JoinRequest,
          where: jr.user_id == ^user_id and jr.organization_id == ^org_id,
          select: jr.status
        )
      )
    end)
  end

  describe "admin of the organization" do
    test "lists the pending request and can reject it", ctx do
      act_as(ctx.a, ctx.admin_a)

      assert [%JoinRequest{id: id}] = Organizations.list_pending_join_requests(ctx.a.id)
      assert id == ctx.request.id

      assert {:ok, %JoinRequest{status: "rejected"}} =
               Organizations.reject_join_request(ctx.request, ctx.admin_a.id)

      assert stored(ctx.request).status == "rejected"
    end

    test "approves the request: request approved, member created, 2FA deadline set", ctx do
      {:ok, _} =
        Organizations.update_security_settings(ctx.a, %{
          enforce_2fa: true,
          enforce_2fa_grace_period_days: 30
        })

      act_as(ctx.a, ctx.admin_a)

      assert {:ok, %{membership: %Membership{}}} =
               Organizations.approve_join_request(ctx.request, ctx.admin_a.id)

      assert %JoinRequest{status: "approved", reviewed_by_id: reviewer_id} = stored(ctx.request)
      assert reviewer_id == ctx.admin_a.id

      membership =
        Repo.without_rls(fn ->
          Repo.get_by!(Membership, user_id: ctx.requester.id, organization_id: ctx.a.id)
        end)

      assert membership.role == "member"
      assert DateTime.diff(membership.totp_required_by, DateTime.utc_now(), :day) in 29..30
    end

    test "rejects the request: status and reviewer stored, no member created", ctx do
      act_as(ctx.a, ctx.admin_a)

      assert {:ok, %JoinRequest{status: "rejected"}} =
               Organizations.reject_join_request(ctx.request, ctx.admin_a.id)

      assert %JoinRequest{status: "rejected", reviewed_by_id: reviewer_id} = stored(ctx.request)
      assert reviewer_id == ctx.admin_a.id
      refute Organizations.get_user_membership(ctx.requester.id, ctx.a.id)
    end

    test "raw query in the admin's database context sees the row", ctx do
      setup_rls(ctx.a.id, ctx.admin_a.id)
      assert [%JoinRequest{id: id}] = Repo.all(JoinRequest)
      assert id == ctx.request.id
    end

    test "demoted after reading the request: approval is refused, nothing changes", ctx do
      act_as(ctx.a, ctx.admin_a)
      request = Organizations.get_join_request(ctx.request.id, ctx.a.id)
      assert %JoinRequest{} = request

      # memberships has no RLS: the role change works on this connection too
      {1, _} =
        Repo.update_all(from(m in Membership, where: m.id == ^ctx.admin_membership.id),
          set: [role: "member"]
        )

      assert Organizations.approve_join_request(request, ctx.admin_a.id) ==
               {:error, :not_pending}

      assert stored(ctx.request).status == "pending"
      refute Organizations.get_user_membership(ctx.requester.id, ctx.a.id)
    end
  end

  describe "plain member of the organization" do
    test "the context function lists nothing", ctx do
      act_as(ctx.a, ctx.member_a)
      assert Organizations.list_pending_join_requests(ctx.a.id) == []
      assert Organizations.get_join_request(ctx.request.id, ctx.a.id) == nil
    end

    test "raw reads see nothing, updates change 0 rows, inserts are refused", ctx do
      setup_rls(ctx.a.id, ctx.member_a.id)

      assert Repo.all(JoinRequest) == []

      assert {0, _} =
               Repo.update_all(from(j in JoinRequest, where: j.id == ^ctx.request.id),
                 set: [status: "approved"]
               )

      error =
        assert_raise Postgrex.Error, fn ->
          Repo.insert(%JoinRequest{user_id: ctx.member_a.id, organization_id: ctx.a.id})
        end

      assert error.postgres.code == :insufficient_privilege
    end
  end

  describe "other organization and no context" do
    test "an admin of another organization sees nothing", ctx do
      setup_rls(ctx.b.id, ctx.owner_b.id)
      assert Repo.all(JoinRequest) == []
    end

    test "an admin of another organization cannot fetch the request by id", ctx do
      act_as(ctx.b, ctx.owner_b)
      assert Organizations.get_join_request(ctx.request.id, ctx.b.id) == nil
      # even naming the request's own organization: the database refuses the row
      assert Organizations.get_join_request(ctx.request.id, ctx.a.id) == nil
      assert Organizations.list_pending_join_requests(ctx.a.id) == []
    end

    test "no organization context sees nothing", _ctx do
      Repo.assume_app_role()
      assert Repo.all(JoinRequest) == []
    end
  end

  describe "requester side (not a member, no organization context)" do
    test "creates a request and finds only their own pending request", ctx do
      user = user_fixture()
      other = user_fixture()
      Repo.assume_app_role()

      assert {:ok, %JoinRequest{id: id}} = Organizations.create_join_request(user.id, ctx.a.id)

      assert %JoinRequest{id: ^id, status: "pending"} =
               Organizations.get_pending_join_request(user.id, ctx.a.id)

      assert Organizations.get_pending_join_request(other.id, ctx.a.id) == nil
      assert Organizations.get_pending_join_request(user.id, ctx.b.id) == nil
      assert stored_pending(user.id, ctx.a.id) == ["pending"]
    end

    test "a malformed id in either position finds nothing instead of raising", ctx do
      Repo.assume_app_role()

      assert Organizations.get_pending_join_request("not-a-uuid", ctx.a.id) == nil
      assert Organizations.get_pending_join_request(ctx.requester.id, "not-a-uuid") == nil
      assert %JoinRequest{} = Organizations.get_pending_join_request(ctx.requester.id, ctx.a.id)
    end

    test "a second pending request is refused as a changeset error", ctx do
      Repo.assume_app_role()

      assert {:error, %Ecto.Changeset{}} =
               Organizations.create_join_request(ctx.requester.id, ctx.a.id)

      assert stored_pending(ctx.requester.id, ctx.a.id) == ["pending"]
    end

    test "registering with a join request creates user and pending request", ctx do
      Repo.assume_app_role()

      assert {:ok, user} =
               Accounts.register_user_and_request_join(valid_user_attributes(), ctx.a.id)

      assert stored_pending(user.id, ctx.a.id) == ["pending"]
      refute Organizations.get_user_membership(user.id, ctx.a.id)
    end

    test "accepting an invite resolves the user's pending request", ctx do
      invite = invite_fixture(ctx.a, ctx.owner_a, %{email: ctx.requester.email})
      Repo.assume_app_role()

      assert {:ok, %{membership: %Membership{}}} =
               Organizations.accept_invite(invite, ctx.requester)

      assert stored_pending(ctx.requester.id, ctx.a.id) == ["approved"]
    end

    test "registering through an invite resolves nothing foreign and succeeds", ctx do
      email = unique_user_email()
      invite = invite_fixture(ctx.a, ctx.owner_a, %{email: email})
      Repo.assume_app_role()

      assert {:ok, user} =
               Accounts.register_user_and_accept_invite(
                 valid_user_attributes(%{email: email}),
                 invite
               )

      assert Organizations.get_user_membership(user.id, ctx.a.id)
      assert stored(ctx.request).status == "pending"
    end
  end
end
