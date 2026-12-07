defmodule EstimateWeb.ProjectLive.Show.CollaboratorsRaceTest do
  # The window LiveAccess cannot close: the acting user's authority is lost
  # after the per-event access check ran and before the write's transaction
  # locked their rows. The page then still believes `can_manage_collaborators`,
  # and the context function's in-transaction re-check is what refuses. The
  # handlers are called directly with that (now stale) socket.
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, CRMFixtures, PortfolioFixtures}
  alias Estimate.Portfolio
  alias Estimate.Portfolio.ProjectCollaborator
  alias EstimateWeb.ProjectLive.Show.Collaborators

  setup do
    %{organization: org} = user_with_organization_fixture()
    owner = user_fixture()
    _ = membership_fixture(owner, org)
    editor = user_fixture()
    _ = membership_fixture(editor, org)
    project = project_fixture(customer_fixture(org), owner)

    editor_collab =
      Repo.insert!(%ProjectCollaborator{
        project_id: project.id,
        user_id: editor.id,
        role: "editor"
      })

    # a second owner demotes `owner`, unseen by `owner`'s open page
    _ =
      Repo.insert!(%ProjectCollaborator{
        project_id: project.id,
        user_id: user_fixture().id,
        role: "owner"
      })

    Repo.update_all(
      from(pc in ProjectCollaborator,
        where: pc.project_id == ^project.id and pc.user_id == ^owner.id
      ),
      set: [role: "viewer"]
    )

    Repo.assume_app_role()
    Repo.put_org_id(org.id)
    Repo.put_user_id(owner.id)

    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        flash: %{},
        current_user: owner,
        current_collaborator: nil,
        org_id: org.id,
        project: project,
        can_manage_collaborators: true,
        collaborators: [editor_collab],
        available_members: [],
        removing_collaborator: editor_collab,
        collaborators_rev: 0
      }
    }

    %{socket: socket, editor_collab: editor_collab}
  end

  defp role_of(%ProjectCollaborator{id: id}),
    do: Repo.one(from(pc in ProjectCollaborator, where: pc.id == ^id, select: pc.role))

  test "a role change is refused with Not authorized and the select snaps back", ctx do
    assert {:noreply, socket} =
             Collaborators.change_collaborator_role(ctx.socket, %{
               "id" => ctx.editor_collab.id,
               "role" => "owner"
             })

    assert socket.assigns.flash["error"] == "Not authorized"
    assert socket.assigns.collaborators_rev == 1
    assert role_of(ctx.editor_collab) == "editor"
  end

  test "a removal is refused with Not authorized and the modal closes", ctx do
    assert {:noreply, socket} = Collaborators.remove_collaborator(ctx.socket, %{})

    assert socket.assigns.flash["error"] == "Not authorized"
    assert socket.assigns.removing_collaborator == nil
    assert role_of(ctx.editor_collab) == "editor"
    assert Portfolio.list_collaborators(ctx.socket.assigns.project.id) |> length() == 3
  end
end
