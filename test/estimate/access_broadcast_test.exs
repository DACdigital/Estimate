defmodule Estimate.AccessBroadcastTest do
  # Subscribes the test process to the per-user access topics: a successful
  # change of a role, a membership or a collaborator row broadcasts to the
  # affected users; a refused one broadcasts nothing.
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures
  import Estimate.PortfolioFixtures

  alias Estimate.{AccessEvents, Organizations, Portfolio}

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    %{org: org, owner: owner}
  end

  defp member(org, role \\ "member") do
    user = user_fixture()
    %{user: user, membership: membership_fixture(user, org, role)}
  end

  defp watch(users), do: Enum.each(users, &AccessEvents.subscribe(&1.id))

  describe "AccessEvents" do
    test "topic, subscribe and broadcast" do
      id = Ecto.UUID.generate()
      assert AccessEvents.topic(id) == "user_access:" <> id
      assert AccessEvents.subscribe(id) == :ok
      assert AccessEvents.broadcast(id) == :ok
      assert_receive {:access_changed, ^id}
    end
  end

  describe "membership" do
    test "role change tells the member", %{org: org} do
      %{user: user, membership: m} = member(org)
      watch([user])
      uid = user.id
      assert {:ok, _} = Organizations.update_membership_role(m, "admin")
      assert_receive {:access_changed, ^uid}
    end

    test "a refused role change tells nobody", %{org: org, owner: owner} do
      owner_membership = Organizations.get_user_membership(owner.id, org.id)
      watch([owner])

      assert {:error, :target_is_owner} =
               Organizations.update_membership_role(owner_membership, "member")

      assert {:error, :invalid_role} =
               Organizations.update_membership_role(owner_membership, "king")

      refute_receive {:access_changed, _}
    end

    test "delete_membership tells the removed member", %{org: org} do
      %{user: user, membership: m} = member(org)
      watch([user])
      uid = user.id
      assert {:ok, _} = Organizations.delete_membership(m)
      assert_receive {:access_changed, ^uid}
    end

    test "delete_membership tells the removed member and every new project owner", %{
      org: org,
      owner: owner
    } do
      %{user: leaving, membership: m} = member(org, "admin")
      %{user: heir} = member(org)
      project = project_fixture(customer_fixture(org), leaving)
      watch([leaving, heir, owner])

      assert {:ok, _} = Organizations.delete_membership(m, %{project.id => heir.id})

      assert_receive {:access_changed, a}
      assert_receive {:access_changed, b}
      assert Enum.sort([a, b]) == Enum.sort([leaving.id, heir.id])
      refute_receive {:access_changed, _}
    end

    test "a refused removal tells nobody", %{org: org, owner: owner} do
      owner_membership = Organizations.get_user_membership(owner.id, org.id)
      watch([owner])
      assert {:error, :target_is_owner} = Organizations.delete_membership(owner_membership)
      refute_receive {:access_changed, _}
    end

    test "leave_organization tells the leaver", %{org: org} do
      %{user: user} = member(org)
      watch([user])
      uid = user.id
      assert {:ok, _} = Organizations.leave_organization(user.id, org.id)
      assert_receive {:access_changed, ^uid}
    end

    test "a refused leave tells nobody", %{org: org, owner: owner} do
      watch([owner])
      assert {:error, :sole_owner} = Organizations.leave_organization(owner.id, org.id)
      refute_receive {:access_changed, _}
    end

    test "ownership transfer tells both users", %{org: org, owner: owner} do
      %{user: target} = member(org, "admin")
      watch([owner, target])

      assert {:ok, _} = Organizations.transfer_ownership(org.id, owner.id, target.id)

      assert_receive {:access_changed, a}
      assert_receive {:access_changed, b}
      assert Enum.sort([a, b]) == Enum.sort([owner.id, target.id])
    end

    test "a refused transfer tells nobody", %{org: org, owner: owner} do
      %{user: other} = member(org)
      watch([owner, other])
      assert {:error, :not_owner} = Organizations.transfer_ownership(org.id, other.id, owner.id)
      refute_receive {:access_changed, _}
    end
  end

  describe "project collaborators" do
    setup %{org: org, owner: owner} do
      %{user: user} = member(org)
      project = project_fixture(customer_fixture(org), owner)
      %{user: user, project: project}
    end

    test "add, role change and removal tell the collaborator", %{user: user, project: project} do
      watch([user])
      uid = user.id

      assert {:ok, collab} = Portfolio.add_collaborator(project.id, user.id, "viewer")
      assert_receive {:access_changed, ^uid}

      assert {:ok, collab} = Portfolio.update_collaborator_role(collab, "editor")
      assert_receive {:access_changed, ^uid}

      assert {:ok, _} = Portfolio.remove_collaborator(collab)
      assert_receive {:access_changed, ^uid}
    end

    test "failed operations tell nobody", %{owner: owner, project: project, user: user} do
      watch([owner, user])
      owner_collab = Portfolio.get_collaborator(project.id, owner.id)

      assert {:error, :last_owner} = Portfolio.update_collaborator_role(owner_collab, "viewer")
      assert {:error, :last_owner} = Portfolio.remove_collaborator(owner_collab)

      assert {:error, :not_a_member} =
               Portfolio.add_collaborator(project.id, Ecto.UUID.generate(), "viewer")

      refute_receive {:access_changed, _}
    end
  end
end
