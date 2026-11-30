defmodule Estimate.Organizations.DeleteMembershipReinviteTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Organizations

  test "an old membership struct of a removed-and-re-invited member does not delete the new row" do
    %{organization: org} = user_with_organization_fixture()
    member = user_fixture()
    old = membership_fixture(member, org)
    Estimate.Repo.delete!(old)
    new = membership_fixture(member, org)

    assert {:error, :not_found} = Organizations.delete_membership(old, %{})
    assert Estimate.Repo.get(Estimate.Accounts.Membership, new.id)
  end
end
