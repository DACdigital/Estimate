defmodule EstimateWeb.TestSupport.SafeEventsDeepLive do
  @moduledoc "Test-only LiveView whose event handler fails one call deeper than its head."
  use EstimateWeb, :live_view

  def mount(_params, _session, socket), do: {:ok, socket}

  def render(assigns) do
    ~H"""
    <div id="deep">deep</div>
    """
  end

  def handle_event("deep", params, socket),
    do: {:noreply, Phoenix.Component.assign(socket, :v, helper(Map.keys(params)))}

  defp helper([:never]), do: :ok
end
