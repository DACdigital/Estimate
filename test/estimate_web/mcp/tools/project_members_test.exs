defmodule EstimateWeb.MCP.Tools.ProjectMembersTest do
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, PortfolioFixtures, MCPFixtures, MCPTestHelpers}

  alias Anubis.Server.Response
  alias Estimate.Portfolio
  alias EstimateWeb.MCP.Tools.{ListOrganizationMembers, ListProjectMembers}

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture(%{name: "Olga Owner"})
    project = project_fixture(nil, owner)
    %{owner: owner, org: org, project: project}
  end

  defp member(org, attrs, org_role \\ "member") do
    user = user_fixture(attrs)
    _ = membership_fixture(user, org, org_role)
    user
  end

  describe "list_organization_members" do
    test "returns every member of the caller's org with org role, sorted by name", %{
      owner: owner,
      org: org
    } do
      zed = member(org, %{name: "Zed Zebra"})
      amy = member(org, %{name: "Amy Admin"}, "admin")
      %{user: outsider} = user_with_organization_fixture()

      assert {:reply, resp, _} =
               ListOrganizationMembers.execute(%{}, mcp_frame(zed, org, "member"))

      refute resp.isError
      assert %{"members" => members} = json_content(resp)

      assert Enum.map(members, & &1["name"]) == ["Amy Admin", "Olga Owner", "Zed Zebra"]

      assert %{
               "user_id" => amy.id,
               "name" => "Amy Admin",
               "email" => amy.email,
               "role" => "admin"
             } ==
               Enum.find(members, &(&1["user_id"] == amy.id))

      assert Enum.find(members, &(&1["user_id"] == owner.id))["role"] == "owner"
      refute outsider.id in Enum.map(members, & &1["user_id"])
    end
  end

  describe "list_project_members" do
    test "org admin sees members with project roles, owners first", %{
      owner: owner,
      org: org,
      project: project
    } do
      viewer = member(org, %{name: "Aaron Viewer"})
      {:ok, _} = Portfolio.add_collaborator(project.id, viewer.id, "viewer")

      assert {:reply, resp, _} =
               ListProjectMembers.execute(
                 %{project_id: project.id},
                 mcp_frame(owner, org, "owner")
               )

      refute resp.isError
      body = json_content(resp)
      assert body["project_id"] == project.id

      assert [
               %{"name" => "Olga Owner", "role" => "owner"},
               %{"name" => "Aaron Viewer", "role" => "viewer", "email" => email, "user_id" => uid}
             ] = body["members"]

      assert email == viewer.email
      assert uid == viewer.id
    end

    test "a viewer collaborator can list", %{org: org, project: project} do
      viewer = member(org, %{name: "Vera"})
      {:ok, _} = Portfolio.add_collaborator(project.id, viewer.id, "viewer")

      assert {:reply, resp, _} =
               ListProjectMembers.execute(
                 %{project_id: project.id},
                 mcp_frame(viewer, org, "member")
               )

      refute resp.isError
      assert length(json_content(resp)["members"]) == 2
    end

    test "an org member who is not a collaborator gets project not found", %{
      org: org,
      project: project
    } do
      stranger = member(org, %{name: "Sam"})

      assert {:reply, %Response{isError: true} = resp, _} =
               ListProjectMembers.execute(
                 %{project_id: project.id},
                 mcp_frame(stranger, org, "member")
               )

      assert json_error(resp) == "project not found"
    end

    test "a foreign-org project is not found even for an org owner", %{owner: owner, org: org} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      for id <- [foreign.id, Ecto.UUID.generate(), "not-a-uuid"] do
        assert {:reply, %Response{isError: true} = resp, _} =
                 ListProjectMembers.execute(%{project_id: id}, mcp_frame(owner, org, "owner"))

        assert json_error(resp) == "project not found"
      end
    end

    test "a collaborator of a foreign project cannot list it through another org's token", %{
      org: org
    } do
      %{user: other_owner, organization: _other_org} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)
      # other_owner IS a collaborator of `foreign`, but the token is for `org`
      _ = membership_fixture(other_owner, org, "member")

      assert {:reply, %Response{isError: true} = resp, _} =
               ListProjectMembers.execute(
                 %{project_id: foreign.id},
                 mcp_frame(other_owner, org, "member")
               )

      assert json_error(resp) == "project not found"
    end
  end
end
