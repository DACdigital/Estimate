defmodule EstimateWeb.MCP.AuthzTest do
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, PortfolioFixtures, EstimationEngineFixtures, MCPFixtures}
  alias EstimateWeb.MCP.{Authz, Scope}

  defp claims(user, org, role), do: Scope.claims(mcp_frame(user, org, role))

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{owner: owner, org: org}
  end

  describe "require_write_enabled" do
    test "off by default, on after enable", %{owner: owner, org: org} do
      assert Authz.require_write_enabled(claims(owner, org, "owner")) == {:error, :write_disabled}
      enable_mcp_write(org)
      assert Authz.require_write_enabled(claims(owner, org, "owner")) == :ok
    end
  end

  describe "require_org_admin" do
    test "owner/admin pass, member fails", %{owner: owner, org: org} do
      assert Authz.require_org_admin(claims(owner, org, "owner")) == :ok
      assert Authz.require_org_admin(claims(owner, org, "admin")) == :ok
      assert Authz.require_org_admin(claims(owner, org, "member")) == {:error, :unauthorized}
    end

    test "claims without a role never pass", %{owner: owner} do
      assert Authz.require_org_admin(%{user_id: owner.id}) == {:error, :unauthorized}
      assert Authz.require_org_admin(%{}) == {:error, :unauthorized}
    end
  end

  describe "require_can_edit_project" do
    setup %{owner: owner} do
      project = project_fixture(nil, owner)
      %{project: project}
    end

    test "org admin always passes", %{owner: owner, org: org, project: project} do
      assert Authz.require_can_edit_project(project.id, claims(owner, org, "admin")) == :ok
    end

    test "member who is owner/editor collaborator passes; viewer/non-collaborator fails",
         %{org: org, project: project} do
      member = build_member(org)
      member = member.user

      # non-collaborator member
      assert Authz.require_can_edit_project(project.id, claims(member, org, "member")) ==
               {:error, :unauthorized}

      {:ok, _} = Estimate.Portfolio.add_collaborator(project.id, member.id, "viewer")

      assert Authz.require_can_edit_project(project.id, claims(member, org, "member")) ==
               {:error, :unauthorized}

      collab = Estimate.Portfolio.get_collaborator(project.id, member.id)
      {:ok, _} = Estimate.Portfolio.update_collaborator_role(collab, "editor")
      assert Authz.require_can_edit_project(project.id, claims(member, org, "member")) == :ok
    end
  end

  describe "project_id_for / ensure_project" do
    test "resolves estimation/epic/task/role to project; foreign → not_found",
         %{owner: owner, org: org} do
      project = project_fixture(nil, owner)
      est = estimation_fixture(project)
      epic = epic_fixture(est)
      task = task_fixture(epic)

      assert Authz.ensure_project(project.id, org.id) == {:ok, project.id}
      assert Authz.project_id_for(:estimation, est.id, org.id) == {:ok, project.id}
      assert Authz.project_id_for(:epic, epic.id, org.id) == {:ok, project.id}
      assert Authz.project_id_for(:task, task.id, org.id) == {:ok, project.id}

      %{organization: other} = user_with_organization_fixture()
      assert Authz.project_id_for(:estimation, est.id, other.id) == {:error, :not_found}
      assert Authz.ensure_project(project.id, other.id) == {:error, :not_found}
      assert Authz.project_id_for(:task, "not-a-uuid", org.id) == {:error, :not_found}
    end
  end

  describe "edit_gate/2" do
    setup %{owner: owner, org: org} do
      project = project_fixture(nil, owner)
      est = estimation_fixture(project)
      epic = epic_fixture(est)
      task = task_fixture(epic)

      {:ok, role} =
        Estimate.EstimationEngine.create_role(%{
          "estimation_id" => est.id,
          "name" => "BE",
          "abbreviation" => "BE"
        })

      %{user: viewer} = build_member(org)
      {:ok, _} = Estimate.Portfolio.add_collaborator(project.id, viewer.id, "viewer")
      %{user: editor} = build_member(org)
      {:ok, _} = Estimate.Portfolio.add_collaborator(project.id, editor.id, "editor")

      %{
        project: project,
        est: est,
        epic: epic,
        task: task,
        role: role,
        viewer: viewer,
        editor: editor
      }
    end

    test "org admin passes for every kind",
         %{owner: owner, org: org, project: project, est: est, epic: epic, role: role, task: task} do
      owner_claims = claims(owner, org, "owner")

      for {kind, id} <- [
            project: project.id,
            estimation: est.id,
            epic: epic.id,
            role: role.id,
            task: task.id
          ] do
        assert Authz.edit_gate(kind, id).(owner_claims) == :ok
      end
    end

    test "viewer collaborator is :unauthorized, editor collaborator passes",
         %{org: org, project: project, est: est, task: task, viewer: viewer, editor: editor} do
      viewer_claims = claims(viewer, org, "member")

      assert Authz.edit_gate(:estimation, est.id).(viewer_claims) == {:error, :unauthorized}
      assert Authz.edit_gate(:project, project.id).(viewer_claims) == {:error, :unauthorized}
      assert Authz.edit_gate(:task, task.id).(claims(editor, org, "member")) == :ok
    end

    test "an id from another org, an unknown id and a malformed id are :not_found",
         %{owner: owner, org: org} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign_project = project_fixture(nil, other_owner)
      owner_claims = claims(owner, org, "owner")

      for id <- [foreign_project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        assert Authz.edit_gate(:project, id).(owner_claims) == {:error, :not_found}
      end

      assert Authz.edit_gate(:epic, "not-a-uuid").(owner_claims) == {:error, :not_found}
    end
  end

  test "project_id_for(:project, …) and ensure_project/2 agree", %{owner: owner, org: org} do
    project = project_fixture(nil, owner)
    %{organization: other_org} = user_with_organization_fixture()

    assert Authz.project_id_for(:project, project.id, org.id) == {:ok, project.id}
    assert Authz.ensure_project(project.id, org.id) == {:ok, project.id}
    assert Authz.ensure_project(project.id, other_org.id) == {:error, :not_found}
  end

  describe "require_write_scope" do
    test "write scope passes, read-only fails", %{owner: owner, org: org} do
      full = Scope.claims(mcp_frame(owner, org, "owner"))
      assert Authz.require_write_scope(full) == :ok
      ro = Scope.claims(mcp_frame(owner, org, "owner", "mcp:read"))
      assert Authz.require_write_scope(ro) == {:error, :insufficient_scope}
    end
  end

  # Adds a second user as an org member (role "member") and returns %{user: user}.
  defp build_member(org) do
    user = user_fixture()
    _ = membership_fixture(user, org, "member")
    %{user: user}
  end

  describe "project member gates" do
    setup %{owner: owner, org: org} do
      project = project_fixture(nil, owner)

      member = fn role ->
        user = user_fixture()
        _ = membership_fixture(user, org, "member")
        if role, do: {:ok, _} = Estimate.Portfolio.add_collaborator(project.id, user.id, role)
        user
      end

      %{project: project, member: member}
    end

    test "require_can_manage_project: org admin and project owner pass; editor, viewer, outsider fail",
         %{owner: owner, org: org, project: project, member: member} do
      assert Authz.require_can_manage_project(project.id, claims(owner, org, "admin")) == :ok

      assert Authz.require_can_manage_project(project.id, claims(member.("owner"), org, "member")) ==
               :ok

      for role <- ["editor", "viewer", nil] do
        assert Authz.require_can_manage_project(project.id, claims(member.(role), org, "member")) ==
                 {:error, :unauthorized}
      end
    end

    test "require_can_view_project: admin and any collaborator pass; a non-collaborator gets :not_found",
         %{owner: owner, org: org, project: project, member: member} do
      assert Authz.require_can_view_project(project.id, claims(owner, org, "admin")) == :ok

      assert Authz.require_can_view_project(project.id, claims(member.("viewer"), org, "member")) ==
               :ok

      assert Authz.require_can_view_project(project.id, claims(member.(nil), org, "member")) ==
               {:error, :not_found}
    end

    test "manage_gate: a foreign-org project is :not_found even for an org owner", %{
      owner: owner,
      org: org
    } do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert Authz.manage_gate(foreign.id).(claims(owner, org, "owner")) == {:error, :not_found}
      assert Authz.manage_gate("not-a-uuid").(claims(owner, org, "owner")) == {:error, :not_found}
    end
  end
end
