defmodule EstimateWeb.TestSupport.SafeEventsBareLive do
  @moduledoc "Test-only LiveView without any handle_event/3."
  use EstimateWeb, :live_view

  def mount(_params, _session, socket), do: {:ok, socket}

  def render(assigns) do
    ~H"""
    <div id="bare">bare</div>
    """
  end
end
