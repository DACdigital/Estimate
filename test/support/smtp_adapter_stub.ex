defmodule Estimate.TestSupport.SMTPAdapterStub do
  @moduledoc """
  Stand-in for `Swoosh.Adapters.SMTP` (configured as `:smtp_adapter` in test).

  Usage, from a test module that is `async: false` (the stub is configured
  through Application env, which is global; that is also what makes it work
  from a LiveView process, where the test process dictionary is not visible):

      setup do
        SMTPAdapterStub.stub({:ok, "queued"})   # or {:error, :no_relay} etc.
        :ok
      end

      test "..." do
        # ... anything that ends in Estimate.Mailer.deliver_with_org_smtp/2,
        # in this process or any other (LiveView, Task) ...
        assert_receive {:smtp_delivery, %Swoosh.Email{} = email, config}
      end

  `stub/1` registers the calling process as the receiver of
  `{:smtp_delivery, email, config}` and the canned result, and restores the
  previous env on test exit. A delivery with no stub registered raises: a test
  that reaches `Mailer.deliver_with_org_smtp/2` must say what the relay answers.
  """

  @key :smtp_adapter_stub

  @doc "Sets the canned result and makes the caller receive deliveries. Restores on exit."
  def stub(result) do
    previous = Application.get_env(:estimate, @key)
    Application.put_env(:estimate, @key, %{pid: self(), result: result})

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:estimate, @key)
        value -> Application.put_env(:estimate, @key, value)
      end
    end)

    :ok
  end

  def deliver(email, config) do
    case Application.get_env(:estimate, @key) do
      %{pid: pid, result: result} ->
        send(pid, {:smtp_delivery, email, config})
        result

      nil ->
        raise "SMTPAdapterStub: no stub registered — call SMTPAdapterStub.stub/1 in the test (async: false)"
    end
  end
end
