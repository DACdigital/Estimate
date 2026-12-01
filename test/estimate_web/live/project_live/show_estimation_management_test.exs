defmodule EstimateWeb.ProjectLive.ShowEstimationManagementTest do
  # The project page as each kind of user drives it: the dashboard figures, the
  # estimations tab (set current / delete / trash), the new-estimation modal (blank,
  # template, JSON, copy), the project details form and the danger zone.
  #
  # Roles: owner (project owner collaborator), editor (editor collaborator, no delete),
  # viewer (read only), admin (org admin, not a collaborator).
  #
  # For every refusal the control is asserted ABSENT and a FORGED event with the real
  # event name and payload shape is asserted refused with the handler's flash and an
  # unchanged database.
  #
  # Not here: renaming an estimation lives on the estimator page (EstimatorLive.Settings,
  # see estimator_live/settings_test.exs), not on the project page.
  use EstimateWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures
  import Estimate.PortfolioFixtures
  import Estimate.EstimationEngineFixtures
  import Estimate.ExactEstimationFixtures

  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.Calculator
  alias Estimate.Organizations.Currencies
  alias Estimate.Portfolio
  alias Estimate.Templates

  defp assigns(lv), do: :sys.get_state(lv.pid).socket.assigns

  defp overview_path(org, project), do: ~p"/org/#{org.id}/projects/#{project.id}"
  defp estimations_path(org, project), do: ~p"/org/#{org.id}/projects/#{project.id}/estimations"

  defp squish(lazy), do: lazy |> LazyHTML.text() |> String.split() |> Enum.join(" ")

  # LiveView renders without whitespace between tags: add it back so adjacent
  # elements do not run together ("38.0h$3,220.00")
  defp parse(html), do: html |> String.replace("><", "> <") |> LazyHTML.from_fragment()

  defp text(html, selector), do: html |> parse() |> LazyHTML.query(selector) |> squish()

  defp live_as(conn, user, path), do: live(log_in_user(conn, user), path)

  defp live_estimations(ids), do: Enum.sort(Enum.map(ids, & &1.id))

  defp listed(project), do: EstimationEngine.list_estimations(project.id, project.organization_id)
  defp trashed(project), do: EstimationEngine.list_deleted_estimations(project.id)

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)

    member = fn role ->
      user = user_fixture()
      _ = membership_fixture(user, org, if(role == "admin", do: "admin", else: "member"))

      if role != "admin",
        do: {:ok, _} = Portfolio.add_collaborator(project.id, user.id, role)

      user
    end

    # the first estimation of a project becomes current automatically
    current = exact_estimation(project)
    other = estimation_fixture(project, %{"name" => "Second"})
    assert current.is_current
    refute other.is_current

    %{
      org: org,
      project: project,
      owner: owner,
      editor: member.("editor"),
      viewer: member.("viewer"),
      admin: member.("admin"),
      current: current,
      other: other
    }
  end

  describe "dashboard on the project overview" do
    test "shows the current estimation's exact figures and switches tabs", ctx do
      %{conn: conn, org: org, project: project, owner: owner, current: current} = ctx
      {:ok, lv, html} = live_as(conn, owner, overview_path(org, project))

      # base 3220 / 38h; overheads 240 + 300 + 156; final 3916 / 45.8h
      assert text(html, "#dash-card-base") == "Base 38.0h $3,220.00"
      assert text(html, "#dash-card-total") == "Final Total 45.8h $3,916.00"
      assert text(html, "#dash-estimation-link") == current.name

      # the dashboard is exactly the Calculator's numbers
      assert Decimal.equal?(
               Calculator.calc_total_with_overhead_cost(current.epics, current.roles),
               Decimal.new("3916")
             )

      html = lv |> element("#dash-tab-by_epic") |> render_click()
      assert text(html, "#dash-epic-total") == "Total 5 38.0h $3,220.00 $3,916.00"
      assert assigns(lv).dashboard_tab == :by_epic

      html = lv |> element("#dash-tab-by_priority") |> render_click()
      assert text(html, "#dash-priority-must") == "Must 2 14.0h $1,616.00"
      assert text(html, "#dash-priority-wont") == "Won't 1 5.0h $520.00"

      html = lv |> element("#dash-tab-by_role") |> render_click()

      assert text(html, "#dash-role-total") ==
               "Total 38.0h $3,220.00 2.7h $240.00 3.5h $300.00 1.7h $156.00 45.8h $3,916.00"
    end

    test "with several estimations only the current one feeds the dashboard; setting another current moves it",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner, current: current, other: other} =
        ctx

      {:ok, lv, html} = live_as(conn, owner, estimations_path(org, project))

      # the marker: "Current" badge on the current row, "Set current" on the other only
      refute has_element?(
               lv,
               ~s(button[phx-click=set_current_estimation][phx-value-id="#{current.id}"])
             )

      assert has_element?(
               lv,
               ~s(button[phx-click=set_current_estimation][phx-value-id="#{other.id}"])
             )

      assert html =~ "Current"
      assert has_element?(lv, "#estimation-current-#{current.id}")
      refute has_element?(lv, "#estimation-current-#{other.id}")

      lv
      |> element(~s(button[phx-click=set_current_estimation][phx-value-id="#{other.id}"]))
      |> render_click()

      # marker moved
      assert has_element?(lv, "#estimation-current-#{other.id}")
      refute has_element?(lv, "#estimation-current-#{current.id}")

      assert has_element?(
               lv,
               ~s(button[phx-click=set_current_estimation][phx-value-id="#{current.id}"])
             )

      refute has_element?(
               lv,
               ~s(button[phx-click=set_current_estimation][phx-value-id="#{other.id}"])
             )

      assert EstimationEngine.get_estimation!(other.id, org.id).is_current
      refute EstimationEngine.get_estimation!(current.id, org.id).is_current

      # the dashboard now describes "Second" (no tasks): zero hours, no money
      html = render_patch(lv, overview_path(org, project))
      assert text(html, "#dash-estimation-link") == "Second"
      assert text(html, "#dash-card-total") == "Final Total 0h -"
      assert text(html, "#dash-card-base") == "Base 0h -"
    end

    test "a project without estimations shows the empty state and no figures", ctx do
      %{conn: conn, org: org, owner: owner} = ctx
      empty = project_fixture(nil, owner)

      {:ok, lv, html} = live_as(conn, owner, overview_path(org, empty))

      assert html =~ "No estimations yet"
      refute has_element?(lv, "#dash-card-total")
      refute has_element?(lv, "#dash-tab-by_role")
    end
  end

  describe "which estimation controls each role sees (estimations tab)" do
    defp controls(lv, ctx) do
      %{
        new: has_element?(lv, "button[phx-click=open_estimation_modal]"),
        set_current:
          has_element?(
            lv,
            ~s(button[phx-click=set_current_estimation][phx-value-id="#{ctx.other.id}"])
          ),
        delete:
          has_element?(
            lv,
            ~s(button[phx-click=confirm_delete_estimation][phx-value-id="#{ctx.other.id}"])
          )
      }
    end

    test "owner, org admin: create, set current and delete", ctx do
      for user <- [ctx.owner, ctx.admin] do
        {:ok, lv, _} = live_as(ctx.conn, user, estimations_path(ctx.org, ctx.project))
        assert controls(lv, ctx) == %{new: true, set_current: true, delete: true}
      end
    end

    test "editor: create and set current, no delete", ctx do
      {:ok, lv, _} = live_as(ctx.conn, ctx.editor, estimations_path(ctx.org, ctx.project))
      assert controls(lv, ctx) == %{new: true, set_current: true, delete: false}
    end

    test "the current estimation row never offers delete", ctx do
      {:ok, lv, _} = live_as(ctx.conn, ctx.owner, estimations_path(ctx.org, ctx.project))

      refute has_element?(
               lv,
               ~s(button[phx-click=confirm_delete_estimation][phx-value-id="#{ctx.current.id}"])
             )
    end
  end

  describe "estimation list through the UI" do
    test "an editor sets another estimation current", ctx do
      %{conn: conn, org: org, project: project, editor: editor, other: other, current: current} =
        ctx

      {:ok, lv, _} = live_as(conn, editor, estimations_path(org, project))

      lv
      |> element(~s(button[phx-click=set_current_estimation][phx-value-id="#{other.id}"]))
      |> render_click()

      assert Enum.find(listed(project), & &1.is_current).id == other.id
      assert assigns(lv).current_estimation.id == other.id
      refute Enum.find(listed(project), &(&1.id == current.id)).is_current
    end

    test "delete: confirm, cancel, confirm again, delete moves it to the trash (owner)", ctx do
      %{conn: conn, org: org, project: project, owner: owner, other: other} = ctx
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      confirm = ~s(button[phx-click=confirm_delete_estimation][phx-value-id="#{other.id}"])

      html = lv |> element(confirm) |> render_click()
      assert squish(parse(html)) =~ ~s(Delete "Second"?)
      assert has_element?(lv, ~s(button[phx-click=delete_estimation][phx-value-id="#{other.id}"]))

      lv |> element("button[phx-click=cancel_delete_estimation]") |> render_click()
      refute has_element?(lv, "button[phx-click=delete_estimation]")
      assert Enum.any?(listed(project), &(&1.id == other.id))

      lv |> element(confirm) |> render_click()

      html =
        lv
        |> element(~s(button[phx-click=delete_estimation][phx-value-id="#{other.id}"]))
        |> render_click()

      assert html =~ "Estimation moved to trash"
      refute Enum.any?(listed(project), &(&1.id == other.id))
      assert Enum.map(trashed(project), & &1.id) == [other.id]
      # the trash section appears, collapsed, with the count
      assert html =~ "Trash (1)"
    end

    test "an org admin (not a collaborator) deletes an estimation", ctx do
      %{conn: conn, org: org, project: project, admin: admin, other: other} = ctx
      {:ok, lv, _} = live_as(conn, admin, estimations_path(org, project))

      lv
      |> element(~s(button[phx-click=confirm_delete_estimation][phx-value-id="#{other.id}"]))
      |> render_click()

      html =
        lv
        |> element(~s(button[phx-click=delete_estimation][phx-value-id="#{other.id}"]))
        |> render_click()

      assert html =~ "Estimation moved to trash"
      assert Enum.map(trashed(project), & &1.id) == [other.id]
    end

    test "trash: expand, restore, delete again, permanent delete removes the rows (owner)", ctx do
      %{conn: conn, org: org, project: project, owner: owner, other: other} = ctx
      {:ok, _} = EstimationEngine.soft_delete_estimation(other)

      {:ok, lv, html} = live_as(conn, owner, estimations_path(org, project))
      assert html =~ "Trash (1)"
      # collapsed: no restore control yet
      refute has_element?(lv, "button[phx-click=restore_estimation]")

      lv |> element("button[phx-click=toggle_trash]") |> render_click()

      assert has_element?(
               lv,
               ~s(button[phx-click=restore_estimation][phx-value-id="#{other.id}"])
             )

      html =
        lv
        |> element(~s(button[phx-click=restore_estimation][phx-value-id="#{other.id}"]))
        |> render_click()

      assert html =~ "Estimation restored"
      assert Enum.any?(listed(project), &(&1.id == other.id))
      assert trashed(project) == []

      # trash it again, then remove it for good through the confirmation row
      {:ok, _} =
        EstimationEngine.soft_delete_estimation(
          EstimationEngine.get_estimation!(other.id, org.id)
        )

      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      lv |> element("button[phx-click=toggle_trash]") |> render_click()

      html =
        lv
        |> element(~s(button[phx-click=confirm_permanent_delete][phx-value-id="#{other.id}"]))
        |> render_click()

      assert squish(parse(html)) =~ ~s(Permanently delete "Second"?)

      lv |> element("button[phx-click=cancel_permanent_delete]") |> render_click()
      refute has_element?(lv, "button[phx-click=permanent_delete_estimation]")
      assert Enum.map(trashed(project), & &1.id) == [other.id]

      lv
      |> element(~s(button[phx-click=confirm_permanent_delete][phx-value-id="#{other.id}"]))
      |> render_click()

      html =
        lv
        |> element(~s(button[phx-click=permanent_delete_estimation][phx-value-id="#{other.id}"]))
        |> render_click()

      assert html =~ "Estimation permanently deleted"
      assert trashed(project) == []

      assert_raise Ecto.NoResultsError, fn ->
        EstimationEngine.get_estimation!(other.id, org.id)
      end
    end

    test "restoring when another estimation is current keeps the current marker (restore assigns current_estimation)",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner, other: other, current: current} =
        ctx

      {:ok, _} = EstimationEngine.soft_delete_estimation(other)
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      lv |> element("button[phx-click=toggle_trash]") |> render_click()

      lv
      |> element(~s(button[phx-click=restore_estimation][phx-value-id="#{other.id}"]))
      |> render_click()

      assert assigns(lv).current_estimation.id == current.id
    end

    test "restoring into a project without a current estimation makes the restored one current",
         ctx do
      # soft-deleting the current one is refused in the UI; do it in the context
      %{conn: conn, org: org, project: project, owner: owner, other: other, current: current} =
        ctx

      {:ok, _} =
        EstimationEngine.soft_delete_estimation(
          EstimationEngine.get_estimation!(current.id, org.id)
        )

      {:ok, _} = EstimationEngine.soft_delete_estimation(other)
      assert listed(project) == []

      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      lv |> element("button[phx-click=toggle_trash]") |> render_click()

      lv
      |> element(~s(button[phx-click=restore_estimation][phx-value-id="#{other.id}"]))
      |> render_click()

      assert Enum.map(listed(project), & &1.id) == [other.id]
      assert Enum.find(listed(project), & &1.is_current).id == other.id
      assert assigns(lv).current_estimation.id == other.id
    end
  end

  describe "a trashed estimation purged or restored elsewhere meanwhile" do
    setup ctx do
      {:ok, _} = EstimationEngine.soft_delete_estimation(ctx.other)
      [stale] = trashed(ctx.project)

      {:ok, lv, _} = live_as(ctx.conn, ctx.owner, estimations_path(ctx.org, ctx.project))
      lv |> element("button[phx-click=toggle_trash]") |> render_click()

      row = ~s(button[phx-click=restore_estimation][phx-value-id="#{stale.id}"])
      assert has_element?(lv, row)

      %{lv: lv, stale: stale, row: row}
    end

    test "restore: 'no longer in the trash', the stale row disappears", ctx do
      %{lv: lv, stale: stale, row: row} = ctx
      {:ok, _} = EstimationEngine.hard_delete_estimation(stale)

      render_click(lv, "restore_estimation", %{"id" => stale.id})

      assert has_element?(lv, "#flash-error", "This estimation is no longer in the trash")
      refute has_element?(lv, row)
      assert assigns(lv).deleted_estimations == []
    end

    test "restore of one already restored: same flash, and it shows in the live list", ctx do
      %{lv: lv, stale: stale, row: row} = ctx
      {:ok, _} = EstimationEngine.restore_estimation(stale)

      render_click(lv, "restore_estimation", %{"id" => stale.id})

      assert has_element?(lv, "#flash-error", "This estimation is no longer in the trash")
      refute has_element?(lv, row)
      assert stale.id in Enum.map(assigns(lv).estimations, & &1.id)
    end

    test "permanent delete: same flash, confirmation closed, stale row gone", ctx do
      %{lv: lv, stale: stale, row: row} = ctx

      lv
      |> element(~s(button[phx-click=confirm_permanent_delete][phx-value-id="#{stale.id}"]))
      |> render_click()

      {:ok, _} = EstimationEngine.hard_delete_estimation(stale)

      lv
      |> element(~s(button[phx-click=permanent_delete_estimation][phx-value-id="#{stale.id}"]))
      |> render_click()

      assert has_element?(lv, "#flash-error", "This estimation is no longer in the trash")
      refute has_element?(lv, "button[phx-click=permanent_delete_estimation]")
      refute has_element?(lv, row)
      assert assigns(lv).permanently_deleting == nil
    end
  end

  describe "forged events (real event names and payloads) are refused" do
    test "editor: delete, restore and permanent delete need project-delete rights", ctx do
      %{conn: conn, org: org, project: project, editor: editor, other: other} = ctx

      {:ok, trashed_est} =
        EstimationEngine.soft_delete_estimation(estimation_fixture(project, %{"name" => "Gone"}))

      {:ok, lv, _} = live_as(conn, editor, estimations_path(org, project))

      # delete_estimation (Show.Estimations.delete_estimation/2) -> Authz.require_can_delete
      html = render_click(lv, "delete_estimation", %{"id" => other.id})
      assert html =~ "Not authorized"
      assert Enum.any?(listed(project), &(&1.id == other.id))
      assert assigns(lv).deleting_estimation == nil

      # restore_estimation
      render_click(lv, "lv:clear-flash", %{"key" => "error"})
      html = render_click(lv, "restore_estimation", %{"id" => trashed_est.id})
      assert html =~ "Not authorized"
      assert Enum.map(trashed(project), & &1.id) == [trashed_est.id]

      # permanent_delete_estimation
      render_click(lv, "lv:clear-flash", %{"key" => "error"})
      html = render_click(lv, "permanent_delete_estimation", %{"id" => trashed_est.id})
      assert html =~ "Not authorized"
      assert Enum.map(trashed(project), & &1.id) == [trashed_est.id]
      assert Estimate.Repo.get!(EstimationEngine.Estimation, trashed_est.id).deleted_at
    end

    test "viewer: no controls, and set current / create / save are refused with real ids", ctx do
      %{conn: conn, org: org, project: project, viewer: viewer, other: other, current: current} =
        ctx

      {:ok, lv, _} = live_as(conn, viewer, estimations_path(org, project))
      %{new: new?, delete: delete?, set_current: set_current?} = controls(lv, ctx)
      refute new?
      refute delete?
      refute set_current?

      html = render_click(lv, "set_current_estimation", %{"id" => other.id})
      assert html =~ "Not authorized"
      assert Enum.find(listed(project), & &1.is_current).id == current.id
      assert assigns(lv).current_estimation.id == current.id

      before = live_estimations(listed(project))
      render_click(lv, "lv:clear-flash", %{"key" => "error"})

      html =
        render_click(lv, "create_estimation", %{
          "estimation" => %{"name" => "Viewer Made"},
          "source" => "fresh"
        })

      assert html =~ "Not authorized"
      assert live_estimations(listed(project)) == before
    end

    test "viewer: the project details form has no Save and a forged save changes nothing", ctx do
      %{conn: conn, org: org, project: project, viewer: viewer} = ctx
      {:ok, lv, _} = live_as(conn, viewer, overview_path(org, project))

      refute has_element?(lv, "#project-form button[type=submit]")

      html = render_click(lv, "save", %{"project" => %{"name" => "Hijacked"}})
      assert html =~ "Not authorized"
      assert Portfolio.get_project_with_roles!(project.id, org.id).name == project.name
    end

    test "editor: the danger zone is absent and a forged delete with the right name is refused",
         ctx do
      %{conn: conn, org: org, project: project, editor: editor} = ctx
      {:ok, lv, _} = live_as(conn, editor, overview_path(org, project))

      refute has_element?(lv, "button[phx-click=confirm_delete_project]")

      # confirm_delete_project is gated: the modal never opens
      html = render_click(lv, "confirm_delete_project", %{})
      assert html =~ "Not authorized"
      refute has_element?(lv, "#delete-project-modal")

      # typing the name is not gated, deleting is
      render_click(lv, "lv:clear-flash", %{"key" => "error"})
      render_click(lv, "validate_delete_confirmation", %{"value" => project.name})
      html = render_click(lv, "delete_project", %{})
      assert html =~ "Not authorized"
      assert Portfolio.get_project_with_roles!(project.id, org.id).id == project.id
    end
  end

  describe "project details" do
    test "an editor edits the project and the new name is stored and shown", ctx do
      %{conn: conn, org: org, project: project, editor: editor} = ctx
      {:ok, lv, _} = live_as(conn, editor, overview_path(org, project))

      html =
        lv
        |> form("#project-form", %{"project" => %{"name" => "Renamed By Editor"}})
        |> render_submit()

      assert html =~ "Project updated"
      assert Portfolio.get_project_with_roles!(project.id, org.id).name == "Renamed By Editor"
      assert assigns(lv).project.name == "Renamed By Editor"
    end

    test "the validate event marks an invalid change without saving it", ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      {:ok, lv, _} = live_as(conn, owner, overview_path(org, project))

      lv
      |> form("#project-form", %{"project" => %{"name" => ""}})
      |> render_change()

      assert assigns(lv).form.source.action == :validate
      assert Portfolio.get_project_with_roles!(project.id, org.id).name == project.name
    end
  end

  describe "danger zone" do
    test "an org admin deletes the project through the modal: the button needs the exact name",
         ctx do
      %{conn: conn, org: org, project: project, admin: admin} = ctx
      {:ok, lv, _} = live_as(conn, admin, overview_path(org, project))

      lv |> element("button[phx-click=confirm_delete_project]") |> render_click()
      assert has_element?(lv, "#delete-project-modal")

      # the impact numbers: 2 estimations (current + Second), 5 tasks, 3 collaborators (owner, editor, viewer)
      impact = text(render(lv), "#delete-project-modal ul")
      assert impact =~ "2 estimations"
      assert impact =~ "5 tasks across all estimations"
      assert impact =~ "3 collaborator assignments"

      # a wrong name keeps the button disabled
      lv
      |> element("#delete-project-modal input[phx-keyup=validate_delete_confirmation]")
      |> render_keyup(%{"value" => "nope"})

      assert has_element?(lv, "#delete-project-modal button[phx-click=delete_project][disabled]")

      lv
      |> element("#delete-project-modal input[phx-keyup=validate_delete_confirmation]")
      |> render_keyup(%{"value" => project.name})

      refute has_element?(lv, "#delete-project-modal button[phx-click=delete_project][disabled]")

      lv |> element("#delete-project-modal button[phx-click=delete_project]") |> render_click()

      {path, flash} = assert_redirect(lv)
      assert path == ~p"/org/#{org.id}/projects"
      assert flash["info"] == "Project deleted"

      assert_raise Ecto.NoResultsError, fn ->
        Portfolio.get_project_with_roles!(project.id, org.id)
      end

      # its estimations went with it
      assert_raise Ecto.NoResultsError, fn ->
        EstimationEngine.get_estimation!(ctx.current.id, org.id)
      end
    end

    test "cancel closes the modal and clears the typed name", ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      {:ok, lv, _} = live_as(conn, owner, overview_path(org, project))

      lv |> element("button[phx-click=confirm_delete_project]") |> render_click()

      lv
      |> element("#delete-project-modal input[phx-keyup=validate_delete_confirmation]")
      |> render_keyup(%{"value" => "partial"})

      lv
      |> element("#delete-project-modal button[phx-click=cancel_delete_project]")
      |> render_click()

      refute has_element?(lv, "#delete-project-modal")
      assert assigns(lv).delete_confirmation_input == ""
    end
  end

  describe "new estimation modal" do
    defp open_modal(lv),
      do: lv |> element("button[phx-click=open_estimation_modal]") |> render_click()

    defp pick_source(lv, source) do
      lv
      |> element(~s(button[phx-click=set_estimation_source][phx-value-source="#{source}"]))
      |> render_click()
    end

    defp new_estimation(project, before_ids) do
      Enum.find(listed(project), &(&1.id not in before_ids))
    end

    test "an editor creates a blank estimation: it gets the seeded role templates", ctx do
      %{conn: conn, org: org, project: project, editor: editor} = ctx
      before_ids = Enum.map(listed(project), & &1.id)
      {:ok, lv, _} = live_as(conn, editor, estimations_path(org, project))

      open_modal(lv)

      lv
      |> form("#new-estimation-form", %{"estimation" => %{"name" => "Blank One"}})
      |> render_submit()

      {path, flash} = assert_redirect(lv)
      assert flash["info"] == "Estimation created"

      created = new_estimation(project, before_ids)
      assert created.name == "Blank One"

      assert path ==
               ~p"/org/#{org.id}/projects/#{project.id}/estimations/#{created.id}/estimator"

      loaded = EstimationEngine.get_estimation!(created.id, org.id)
      template_names = org.id |> Estimate.Accounts.list_role_templates() |> Enum.map(& &1.name)
      assert template_names != []
      assert Enum.sort(Enum.map(loaded.roles, & &1.name)) == Enum.sort(template_names)
      assert loaded.epics == []
    end

    test "from a template: the epic and task structure is created with the chosen name", ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      template = Estimate.TemplatesFixtures.template_fixture(org, %{name: "Std"})

      {:ok, epic} =
        Templates.create_template_epic(%{
          "name" => "Discovery",
          "position" => 0,
          "estimation_template_id" => template.id
        })

      {:ok, _} =
        Templates.create_template_task(%{
          "name" => "Workshop",
          "position" => 0,
          "priority" => "must",
          "estimation_template_epic_id" => epic.id
        })

      before_ids = Enum.map(listed(project), & &1.id)
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))

      open_modal(lv)
      html = pick_source(lv, "template")
      assert html =~ "Std (1 epics, 1 tasks)"

      lv
      |> form("#new-estimation-form", %{
        "estimation" => %{"name" => "From Std"},
        "estimation_template_id" => template.id
      })
      |> render_submit()

      {_path, flash} = assert_redirect(lv)
      assert flash["info"] == "Estimation created"

      created = new_estimation(project, before_ids)
      loaded = EstimationEngine.get_estimation!(created.id, org.id)
      assert created.name == "From Std"
      assert Enum.map(loaded.epics, & &1.name) == ["Discovery"]
      assert Enum.map(Enum.flat_map(loaded.epics, & &1.tasks), & &1.name) == ["Workshop"]
    end

    test "from a template with an unknown, foreign or malformed id: 'Template not found', nothing created, dialog usable",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      %{organization: other} = user_with_organization_fixture()
      foreign = Estimate.TemplatesFixtures.template_fixture(other, %{name: "Foreign"})
      _own = Estimate.TemplatesFixtures.template_fixture(org, %{name: "Own"})
      before_ids = Enum.map(listed(project), & &1.id)
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "template")

      for id <- [foreign.id, Ecto.UUID.generate(), "not-a-uuid"] do
        html =
          render_hook(lv, "create_estimation", %{
            "source" => "template",
            "estimation" => %{"name" => "Forged"},
            "estimation_template_id" => id
          })

        assert html =~ "Template not found"
        assert has_element?(lv, "#new-estimation-form")
        assert Enum.sort(Enum.map(listed(project), & &1.id)) == Enum.sort(before_ids)
      end

      assert assigns(lv).show_new_estimation_modal
    end

    test "from an uploaded JSON file: the document prefills the form and resolves its currency, then imports",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      eur = org.id |> Currencies.list_currencies() |> Enum.find(&(&1.code == "EUR"))
      before_ids = Enum.map(listed(project), & &1.id)

      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "json")
      # nothing parsed yet: the submit is disabled
      assert has_element?(lv, "#new-estimation-form button[type=submit][disabled]")

      json =
        Jason.encode!(%{
          "estimation" => "Imported Plan",
          "description" => "from a document",
          "currency" => "eur",
          "epics" => [
            %{
              "name" => "Core",
              "tasks" => [%{"name" => "Build", "priority" => "should"}, %{"name" => "Ship"}]
            }
          ]
        })

      # the file-reader hook pushes the file content
      html = render_hook(lv, "json_file_uploaded", %{"content" => json})

      assert html =~ "1 epics, 2 tasks will be imported"
      # the lower-case code was resolved to the org's EUR currency and preselected
      assert assigns(lv).modal_currency_id == eur.id

      assert html
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("select[name=currency_id] option[selected]")
             |> squish() =~ "EUR"

      # the form is prefilled from the document
      assert assigns(lv).estimation_form.params["name"] == "Imported Plan"
      refute has_element?(lv, "#new-estimation-form button[type=submit][disabled]")

      lv |> form("#new-estimation-form") |> render_submit()

      {_path, flash} = assert_redirect(lv)
      assert flash["info"] == "Estimation created"

      created = new_estimation(project, before_ids)
      loaded = EstimationEngine.get_estimation!(created.id, org.id)
      assert created.name == "Imported Plan"
      assert loaded.currency.code == "EUR"
      assert Enum.map(loaded.epics, & &1.name) == ["Core"]
      assert Enum.map(Enum.flat_map(loaded.epics, & &1.tasks), & &1.name) == ["Build", "Ship"]
    end

    test "an uploaded JSON with an unknown currency code keeps the modal's currency", ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "json")
      before = assigns(lv).modal_currency_id

      json =
        Jason.encode!(%{
          "estimation" => "X",
          "currency" => "ZZZ",
          "epics" => [%{"name" => "E", "tasks" => [%{"name" => "T"}]}]
        })

      render_hook(lv, "json_file_uploaded", %{"content" => json})

      assert assigns(lv).json_parsed
      assert assigns(lv).modal_currency_id == before
    end

    defp paste_doc(currency) do
      Jason.encode!(
        Map.merge(
          %{
            "estimation" => "Pasted Plan",
            "epics" => [%{"name" => "Core", "tasks" => [%{"name" => "Build"}]}]
          },
          if(currency, do: %{"currency" => currency}, else: %{})
        )
      )
    end

    defp selected_currency(lv) do
      lv
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("select[name=currency_id] option[selected]")
      |> squish()
    end

    # The browser names the changed input in `_target`; the test helper only does so
    # when told.
    defp paste(lv, json) do
      lv
      |> form("#new-estimation-form", %{"json_input" => json})
      |> render_change(%{"_target" => ["json_input"]})
    end

    defp pick_currency(lv, currency) do
      lv
      |> form("#new-estimation-form", %{"currency_id" => currency.id})
      |> render_change(%{"_target" => ["currency_id"]})
    end

    test "pasted JSON applies the document's currency like the upload does, and imports in it",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      eur = org.id |> Currencies.list_currencies() |> Enum.find(&(&1.code == "EUR"))
      before_ids = Enum.map(listed(project), & &1.id)

      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "json")
      refute assigns(lv).modal_currency_id == eur.id
      refute selected_currency(lv) =~ "EUR"

      paste(lv, paste_doc("eur"))

      assert assigns(lv).modal_currency_id == eur.id
      assert selected_currency(lv) =~ "EUR"

      lv |> form("#new-estimation-form") |> render_submit()
      assert_redirect(lv)

      created = new_estimation(project, before_ids)
      assert EstimationEngine.get_estimation!(created.id, org.id).currency.code == "EUR"
    end

    test "a non-text currency in a pasted or uploaded document is a validation error", ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "json")
      before = assigns(lv).modal_currency_id

      for bad <- [123, false, [], %{}] do
        doc =
          Jason.encode!(%{
            "currency" => bad,
            "epics" => [%{"name" => "E", "tasks" => [%{"name" => "T"}]}]
          })

        for html <- [paste(lv, doc), render_hook(lv, "json_file_uploaded", %{"content" => doc})] do
          assert html =~ "&quot;currency&quot; must be a string"
          assert assigns(lv).json_error == ~s("currency" must be a string)
        end

        assert assigns(lv).json_parsed == nil
        assert assigns(lv).modal_currency_id == before
      end

      # the dialog is still usable: a valid document goes through afterwards
      paste(lv, paste_doc("eur"))
      assert assigns(lv).json_parsed
    end

    test "after pasting, a manual change of the currency select wins", ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      currencies = Currencies.list_currencies(org.id)
      eur = Enum.find(currencies, &(&1.code == "EUR"))
      usd = Enum.find(currencies, &(&1.code == "USD"))
      before_ids = Enum.map(listed(project), & &1.id)

      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "json")
      paste(lv, paste_doc("EUR"))
      assert assigns(lv).modal_currency_id == eur.id

      pick_currency(lv, usd)

      assert assigns(lv).modal_currency_id == usd.id
      assert selected_currency(lv) =~ "USD"

      lv |> form("#new-estimation-form") |> render_submit()
      assert_redirect(lv)

      created = new_estimation(project, before_ids)
      assert EstimationEngine.get_estimation!(created.id, org.id).currency.code == "USD"
    end

    test "a pasted document without a currency, or with an unknown one, leaves the select as is",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      gbp = org.id |> Currencies.list_currencies() |> Enum.find(&(&1.code == "GBP"))

      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "json")
      pick_currency(lv, gbp)
      assert assigns(lv).modal_currency_id == gbp.id

      paste(lv, paste_doc(nil))
      assert assigns(lv).json_parsed
      assert assigns(lv).modal_currency_id == gbp.id
      assert selected_currency(lv) =~ "GBP"

      paste(lv, paste_doc("ZZZ"))
      assert assigns(lv).json_parsed
      assert assigns(lv).modal_currency_id == gbp.id
      assert selected_currency(lv) =~ "GBP"
    end

    test "clearing the pasted JSON drops the parsed document", ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "json")

      json = Jason.encode!(%{"epics" => [%{"name" => "E", "tasks" => [%{"name" => "T"}]}]})
      lv |> form("#new-estimation-form", %{"json_input" => json}) |> render_change()
      assert assigns(lv).json_parsed

      lv |> form("#new-estimation-form", %{"json_input" => ""}) |> render_change()
      assert assigns(lv).json_parsed == nil
      assert assigns(lv).json_error == nil
    end

    test "copy: picking another source estimation prefills the name; the copy keeps epics, tasks and hours",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner, current: current} = ctx
      before_ids = Enum.map(listed(project), & &1.id)

      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "copy")

      # switch the "Copy from" select to the current (exact) estimation, then back and forth
      lv
      |> form("#new-estimation-form", %{"source_estimation_id" => ctx.other.id})
      |> render_change()

      assert assigns(lv).estimation_form.params["name"] == "Copy of Second"

      lv
      |> form("#new-estimation-form", %{"source_estimation_id" => current.id})
      |> render_change()

      assert assigns(lv).source_estimation_id == current.id
      assert assigns(lv).estimation_form.params["name"] == "Copy of #{current.name}"

      lv |> form("#new-estimation-form") |> render_submit()

      {_path, flash} = assert_redirect(lv)
      assert flash["info"] == "Estimation copied"

      copy = new_estimation(project, before_ids)
      assert copy.name == "Copy of #{current.name}"
      loaded = EstimationEngine.get_estimation!(copy.id, org.id)

      # structure and hours survive (task priorities are deliberately not asserted)
      assert Enum.map(loaded.epics, & &1.name) == ["Auth", "Billing"]

      assert Enum.map(Enum.flat_map(loaded.epics, & &1.tasks), & &1.name) ==
               ~w(T1 T2 T3 T4 T5)

      assert Decimal.equal?(Calculator.calc_total_hours(loaded.epics), Decimal.new("38"))
      assert Enum.sort(Enum.map(loaded.roles, & &1.name)) == ~w(DEV PM QA UX)
    end

    test "validate with an unknown copy source id leaves the form alone", ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)
      pick_source(lv, "copy")

      before = assigns(lv).estimation_form.params

      render_change(lv, "validate_estimation", %{"source_estimation_id" => Ecto.UUID.generate()})

      assert assigns(lv).estimation_form.params == before
    end

    test "the roles table: a typed rate is parsed, an empty or garbage rate keeps the old one",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)

      role = hd(assigns(lv).modal_roles)
      old_rate = role.hourly_rate

      change = fn rate ->
        render_change(lv, "validate_estimation", %{
          "roles" => %{to_string(role.temp_id) => %{"hourly_rate" => rate}}
        })

        Enum.find(assigns(lv).modal_roles, &(&1.temp_id == role.temp_id)).hourly_rate
      end

      assert Decimal.equal?(change.("123.5"), Decimal.new("123.5"))
      assert Decimal.equal?(change.(""), Decimal.new("123.5"))
      assert Decimal.equal?(change.("abc"), Decimal.new("123.5"))
      refute Decimal.equal?(old_rate, Decimal.new("123.5"))
    end

    test "a currency change reprices template roles but keeps a custom role's typed rate; the same currency again changes nothing",
         ctx do
      %{conn: conn, org: org, project: project, owner: owner} = ctx
      currencies = Currencies.list_currencies(org.id)
      main = Enum.find(currencies, & &1.is_main)
      other = Enum.find(currencies, &(&1.id != main.id))
      {:ok, lv, _} = live_as(conn, owner, estimations_path(org, project))
      open_modal(lv)

      # a custom role (no template behind it) with a typed rate
      render_click(lv, "add_modal_role", %{})
      custom = List.last(assigns(lv).modal_roles)
      assert custom.template_id == nil

      rate_of = fn temp_id ->
        Enum.find(assigns(lv).modal_roles, &(&1.temp_id == temp_id)).hourly_rate
      end

      render_change(lv, "validate_estimation", %{
        "roles" => %{to_string(custom.temp_id) => %{"hourly_rate" => "77"}}
      })

      assert Decimal.equal?(rate_of.(custom.temp_id), Decimal.new(77))

      # switch to a currency the seeded templates have no rates for: template roles
      # drop to 0, the custom role keeps 77
      render_change(lv, "validate_estimation", %{"currency_id" => other.id})
      template_role = hd(assigns(lv).modal_roles)
      assert template_role.template_id
      assert Decimal.equal?(template_role.hourly_rate, Decimal.new(0))
      assert Decimal.equal?(rate_of.(custom.temp_id), Decimal.new(77))

      # type a rate on the template role, then pick the SAME currency again: not repriced
      render_change(lv, "validate_estimation", %{
        "roles" => %{to_string(template_role.temp_id) => %{"hourly_rate" => "999"}}
      })

      render_change(lv, "validate_estimation", %{"currency_id" => other.id})
      assert Decimal.equal?(rate_of.(template_role.temp_id), Decimal.new(999))
    end
  end
end
