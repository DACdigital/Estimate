defmodule Estimate.HTTP do
  @moduledoc """
  Single place to inject extra `Req` options into every outbound request.
  Production leaves `:req_options` unset (no change); the test config points
  it at `Req.Test`, so no test ever touches the network.
  """

  @spec req_options() :: keyword()
  def req_options, do: Application.get_env(:estimate, :req_options, [])
end
