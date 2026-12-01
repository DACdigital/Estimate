defmodule Estimate.Organizations.AcceptInviteLockTest do
  # Not async: a global telemetry handler captures every Repo query.
  use Estimate.DataCase, async: false

  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.{JoinRequest, Membership}
  alias Estimate.Organizations

  # Lock order: join-request rows before membership rows (approve_join_request/2
  # takes them in that order). The Ecto sandbox gives a single connection, so
  # real contention cannot be exercised; this asserts the statement order inside
  # the transaction. It runs in the request shape: the accepting user is not a
  # member yet, so a plain SELECT ... FOR UPDATE on join_requests would see no
  # row under RLS and lock nothing.
  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    requester = user_fixture()
    {:ok, request} = Organizations.create_join_request(requester.id, org.id)
    %{owner: owner, org: org, requester: requester, request: request}
  end

  test "locks the user's pending join request before inserting the membership", ctx do
    invite = invite_fixture(ctx.org, ctx.owner, %{email: ctx.requester.email})
    Repo.assume_app_role()

    queries =
      capture_queries(fn ->
        assert {:ok, %{membership: %Membership{}}} =
                 Organizations.accept_invite(invite, ctx.requester)
      end)

    assert_lock_precedes_membership_insert(queries)

    {_sql, lock_result} =
      Enum.find(queries, fn {sql, _} ->
        sql =~ ~s(FROM "join_requests") and sql =~ "FOR UPDATE"
      end)

    # the lock really found (and so locked) the pending row, not nothing
    assert lock_result.num_rows == 1

    assert Repo.without_rls(fn -> Repo.get!(JoinRequest, ctx.request.id) end).status ==
             "approved"

    assert [_one] = memberships_of(ctx.requester.id, ctx.org.id)
  end

  test "registering through an invite takes the same order", ctx do
    email = unique_user_email()
    invite = invite_fixture(ctx.org, ctx.owner, %{email: email})
    Repo.assume_app_role()

    queries =
      capture_queries(fn ->
        assert {:ok, user} =
                 Accounts.register_user_and_accept_invite(
                   valid_user_attributes(%{email: email}),
                   invite
                 )

        assert [_one] = memberships_of(user.id, ctx.org.id)
      end)

    assert_lock_precedes_membership_insert(queries)
  end

  test "without a pending request the lock finds nothing and acceptance still succeeds", ctx do
    other = user_fixture()
    invite = invite_fixture(ctx.org, ctx.owner, %{email: other.email})
    Repo.assume_app_role()

    assert {:ok, %{membership: %Membership{}, resolve_join_requests: 0}} =
             Organizations.accept_invite(invite, other)
  end

  defp assert_lock_precedes_membership_insert(queries) do
    statements = Enum.map(queries, &elem(&1, 0))
    begin = Enum.find_index(statements, &(&1 =~ ~r/^begin/i))
    commit = Enum.find_index(statements, &(&1 =~ ~r/^commit/i))

    lock =
      Enum.find_index(statements, fn sql ->
        sql =~ ~s(FROM "join_requests") and sql =~ "FOR UPDATE" and sql =~ "ORDER BY"
      end)

    insert = Enum.find_index(statements, &(&1 =~ ~s(INSERT INTO "memberships")))

    assert begin && lock && insert && commit
    assert begin < lock and lock < insert and insert < commit
  end

  defp memberships_of(user_id, org_id) do
    Repo.without_rls(fn ->
      Repo.all(
        from(m in Membership, where: m.user_id == ^user_id and m.organization_id == ^org_id)
      )
    end)
  end

  defp capture_queries(fun) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:estimate, :repo, :query],
      fn _event, _measurements, %{query: sql, result: result}, _config ->
        rows =
          case result do
            {:ok, %{num_rows: n}} -> n
            _ -> nil
          end

        send(test_pid, {:sql, {sql, %{num_rows: rows}}})
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler_id)
    end

    drain([])
  end

  defp drain(acc) do
    receive do
      {:sql, entry} -> drain([entry | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
