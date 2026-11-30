defmodule EstimateWeb.TestSupport.SafeEventsOwnHeadLive do
  @moduledoc "Test-only LiveView whose own handle_event/3 heads reject an unknown event."
  use EstimateWeb, :live_view

  def mount(_params, _session, socket), do: {:ok, socket}

  def render(assigns) do
    ~H"""
    <div id="own-head">own head</div>
    """
  end

  def handle_event("known", %{"id" => _id}, socket), do: {:noreply, socket}
end
