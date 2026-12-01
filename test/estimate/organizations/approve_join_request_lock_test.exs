defmodule Estimate.Organizations.ApproveJoinRequestLockTest do
  # Not async: a global telemetry handler captures every Repo query.
  use Estimate.DataCase, async: false

  import Estimate.AccountsFixtures

  alias Estimate.Organizations

  # The Ecto sandbox gives a single connection, so real lock contention cannot
  # be exercised; this asserts the FOR UPDATE statement is issued inside the
  # transaction, before the membership is created.
  test "locks the pending join-request row inside the transaction before inserting the membership" do
    %{user: owner, organization: org} = user_with_organization_fixture()
    {:ok, request} = Organizations.create_join_request(user_fixture().id, org.id)

    statements =
      capture_sql(fn ->
        assert {:ok, _} = Organizations.approve_join_request(request, owner.id)
      end)

    begin = Enum.find_index(statements, &(&1 =~ ~r/^begin/i))
    commit = Enum.find_index(statements, &(&1 =~ ~r/^commit/i))

    lock =
      Enum.find_index(statements, &(&1 =~ ~s(FROM "join_requests") and &1 =~ "FOR UPDATE"))

    insert = Enum.find_index(statements, &(&1 =~ ~s(INSERT INTO "memberships")))

    assert begin && lock && insert && commit
    assert begin < lock and lock < insert and insert < commit
  end

  test "approving does not lock project-collaborator rows (outside the memberships-first rule)" do
    %{user: owner, organization: org} = user_with_organization_fixture()
    {:ok, request} = Organizations.create_join_request(user_fixture().id, org.id)

    statements =
      capture_sql(fn ->
        assert {:ok, _} = Organizations.approve_join_request(request, owner.id)
      end)

    refute Enum.any?(
             statements,
             &(&1 =~ ~s(FROM "project_collaborators") and &1 =~ "FOR UPDATE")
           )
  end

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
