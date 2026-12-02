defmodule EstimateWeb.DashboardLive.Index do
  use EstimateWeb, :live_view

  alias Estimate.CRM
  alias Estimate.EstimationEngine
  alias Estimate.Organizations
  alias Estimate.Portfolio
  alias EstimateWeb.Format

  @recent_limit 8
  @menu_limit 5

  @impl true
  def render(assigns) do
    ~H"""
    <div id="dashboard" class="text-[13px]">
      <div class="flex flex-wrap items-end justify-between gap-x-4 gap-y-3 mb-6">
        <div>
          <h1 class="text-2xl font-bold text-base-content">Dashboard</h1>
          <p id="dashboard-stats" class="mt-1 text-base-content/50">
            <.link
              navigate={~p"/org/#{@org_id}/customers"}
              class="hover:text-base-content/80 hover:underline"
            >
              {count_label(@customer_count, "customer")}
            </.link>
            ·
            <.link
              navigate={~p"/org/#{@org_id}/projects"}
              class="hover:text-base-content/80 hover:underline"
            >
              {count_label(@project_count, "project")}
            </.link>
            · <span>{count_label(@estimation_count, "estimation")}</span>
          </p>
        </div>

        <div id="dashboard-actions" class="flex items-center gap-2">
          <.link
            id="new-project"
            navigate={~p"/org/#{@org_id}/projects/new"}
            class="h-8 px-3 inline-flex items-center rounded-lg border border-base-300 text-base-content/80 hover:bg-base-200 transition-colors"
          >
            New project
          </.link>
          <.new_estimation_menu :if={@menu_projects != []} org_id={@org_id} projects={@menu_projects} />
        </div>
      </div>

      <div class={[
        "grid grid-cols-1 gap-6 items-start",
        @is_admin && "lg:grid-cols-[5fr_3fr]"
      ]}>
        <section
          id="recent-work"
          data-sort="updated"
          class="bg-base-100 border border-base-300 rounded-xl overflow-hidden"
        >
          <header class="flex items-center justify-between gap-3 px-4 py-3 border-b border-base-300">
            <h2 class="text-sm font-semibold text-base-content">Recent work</h2>
            <div
              :if={@updated_rows != []}
              id="recent-sort"
              class="flex items-center gap-0.5 h-8 p-0.5 rounded-lg bg-base-200"
            >
              <button
                :for={{sort, label} <- [{"updated", "Updated"}, {"new", "New"}]}
                id={"recent-sort-#{sort}"}
                type="button"
                phx-click={JS.set_attribute({"data-sort", sort}, to: "#recent-work")}
                class="h-7 px-2.5 rounded-md text-base-content/60 hover:text-base-content transition-colors"
              >
                {label}
              </button>
            </div>
          </header>

          <div :if={@updated_rows == []} id="recent-empty" class="px-4 py-10 text-center">
            <p class="text-base-content/60">No estimations yet</p>
            <.link
              :if={@start_path}
              id="recent-empty-new-estimation"
              navigate={@start_path}
              class="mt-3 h-8 px-3 inline-flex items-center rounded-lg bg-neutral text-neutral-content font-medium hover:bg-neutral/90 transition-colors"
            >
              New estimation
            </.link>
          </div>

          <div
            :for={{list, rows} <- recent_lists(assigns)}
            id={list}
            class="divide-y divide-base-200"
          >
            <.recent_row :for={row <- rows} id={"#{list}-#{row.id}"} row={row} org_id={@org_id} />
          </div>
        </section>

        <section
          :if={@is_admin}
          id="needs-attention"
          class="bg-base-100 border border-base-300 rounded-xl overflow-hidden"
        >
          <header class="px-4 py-3 border-b border-base-300">
            <h2 class="text-sm font-semibold text-base-content">Needs attention</h2>
          </header>
          <p
            :if={@attention_items == []}
            id="needs-attention-clear"
            class="flex items-center gap-2 px-4 py-3 text-base-content/60"
          >
            <.icon name="hero-check-circle" class="w-4 h-4 text-success" /> All clear
          </p>
          <div class="divide-y divide-base-200">
            <.link
              :for={item <- @attention_items}
              id={"attention-#{item.key}"}
              navigate={item.to}
              class="flex items-center gap-3 px-4 h-11 hover:bg-base-200/60 transition-colors"
            >
              <.icon name={item.icon} class={["w-4 h-4 shrink-0", item.tone]} />
              <span data-role="label" class="flex-1 min-w-0 truncate text-base-content/80">
                {item.label}
              </span>
              <span data-role="count" class="font-mono text-base-content/60">{item.count}</span>
            </.link>
          </div>
        </section>
      </div>
    </div>
    """
  end

  attr :org_id, :string, required: true
  attr :projects, :list, required: true

  defp new_estimation_menu(assigns) do
    ~H"""
    <div
      id="new-estimation-wrap"
      class="relative"
      phx-click-away={JS.hide(to: "#new-estimation-menu")}
      phx-window-keydown={JS.hide(to: "#new-estimation-menu")}
      phx-key="Escape"
    >
      <button
        id="new-estimation"
        type="button"
        aria-haspopup="menu"
        phx-click={JS.toggle(to: "#new-estimation-menu")}
        class="h-8 px-3 inline-flex items-center gap-1.5 rounded-lg bg-neutral text-neutral-content font-medium hover:bg-neutral/90 transition-colors"
      >
        New estimation <.icon name="hero-chevron-down" class="w-3.5 h-3.5" />
      </button>
      <div
        id="new-estimation-menu"
        role="menu"
        style="display: none"
        class="absolute right-0 top-full mt-1 z-30 w-64 p-1 rounded-lg border border-base-300 bg-base-100 shadow-md"
      >
        <.link
          :for={project <- @projects}
          id={"new-estimation-project-#{project.id}"}
          navigate={~p"/org/#{@org_id}/projects/#{project.id}/estimations/new"}
          role="menuitem"
          class="block px-2 py-1.5 rounded-md hover:bg-base-200 transition-colors"
        >
          <span class="block truncate text-base-content/80">{project.name}</span>
          <span class="block truncate text-xs text-base-content/50">{project.customer.name}</span>
        </.link>
        <.link
          id="new-estimation-other"
          navigate={~p"/org/#{@org_id}/projects"}
          role="menuitem"
          class="block mt-1 pt-2 px-2 pb-1.5 border-t border-base-200 rounded-md text-base-content/60 hover:text-base-content transition-colors"
        >
          Other project…
        </.link>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :org_id, :string, required: true

  defp recent_row(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={~p"/org/#{@org_id}/projects/#{@row.project_id}/estimations/#{@row.id}/estimator"}
      class="flex items-center gap-3 px-4 py-3 hover:bg-base-200/60 transition-colors"
    >
      <.avatar name={@row.customer_name} seed={@row.customer_id} type={:customer} />
      <div class="min-w-0 flex-1">
        <p class="flex items-center gap-2 text-sm font-medium text-base-content">
          <span class="truncate">{@row.name}</span>
          <span
            :if={@row.is_current}
            data-role="current-chip"
            class="shrink-0 text-xs font-normal px-2 py-0.5 rounded-full bg-base-200 text-base-content/60"
          >
            current
          </span>
        </p>
        <p data-role="meta" class="truncate text-base-content/50">{@row.meta}</p>
      </div>
      <div class="shrink-0 text-right font-mono">
        <p data-role="cost" class="text-base-content">{@row.cost}</p>
        <p data-role="hours" class="text-base-content/40">{@row.hours}</p>
      </div>
    </.link>
    """
  end

  defp recent_lists(%{updated_rows: [], new_rows: []}), do: []

  defp recent_lists(assigns),
    do: [{"recent-updated", assigns.updated_rows}, {"recent-new", assigns.new_rows}]

  # Light row data for the list: no epics, tasks or estimates stay in the socket.
  defp row(estimation, totals, verb, time_field) do
    project = estimation.project

    %{
      id: estimation.id,
      project_id: project.id,
      name: estimation.name,
      is_current: estimation.is_current,
      customer_id: project.customer.id,
      customer_name: project.customer.name,
      meta:
        Enum.join(
          [
            project.name,
            project.customer.name,
            "#{verb} #{Format.time_ago(Map.fetch!(estimation, time_field))}"
          ],
          " · "
        ),
      cost: Format.format_cost(totals.cost, estimation.currency),
      hours: Format.format_hours_with_unit(totals.hours)
    }
  end

  defp count_label(1, noun), do: "1 #{noun}"
  defp count_label(count, noun), do: "#{count} #{noun}s"

  @impl true
  def mount(_params, _session, socket) do
    org_id = socket.assigns.org_id
    user = socket.assigns.current_user
    membership = socket.assigns.current_membership
    is_admin = admin?(membership)

    projects = Portfolio.list_projects(org_id, user.id, membership.role)
    updated = list_estimations(org_id, :updated_at)
    new = list_estimations(org_id, :inserted_at)

    totals =
      (updated ++ new) |> Enum.map(& &1.id) |> Enum.uniq() |> EstimationEngine.base_totals()

    editable_projects =
      if is_admin, do: projects, else: Portfolio.list_user_edit_projects(user.id, org_id)

    {:ok,
     socket
     |> assign(:customer_count, length(CRM.list_customers(org_id)))
     |> assign(:project_count, length(projects))
     |> assign(:estimation_count, EstimationEngine.count_estimations_for_org(org_id))
     |> assign(:updated_rows, Enum.map(updated, &row(&1, totals[&1.id], "updated", :updated_at)))
     |> assign(:new_rows, Enum.map(new, &row(&1, totals[&1.id], "created", :inserted_at)))
     |> assign(:menu_projects, menu_projects(editable_projects, updated))
     |> assign(:start_path, start_path(org_id, editable_projects))
     |> assign(:is_admin, is_admin)
     |> assign(:attention_items, if(is_admin, do: attention_items(org_id), else: []))
     |> assign(:page_title, "Dashboard")
     |> assign(:active_tab, :dashboard)}
  end

  defp list_estimations(org_id, order_by) do
    EstimationEngine.list_estimations_for_org(org_id, order_by: order_by, limit: @recent_limit)
  end

  # Empty-state call to action: the one editable project's new-estimation page,
  # else the projects list; nil when the user may edit no project.
  defp start_path(_org_id, []), do: nil

  defp start_path(org_id, [project]),
    do: ~p"/org/#{org_id}/projects/#{project.id}/estimations/new"

  defp start_path(org_id, _projects), do: ~p"/org/#{org_id}/projects"

  # Editable projects for the "New estimation" menu: those of the latest work
  # first, then the other editable ones (already latest first), five at most.
  defp menu_projects(editable_projects, recent_estimations) do
    by_id = Map.new(editable_projects, &{&1.id, &1})

    recent_projects =
      recent_estimations
      |> Enum.map(& &1.project_id)
      |> Enum.uniq()
      |> Enum.flat_map(&List.wrap(by_id[&1]))

    (recent_projects ++ editable_projects)
    |> Enum.uniq_by(& &1.id)
    |> Enum.take(@menu_limit)
  end

  # One entry per issue that exists, most urgent first. Where each is fixed:
  # the same page the old watchtower cards linked to.
  defp attention_items(org_id) do
    [
      %{
        key: "2fa",
        label: "Members without 2FA",
        icon: "hero-shield-exclamation",
        tone: "text-error",
        count: Organizations.count_members_without_2fa(org_id),
        to: ~p"/org/#{org_id}/settings/members"
      },
      %{
        key: "projects",
        label: "Projects missing a description",
        icon: "hero-folder",
        tone: "text-warning",
        count: Portfolio.count_projects_missing_descriptions(org_id),
        to: ~p"/org/#{org_id}/projects?watchtower=missing_descriptions"
      },
      %{
        key: "customers",
        label: "Customers missing a description",
        icon: "hero-building-office-2",
        tone: "text-warning",
        count: CRM.count_customers_missing_description(org_id),
        to: ~p"/org/#{org_id}/customers?watchtower=missing_description"
      },
      %{
        key: "trash",
        label: "In trash",
        icon: "hero-trash",
        tone: "text-base-content/40",
        count: EstimationEngine.count_deleted_estimations_for_org(org_id),
        to: ~p"/org/#{org_id}/settings/trash"
      }
    ]
    |> Enum.reject(&(&1.count == 0))
  end
end
