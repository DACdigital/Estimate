defmodule EstimateWeb.DashboardLive.IndexTest do
  use EstimateWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Estimate.AccountsFixtures
  import Estimate.CRMFixtures
  import Estimate.EstimationEngineFixtures
  import Estimate.PortfolioFixtures

  alias Estimate.Accounts.User
  alias Estimate.EstimationEngine
  alias Estimate.EstimationEngine.Estimation
  alias Estimate.Portfolio
  alias Estimate.Repo

  defp query(lv, selector),
    do: lv |> render() |> LazyHTML.from_document() |> LazyHTML.query(selector)

  defp text(lv, selector),
    do: lv |> query(selector) |> LazyHTML.text() |> String.replace(~r/\s+/, " ") |> String.trim()

  defp attr(lv, selector, name), do: lv |> query(selector) |> LazyHTML.attribute(name)

  # Estimation ids of the rows of `list` ("recent-updated" | "recent-new"), in order.
  defp row_ids(lv, list) do
    lv
    |> query("##{list} > a")
    |> LazyHTML.attribute("id")
    |> Enum.map(&String.replace_prefix(&1, "#{list}-", ""))
  end

  defp set_time(estimation, field, seconds_ago) do
    at = DateTime.utc_now() |> DateTime.add(-seconds_ago) |> DateTime.truncate(:second)

    {1, _} =
      Repo.update_all(from(e in Estimation, where: e.id == ^estimation.id),
        set: [{field, at}]
      )

    at
  end

  defp member_of(org, project, collaborator_role) do
    user = user_fixture()
    _ = membership_fixture(user, org, "member")

    if collaborator_role,
      do: {:ok, _} = Portfolio.add_collaborator(project.id, user.id, collaborator_role)

    user
  end

  defp mount_dashboard(user, org), do: live(log_in_user(build_conn(), user), ~p"/org/#{org.id}")

  describe "layout" do
    setup :register_and_log_in_org_owner

    test "quiet stat line, actions, one recent-work card; the old cards are gone", %{
      conn: conn,
      org: org,
      user: user
    } do
      customer_fixture(org)
      estimation_fixture(project_fixture(customer_fixture(org), user))

      {:ok, lv, html} = live(conn, ~p"/org/#{org.id}")

      assert text(lv, "#dashboard-stats") == "2 customers · 1 project · 1 estimation"

      assert has_element?(
               lv,
               ~s(#dashboard-stats a[href="/org/#{org.id}/customers"]),
               "customers"
             )

      assert has_element?(lv, ~s(#dashboard-stats a[href="/org/#{org.id}/projects"]), "project")
      refute has_element?(lv, "#dashboard-stats a", "estimation")

      assert has_element?(
               lv,
               ~s(#dashboard-actions a[href="/org/#{org.id}/projects/new"]),
               "New project"
             )

      assert has_element?(lv, "#recent-work[data-sort=updated] #recent-sort")
      assert has_element?(lv, "#recent-work #recent-updated")
      assert has_element?(lv, "#recent-work #recent-new")

      refute html =~ "Total Customers"
      refute html =~ "Quality Watchtower"
      refute html =~ "Newest Estimations"
    end

    test "an empty organization says so once, without lists or switch, and links on to the only project",
         %{conn: conn, org: org, user: user} do
      project = project_fixture(nil, user)

      {:ok, lv, html} = live(conn, ~p"/org/#{org.id}")

      assert length(String.split(html, "No estimations yet")) == 2
      assert has_element?(lv, "#recent-empty")
      refute has_element?(lv, "#recent-updated")
      refute has_element?(lv, "#recent-sort")

      assert attr(lv, "#recent-empty #recent-empty-new-estimation", "href") ==
               ["/org/#{org.id}/projects/#{project.id}/estimations/new"]

      assert attr(lv, "#recent-empty-new-estimation", "phx-click") == []
    end

    test "with several editable projects the empty-state link leads to the projects list",
         %{conn: conn, org: org, user: user} do
      project_fixture(nil, user)
      project_fixture(nil, user)

      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}")

      assert attr(lv, "#recent-empty-new-estimation", "href") == ["/org/#{org.id}/projects"]
    end

    test "no project to edit: no way to start an estimation", %{conn: conn, org: org} do
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}")

      assert has_element?(lv, "#recent-empty")
      refute has_element?(lv, "#new-estimation")
      refute has_element?(lv, "#recent-empty-new-estimation")
    end

    test "customer count reflects this org only", %{conn: conn, org: org} do
      customer_fixture(org)
      customer_fixture(org)
      %{organization: other} = user_with_organization_fixture()
      customer_fixture(other)

      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}")

      assert text(lv, "#dashboard-stats") =~ "2 customers"
    end
  end

  describe "sort switch" do
    setup :register_and_log_in_org_owner

    test "each button only sets data-sort on #recent-work, no event", %{
      conn: conn,
      org: org,
      user: user
    } do
      estimation_fixture(project_fixture(nil, user))
      {:ok, lv, _} = live(conn, ~p"/org/#{org.id}")

      for sort <- ~w(updated new) do
        assert [json] = attr(lv, "#recent-sort-#{sort}", "phx-click")

        assert Jason.decode!(json) == [
                 ["set_attr", %{"attr" => ["data-sort", sort], "to" => "#recent-work"}]
               ]
      end
    end
  end

  describe "recent work rows" do
    setup %{conn: conn} do
      %{user: owner, organization: org} = user_with_organization_fixture()
      customer = customer_fixture(org, %{"name" => "Acme Corp"})
      project = project_fixture(customer, owner, %{"name" => "Portal"})
      est = estimation_fixture(project, %{name: "Baseline"})
      epic = epic_fixture(est)
      task = task_fixture(epic)
      [role | _] = EstimationEngine.get_estimation!(est.id, org.id).roles
      {:ok, _} = EstimationEngine.update_role(role, %{"hourly_rate" => "100"})
      {:ok, _} = EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: "12.5"})

      %{conn: log_in_user(conn, owner), owner: owner, org: org, project: project, est: est}
    end

    # The dashboard row must print what the project page prints for its base
    # figures (same Calculator, same formatting), here and in `expected`.
    defp assert_row_matches_project_page(ctx, project, est, expected_cost, expected_hours) do
      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")
      {:ok, project_lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}/projects/#{project.id}")
      row = "#recent-updated-#{est.id}"

      assert text(lv, "#{row} [data-role=cost]") == text(project_lv, "#dash-base-cost")
      assert text(lv, "#{row} [data-role=hours]") == text(project_lv, "#dash-base-hours")
      assert text(lv, "#{row} [data-role=cost]") == expected_cost
      assert text(lv, "#{row} [data-role=hours]") == expected_hours
    end

    test "one role: hours and base cost are the project page's", ctx do
      assert_row_matches_project_page(ctx, ctx.project, ctx.est, "$1,250.00", "12.5h")
    end

    test "two roles, one with rate 0: only the paid hours cost, all hours count", ctx do
      project = project_fixture(nil, ctx.owner, %{"name" => "Two roles"})
      est = estimation_fixture(project, %{name: "Mixed"})
      task = task_fixture(epic_fixture(est))
      [paid, free | _] = EstimationEngine.get_estimation!(est.id, ctx.org.id).roles
      {:ok, _} = EstimationEngine.update_role(paid, %{"hourly_rate" => "80"})
      {:ok, _} = EstimationEngine.update_role(free, %{"hourly_rate" => "0"})
      {:ok, _} = EstimationEngine.upsert_task_estimate(task.id, paid.id, %{hours: "3"})
      {:ok, _} = EstimationEngine.upsert_task_estimate(task.id, free.id, %{hours: "7"})

      assert_row_matches_project_page(ctx, project, est, "$240.00", "10.0h")
    end

    test "an estimation without a currency prints like the project page", ctx do
      project = project_fixture(nil, ctx.owner, %{"name" => "No currency"})
      est = estimation_fixture(project, %{name: "Bare"})
      task = task_fixture(epic_fixture(est))
      [role | _] = EstimationEngine.get_estimation!(est.id, ctx.org.id).roles
      {:ok, _} = EstimationEngine.update_role(role, %{"hourly_rate" => "50"})
      {:ok, _} = EstimationEngine.upsert_task_estimate(task.id, role.id, %{hours: "2"})

      {1, _} =
        Repo.update_all(from(e in Estimation, where: e.id == ^est.id), set: [currency_id: nil])

      assert EstimationEngine.get_estimation!(est.id, ctx.org.id).currency == nil

      assert_row_matches_project_page(ctx, project, est, "$100.00", "2.0h")
    end

    test "an estimation without work prints the project page's empty figures", ctx do
      project = project_fixture(nil, ctx.owner, %{"name" => "Empty"})
      est = estimation_fixture(project, %{name: "Blank"})

      assert_row_matches_project_page(ctx, project, est, "-", "0h")
    end

    test "the lists carry light rows: no epics, tasks or estimates stay in the socket", ctx do
      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")
      assigns = :sys.get_state(lv.pid).socket.assigns

      rows = assigns.updated_rows ++ assigns.new_rows
      assert rows != []

      for row <- rows do
        assert is_map(row) and not is_struct(row)
        refute Map.has_key?(row, :epics)
      end

      refute Enum.any?(Map.values(assigns), &match?(%Estimate.EstimationEngine.Estimation{}, &1))
    end

    test "the row links to the estimator; line 2 names project, customer and time", ctx do
      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")
      row = "#recent-updated-#{ctx.est.id}"

      assert attr(lv, row, "href") == [
               "/org/#{ctx.org.id}/projects/#{ctx.project.id}/estimations/#{ctx.est.id}/estimator"
             ]

      assert text(lv, "#{row} [data-role=meta]") == "Portal · Acme Corp · updated just now"

      assert text(lv, "#recent-new-#{ctx.est.id} [data-role=meta]") ==
               "Portal · Acme Corp · created just now"
    end

    test "the current chip appears only on the current estimation", ctx do
      other = estimation_fixture(ctx.project, %{name: "Alternative"})
      assert Repo.get!(Estimation, ctx.est.id).is_current
      refute Repo.get!(Estimation, other.id).is_current

      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")

      assert has_element?(lv, "#recent-updated-#{ctx.est.id} [data-role=current-chip]", "current")
      assert has_element?(lv, "#recent-new-#{ctx.est.id} [data-role=current-chip]")
      refute has_element?(lv, "#recent-updated-#{other.id} [data-role=current-chip]")
    end

    test "work inside an older estimation moves it to the top of Updated, not of New", ctx do
      older = estimation_fixture(ctx.project, %{name: "Older"})
      newer = estimation_fixture(ctx.project, %{name: "Newer"})
      set_time(ctx.est, :inserted_at, 10 * 86_400)
      set_time(ctx.est, :updated_at, 3 * 86_400)
      set_time(older, :updated_at, 2 * 86_400)
      set_time(newer, :updated_at, 86_400)

      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")
      assert row_ids(lv, "recent-updated") == [newer.id, older.id, ctx.est.id]
      new_order = row_ids(lv, "recent-new")
      assert List.last(new_order) == ctx.est.id

      epic = epic_fixture(ctx.est)
      {:ok, _} = EstimationEngine.create_task(%{"name" => "More", "epic_id" => epic.id})

      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")
      assert hd(row_ids(lv, "recent-updated")) == ctx.est.id
      assert row_ids(lv, "recent-new") == new_order
    end

    test "each list is limited to eight rows", ctx do
      for n <- 1..9, do: estimation_fixture(ctx.project, %{name: "Extra #{n}"})

      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")

      assert length(row_ids(lv, "recent-updated")) == 8
      assert length(row_ids(lv, "recent-new")) == 8
      assert text(lv, "#dashboard-stats") =~ "10 estimations"
    end
  end

  describe "access" do
    setup do
      %{user: owner, organization: org} = user_with_organization_fixture()
      visible = project_fixture(nil, owner, %{"name" => "Visible project"})
      hidden = project_fixture(nil, owner, %{"name" => "Hidden project"})

      %{
        org: org,
        visible: visible,
        hidden: hidden,
        visible_est: estimation_fixture(visible, %{name: "Visible estimation"}),
        hidden_est: estimation_fixture(hidden, %{name: "Hidden estimation"})
      }
    end

    test "a member sees no row and no menu entry of a project they do not collaborate on", ctx do
      member = member_of(ctx.org, ctx.visible, "editor")
      {:ok, lv, _} = mount_dashboard(member, ctx.org)

      assert row_ids(lv, "recent-updated") == [ctx.visible_est.id]
      assert row_ids(lv, "recent-new") == [ctx.visible_est.id]
      refute render(lv) =~ "Hidden"
      assert has_element?(lv, "#new-estimation-project-#{ctx.visible.id}")
      refute has_element?(lv, "#new-estimation-project-#{ctx.hidden.id}")
    end

    test "a viewer sees recent work but cannot start an estimation", ctx do
      viewer = member_of(ctx.org, ctx.visible, "viewer")
      {:ok, lv, _} = mount_dashboard(viewer, ctx.org)

      assert row_ids(lv, "recent-updated") == [ctx.visible_est.id]
      refute has_element?(lv, "#new-estimation")
      refute has_element?(lv, "#new-estimation-menu")
    end

    test "a member without any project sees no estimation and cannot start one", ctx do
      member = member_of(ctx.org, ctx.visible, nil)
      {:ok, lv, html} = mount_dashboard(member, ctx.org)

      assert row_ids(lv, "recent-updated") == []
      assert html =~ "No estimations yet"
      refute has_element?(lv, "#new-estimation")
    end
  end

  describe "new estimation menu" do
    setup %{conn: conn} do
      %{user: owner, organization: org} = user_with_organization_fixture()
      %{conn: log_in_user(conn, owner), owner: owner, org: org}
    end

    test "is closed by default and only toggled by JS", ctx do
      project = project_fixture(nil, ctx.owner, %{"name" => "Portal"})
      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")

      assert [style] = attr(lv, "#new-estimation-menu", "style")
      assert style =~ "display: none"

      assert [toggle] = attr(lv, "#new-estimation", "phx-click")
      assert [["toggle", %{"to" => "#new-estimation-menu"}]] = Jason.decode!(toggle)

      assert has_element?(
               lv,
               ~s(#new-estimation-menu a[href="/org/#{ctx.org.id}/projects/#{project.id}/estimations/new"]),
               "Portal"
             )

      assert has_element?(
               lv,
               ~s(#new-estimation-other[href="/org/#{ctx.org.id}/projects"]),
               "Other project…"
             )

      assert attr(lv, "#new-estimation-wrap", "phx-key") == ["Escape"]
      assert attr(lv, "#new-estimation-wrap", "phx-click-away") != []
    end

    test "lists five editable projects at most, last worked on first", ctx do
      worked_on =
        for n <- 1..7 do
          project = project_fixture(nil, ctx.owner, %{"name" => "Project #{n}"})
          {project, estimation_fixture(project, %{name: "Estimate #{n}"})}
        end

      # Project 4's estimation was worked on most recently, project 2's just before.
      for {{_, est}, n} <- Enum.with_index(worked_on, 1),
          do: set_time(est, :updated_at, 100_000 + n)

      {p2, e2} = Enum.at(worked_on, 1)
      {p4, e4} = Enum.at(worked_on, 3)
      set_time(e2, :updated_at, 60)
      set_time(e4, :updated_at, 10)

      {:ok, lv, _} = live(ctx.conn, ~p"/org/#{ctx.org.id}")

      ids = lv |> query("#new-estimation-menu a") |> LazyHTML.attribute("id")

      assert length(ids) == 6

      assert Enum.take(ids, 2) == [
               "new-estimation-project-#{p4.id}",
               "new-estimation-project-#{p2.id}"
             ]

      assert List.last(ids) == "new-estimation-other"
    end

    test "a project-role owner who is only an org member is offered the project", ctx do
      project = project_fixture(nil, ctx.owner, %{"name" => "Theirs"})
      user = member_of(ctx.org, project, "owner")

      {:ok, lv, _} = mount_dashboard(user, ctx.org)

      assert has_element?(lv, "#new-estimation-project-#{project.id}")
    end

    test "an org admin who is not the owner is offered every project", ctx do
      first = project_fixture(nil, ctx.owner, %{"name" => "First"})
      second = project_fixture(nil, ctx.owner, %{"name" => "Second"})
      admin = user_fixture()
      _ = membership_fixture(admin, ctx.org, "admin")

      {:ok, lv, _} = mount_dashboard(admin, ctx.org)

      assert has_element?(lv, "#new-estimation-project-#{first.id}")
      assert has_element?(lv, "#new-estimation-project-#{second.id}")
    end

    test "an editor collaborator is offered the project; a viewer-only one is not", ctx do
      editable = project_fixture(nil, ctx.owner, %{"name" => "Editable"})
      read_only = project_fixture(nil, ctx.owner, %{"name" => "Read only"})
      user = user_fixture()
      _ = membership_fixture(user, ctx.org, "member")
      {:ok, _} = Portfolio.add_collaborator(editable.id, user.id, "editor")
      {:ok, _} = Portfolio.add_collaborator(read_only.id, user.id, "viewer")

      {:ok, lv, _} = mount_dashboard(user, ctx.org)

      assert has_element?(lv, "#new-estimation-project-#{editable.id}")
      refute has_element?(lv, "#new-estimation-project-#{read_only.id}")
    end
  end

  describe "needs attention" do
    test "an admin sees non-zero items in a fixed order with the old link targets", %{conn: conn} do
      %{user: owner, organization: org} = user_with_organization_fixture()
      member = user_fixture()
      _ = membership_fixture(member, org, "member")
      project = project_fixture(customer_fixture(org), owner)
      trashed = estimation_fixture(project)
      {:ok, _} = EstimationEngine.soft_delete_estimation(trashed)

      {:ok, lv, _} = live(log_in_user(conn, owner), ~p"/org/#{org.id}")

      ids = lv |> query("#needs-attention a") |> LazyHTML.attribute("id")
      assert ids == ~w(attention-2fa attention-projects attention-customers attention-trash)

      assert attr(lv, "#attention-2fa", "href") == ["/org/#{org.id}/settings/members"]

      assert attr(lv, "#attention-projects", "href") ==
               ["/org/#{org.id}/projects?watchtower=missing_descriptions"]

      assert attr(lv, "#attention-customers", "href") ==
               ["/org/#{org.id}/customers?watchtower=missing_description"]

      assert attr(lv, "#attention-trash", "href") == ["/org/#{org.id}/settings/trash"]

      for {key, label, count} <- [
            {"2fa", "Members without 2FA", "2"},
            {"projects", "Projects missing a description", "1"},
            {"customers", "Customers missing a description", "1"},
            {"trash", "In trash", "1"}
          ] do
        assert text(lv, "#attention-#{key} [data-role=label]") == label
        assert text(lv, "#attention-#{key} [data-role=count]") == count
      end

      refute has_element?(lv, "#needs-attention-clear")
    end

    test "rows with a zero count are absent", %{conn: conn} do
      %{user: owner, organization: org} = user_with_organization_fixture()

      {:ok, lv, _} = live(log_in_user(conn, owner), ~p"/org/#{org.id}")

      assert has_element?(lv, "#attention-2fa")
      refute has_element?(lv, "#attention-projects")
      refute has_element?(lv, "#attention-customers")
      refute has_element?(lv, "#attention-trash")
    end

    test "all clear when nothing needs attention", %{conn: conn} do
      %{user: owner, organization: org} = user_with_organization_fixture()
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {1, _} =
        Repo.update_all(from(u in User, where: u.id == ^owner.id), set: [totp_enabled_at: now])

      {:ok, lv, _} = live(log_in_user(conn, owner), ~p"/org/#{org.id}")

      assert text(lv, "#needs-attention-clear") == "All clear"
      refute has_element?(lv, "#needs-attention a")
    end

    test "is hidden from plain members, and Recent work stays", %{conn: conn} do
      %{organization: org} = user_with_organization_fixture()
      member = user_fixture()
      membership_fixture(member, org, "member")

      {:ok, lv, _html} = live(log_in_user(conn, member), ~p"/org/#{org.id}")

      refute has_element?(lv, "#needs-attention")
      refute has_element?(lv, ~s(a[href="/org/#{org.id}/settings/members"]))
      assert has_element?(lv, "#recent-work")
    end
  end
end
