defmodule Estimate.Mailer do
  use Swoosh.Mailer, otp_app: :estimate

  alias Estimate.Organizations

  def deliver_with_org_smtp(%Swoosh.Email{} = email, org) do
    case Organizations.get_decrypted_smtp_password(org) do
      nil ->
        # Removed (or never set): no connection attempt with a nil password.
        {:error, :no_credentials}

      password ->
        ref = make_ref()

        with {:ok, config} <- smtp_config(org, password, ref) do
          deliver_with_config(email, config, ref)
        end
    end
  end

  @doc false
  # Test seam: delivery with an explicit relay config (the handshake tests point
  # the real config at a local port; port 465 cannot be bound in a test).
  def deliver_with_config(email, config, ref) do
    case smtp_adapter().deliver(email, config) do
      {:error, _} = error ->
        if rejected_certificate?(ref), do: {:error, :certificate_rejected}, else: error

      other ->
        other
    end
  end

  @doc false
  # The relay options for `org`. The certificate of the relay is verified
  # against the trust store and the host name, for STARTTLS (`tls_options`,
  # used for the upgrade) and for implicit TLS on port 465 (`sockopts`, used
  # for the initial `ssl:connect`) — gen_smtp reads different keys for the two.
  def smtp_config(org, password, ref) do
    with {:ok, cacerts} <- load_trust_store() do
      tls = tls_options(org.smtp_host, cacerts, ref)
      implicit_tls? = org.smtp_port == 465

      {:ok, relay_options(org, password, implicit_tls?, tls)}
    end
  end

  defp relay_options(org, password, implicit_tls?, tls) do
    [
      relay: org.smtp_host,
      # a submission relay is the configured host, not whatever its MX record says
      no_mx_lookups: true,
      port: org.smtp_port || 587,
      username: org.smtp_username,
      password: password,
      # implicit TLS is already encrypted; `:always` would demand a STARTTLS
      # offer that servers on 465 do not make (`missing_requirement, tls`)
      tls: if(implicit_tls?, do: :never, else: :always),
      auth: :always,
      ssl: implicit_tls?,
      tls_options: tls
    ] ++ if(implicit_tls?, do: [sockopts: tls], else: [])
  end

  # `depth` has to be set: gen_smtp's own default is 0, which rejects any relay
  # whose certificate is issued through an intermediate CA. gen_smtp drops the
  # reason of a failed STARTTLS upgrade (`{:temporary_failure, :tls_failed}`),
  # so `verify_fun` reports a rejected certificate to the caller itself.
  defp tls_options(host, cacerts, ref) do
    [
      versions: [:"tlsv1.2", :"tlsv1.3"],
      verify: :verify_peer,
      cacerts: cacerts,
      # "smtp.example.com." names the same host but would not match the certificate
      server_name_indication: host |> String.replace_suffix(".", "") |> String.to_charlist(),
      depth: 10,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)],
      verify_fun: {&report_verification/3, {self(), ref}}
    ]
  end

  # Tests inject their own CA (a list, or a 0-arity loader); production uses the
  # operating system's. A store that cannot be loaded is a delivery error, not a crash.
  defp load_trust_store do
    case Application.get_env(:estimate, :smtp_cacerts) do
      nil -> load_trust_store(&:public_key.cacerts_get/0)
      cacerts when is_list(cacerts) -> {:ok, cacerts}
      loader when is_function(loader, 0) -> load_trust_store(loader)
    end
  end

  defp load_trust_store(loader) do
    {:ok, loader.()}
  rescue
    _ -> {:error, :no_trust_store}
  end

  @doc false
  def report_verification(_cert, {:bad_cert, reason}, {pid, ref}) do
    send(pid, {:certificate_rejected, ref, reason})
    {:fail, {:bad_cert, reason}}
  end

  def report_verification(_cert, {:extension, _}, state), do: {:unknown, state}
  def report_verification(_cert, :valid, state), do: {:valid, state}
  def report_verification(_cert, :valid_peer, state), do: {:valid, state}

  # gen_smtp retries (and tries every address of the host), so one failed
  # delivery produces several reports: take them all, none may reach the
  # caller's mailbox (a LiveView would log them as unhandled messages).
  defp rejected_certificate?(ref, found? \\ false) do
    receive do
      {:certificate_rejected, ^ref, _reason} -> rejected_certificate?(ref, true)
    after
      0 -> found?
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

  def describe_error(:no_trust_store), do: "The system's certificate store could not be loaded"

  def describe_error(:certificate_rejected),
    do: "The mail server's certificate could not be verified"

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
