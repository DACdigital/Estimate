defmodule EstimateWeb.SettingsLive.TrashTest do
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures
  import Estimate.EstimationEngineFixtures
  import Estimate.PortfolioFixtures

  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.Estimation
  alias Estimate.Repo

  setup :register_and_log_in_org_owner

  defp trash_path(org), do: ~p"/org/#{org.id}/settings/trash"

  defp deleted_estimation(user, attrs \\ %{}) do
    project = project_fixture(nil, user)
    estimation = estimation_fixture(project, attrs)
    {:ok, deleted} = EstimationEngine.soft_delete_estimation(estimation)
    deleted
  end

  describe "listing" do
    test "empty trash shows the empty state", %{conn: conn, org: org} do
      {:ok, lv, html} = live(conn, trash_path(org))
      assert html =~ "No deleted estimations"
      assert has_element?(lv, "#settings-rail")
      refute has_element?(lv, "button[phx-click=restore_estimation]")
    end

    test "lists this org's soft-deleted estimations with their project, not live or foreign ones",
         %{conn: conn, org: org, user: user} do
      gone = deleted_estimation(user, %{"name" => "Gone Estimation"})
      _live = estimation_fixture(project_fixture(nil, user), %{"name" => "Still Alive"})
      %{user: other_user} = user_with_organization_fixture()
      _foreign = deleted_estimation(other_user, %{"name" => "Foreign Deleted"})

      {:ok, lv, html} = live(conn, trash_path(org))

      assert html =~ "Gone Estimation"
      assert html =~ Repo.preload(gone, :project).project.name
      refute html =~ "No deleted estimations"
      refute html =~ "Still Alive"
      refute html =~ "Foreign Deleted"
      assert has_element?(lv, "button[phx-click=restore_estimation][phx-value-id='#{gone.id}']")
    end
  end

  describe "admin restore" do
    test "restores the estimation and removes it from the list", %{
      conn: conn,
      org: org,
      user: user
    } do
      deleted = deleted_estimation(user, %{"name" => "Bring Me Back"})
      {:ok, lv, _} = live(conn, trash_path(org))

      html = lv |> element("button[phx-click=restore_estimation]") |> render_click()

      assert html =~ "Estimation restored"
      assert html =~ "No deleted estimations"
      refute html =~ "Bring Me Back"
      assert Repo.get!(Estimation, deleted.id).deleted_at == nil
    end

    test "an id that is not in the list is refused and nothing changes", %{
      conn: conn,
      org: org,
      user: user
    } do
      deleted = deleted_estimation(user)
      %{user: other_user} = user_with_organization_fixture()
      foreign = deleted_estimation(other_user)
      {:ok, lv, _} = live(conn, trash_path(org))

      html = render_click(lv, "restore_estimation", %{"id" => foreign.id})

      assert html =~ "Estimation not found"
      assert Repo.get!(Estimation, foreign.id).deleted_at
      assert Repo.get!(Estimation, deleted.id).deleted_at
    end
  end

  describe "admin permanent delete" do
    test "asks for confirmation first; cancel keeps the estimation", %{
      conn: conn,
      org: org,
      user: user
    } do
      deleted = deleted_estimation(user, %{"name" => "Maybe Delete"})
      {:ok, lv, _} = live(conn, trash_path(org))

      html = lv |> element("button[phx-click=confirm_permanent_delete]") |> render_click()
      assert html =~ "Permanently delete"
      assert html =~ "Maybe Delete"
      assert Repo.get(Estimation, deleted.id)

      html = lv |> element("button[phx-click=cancel_permanent_delete]") |> render_click()
      refute html =~ "Permanently delete"
      assert html =~ "Maybe Delete"
      assert Repo.get(Estimation, deleted.id)
    end

    test "confirming deletes the row for good", %{conn: conn, org: org, user: user} do
      deleted = deleted_estimation(user, %{"name" => "Delete Forever Me"})
      {:ok, lv, _} = live(conn, trash_path(org))

      lv |> element("button[phx-click=confirm_permanent_delete]") |> render_click()
      html = lv |> element("button[phx-click=permanent_delete_estimation]") |> render_click()

      assert html =~ "Estimation permanently deleted"
      assert html =~ "No deleted estimations"
      refute html =~ "Delete Forever Me"
      refute Repo.get(Estimation, deleted.id)
    end

    test "an id that is not in the list is refused and the row survives", %{
      conn: conn,
      org: org,
      user: user
    } do
      %{user: other_user} = user_with_organization_fixture()
      foreign = deleted_estimation(other_user)
      _mine = deleted_estimation(user)
      {:ok, lv, _} = live(conn, trash_path(org))

      render_click(lv, "confirm_permanent_delete", %{"id" => foreign.id})
      html = render_click(lv, "permanent_delete_estimation", %{"id" => foreign.id})

      assert html =~ "Estimation not found"
      refute html =~ "Permanently delete"
      assert Repo.get(Estimation, foreign.id)
    end
  end

  describe "an estimation another admin already purged or restored" do
    test "restore: flash, row gone from the list, the next restore still works", %{
      conn: conn,
      org: org,
      user: user
    } do
      stale = deleted_estimation(user, %{"name" => "Stale One"})
      other = deleted_estimation(user, %{"name" => "Other One"})
      {:ok, lv, _} = live(conn, trash_path(org))

      Repo.delete!(stale)
      render_click(lv, "restore_estimation", %{"id" => stale.id})

      assert has_element?(lv, "#flash-error", "This estimation is no longer in the trash")
      refute render(lv) =~ "Stale One"

      lv
      |> element("button[phx-click=restore_estimation][phx-value-id='#{other.id}']")
      |> render_click()

      assert Repo.get!(Estimation, other.id).deleted_at == nil
    end

    test "restore of one restored meanwhile is refused the same way", %{
      conn: conn,
      org: org,
      user: user
    } do
      stale = deleted_estimation(user, %{"name" => "Restored Elsewhere"})
      {:ok, lv, _} = live(conn, trash_path(org))

      {:ok, _} = EstimationEngine.restore_estimation(stale)
      render_click(lv, "restore_estimation", %{"id" => stale.id})

      assert has_element?(lv, "#flash-error", "no longer in the trash")
      refute render(lv) =~ "Restored Elsewhere"
    end

    test "purge: flash, confirmation closed, row gone, view usable", %{
      conn: conn,
      org: org,
      user: user
    } do
      stale = deleted_estimation(user, %{"name" => "Purged Elsewhere"})
      other = deleted_estimation(user, %{"name" => "Still Here"})
      {:ok, lv, _} = live(conn, trash_path(org))

      lv
      |> element("button[phx-click=confirm_permanent_delete][phx-value-id='#{stale.id}']")
      |> render_click()

      Repo.delete!(stale)
      lv |> element("button[phx-click=permanent_delete_estimation]") |> render_click()

      assert has_element?(lv, "#flash-error", "This estimation is no longer in the trash")
      refute render(lv) =~ "Purged Elsewhere"
      refute render(lv) =~ "Permanently delete"

      lv
      |> element("button[phx-click=confirm_permanent_delete][phx-value-id='#{other.id}']")
      |> render_click()

      lv |> element("button[phx-click=permanent_delete_estimation]") |> render_click()
      refute Repo.get(Estimation, other.id)
    end
  end

  describe "non-admin" do
    test "a member is redirected to the dashboard with an error and the rail hides Trash", %{
      org: org,
      user: user
    } do
      _ = deleted_estimation(user)
      member = user_fixture()
      membership_fixture(member, org, "member")
      conn = log_in_user(build_conn(), member)

      assert {:error, {:live_redirect, %{to: to, flash: %{"error" => "Not authorized"}}}} =
               live(conn, trash_path(org))

      assert to == ~p"/org/#{org.id}"

      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}/settings")
      refute has_element?(lv, ~s(#settings-rail a[href="#{trash_path(org)}"]))
    end
  end
end
