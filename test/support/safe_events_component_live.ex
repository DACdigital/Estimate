defmodule EstimateWeb.TestSupport.SafeEventsComponentLive do
  @moduledoc "Test-only LiveView hosting SafeEventsComponent."
  use EstimateWeb, :live_view

  def mount(_params, _session, socket), do: {:ok, socket}

  def render(assigns) do
    ~H"""
    <div id="host">
      <.live_component module={EstimateWeb.TestSupport.SafeEventsComponent} id="comp" />
    </div>
    """
  end
end
