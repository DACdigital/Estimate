defmodule Estimate.TestSupport.GoogleStrategyStub do
  @moduledoc """
  Stand-in for `Assent.Strategy.Google` in tests. Each test stages the result
  it wants in its own process dictionary (the controller runs in the test
  process under `ConnCase`); the config the controller passed is recorded so
  tests can assert on it.
  """

  @doc "Stage the return value of `authorize_url/1`."
  def stub_authorize_url(result), do: Process.put(:google_stub_authorize_url, result)

  @doc "Stage the return value of `callback/2`."
  def stub_callback(result), do: Process.put(:google_stub_callback, result)

  @doc "The `{config, params}` the controller last passed to `callback/2`."
  def last_callback_call, do: Process.get(:google_stub_last_callback)

  def authorize_url(config) do
    Process.put(:google_stub_last_authorize_config, config)
    Process.get(:google_stub_authorize_url, {:error, :not_staged})
  end

  def callback(config, params) do
    Process.put(:google_stub_last_callback, {config, params})
    Process.get(:google_stub_callback, {:error, :not_staged})
  end
end
