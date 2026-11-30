defmodule Estimate.Organizations.DeleteMembershipLockTest do
  # Not async: a global telemetry handler captures every Repo query.
  use Estimate.DataCase, async: false

  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures
  import Estimate.PortfolioFixtures

  alias Estimate.Organizations

  # The Ecto sandbox gives a single connection, so real lock contention cannot
  # be exercised; this asserts the FOR UPDATE statement is issued inside the
  # transaction instead.
  test "locks the reassignment target's membership row inside the transaction" do
    %{user: owner, organization: org} = user_with_organization_fixture()
    member = user_fixture()
    membership = membership_fixture(member, org)
    project = project_fixture(customer_fixture(org), member)

    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:estimate, :repo, :query],
      fn _event, _measurements, %{query: sql}, _config -> send(test_pid, {:sql, sql}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    assert {:ok, _} = Organizations.delete_membership(membership, %{project.id => owner.id})

    statements = drain_sql([])

    begin = Enum.find_index(statements, &(&1 =~ ~r/^begin/i))
    commit = Enum.find_index(statements, &(&1 =~ ~r/^commit/i))
    lock = Enum.find_index(statements, &(&1 =~ ~s(FROM "memberships") and &1 =~ "FOR UPDATE"))

    assert begin && commit && lock
    assert begin < lock and lock < commit
  end

  test "a target who is not a member is rejected" do
    %{organization: org} = user_with_organization_fixture()
    member = user_fixture()
    membership = membership_fixture(member, org)
    project = project_fixture(customer_fixture(org), member)

    assert {:error, :invalid_member} =
             Organizations.delete_membership(membership, %{project.id => user_fixture().id})

    assert {:error, :invalid_member} =
             Organizations.delete_membership(membership, %{project.id => "not-a-uuid"})
  end

  describe "lock order: memberships before owner rows, both ORDER BY id" do
    test "delete_membership/2 with a reassignment" do
      %{user: owner, organization: org} = user_with_organization_fixture()
      member = user_fixture()
      membership = membership_fixture(member, org)
      project = project_fixture(customer_fixture(org), member)

      statements =
        capture_sql(fn ->
          assert {:ok, _} = Organizations.delete_membership(membership, %{project.id => owner.id})
        end)

      assert_lock_order(statements)
    end

    test "leave_organization/2" do
      %{organization: org} = user_with_organization_fixture()
      member = user_fixture()
      _ = membership_fixture(member, org)

      statements =
        capture_sql(fn ->
          assert {:ok, _} = Organizations.leave_organization(member.id, org.id)
        end)

      assert_lock_order(statements)
    end

    test "delete_membership/2 on an already-deleted membership returns an error, no raise" do
      %{organization: org} = user_with_organization_fixture()
      member = user_fixture()
      membership = membership_fixture(member, org)
      Estimate.Repo.delete!(membership)

      assert {:error, :not_found} = Organizations.delete_membership(membership, %{})
    end
  end

  describe "ownership transfer and add_collaborator lock memberships first" do
    test "transfer_ownership/3 locks both membership rows (ORDER BY) before the first UPDATE" do
      %{user: owner, organization: org} = user_with_organization_fixture()
      member = user_fixture()
      _ = membership_fixture(member, org, "member")

      statements =
        capture_sql(fn ->
          assert {:ok, _} = Organizations.transfer_ownership(org.id, owner.id, member.id)
        end)

      begin = Enum.find_index(statements, &(&1 =~ ~r/^begin/i))

      lock =
        Enum.find_index(
          statements,
          &(&1 =~ ~s(FROM "memberships") and &1 =~ "ORDER BY" and &1 =~ "FOR UPDATE")
        )

      update = Enum.find_index(statements, &(&1 =~ ~s(UPDATE "memberships")))

      assert begin && lock && update
      assert begin < lock and lock < update
    end

    test "add_collaborator/3 reads the membership FOR SHARE before inserting, in one transaction" do
      %{user: owner, organization: org} = user_with_organization_fixture()
      member = user_fixture()
      _ = membership_fixture(member, org, "member")
      project = project_fixture(customer_fixture(org), owner)

      statements =
        capture_sql(fn ->
          assert {:ok, _} = Estimate.Portfolio.add_collaborator(project.id, member.id, "viewer")
        end)

      begin = Enum.find_index(statements, &(&1 =~ ~r/^begin/i))
      commit = Enum.find_index(statements, &(&1 =~ ~r/^commit/i))

      share =
        Enum.find_index(statements, &(&1 =~ ~s(FROM "memberships") and &1 =~ "FOR SHARE"))

      insert = Enum.find_index(statements, &(&1 =~ ~s(INSERT INTO "project_collaborators")))

      assert begin && share && insert && commit
      assert begin < share and share < insert and insert < commit
    end

    test "add_collaborator/3 error shapes are unchanged" do
      %{user: owner, organization: org} = user_with_organization_fixture()
      project = project_fixture(customer_fixture(org), owner)

      assert {:error, :not_a_member} =
               Estimate.Portfolio.add_collaborator(project.id, user_fixture().id, "viewer")

      assert {:error, :not_a_member} =
               Estimate.Portfolio.add_collaborator(Ecto.UUID.generate(), owner.id, "viewer")

      assert {:error, %Ecto.Changeset{}} =
               Estimate.Portfolio.add_collaborator(project.id, owner.id, "bogus-role")
    end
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

  defp assert_lock_order(statements) do
    locks = fn table ->
      Enum.find_index(statements, &(&1 =~ ~s(FROM "#{table}") and &1 =~ "FOR UPDATE"))
    end

    m = locks.("memberships")
    pc = locks.("project_collaborators")
    assert m && pc
    assert m < pc
    assert Enum.at(statements, m) =~ "ORDER BY"
    assert Enum.at(statements, pc) =~ "ORDER BY"
  end

  defp drain_sql(acc) do
    receive do
      {:sql, sql} -> drain_sql([sql | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
