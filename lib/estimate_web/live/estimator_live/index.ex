defmodule EstimateWeb.EstimatorLive.Index do
  use EstimateWeb, :live_view

  alias Estimate.EstimationEngine
  alias Estimate.Organizations.Currencies
  alias Estimate.Portfolio
  alias EstimateWeb.LiveAccess

  alias EstimateWeb.EstimatorLive.{
    AI,
    Epics,
    Estimates,
    Export,
    Grid,
    Settings,
    Sync,
    Tasks,
    ViewState
  }

  import EstimateWeb.EstimatorLive.Helpers
  import EstimateWeb.EstimatorLive.Components.CostBreakdown
  import EstimateWeb.EstimatorLive.Components.EstimatorModals
  import EstimateWeb.EstimatorLive.Components.EstimationTable

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- Two top-level boxes, both laid out as children of <main> (the LiveView
         container is display: contents). max-h-full caps the first at main's
         content box, so a long grid scrolls inside its card. It must be a
         child of main itself: % heights do not resolve in an auto-height parent. --%>
    <div
      id="estimator-notes-scope"
      data-notes="lens"
      class="max-w-7xl mx-auto max-h-full flex flex-col"
    >
      <%!-- Breadcrumb --%>
      <nav
        id="estimator-breadcrumb"
        class="flex items-center space-x-2 text-sm text-base-content/60 mb-6"
      >
        <.link
          navigate={~p"/org/#{@org_id}/customers/#{@customer.id}"}
          class="hover:text-base-content"
        >
          {@customer.name}
        </.link>
        <span class="text-base-content/30">›</span>
        <.link navigate={~p"/org/#{@org_id}/projects/#{@project.id}"} class="hover:text-base-content">
          {@project.name}
        </.link>
        <span class="text-base-content/30">›</span>
        <span class="text-base-content font-medium">{@estimation.name}</span>
        <span :if={@estimation.currency} class="text-base-content/30 ml-2">•</span>
        <span :if={@estimation.currency} class="text-base-content/40">
          {@estimation.currency.code}
        </span>
        <button
          :if={@can_edit}
          phx-click="open_settings"
          class="ml-2 text-base-content/40 hover:text-base-content/70 transition-colors"
          title="Estimation settings"
        >
          <.icon name="hero-cog-6-tooth" class="w-4 h-4" />
        </button>
      </nav>

      <%!-- Toolbar: how you see the grid (left), what you do (right) --%>
      <div
        id="estimator-toolbar"
        class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2 mb-4 text-[13px]"
      >
        <div id="toolbar-view" class="flex flex-wrap items-center gap-x-3 gap-y-2">
          <%!-- Notes mode lives in the browser: data-notes on #estimator-notes-scope --%>
          <div id="notes-mode" class="flex items-center gap-2">
            <span class="text-base-content/50">Notes</span>
            <div class="flex items-center gap-0.5 h-8 p-0.5 rounded-lg bg-base-200">
              <button
                :for={{mode, label} <- [{"off", "Off"}, {"lens", "Lens"}, {"all", "All"}]}
                id={"notes-mode-#{mode}"}
                type="button"
                title={if(mode == "all", do: "All notes open")}
                phx-click={JS.set_attribute({"data-notes", mode}, to: "#estimator-notes-scope")}
                class="h-7 px-2.5 rounded-md text-base-content/60 hover:text-base-content transition-colors"
              >
                {label}
              </button>
            </div>
          </div>
          <span class="hidden sm:block w-px h-5 bg-base-300" aria-hidden="true"></span>
          <div
            class="flex items-center gap-1"
            id="priority-filter"
            phx-hook="PriorityFilter"
            data-estimation-id={@estimation.id}
          >
            <button
              :for={
                {priority, label, on_cls} <- [
                  {"must", "M", "bg-error text-error-content"},
                  {"should", "S", "bg-warning text-warning-content"},
                  {"could", "C", "bg-info text-info-content"},
                  {"wont", "W", "bg-neutral text-neutral-content"}
                ]
              }
              type="button"
              phx-click="toggle_priority"
              phx-value-priority={priority}
              aria-pressed={to_string(MapSet.member?(@enabled_priorities, priority))}
              class={[
                "size-[26px] rounded border text-[11px] font-bold transition-colors",
                if(MapSet.member?(@enabled_priorities, priority),
                  do: [on_cls, "border-transparent"],
                  else: "border-base-300 text-base-content/40 hover:text-base-content/60"
                )
              ]}
              title={priority_label(priority)}
            >
              {label}
            </button>
          </div>
          <span class="hidden sm:block w-px h-5 bg-base-300" aria-hidden="true"></span>
          <button
            id="toggle-all-in-rates"
            type="button"
            role="switch"
            aria-checked={to_string(@show_all_in_rates)}
            phx-click="toggle_all_in_rates"
            class={[
              "flex items-center gap-2 h-8 transition-colors",
              if(@show_all_in_rates,
                do: "text-base-content",
                else: "text-base-content/50 hover:text-base-content/70"
              )
            ]}
          >
            <span class={[
              "relative w-7 h-4 rounded-full transition-colors",
              if(@show_all_in_rates, do: "bg-neutral", else: "bg-base-300")
            ]}>
              <span class={[
                "absolute left-0.5 top-0.5 size-3 rounded-full bg-base-100 shadow-sm transition-transform",
                @show_all_in_rates && "translate-x-3"
              ]}>
              </span>
            </span>
            All-in rates
          </button>
        </div>

        <div id="toolbar-actions" class="flex items-center gap-2">
          <div
            id="more-actions-wrap"
            class="relative"
            phx-click-away={JS.hide(to: "#more-actions-menu")}
            phx-window-keydown={JS.hide(to: "#more-actions-menu")}
            phx-key="Escape"
          >
            <button
              id="more-actions"
              type="button"
              aria-label="More actions"
              aria-haspopup="menu"
              phx-click={JS.toggle(to: "#more-actions-menu")}
              class="size-8 flex items-center justify-center rounded-lg border border-base-300 text-base-content/50 hover:text-base-content/80 transition-colors"
            >
              <.icon name="hero-ellipsis-horizontal" class="w-4 h-4" />
            </button>
            <div
              id="more-actions-menu"
              role="menu"
              style="display: none"
              class="absolute right-0 top-full mt-1 z-30 min-w-44 p-1 rounded-lg border border-base-300 bg-base-100 shadow-md"
            >
              <button
                id="copy-json"
                type="button"
                role="menuitem"
                phx-click={JS.hide(to: "#more-actions-menu") |> JS.push("copy_json")}
                class="flex w-full items-center gap-2 h-8 px-2 rounded-md text-left text-base-content/80 hover:bg-base-200 transition-colors"
              >
                <.icon name="hero-clipboard-document" class="w-4 h-4" /> Copy JSON
              </button>
              <button
                :if={@can_edit}
                id="save-as-template"
                type="button"
                role="menuitem"
                phx-click={JS.hide(to: "#more-actions-menu") |> JS.push("open_save_as_template")}
                class="flex w-full items-center gap-2 h-8 px-2 rounded-md text-left text-base-content/80 hover:bg-base-200 transition-colors"
              >
                <.icon name="hero-rectangle-stack" class="w-4 h-4" /> Save as template
              </button>
            </div>
          </div>
          <button
            :if={@can_edit}
            id="add-epic"
            type="button"
            phx-click="add_epic"
            class="h-8 px-3 rounded-lg bg-neutral text-neutral-content font-medium hover:bg-neutral/90 transition-colors"
          >
            Add epic
          </button>
        </div>
      </div>

      <.estimation_table
        estimation={@estimation}
        rows={@streams.rows}
        totals={@totals}
        grid_empty?={@grid_empty?}
        editing={@editing}
        editing_rate={@editing_rate}
        can_edit={@can_edit}
        show_all_in_rates={@show_all_in_rates}
      />
    </div>

    <div class="max-w-7xl mx-auto">
      <%!-- Cost Breakdown Panel (hidden when all-in rates enabled) --%>
      <.cost_breakdown
        :if={not @grid_empty? and not @show_all_in_rates}
        totals={@totals}
        currency={@estimation.currency}
        show_breakdown={@show_breakdown}
      />

      <.estimator_modals
        modal={@modal}
        epic_form={@epic_form}
        task_form={@task_form}
        settings_form={@settings_form}
        deleting_epic={@deleting_epic}
        deleting_task={@deleting_task}
        deleting_role_id={@deleting_role_id}
        estimation={@estimation}
        currencies={@currencies}
        ai_configured={@ai_configured}
        ai_loading={@ai_loading}
      />
    </div>
    """
  end

  @impl true
  def mount(%{"project_id" => project_id, "id" => id}, _session, socket) do
    org_id = socket.assigns.org_id
    user_id = socket.assigns.current_user.id
    collaborator = Portfolio.get_collaborator(project_id, user_id)

    if admin?(socket.assigns.current_membership) or collaborator do
      project = Portfolio.get_project!(project_id, org_id)
      estimation = EstimationEngine.get_estimation!(id, org_id)

      unless estimation.project_id == project_id do
        raise Ecto.NoResultsError, queryable: Estimate.EstimationEngine.Estimation
      end

      currencies = Currencies.list_currencies(org_id)
      can_edit = can_edit_project?(socket.assigns.current_membership, collaborator)

      if connected?(socket) do
        EstimationEngine.subscribe(id)
      end

      {:ok,
       socket
       |> LiveAccess.track_project(project_id, collaborator)
       |> assign(:page_title, "Estimator - #{estimation.name}")
       |> assign(:active_tab, :projects)
       |> assign(:customer, project.customer)
       |> assign(:project, project)
       |> assign(:estimation, estimation)
       |> assign(:currencies, currencies)
       |> assign(:can_edit, can_edit)
       |> assign(:editing, nil)
       |> assign(:editing_rate, nil)
       |> assign(:modal, nil)
       |> assign(:settings_form, to_form(%{}))
       |> assign(:epic_form, nil)
       |> assign(:task_form, nil)
       |> assign(:current_epic_id, nil)
       |> assign(:deleting_epic, nil)
       |> assign(:deleting_task, nil)
       |> assign(:deleting_role_id, nil)
       |> assign(:show_breakdown, false)
       |> assign(:show_all_in_rates, false)
       |> assign(:enabled_priorities, MapSet.new(["must", "should", "could", "wont"]))
       |> assign(
         :ai_configured,
         socket.assigns.current_organization.encrypted_openrouter_api_key != nil
       )
       |> assign(:ai_loading, nil)
       |> Grid.init()}
    else
      {:ok,
       socket
       |> Phoenix.LiveView.put_flash(:error, "You don't have access to this project.")
       |> Phoenix.LiveView.redirect(to: ~p"/org/#{org_id}/projects")}
    end
  end

  @impl true
  def handle_event("add_epic", params, socket), do: Epics.add_epic(socket, params)
  def handle_event("edit_epic", params, socket), do: Epics.edit_epic(socket, params)
  def handle_event("save_epic", params, socket), do: Epics.save_epic(socket, params)

  def handle_event("confirm_delete_epic", params, socket),
    do: Epics.confirm_delete_epic(socket, params)

  def handle_event("cancel_delete_epic", params, socket),
    do: Epics.cancel_delete_epic(socket, params)

  def handle_event("delete_epic", params, socket), do: Epics.delete_epic(socket, params)

  def handle_event("add_task", params, socket), do: Tasks.add_task(socket, params)

  def handle_event("edit_task", params, socket), do: Tasks.edit_task(socket, params)

  def handle_event("validate_task", params, socket), do: Tasks.validate_task(socket, params)

  def handle_event("save_task", params, socket), do: Tasks.save_task(socket, params)

  def handle_event("confirm_delete_task", params, socket),
    do: Tasks.confirm_delete_task(socket, params)

  def handle_event("cancel_delete_task", params, socket),
    do: Tasks.cancel_delete_task(socket, params)

  def handle_event("delete_task", params, socket), do: Tasks.delete_task(socket, params)

  def handle_event("close_modal", params, socket), do: ViewState.close_modal(socket, params)

  def handle_event("cancel_edit", params, socket), do: Estimates.cancel_edit(socket, params)

  def handle_event("edit_estimate", params, socket), do: Estimates.edit_estimate(socket, params)

  def handle_event("edit_rate", params, socket), do: Estimates.edit_rate(socket, params)

  def handle_event("save_rate", params, socket), do: Estimates.save_rate(socket, params)

  def handle_event("save_estimate", params, socket), do: Estimates.save_estimate(socket, params)

  def handle_event("reorder_epics", params, socket), do: Epics.reorder_epics(socket, params)

  def handle_event("reorder_tasks", params, socket), do: Tasks.reorder_tasks(socket, params)

  def handle_event("toggle_breakdown", params, socket),
    do: ViewState.toggle_breakdown(socket, params)

  def handle_event("copy_json", params, socket), do: Export.copy_json(socket, params)

  def handle_event("toggle_all_in_rates", params, socket),
    do: ViewState.toggle_all_in_rates(socket, params)

  def handle_event("toggle_priority", params, socket),
    do: ViewState.toggle_priority(socket, params)

  def handle_event("restore_priorities", params, socket),
    do: ViewState.restore_priorities(socket, params)

  def handle_event("open_settings", params, socket), do: Settings.open_settings(socket, params)

  def handle_event("open_save_as_template", params, socket),
    do: Export.open_save_as_template(socket, params)

  def handle_event("save_as_template", params, socket),
    do: Export.save_as_template(socket, params)

  def handle_event("add_estimation_role", params, socket),
    do: Settings.add_estimation_role(socket, params)

  def handle_event("save_settings", params, socket), do: Settings.save_settings(socket, params)

  def handle_event("confirm_delete_role", params, socket),
    do: Settings.confirm_delete_role(socket, params)

  def handle_event("cancel_delete_role", params, socket),
    do: Settings.cancel_delete_role(socket, params)

  def handle_event("delete_estimation_role", params, socket),
    do: Settings.delete_estimation_role(socket, params)

  def handle_event("reorder_roles", params, socket), do: Settings.reorder_roles(socket, params)

  def handle_event("ai_enhance_description", params, socket),
    do: AI.enhance_description(socket, params)

  @impl true
  def handle_async({:ai_enhance, target}, result, socket),
    do: AI.handle_result(target, result, socket)

  @impl true
  def handle_info(event, socket), do: Sync.handle(event, socket)
end
