defmodule Estimate.Mailer do
  use Swoosh.Mailer, otp_app: :estimate

  alias Estimate.Organizations

  def deliver_with_org_smtp(%Swoosh.Email{} = email, org) do
    case Organizations.get_decrypted_smtp_password(org) do
      nil ->
        # Removed (or never set): no connection attempt with a nil password.
        {:error, :no_credentials}

      password ->
        config = [
          relay: org.smtp_host,
          port: org.smtp_port || 587,
          username: org.smtp_username,
          password: password,
          tls: :always,
          auth: :always,
          ssl: org.smtp_port == 465
        ]

        smtp_adapter().deliver(email, config)
    end
  end

  # Test seam: tests swap in a stub adapter (test/support/smtp_adapter_stub.ex).
  defp smtp_adapter, do: Application.get_env(:estimate, :smtp_adapter, Swoosh.Adapters.SMTP)

  @doc """
  Short, human text for an error returned by `deliver_with_org_smtp/2`.

  Shapes come from `Swoosh.Adapters.SMTP.deliver/2` over `:gen_smtp_client`:
  `{type, {failure, host, detail}}` (type is `:retries_exceeded`, `:no_more_hosts`
  or `:send`) and the bare option errors `:no_relay`, `:invalid_port`,
  `:no_credentials`. Never returns the raw term or any server-supplied text
  (server replies may echo credentials); the raw reason belongs in the log.
  """
  @spec describe_error(term()) :: String.t()
  def describe_error({type, {failure, _host, detail}})
      when type in [:retries_exceeded, :no_more_hosts, :send],
      do: describe_failure(failure, detail)

  def describe_error(:no_relay), do: "no SMTP host is configured"
  def describe_error(:invalid_port), do: "the SMTP port is invalid"
  def describe_error(:no_credentials), do: "SMTP username and password are required"
  def describe_error(_), do: "unexpected error — see the server log"

  defp describe_failure(:network_failure, {:error, :timeout}),
    do: "the SMTP server did not respond in time"

  defp describe_failure(:network_failure, {:error, :econnrefused}),
    do: "the SMTP server refused the connection (check host and port)"

  defp describe_failure(:network_failure, {:error, :nxdomain}),
    do: "the SMTP host name could not be found"

  defp describe_failure(:network_failure, _), do: "could not connect to the SMTP server"

  defp describe_failure(:permanent_failure, :auth_failed),
    do: "the SMTP server rejected the username or password"

  defp describe_failure(_, :tls_failed), do: tls_failed_text()
  defp describe_failure(:permanent_failure, :ssl_not_started), do: tls_failed_text()

  defp describe_failure(:missing_requirement, :tls),
    do: "the SMTP server does not offer TLS, which is required"

  defp describe_failure(:missing_requirement, :auth),
    do: "the SMTP server does not offer authentication, which is required"

  defp describe_failure(:permanent_failure, <<a, b, c, _::binary>>)
       when a in ?0..?9 and b in ?0..?9 and c in ?0..?9,
       do: "the SMTP server rejected the message (code #{<<a, b, c>>})"

  defp describe_failure(:permanent_failure, detail) when is_binary(detail),
    do: "the SMTP server rejected the message"

  defp describe_failure(:temporary_failure, detail) when is_binary(detail),
    do: "the SMTP server temporarily refused the message, try again later"

  defp describe_failure(:unexpected_response, _),
    do: "the SMTP server sent an unexpected response"

  defp describe_failure(_, _), do: "unexpected error — see the server log"

  defp tls_failed_text, do: "the TLS handshake with the SMTP server failed"
end
