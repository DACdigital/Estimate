defmodule EstimateWeb.MCP.Tools.WriteProjectMembersTest do
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, PortfolioFixtures, MCPFixtures, MCPTestHelpers}

  alias Anubis.Server.Response
  alias Estimate.MCP.OAuth.Scopes
  alias Estimate.Portfolio
  alias Estimate.Repo

  alias EstimateWeb.MCP.Tools.{
    AddProjectMember,
    ListProjectMembers,
    RemoveProjectMember,
    UpdateProjectMember
  }

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    org = enable_mcp_write(org)
    project = project_fixture(nil, owner)
    target = user_fixture(%{name: "Tara Target"})
    _ = membership_fixture(target, org, "member")
    %{owner: owner, org: org, project: project, target: target}
  end

  defp member(org, project_and_role) do
    user = user_fixture()
    _ = membership_fixture(user, org, "member")

    with {project, role} <- project_and_role do
      # an earlier tool call in this test process left the caller's context behind
      {:ok, _} =
        Estimate.AccessHelpers.without_request_context(fn ->
          Portfolio.add_collaborator(project.id, user.id, role)
        end)
    end

    user
  end

  # %{user_id => role} for the whole project — the state every denial must leave untouched
  defp roles(project) do
    project.id |> Portfolio.list_collaborators() |> Map.new(&{&1.user_id, &1.role})
  end

  defp error(reply) do
    assert {:reply, %Response{isError: true} = resp, _} = reply
    json_error(resp)
  end

  describe "add_project_member" do
    test "project owner adds an org member by email with a role", %{
      owner: owner,
      org: org,
      project: project,
      target: target
    } do
      assert {:reply, resp, _} =
               AddProjectMember.execute(
                 %{project_id: project.id, email: String.upcase(target.email), role: "editor"},
                 mcp_frame(owner, org, "member")
               )

      refute resp.isError
      body = json_content(resp)

      assert %{"user_id" => uid, "name" => "Tara Target", "email" => email, "role" => "editor"} =
               body

      assert uid == target.id
      assert email == target.email
      assert body["project_id"] == project.id
      assert body["url"] =~ "/projects/#{project.id}/collaborators"
      assert roles(project)[target.id] == "editor"
    end

    test "role defaults to viewer", %{owner: owner, org: org, project: project, target: target} do
      assert {:reply, resp, _} =
               AddProjectMember.execute(
                 %{project_id: project.id, email: target.email},
                 mcp_frame(owner, org)
               )

      refute resp.isError
      assert roles(project)[target.id] == "viewer"
    end

    test "an org admin who is not on the project may add, including themselves", %{
      org: org,
      project: project
    } do
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")

      assert {:reply, resp, _} =
               AddProjectMember.execute(
                 %{project_id: project.id, email: admin.email, role: "owner"},
                 mcp_frame(admin, org, "admin")
               )

      refute resp.isError
      assert roles(project)[admin.id] == "owner"
    end

    test "editor and viewer callers are not authorized; a non-collaborator gets not found", %{
      org: org,
      project: project,
      target: target
    } do
      # the projects row-level policy hides the project from an org member who is not on it,
      # so the lookup fails before the authorization answer and no project existence leaks
      for {spec, expected} <- [
            {{project, "editor"}, "not authorized"},
            {{project, "viewer"}, "not authorized"},
            {nil, "not found"}
          ] do
        caller = member(org, spec)
        before = roles(project)

        assert error(
                 AddProjectMember.execute(
                   %{project_id: project.id, email: target.email, role: "viewer"},
                   mcp_frame(caller, org, "member")
                 )
               ) == expected

        assert roles(project) == before
      end
    end

    test "an email outside the org is refused with the same text as an unknown one", %{
      owner: owner,
      org: org,
      project: project
    } do
      %{user: outsider} = user_with_organization_fixture()
      before = roles(project)

      for email <- [outsider.email, "nobody@example.com"] do
        assert error(
                 AddProjectMember.execute(
                   %{project_id: project.id, email: email},
                   mcp_frame(owner, org)
                 )
               ) == "no organization member with that email"
      end

      assert roles(project) == before
    end

    test "adding an existing member is refused and keeps the role", %{
      owner: owner,
      org: org,
      project: project
    } do
      existing = member(org, {project, "viewer"})

      assert error(
               AddProjectMember.execute(
                 %{project_id: project.id, email: existing.email, role: "owner"},
                 mcp_frame(owner, org)
               )
             ) == "already a project member; use update_project_member to change the role"

      assert roles(project)[existing.id] == "viewer"
    end

    test "a foreign-org project is not found, even for an org owner", %{
      owner: owner,
      org: org,
      target: target
    } do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert error(
               AddProjectMember.execute(
                 %{project_id: foreign.id, email: target.email},
                 mcp_frame(owner, org)
               )
             ) == "not found"

      assert roles(foreign) == %{other_owner.id => "owner"}
    end

    test "writes disabled and read-only scope are refused", %{
      owner: owner,
      org: org,
      project: project,
      target: target
    } do
      assert error(
               AddProjectMember.execute(
                 %{project_id: project.id, email: target.email},
                 mcp_frame(owner, org, "owner", Scopes.read_only())
               )
             ) =~ "read-only"

      {:ok, _} =
        Estimate.Organizations.update_mcp_write_settings(org, %{mcp_write_enabled: false})

      assert error(
               AddProjectMember.execute(
                 %{project_id: project.id, email: target.email},
                 mcp_frame(owner, org)
               )
             ) =~ "writes are disabled"

      refute Map.has_key?(roles(project), target.id)
    end
  end

  describe "update_project_member" do
    setup %{org: org, project: project} do
      %{editor: member(org, {project, "editor"})}
    end

    test "project owner changes a role", %{
      owner: owner,
      org: org,
      project: project,
      editor: editor
    } do
      assert {:reply, resp, _} =
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: editor.email, role: "viewer"},
                 mcp_frame(owner, org, "member")
               )

      refute resp.isError
      assert %{"user_id" => uid, "role" => "viewer", "url" => _} = json_content(resp)
      assert uid == editor.id
      assert roles(project)[editor.id] == "viewer"
    end

    test "an editor cannot change roles", %{
      org: org,
      project: project,
      editor: editor,
      owner: owner
    } do
      before = roles(project)

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: owner.email, role: "viewer"},
                 mcp_frame(editor, org, "member")
               )
             ) == "not authorized"

      assert roles(project) == before
    end

    test "you cannot change your own role", %{owner: owner, org: org, project: project} do
      _second_owner = member(org, {project, "owner"})

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: owner.email, role: "viewer"},
                 mcp_frame(owner, org)
               )
             ) == "you cannot change your own project access"

      assert roles(project)[owner.id] == "owner"
    end

    test "an org admin cannot demote the only owner", %{owner: owner, org: org, project: project} do
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: owner.email, role: "editor"},
                 mcp_frame(admin, org, "admin")
               )
             ) == "cannot remove or demote the last project owner"

      assert roles(project)[owner.id] == "owner"
    end

    test "an org member who is not on the project is refused as not a project member", %{
      owner: owner,
      org: org,
      project: project,
      target: target
    } do
      before = roles(project)

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: target.email, role: "editor"},
                 mcp_frame(owner, org)
               )
             ) == "not a project member"

      refute Map.has_key?(roles(project), target.id)
      assert roles(project) == before
    end

    test "a foreign-org project is not found", %{owner: owner, org: org} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: foreign.id, email: other_owner.email, role: "viewer"},
                 mcp_frame(owner, org)
               )
             ) == "not found"

      assert roles(foreign) == %{other_owner.id => "owner"}
    end
  end

  describe "remove_project_member" do
    setup %{org: org, project: project} do
      %{viewer: member(org, {project, "viewer"})}
    end

    test "project owner removes a member", %{
      owner: owner,
      org: org,
      project: project,
      viewer: viewer
    } do
      assert {:reply, resp, _} =
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: viewer.email},
                 mcp_frame(owner, org, "member")
               )

      refute resp.isError

      assert json_content(resp) == %{
               "removed" => true,
               "project_id" => project.id,
               "user_id" => viewer.id,
               "email" => viewer.email
             }

      refute Map.has_key?(roles(project), viewer.id)
    end

    test "a viewer cannot remove anyone", %{
      org: org,
      project: project,
      viewer: viewer,
      owner: owner
    } do
      before = roles(project)

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: owner.email},
                 mcp_frame(viewer, org, "member")
               )
             ) == "not authorized"

      assert roles(project) == before
    end

    test "you cannot remove yourself", %{owner: owner, org: org, project: project} do
      _second_owner = member(org, {project, "owner"})

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: owner.email},
                 mcp_frame(owner, org)
               )
             ) == "you cannot change your own project access"

      assert roles(project)[owner.id] == "owner"
    end

    test "an org admin cannot remove the only owner", %{owner: owner, org: org, project: project} do
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: owner.email},
                 mcp_frame(admin, org, "admin")
               )
             ) == "cannot remove or demote the last project owner"

      assert roles(project)[owner.id] == "owner"
    end

    test "removing someone who is not on the project is refused", %{
      owner: owner,
      org: org,
      project: project,
      target: target
    } do
      before = roles(project)

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: target.email},
                 mcp_frame(owner, org)
               )
             ) == "not a project member"

      assert roles(project) == before
    end

    test "a foreign-org project is not found and untouched", %{owner: owner, org: org} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: foreign.id, email: other_owner.email},
                 mcp_frame(owner, org)
               )
             ) == "not found"

      assert roles(foreign) == %{other_owner.id => "owner"}
    end
  end

  describe "collaborator rows of users who left the organization" do
    # Leftover state from before delete_membership/2 cleaned collaborator rows:
    # delete only the membership row, bypassing delete_membership/2.
    defp leftover(org, project, role) do
      user = member(org, {project, role})
      membership = Estimate.Organizations.get_user_membership(user.id, org.id)
      Repo.delete!(membership)
      user
    end

    test "list_project_members still lists them", %{owner: owner, org: org, project: project} do
      ex = leftover(org, project, "viewer")

      assert {:reply, resp, _} =
               ListProjectMembers.execute(%{project_id: project.id}, mcp_frame(owner, org))

      assert ex.id in Enum.map(json_content(resp)["members"], & &1["user_id"])
    end

    test "remove_project_member removes the row (case-insensitive, trimmed email)", %{
      owner: owner,
      org: org,
      project: project
    } do
      ex = leftover(org, project, "viewer")

      assert {:reply, resp, _} =
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: "  " <> String.upcase(ex.email) <> " "},
                 mcp_frame(owner, org)
               )

      refute resp.isError
      assert json_content(resp)["user_id"] == ex.id
      refute Map.has_key?(roles(project), ex.id)
    end

    test "the last-owner guard still applies", %{org: org, project: project} do
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")
      owner_ex = leftover(org, project, "owner")
      # demote the original owner so the leftover row is the last owner
      original = Enum.find(Portfolio.list_collaborators(project.id), &(&1.user_id != owner_ex.id))
      {:ok, _} = Portfolio.update_collaborator_role(original, "viewer")
      before = roles(project)

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: owner_ex.email},
                 mcp_frame(admin, org, "admin")
               )
             ) == "cannot remove or demote the last project owner"

      assert roles(project) == before
    end

    test "update_project_member still requires an organization member", %{
      owner: owner,
      org: org,
      project: project
    } do
      ex = leftover(org, project, "viewer")
      before = roles(project)

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: ex.email, role: "editor"},
                 mcp_frame(owner, org)
               )
             ) == "no organization member with that email"

      assert roles(project) == before
    end

    test "an e-mail with an account but no row on THIS project is not resolved", %{
      owner: owner,
      org: org,
      project: project
    } do
      stranger = user_fixture()

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: stranger.email},
                 mcp_frame(owner, org)
               )
             ) == "no organization member with that email"
    end
  end
end
