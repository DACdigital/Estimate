defmodule EstimateWeb.EstimatorLive.Components.EstimationTable do
  @moduledoc "Function components rendering the estimation grid and its epic header, task and subtotal rows."

  use EstimateWeb, :html

  import EstimateWeb.EstimatorLive.Helpers
  import EstimateWeb.EstimatorLive.Components.EstimateCell

  alias EstimateWeb.EstimatorLive.Rows

  attr :estimation, :map, required: true
  attr :rows, :any, required: true, doc: "the :rows stream"
  attr :totals, :map, required: true
  attr :grid_empty?, :boolean, required: true
  attr :editing, :string, default: nil
  attr :editing_rate, :string, default: nil
  attr :can_edit, :boolean, required: true
  attr :show_all_in_rates, :boolean, required: true

  def estimation_table(assigns) do
    ~H"""
    <%!-- min-h-0 on card and scroll box: they shrink to the page's max-h-full
         wrapper and the grid scrolls inside --%>
    <div
      id="estimation-card"
      class="min-h-0 flex flex-col bg-base-100 border border-base-300 rounded-xl"
    >
      <%!-- @container: task notes are sized from this scroll box (cqw) --%>
      <div
        id="estimation-grid"
        phx-hook=".NotesLens"
        class="@container min-h-0 overflow-auto rounded-xl"
      >
        <table class="w-full">
          <thead class="sticky top-0 z-20">
            <tr class="bg-base-200 border-b border-base-content/10">
              <th class="px-6 py-2.5 text-left text-xs font-medium text-base-content/60 uppercase tracking-wider w-72 min-w-72 sticky left-0 z-30 bg-base-200">
                Task
              </th>
              <th
                :for={role <- @estimation.roles}
                class="px-3 py-2.5 text-center text-xs font-medium text-base-content/60 uppercase tracking-wider w-24 min-w-24"
              >
                <div class="relative group/role">
                  <div>{role.abbreviation}</div>
                  <span class="pointer-events-none absolute left-1/2 -translate-x-1/2 top-full mt-1 px-2 py-1 bg-neutral text-neutral-content text-[10px] font-normal normal-case rounded shadow-lg opacity-0 group-hover/role:opacity-100 transition-opacity whitespace-nowrap z-50">
                    {role.name}
                  </span>
                </div>
                <.rate_cell
                  role={role}
                  currency={@estimation.currency}
                  editing_rate={@editing_rate}
                  show_all_in_rates={@show_all_in_rates}
                  can_edit={@can_edit}
                />
              </th>
              <th class="px-4 py-2.5 text-center text-xs font-medium text-base-content/60 uppercase tracking-wider w-24">
                Hours
              </th>
              <th class="px-4 py-2.5 text-center text-xs font-medium text-base-content/60 uppercase tracking-wider w-28">
                Cost
              </th>
            </tr>
          </thead>
          <tbody
            id="epics-container"
            phx-update="stream"
            phx-hook={if @can_edit, do: "Sortable"}
            data-group="epics"
          >
            <.grid_row
              :for={{dom_id, row} <- @rows}
              id={dom_id}
              row={row}
              roles={@estimation.roles}
              currency={@estimation.currency}
              editing={@editing}
              can_edit={@can_edit}
            />
          </tbody>
          <tfoot class="sticky bottom-0 z-20">
            <tr class="bg-neutral text-neutral-content">
              <td class="px-6 py-3 text-right font-semibold sticky left-0 z-10 bg-neutral">
                Total
              </td>
              <td :for={role <- @estimation.roles} class="px-3 py-3 text-center text-sm font-mono">
                {format_hours(Map.get(@totals.role_hours, role.id, Decimal.new(0)))}
              </td>
              <td class="px-4 py-3 text-center font-mono font-bold">
                {format_hours(@totals.total_hours)}
              </td>
              <td class="px-4 py-3 text-center font-mono font-bold">
                {format_cost(@totals.base_cost, @estimation.currency)}
              </td>
            </tr>
          </tfoot>
        </table>
      </div>
      <%!-- Notes lens: a click in a task row selects it (lens-open); the pin
           toggles lens-pinned. Delegated, never stops the event, so inner
           phx-clicks and the drag handle keep working; JS commands keep the
           classes across patches. --%>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".NotesLens">
        export default {
          mounted() {
            this.el.addEventListener("click", (e) => {
              const row = e.target.closest("tr[data-lens-row]")
              if (!row) return
              const js = this.js()
              if (e.target.closest("[data-lens-pin]")) js.toggleClass(row, "lens-pinned")
              const open = this.el.querySelector("tr.lens-open")
              if (open && open !== row) js.removeClass(open, "lens-open")
              js.addClass(row, "lens-open")
            })
          }
        }
      </script>

      <%!-- Empty State --%>
      <div :if={@grid_empty?} class="px-6 py-16 text-center border-t border-base-300">
        <.icon name="hero-rectangle-stack" class="w-12 h-12 text-base-content/30 mx-auto" />
        <p class="mt-3 text-base-content/60">No epics yet</p>
        <p class="text-sm text-base-content/40 mt-1">Add your first epic to start estimating</p>
        <button
          :if={@can_edit}
          phx-click="add_epic"
          class="mt-4 px-4 py-2 bg-neutral text-neutral-content text-sm rounded-lg hover:bg-neutral/90 transition-colors font-medium"
        >
          Add Epic
        </button>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :row, :any, required: true
  attr :roles, :list, required: true
  attr :currency, :map, required: true
  attr :editing, :string, default: nil
  attr :can_edit, :boolean, required: true

  # One <tr> per stream item. The three clauses dispatch on the row struct.
  def grid_row(%{row: %Rows.EpicHeader{}} = assigns) do
    ~H"""
    <tr id={@id} class="bg-base-200 border-t border-base-content/10" data-id={@row.epic.id}>
      <td class="px-6 py-3 sticky left-0 z-10 bg-base-200 w-72 min-w-72">
        <div class="flex items-center gap-3">
          <span
            :if={@can_edit}
            class="cursor-move text-base-content/40 hover:text-base-content/70 drag-handle"
          >
            <.icon name="hero-bars-3" class="w-4 h-4" />
          </span>
          <%= if @can_edit do %>
            <span
              class="font-semibold text-base-content cursor-pointer hover:text-base-content/70"
              phx-click="edit_epic"
              phx-value-id={@row.epic.id}
            >
              {@row.epic.name}
            </span>
          <% else %>
            <span class="font-semibold text-base-content">{@row.epic.name}</span>
          <% end %>
        </div>
      </td>
      <td colspan={length(@roles) + 2} class="px-6 py-3 bg-base-200 text-right">
        <div :if={@can_edit} class="flex items-center justify-end gap-3">
          <button
            phx-click="add_task"
            phx-value-epic-id={@row.epic.id}
            class="text-sm text-base-content/60 hover:text-base-content transition-colors"
          >
            + Add Task
          </button>
          <button
            phx-click="confirm_delete_epic"
            phx-value-id={@row.epic.id}
            class="text-sm text-base-content/40 hover:text-error transition-colors"
          >
            <.icon name="hero-trash" class="w-4 h-4" />
          </button>
        </div>
      </td>
    </tr>
    """
  end

  # Notes lens (styles: "Estimator notes lens" in app.css). Selecting and pinning
  # are browser-side classes on the <tr>, set by the .NotesLens hook; the note is
  # always rendered and CSS decides whether it shows one line or in full. The
  # note is laid out wider than the Task column (from the name's left edge to the
  # grid's visible right edge) inside a zero-width lane, so it never widens the
  # column.
  def grid_row(%{row: %Rows.Task{}} = assigns) do
    assigns = assign(assigns, :note?, String.trim(assigns.row.task.description || "") != "")

    ~H"""
    <tr
      id={@id}
      class="group border-t border-base-content/5"
      data-id={@row.task.id}
      data-epic-id={@row.epic_id}
      data-lens-row
    >
      <td class="px-6 py-1.5 align-top sticky left-0 z-10 bg-base-100">
        <div class="flex items-start gap-3">
          <span
            :if={@can_edit}
            class="h-8 flex items-center cursor-move text-base-content/30 hover:text-base-content/60 drag-handle opacity-0 group-hover:opacity-100 transition-opacity"
          >
            <.icon name="hero-bars-3" class="w-3 h-3" />
          </span>
          <span class="relative group/priority h-8 flex items-center">
            <span class={"w-5 h-5 flex items-center justify-center text-[10px] rounded font-medium cursor-help #{priority_class(@row.task.priority)}"}>
              {String.first(priority_label(@row.task.priority))}
            </span>
            <span class="pointer-events-none absolute left-0 bottom-full mb-2 w-48 px-3 py-2 bg-neutral text-neutral-content text-xs rounded-lg shadow-lg opacity-0 group-hover/priority:opacity-100 transition-opacity z-50">
              <span class="font-semibold">{priority_label(@row.task.priority)}</span>
              <span class="block mt-1 text-neutral-content/60 leading-relaxed">
                {priority_description(@row.task.priority)}
              </span>
              <span class="absolute top-full left-3 border-4 border-transparent border-t-neutral">
              </span>
            </span>
          </span>
          <div class="min-w-0 flex-1">
            <%!-- Natural height: a name may wrap. py-1.5 + 20px lines centre the
                 first line on the 2rem hours-cell line; icons are line-tall. --%>
            <div class="min-h-8 py-1.5 flex items-start gap-2">
              <%= if @can_edit do %>
                <span
                  id={"task-name-#{@row.task.id}"}
                  class="text-sm text-base-content/80 cursor-pointer hover:text-base-content"
                  phx-click="edit_task"
                  phx-value-id={@row.task.id}
                >
                  {@row.task.name}
                </span>
              <% else %>
                <span class="text-sm text-base-content/80">{@row.task.name}</span>
              <% end %>
              <button
                :if={@note?}
                id={"pin-#{@row.task.id}"}
                type="button"
                title="Keep the note open"
                data-lens-pin
                class="lens-pin h-5 flex items-center text-base-content/40 hover:text-base-content/70 opacity-0 group-hover:opacity-100 group-[.lens-pinned]:opacity-100 group-[.lens-pinned]:text-base-content/80 transition"
              >
                <.icon name="hero-map-pin" class="w-4 h-4" />
              </button>
              <button
                :if={@can_edit}
                id={"delete-task-#{@row.task.id}"}
                phx-click="confirm_delete_task"
                phx-value-id={@row.task.id}
                class="h-5 flex items-center text-base-content/30 hover:text-error opacity-0 group-hover:opacity-100 transition-opacity"
              >
                <.icon name="hero-trash" class="w-4 h-4" />
              </button>
            </div>
            <div :if={@note?} class="lens-lane w-0 pb-1.5">
              <%!-- width: the grid's visible width minus the name's left offset
                   (5rem; 3.5rem for viewers, who have no drag handle) and a 1.5rem gutter --%>
              <div
                id={"note-#{@row.task.id}"}
                class={[
                  "lens-note flex gap-2 text-[13px]/5",
                  if(@can_edit, do: "w-[calc(100cqw-6.5rem)]", else: "w-[calc(100cqw-5rem)]")
                ]}
              >
                <span class="lens-mark w-0.5 shrink-0 my-0.5 rounded-full"></span>
                <%!-- full lane width, so the closed fade sits at the lane's edge --%>
                <div class="lens-body grid flex-1 min-w-0">
                  <p class="whitespace-pre-line">{@row.task.description}</p>
                </div>
              </div>
            </div>
          </div>
        </div>
      </td>
      <td :for={role <- @roles} class="px-2 py-1.5 text-center align-top">
        <.estimate_cell
          task_id={@row.task.id}
          role_id={role.id}
          estimates={@row.task.estimates}
          editing={@editing}
          can_edit={@can_edit}
        />
      </td>
      <td class="px-4 py-1.5 leading-8 align-top text-center text-sm font-mono text-base-content/70">
        {format_hours(@row.total_hours)}
      </td>
      <td class="px-4 py-1.5 leading-8 align-top text-center text-sm font-mono text-base-content/70">
        {format_cost(@row.total_cost, @currency)}
      </td>
    </tr>
    """
  end

  def grid_row(%{row: %Rows.EpicSubtotal{}} = assigns) do
    ~H"""
    <tr id={@id} class="border-t border-base-content/10">
      <td class="px-6 py-1.5 text-right text-xs text-base-content/40 sticky left-0 z-10 bg-base-100">
        Subtotal
      </td>
      <td
        :for={role <- @roles}
        class="px-3 py-1.5 text-center text-xs font-mono text-base-content/40"
      >
        {format_hours(Map.get(@row.role_hours, role.id, Decimal.new(0)))}
      </td>
      <td class="px-4 py-1.5 text-center text-sm font-mono text-base-content/60">
        {format_hours(@row.epic_hours)}
      </td>
      <td class="px-4 py-1.5 text-center text-sm font-mono text-base-content/60">
        {format_cost(@row.epic_total_cost, @currency)}
      </td>
    </tr>
    """
  end
end
