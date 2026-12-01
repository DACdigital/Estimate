defmodule EstimateWeb.TestSupport.SafeEventsComponent do
  @moduledoc "Test-only LiveComponent whose handle_event/3 heads reject unknown events and missing keys."
  use EstimateWeb, :live_component

  def mount(socket), do: {:ok, Phoenix.Component.assign(socket, :last, "none")}

  def render(assigns) do
    ~H"""
    <div id="cmp">
      <span id="cmp-last">{@last}</span>
      <button id="cmp-known" phx-click="known" phx-value-id="7" phx-target={@myself}>known</button>
      <button id="cmp-missing-key" phx-click="known" phx-target={@myself}>missing</button>
      <button id="cmp-unknown" phx-click="no_such_event" phx-value-id="7" phx-target={@myself}>
        unknown
      </button>
      <button id="cmp-deep" phx-click="deep" phx-value-a="1" phx-target={@myself}>deep</button>
    </div>
    """
  end

  def handle_event("known", %{"id" => id}, socket),
    do: {:noreply, Phoenix.Component.assign(socket, :last, id)}

  def handle_event("deep", params, socket),
    do: {:noreply, Phoenix.Component.assign(socket, :last, helper(Map.keys(params)))}

  defp helper([:never]), do: :ok
end
