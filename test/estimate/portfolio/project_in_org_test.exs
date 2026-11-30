defmodule Estimate.Portfolio.ProjectInOrgTest do
  # The app-role tests reproduce production: connections run as the non-owner
  # role and the request context lives only in the process dictionary.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, PortfolioFixtures}
  alias Estimate.Portfolio

  defp assume_request_context(org, user) do
    Repo.assume_app_role()
    Repo.put_org_id(org.id)
    Repo.put_user_id(user.id)
  end

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{owner: owner, org: org, project: project_fixture(nil, owner)}
  end

  test "true for a project of the org; false for another org; false for an unknown id",
       %{org: org, project: project} do
    %{organization: other_org} = user_with_organization_fixture()

    assert Portfolio.project_in_org?(project.id, org.id)
    refute Portfolio.project_in_org?(project.id, other_org.id)
    refute Portfolio.project_in_org?(Ecto.UUID.generate(), org.id)
  end

  test "a malformed id raises Ecto.Query.CastError (callers rescue it)", %{org: org} do
    assert_raise Ecto.Query.CastError, fn -> Portfolio.project_in_org?("not-a-uuid", org.id) end
  end

  test "under the app role, RLS hides the project from an org member who is not a collaborator",
       %{org: org, project: project} do
    member = user_fixture()
    _ = membership_fixture(member, org)

    assume_request_context(org, member)

    refute Portfolio.project_in_org?(project.id, org.id)
  end

  test "under the app role, a viewer collaborator sees the project", %{org: org, project: project} do
    member = user_fixture()
    _ = membership_fixture(member, org)
    {:ok, _} = Portfolio.add_collaborator(project.id, member.id, "viewer")

    assume_request_context(org, member)

    assert Portfolio.project_in_org?(project.id, org.id)
  end
end
