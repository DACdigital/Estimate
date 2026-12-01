defmodule Estimate.TestSupport.SMTPTLSRelay do
  @moduledoc """
  A local SMTP relay with a real TLS handshake, for `Estimate.MailerTLSTest`.

  Built on `:gen_smtp_server` (listener: `:ranch`) with `:smtp_server_example` as
  the session callback. It listens on 127.0.0.1 only, on a free port, and accepts
  the example module's own login (`username/0`, `password/0`).

    * `:starttls` — plain SMTP greeting, then `STARTTLS` (what port 587 does)
    * `:implicit` — TLS from the first byte (what port 465 does)

  Certificates come from `:public_key.pkix_test_data/1`: `pki/1` builds a root CA
  and a server certificate for the given host names (a `dNSName` each).
  """

  alias Estimate.TestSupport.SMTPImplicitTLSSession

  @username "username"
  @password "PaSSw0rd"

  def username, do: @username
  def password, do: @password

  @doc """
  Generates a CA and a server certificate valid for `hosts`.

  Returns `%{server: tls_options_for_the_relay, cacerts: [ca_der]}`.
  """
  def pki(hosts) do
    san =
      {:Extension, {2, 5, 29, 17}, false, Enum.map(hosts, &{:dNSName, String.to_charlist(&1)})}

    %{server_config: server, client_config: client} =
      :public_key.pkix_test_data(%{
        server_chain: %{
          root: [key: {:rsa, 2048, 65_537}, digest: :sha256],
          peer: [key: {:rsa, 2048, 65_537}, digest: :sha256, extensions: [san]]
        },
        client_chain: %{root: [], peer: []}
      })

    %{server: server, cacerts: Keyword.fetch!(client, :cacerts)}
  end

  @doc "Starts the relay under the test supervisor; returns its port on 127.0.0.1."
  @spec start!(:starttls | :implicit, keyword()) :: :inet.port_number()
  def start!(mode, tls_options) when mode in [:starttls, :implicit] do
    ref = {__MODULE__, System.unique_integer([:positive])}
    callback = if mode == :implicit, do: SMTPImplicitTLSSession, else: :smtp_server_example

    session = [callbackoptions: [auth: true]]

    options =
      case mode do
        :starttls ->
          [sessionoptions: [{:tls_options, tls_options} | session]]

        :implicit ->
          [protocol: :ssl, sessionoptions: session, ranch_opts: %{socket_opts: tls_options}]
      end

    ExUnit.Callbacks.start_supervised!(
      :gen_smtp_server.child_spec(
        ref,
        callback,
        [{:address, {127, 0, 0, 1}}, {:port, 0}, {:domain, ~c"localhost"} | options]
      )
    )

    :ranch.get_port(ref)
  end
end
