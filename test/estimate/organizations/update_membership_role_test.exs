defmodule Estimate.Organizations.UpdateMembershipRoleTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Accounts.Membership
  alias Estimate.Organizations
  alias Estimate.Repo

  setup do
    %{organization: org} = user_with_organization_fixture()
    user = user_fixture()
    %{org: org, user: user, membership: membership_fixture(user, org, "member")}
  end

  test "changes the role of an existing member", %{membership: m} do
    assert {:ok, %Membership{role: "admin"}} = Organizations.update_membership_role(m, "admin")
    assert Repo.get!(Membership, m.id).role == "admin"
  end

  test "a membership that no longer exists answers :not_found", %{membership: m} do
    Repo.delete!(m)
    assert Organizations.update_membership_role(m, "admin") == {:error, :not_found}
    refute Repo.get(Membership, m.id)
  end

  test "a removed and re-invited user's old membership struct is :not_found", %{
    org: org,
    user: user,
    membership: m
  } do
    Repo.delete!(m)
    fresh = membership_fixture(user, org, "member")

    assert Organizations.update_membership_role(m, "admin") == {:error, :not_found}
    assert Repo.get!(Membership, fresh.id).role == "member"
  end

  test "a stale struct cannot demote a membership that became the owner meanwhile", %{
    membership: m
  } do
    Repo.update!(Ecto.Changeset.change(m, role: "owner"))

    assert Organizations.update_membership_role(m, "admin") == {:error, :target_is_owner}
    assert Repo.get!(Membership, m.id).role == "owner"
  end

  test "a non-assignable role is still refused first", %{membership: m} do
    assert Organizations.update_membership_role(m, "owner") == {:error, :invalid_role}
    assert Repo.get!(Membership, m.id).role == "member"
  end
end
