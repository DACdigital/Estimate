defmodule EstimateWeb.CustomerLive.Index do
  use EstimateWeb, :live_view

  alias Estimate.CRM
  alias Estimate.CRM.Customer
  alias Estimate.Organizations.Currencies

  import EstimateWeb.FormatHelpers, only: [domain: 1]

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-4xl mx-auto">
      <%!-- Page Header --%>
      <div class="flex items-center justify-between mb-8">
        <div>
          <h1 class="text-2xl font-bold text-base-content">Customers</h1>
          <p class="mt-1 text-base-content/60">Manage your customer relationships</p>
        </div>
        <.link
          :if={@is_admin}
          id="add-customer"
          patch={~p"/org/#{@org_id}/customers/new"}
          class="px-4 py-2 bg-neutral text-neutral-content text-sm rounded-lg hover:bg-neutral/90 transition-colors font-medium"
        >
          Add Customer
        </.link>
      </div>

      <%!-- Watchtower Filter Banner --%>
      <div
        :if={@watchtower_filter}
        class="mb-4 flex items-center justify-between bg-warning/5 border border-warning/20 rounded-lg px-4 py-2"
      >
        <span class="text-sm text-base-content/70">
          Showing: customers missing description
        </span>
        <.link
          id="clear-watchtower-filter"
          patch={~p"/org/#{@org_id}/customers"}
          class="text-base-content/40 hover:text-base-content/70 transition-colors"
        >
          <.icon name="hero-x-mark" class="w-4 h-4" />
        </.link>
      </div>

      <%!-- Customer List --%>
      <div class="bg-base-100 border border-base-300 rounded-xl overflow-hidden">
        <%= if @customers == [] do %>
          <div class="px-6 py-16 text-center">
            <div class="w-12 h-12 mx-auto mb-4 rounded-full bg-base-200 flex items-center justify-center">
              <.icon name="hero-building-office" class="w-6 h-6 text-base-content/40" />
            </div>
            <p class="text-sm font-medium text-base-content">No customers yet</p>
            <p class="text-sm text-base-content/60 mt-1">Add your first customer to get started.</p>
          </div>
        <% else %>
          <div
            :for={customer <- @customers}
            id={"customer-#{customer.id}"}
            class="px-6 py-5 flex items-center gap-4 border-b border-base-content/10 last:border-b-0 hover:bg-base-200 transition-colors"
          >
            <.link
              navigate={~p"/org/#{@org_id}/customers/#{customer.id}"}
              class="flex items-center gap-4 flex-1 min-w-0"
            >
              <.avatar name={customer.name} seed={customer.id} type={:customer} size={:lg} />
              <div class="min-w-0 flex-1">
                <h3 class="text-sm font-medium text-base-content truncate">{customer.name}</h3>
                <p :if={customer.description} class="text-sm text-base-content/60 truncate">
                  {customer.description}
                </p>
                <p :if={!customer.description} class="text-xs text-base-content/50 truncate">
                  <span class="font-mono text-base-content/40">{customer.key}</span>
                  <span :if={customer.country} class="font-mono text-base-content/40">
                    · {customer.country}
                  </span>
                  <span :if={domain(customer.website_url)}>· {domain(customer.website_url)}</span>
                </p>
              </div>
            </.link>
            <div class="flex items-center gap-3 flex-shrink-0">
              <span :if={customer.default_currency} class="text-xs text-base-content/40 font-mono">
                {customer.default_currency.code}
              </span>
              <span
                id={"customer-#{customer.id}-count"}
                class={[
                  "text-xs px-2 py-0.5 rounded-full bg-base-200",
                  if(customer.project_count == 0,
                    do: "text-base-content/40",
                    else: "text-base-content/60"
                  )
                ]}
              >
                {project_count_label(customer.project_count)}
              </span>
              <.link
                :if={@is_admin}
                id={"edit-customer-#{customer.id}"}
                patch={~p"/org/#{@org_id}/customers/#{customer.id}/edit"}
                class="text-base-content/40 hover:text-base-content/70 transition-colors"
              >
                <.icon name="hero-pencil" class="w-5 h-5" />
              </.link>
            </div>
          </div>
        <% end %>
      </div>

      <%!-- Modal --%>
      <.modal
        :if={@live_action in [:new, :edit]}
        id="customer-modal"
        show
        on_cancel={JS.patch(~p"/org/#{@org_id}/customers")}
      >
        <h2 class="text-xl font-semibold text-base-content mb-6">
          {if @live_action == :new, do: "Add Customer", else: "Edit Customer"}
        </h2>

        <.form for={@form} id="customer-form" phx-submit="save" phx-change="validate">
          <div class="space-y-4">
            <div class="grid grid-cols-2 gap-4">
              <div>
                <label class="block text-xs font-medium text-base-content/60 mb-1.5">
                  Customer Key *
                </label>
                <input
                  type="text"
                  name={@form[:key].name}
                  value={@form[:key].value}
                  placeholder="ACME"
                  required
                  class="w-full px-3 py-2 border border-base-content/20 rounded-lg text-sm font-mono uppercase"
                />
                <.field_errors field={@form[:key]} />
              </div>
              <div>
                <label class="block text-xs font-medium text-base-content/60 mb-1.5">
                  Customer Name *
                </label>
                <input
                  type="text"
                  name={@form[:name].name}
                  value={@form[:name].value}
                  placeholder="Acme Corporation"
                  required
                  class="w-full px-3 py-2 border border-base-content/20 rounded-lg text-sm"
                />
                <.field_errors field={@form[:name]} />
              </div>
            </div>
            <div class="grid grid-cols-2 gap-4">
              <div>
                <label class="block text-xs font-medium text-base-content/60 mb-1.5">Country</label>
                <input
                  type="text"
                  name={@form[:country].name}
                  value={@form[:country].value}
                  placeholder="US"
                  maxlength="2"
                  class="w-full px-3 py-2 border border-base-content/20 rounded-lg text-sm uppercase"
                />
                <.field_errors field={@form[:country]} />
              </div>
              <div>
                <label class="block text-xs font-medium text-base-content/60 mb-1.5">Website</label>
                <input
                  type="url"
                  name={@form[:website_url].name}
                  value={@form[:website_url].value}
                  placeholder="https://acme.com"
                  class="w-full px-3 py-2 border border-base-content/20 rounded-lg text-sm"
                />
                <.field_errors field={@form[:website_url]} />
              </div>
            </div>
            <div>
              <label class="block text-xs font-medium text-base-content/60 mb-1.5">
                Default Currency
              </label>
              <select
                name={@form[:default_currency_id].name}
                class="w-full px-3 py-2 border border-base-content/20 rounded-lg text-sm"
              >
                <option value="">None</option>
                <%= for currency <- @currencies do %>
                  <option
                    value={currency.id}
                    selected={currency.id == @form[:default_currency_id].value}
                  >
                    {currency.code} - {currency.name}
                  </option>
                <% end %>
              </select>
              <.field_errors field={@form[:default_currency_id]} />
            </div>
            <div>
              <label class="block text-xs font-medium text-base-content/60 mb-1.5">Description</label>
              <textarea
                name={@form[:description].name}
                rows="3"
                placeholder="Brief description..."
                class="w-full px-3 py-2 border border-base-content/20 rounded-lg text-sm resize-none"
              ><%= @form[:description].value %></textarea>
              <.field_errors field={@form[:description]} />
            </div>
          </div>
          <div class="mt-6 flex justify-end gap-3">
            <.link
              patch={~p"/org/#{@org_id}/customers"}
              class="px-4 py-2 text-sm text-base-content/70 hover:text-base-content transition-colors"
            >
              Cancel
            </.link>
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-neutral text-neutral-content text-sm rounded-lg hover:bg-neutral/90 transition-colors font-medium"
            >
              {if @live_action == :new, do: "Add Customer", else: "Save Changes"}
            </button>
          </div>
        </.form>
      </.modal>
    </div>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    customers = CRM.list_customers(socket.assigns.org_id)
    currencies = Currencies.list_currencies(socket.assigns.org_id)

    {:ok,
     socket
     |> assign(:page_title, "Customers")
     |> assign(:active_tab, :customers)
     |> assign(:customers, customers)
     |> assign(:currencies, currencies)
     |> assign(:is_admin, admin?(socket.assigns.current_membership))
     |> assign(:watchtower_filter, nil)
     |> assign(:customer, nil)
     |> assign(:form, nil)}
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  # Creating is admin-only too (saving is refused anyway); do not even show the modal.
  defp apply_action(%{assigns: %{is_admin: false}} = socket, :new, _params) do
    socket
    |> put_flash(:error, "Not authorized")
    |> push_navigate(to: ~p"/org/#{socket.assigns.org_id}/customers")
  end

  defp apply_action(socket, :new, _params) do
    changeset = CRM.change_customer(%Customer{})

    socket
    |> assign(:page_title, "New Customer")
    |> assign(:customer, %Customer{})
    |> assign(:form, to_form(changeset))
  end

  # Editing is admin-only (saving is refused anyway); do not even show the modal.
  defp apply_action(%{assigns: %{is_admin: false}} = socket, :edit, _params) do
    socket
    |> put_flash(:error, "Not authorized")
    |> push_navigate(to: ~p"/org/#{socket.assigns.org_id}/customers")
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    case CRM.get_customer(id, socket.assigns.org_id) do
      nil ->
        socket
        |> put_flash(:error, "Customer not found")
        |> push_navigate(to: ~p"/org/#{socket.assigns.org_id}/customers")

      customer ->
        socket
        |> assign(:page_title, "Edit Customer")
        |> assign(:customer, customer)
        |> assign(:form, to_form(CRM.change_customer(customer)))
    end
  end

  defp apply_action(socket, :index, params) do
    watchtower = if socket.assigns.is_admin, do: params["watchtower"]

    customers =
      if watchtower == "missing_description" do
        CRM.list_customers(socket.assigns.org_id, watchtower: :missing_description)
      else
        CRM.list_customers(socket.assigns.org_id)
      end

    socket
    |> assign(:page_title, "Customers")
    |> assign(:customers, customers)
    |> assign(:watchtower_filter, watchtower)
    |> assign(:customer, nil)
    |> assign(:form, nil)
  end

  @impl true
  def handle_event("validate", %{"customer" => customer_params}, socket) do
    changeset =
      socket.assigns.customer
      |> CRM.change_customer(customer_params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(changeset))}
  end

  def handle_event("save", %{"customer" => customer_params}, socket) do
    require_admin(socket, fn ->
      save_customer(socket, socket.assigns.live_action, customer_params)
    end)
  end

  defp save_customer(socket, :new, customer_params) do
    case CRM.create_customer(socket.assigns.org_id, customer_params) do
      {:ok, _customer} ->
        customers = CRM.list_customers(socket.assigns.org_id)

        {:noreply,
         socket
         |> put_flash(:info, "Customer created successfully")
         |> assign(:customers, customers)
         |> push_patch(to: ~p"/org/#{socket.assigns.org_id}/customers")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp save_customer(socket, :edit, customer_params) do
    case CRM.update_customer(socket.assigns.customer, customer_params) do
      {:ok, _customer} ->
        customers = CRM.list_customers(socket.assigns.org_id)

        {:noreply,
         socket
         |> put_flash(:info, "Customer updated successfully")
         |> assign(:customers, customers)
         |> push_patch(to: ~p"/org/#{socket.assigns.org_id}/customers")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp project_count_label(1), do: "1 project"
  defp project_count_label(n), do: "#{n} projects"
end
