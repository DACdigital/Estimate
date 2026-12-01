defmodule Estimate.Organizations.GetUserMembershipTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Organizations

  test "returns the membership of a member of the organization" do
    %{user: owner, organization: org} = user_with_organization_fixture()

    assert %{user_id: user_id, organization_id: org_id} =
             Organizations.get_user_membership(owner.id, org.id)

    assert {user_id, org_id} == {owner.id, org.id}
  end

  test "an unknown user, a user of another organization and a malformed id are all nil" do
    %{organization: org} = user_with_organization_fixture()
    %{user: outsider} = user_with_organization_fixture()

    assert Organizations.get_user_membership(Ecto.UUID.generate(), org.id) == nil
    assert Organizations.get_user_membership(outsider.id, org.id) == nil
    assert Organizations.get_user_membership("not-a-uuid", org.id) == nil
    assert Organizations.get_user_membership("", org.id) == nil
  end
end
