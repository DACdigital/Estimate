defmodule Estimate.Portfolio.OwnerLockRlsTest do
  # Production condition: every connection runs as the non-owner `estimate_app`
  # role, and the acting user's context is only in the process dictionary (as in
  # a LiveView or MCP request), not pinned on the connection. The sandbox rolls
  # back `SET ROLE` with the test transaction and the process dictionary dies
  # with the test process, so nothing leaks into other tests.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, PortfolioFixtures}
  alias Estimate.{Organizations, Portfolio}
  alias Estimate.Portfolio.ProjectCollaborator

  defp assume_request_context(org, user) do
    Repo.assume_app_role()
    Repo.put_org_id(org.id)
    Repo.put_user_id(user.id)
  end

  test "lock_owner_rows_of_projects_owned_by/2 sees the projects under RLS with only the process-dictionary context" do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    owner_collab = Portfolio.get_collaborator(project.id, owner.id)

    assume_request_context(org, owner)

    assert Portfolio.lock_owner_rows_of_projects_owned_by(owner.id, org.id) == [owner_collab.id]
  end

  test "leave_organization/2 refuses a sole project owner under RLS and keeps the membership" do
    %{organization: org} = user_with_organization_fixture()
    leaver = user_fixture()
    _ = membership_fixture(leaver, org)
    project = project_fixture(nil, leaver)

    assert %ProjectCollaborator{role: "owner"} = Portfolio.get_collaborator(project.id, leaver.id)

    assume_request_context(org, leaver)

    assert {:error, :sole_project_owner} = Organizations.leave_organization(leaver.id, org.id)
    assert Organizations.get_user_membership(leaver.id, org.id)
  end
end
