defmodule Estimate.Organizations.DeleteMembershipOwnerTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures
  import Estimate.PortfolioFixtures

  alias Estimate.Accounts.Membership
  alias Estimate.Organizations
  alias Estimate.Portfolio.ProjectCollaborator
  alias Estimate.Repo

  test "a struct read while the user was a member cannot delete them once they became owner" do
    %{user: owner, organization: org} = user_with_organization_fixture()
    target = user_fixture()
    stale = membership_fixture(target, org, "member")
    project = project_fixture(customer_fixture(org), owner)
    {:ok, _} = Estimate.Portfolio.add_collaborator(project.id, target.id, "editor")

    assert {:ok, _} = Organizations.transfer_ownership(org.id, owner.id, target.id)

    assert {:error, :target_is_owner} = Organizations.delete_membership(stale, %{})

    assert %Membership{role: "owner"} = Organizations.get_user_membership(target.id, org.id)
    assert Repo.get_by(ProjectCollaborator, project_id: project.id, user_id: target.id)
    assert Organizations.count_owners(org.id) == 1
  end

  test "an owner can still leave through leave_organization when another owner exists" do
    %{user: owner, organization: org} = user_with_organization_fixture()
    second = user_fixture()
    membership_fixture(second, org, "owner")

    assert {:ok, _} = Organizations.leave_organization(owner.id, org.id)

    refute Organizations.get_user_membership(owner.id, org.id)
    assert Organizations.count_owners(org.id) == 1
  end
end
