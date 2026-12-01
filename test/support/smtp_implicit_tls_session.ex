defmodule Estimate.TestSupport.SMTPImplicitTLSSession do
  @moduledoc """
  Session callback for the implicit-TLS test relay: `:smtp_server_example`, except
  that it does not advertise `STARTTLS` (the connection is already TLS; the example
  module advertises it unconditionally and gen_smtp's session cannot upgrade a
  socket that is already an `:ssl` socket).
  """

  @behaviour :gen_smtp_server_session

  @example :smtp_server_example

  defdelegate init(hostname, session_count, address, options), to: @example
  defdelegate handle_HELO(hostname, state), to: @example
  defdelegate handle_MAIL(from, state), to: @example
  defdelegate handle_MAIL_extension(extension, state), to: @example
  defdelegate handle_RCPT(to, state), to: @example
  defdelegate handle_RCPT_extension(extension, state), to: @example
  defdelegate handle_DATA(from, to, data, state), to: @example
  defdelegate handle_RSET(state), to: @example
  defdelegate handle_VRFY(address, state), to: @example
  defdelegate handle_other(verb, args, state), to: @example
  defdelegate handle_AUTH(type, username, credential, state), to: @example
  defdelegate handle_STARTTLS(state), to: @example
  defdelegate handle_info(info, state), to: @example
  defdelegate handle_error(class, details, state), to: @example
  defdelegate code_change(old_vsn, state, extra), to: @example
  defdelegate terminate(reason, state), to: @example

  # gen_smtp's callback name
  # credo:disable-for-next-line Credo.Check.Readability.FunctionNames
  def handle_EHLO(hostname, extensions, state) do
    case @example.handle_EHLO(hostname, extensions, state) do
      {:ok, advertised, state} -> {:ok, List.keydelete(advertised, ~c"STARTTLS", 0), state}
      error -> error
    end
  end
end
