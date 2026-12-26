defmodule Estimate.Organizations.DeleteMembershipScopeTest do
  # The same person can belong to several organizations. Removing them from one
  # must leave their access to the others, and everybody else's, alone.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, MCPFixtures, PortfolioFixtures}

  alias Estimate.MCP.APIKey
  alias Estimate.{Organizations, Portfolio}
  alias Estimate.Portfolio.ProjectCollaborator

  test "removing a member takes their projects and API key in that organization only" do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{user: other_owner, organization: other_org} = user_with_organization_fixture()
    member = user_fixture()
    membership = membership_fixture(member, org)
    membership_fixture(member, other_org)

    project = project_fixture(nil, owner)
    other_project = project_fixture(nil, other_owner)
    {:ok, _} = Portfolio.add_collaborator(project.id, member.id, "editor")
    {:ok, kept} = Portfolio.add_collaborator(other_project.id, member.id, "editor")

    {_, _, _} = mcp_api_key_fixture(member, org)
    {_, kept_key, _} = mcp_api_key_fixture(member, other_org)
    {_, owner_key, _} = mcp_api_key_fixture(owner, org)

    assert {:ok, _} = Organizations.delete_membership(membership)

    assert [%{id: id}] = Repo.all_by(ProjectCollaborator, user_id: member.id)
    assert id == kept.id

    assert Enum.sort(Repo.all(from k in APIKey, select: k.id)) ==
             Enum.sort([kept_key.id, owner_key.id])

    assert Organizations.get_user_membership(member.id, other_org.id)
  end
end
