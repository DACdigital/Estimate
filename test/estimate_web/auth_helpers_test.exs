defmodule EstimateWeb.AuthHelpersTest do
  use ExUnit.Case, async: true

  alias EstimateWeb.AuthHelpers
  alias Phoenix.LiveView.Socket

  defp socket(membership) do
    %Socket{assigns: %{__changed__: %{}, current_membership: membership, flash: %{}}}
  end

  describe "admin?/1" do
    test "owner and admin are admins; member and any other role are not" do
      assert AuthHelpers.admin?(%{role: "owner"})
      assert AuthHelpers.admin?(%{role: "admin"})
      refute AuthHelpers.admin?(%{role: "member"})
      refute AuthHelpers.admin?(%{role: "superuser"})
      refute AuthHelpers.admin?(%{role: nil})
    end

    test "no membership at all is never an admin" do
      refute AuthHelpers.admin?(nil)
      refute AuthHelpers.admin?(%{})
    end
  end

  describe "can_edit_project?/2" do
    test "an org admin may edit with or without a collaborator row" do
      assert AuthHelpers.can_edit_project?(%{role: "admin"}, nil)
      assert AuthHelpers.can_edit_project?(%{role: "owner"}, %{role: "viewer"})
    end

    test "a member may edit only as project owner or editor" do
      member = %{role: "member"}

      assert AuthHelpers.can_edit_project?(member, %{role: "owner"})
      assert AuthHelpers.can_edit_project?(member, %{role: "editor"})
      refute AuthHelpers.can_edit_project?(member, %{role: "viewer"})
      refute AuthHelpers.can_edit_project?(member, nil)
    end

    test "without a membership only the collaborator row counts" do
      assert AuthHelpers.can_edit_project?(nil, %{role: "editor"})
      refute AuthHelpers.can_edit_project?(nil, nil)
    end
  end

  describe "require_admin/2" do
    test "runs the action for an admin and returns its result" do
      assert AuthHelpers.require_admin(socket(%{role: "owner"}), fn -> :ran end) == :ran
    end

    test "refuses everyone else with a flash and does not run the action" do
      for membership <- [%{role: "member"}, nil] do
        assert {:noreply, refused} =
                 AuthHelpers.require_admin(socket(membership), fn ->
                   flunk("action must not run")
                 end)

        assert Phoenix.Flash.get(refused.assigns.flash, :error) == "Not authorized"
      end
    end
  end
end
