defmodule Estimate.Portfolio.CollaboratorLastOwnerTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, PortfolioFixtures}
  alias Estimate.Portfolio
  alias Estimate.Portfolio.ProjectCollaborator

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    %{org: org, project: project, owner_collab: Portfolio.get_collaborator(project.id, owner.id)}
  end

  defp collab(org, project, role) do
    user = user_fixture()
    _ = membership_fixture(user, org)
    {:ok, collab} = Portfolio.add_collaborator(project.id, user.id, role)
    collab
  end

  defp role_of(collab), do: Repo.get!(ProjectCollaborator, collab.id).role

  test "demoting the only owner is refused and changes nothing", %{owner_collab: owner_collab} do
    assert {:error, :last_owner} = Portfolio.update_collaborator_role(owner_collab, "editor")
    assert role_of(owner_collab) == "owner"
  end

  test "removing the only owner is refused and changes nothing", %{owner_collab: owner_collab} do
    assert {:error, :last_owner} = Portfolio.remove_collaborator(owner_collab)
    assert Repo.get(ProjectCollaborator, owner_collab.id)
  end

  test "with two owners one may be demoted; the remaining one is then protected",
       %{org: org, project: project, owner_collab: first} do
    second = collab(org, project, "owner")

    assert {:ok, %ProjectCollaborator{role: "editor"}} =
             Portfolio.update_collaborator_role(first, "editor")

    # `second` was loaded while two owners existed; the guard reads the database, not the struct
    assert {:error, :last_owner} = Portfolio.remove_collaborator(second)
    assert {:error, :last_owner} = Portfolio.update_collaborator_role(second, "viewer")
    assert role_of(second) == "owner"
  end

  test "with two owners one may be removed", %{org: org, project: project, owner_collab: first} do
    _second = collab(org, project, "owner")
    assert {:ok, _} = Portfolio.remove_collaborator(first)
    refute Repo.get(ProjectCollaborator, first.id)
  end

  test "keeping the owner role on the only owner is allowed", %{owner_collab: owner_collab} do
    assert {:ok, %ProjectCollaborator{role: "owner"}} =
             Portfolio.update_collaborator_role(owner_collab, "owner")
  end

  test "non-owner rows are unaffected by the guard", %{org: org, project: project} do
    editor = collab(org, project, "editor")
    viewer = collab(org, project, "viewer")

    assert {:ok, %ProjectCollaborator{role: "viewer"}} =
             Portfolio.update_collaborator_role(editor, "viewer")

    assert {:ok, _} = Portfolio.remove_collaborator(viewer)
  end

  test "a project that already has no owner does not block non-owner changes, and can be given one",
       %{org: org, project: project, owner_collab: owner_collab} do
    editor = collab(org, project, "editor")
    viewer = collab(org, project, "viewer")
    # diverge: legacy data with zero owners (reachable before this rule existed)
    Repo.update_all(from(pc in ProjectCollaborator, where: pc.id == ^owner_collab.id),
      set: [role: "editor"]
    )

    assert {:ok, _} = Portfolio.remove_collaborator(viewer)

    assert {:ok, %ProjectCollaborator{role: "owner"}} =
             Portfolio.update_collaborator_role(editor, "owner")
  end

  test "an invalid role is still a changeset error", %{org: org, project: project} do
    editor = collab(org, project, "editor")
    assert {:error, %Ecto.Changeset{}} = Portfolio.update_collaborator_role(editor, "boss")
    assert role_of(editor) == "editor"
  end

  test "a collaborator that was already removed is :not_found, not a crash", %{
    org: org,
    project: project
  } do
    viewer = collab(org, project, "viewer")
    assert {:ok, _} = Portfolio.remove_collaborator(viewer)

    # `viewer` is now a stale struct, as a concurrent caller would hold
    assert {:error, :not_found} = Portfolio.remove_collaborator(viewer)
    assert {:error, :not_found} = Portfolio.update_collaborator_role(viewer, "editor")
  end

  # The Ecto sandbox shares one connection, so real lock contention cannot be
  # exercised here; this pins that the query is valid SQL and the contract.
  test "lock_owner_rows_of_projects_owned_by/2 is :ok for owners and non-owners alike", %{
    org: org,
    project: project
  } do
    owner = Repo.get_by!(ProjectCollaborator, project_id: project.id, role: "owner")
    viewer = collab(org, project, "viewer")

    assert :ok = Portfolio.lock_owner_rows_of_projects_owned_by(owner.user_id, org.id)
    assert :ok = Portfolio.lock_owner_rows_of_projects_owned_by(viewer.user_id, org.id)
  end
end
