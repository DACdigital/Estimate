defmodule Estimate.MailerTLSTest do
  # async: false — the SMTP adapter and the trust store are global Application env.
  # Real TLS handshakes against a relay on 127.0.0.1 (see SMTPTLSRelay); nothing
  # here connects anywhere else.
  use Estimate.DataCase, async: false

  # A refused handshake makes the relay's session process log an error; it is expected.
  @moduletag :capture_log

  import Estimate.AccountsFixtures
  import Swoosh.Email, except: [from: 2]

  alias Estimate.{Mailer, Organizations}
  alias Estimate.TestSupport.SMTPTLSRelay

  @cert_message "The mail server's certificate could not be verified"

  setup do
    previous_adapter = Application.fetch_env!(:estimate, :smtp_adapter)
    previous_cacerts = Application.get_env(:estimate, :smtp_cacerts)
    Application.put_env(:estimate, :smtp_adapter, Swoosh.Adapters.SMTP)

    on_exit(fn ->
      Application.put_env(:estimate, :smtp_adapter, previous_adapter)

      case previous_cacerts do
        nil -> Application.delete_env(:estimate, :smtp_cacerts)
        value -> Application.put_env(:estimate, :smtp_cacerts, value)
      end
    end)

    :ok
  end

  defp email do
    new()
    |> to("rcpt@example.com")
    |> Swoosh.Email.from("noreply@example.com")
    |> subject("hello")
    |> text_body("body")
  end

  defp org_for(host, port) do
    %{organization: org} = user_with_organization_fixture()

    {:ok, org} =
      Organizations.update_smtp_settings(org, %{
        "smtp_host" => host,
        "smtp_port" => to_string(port),
        "smtp_username" => SMTPTLSRelay.username(),
        "smtp_from_email" => "noreply@example.com",
        "smtp_password" => SMTPTLSRelay.password()
      })

    org
  end

  describe "STARTTLS" do
    test "a certificate from a CA the trust store holds, issued for the host name, is accepted" do
      %{server: server, cacerts: cacerts} = SMTPTLSRelay.pki(["localhost"])
      Application.put_env(:estimate, :smtp_cacerts, cacerts)
      port = SMTPTLSRelay.start!(:starttls, server)

      assert {:ok, receipt} = Mailer.deliver_with_org_smtp(email(), org_for("localhost", port))
      assert receipt =~ "queued as"
    end

    test "without an injected trust store the operating system's is used: the test CA is refused" do
      %{server: server} = SMTPTLSRelay.pki(["localhost"])
      Application.delete_env(:estimate, :smtp_cacerts)
      port = SMTPTLSRelay.start!(:starttls, server)

      # on a host without a CA store the delivery is refused for that reason instead
      assert {:error, reason} = Mailer.deliver_with_org_smtp(email(), org_for("localhost", port))

      assert Mailer.describe_error(reason) in [
               @cert_message,
               "The system's certificate store could not be loaded"
             ]
    end

    test "a certificate from an unknown CA is refused, and no report is left in the caller's mailbox" do
      %{server: server} = SMTPTLSRelay.pki(["localhost"])
      %{cacerts: other_cacerts} = SMTPTLSRelay.pki(["localhost"])
      Application.put_env(:estimate, :smtp_cacerts, other_cacerts)
      port = SMTPTLSRelay.start!(:starttls, server)

      assert {:error, reason} = Mailer.deliver_with_org_smtp(email(), org_for("localhost", port))
      assert Mailer.describe_error(reason) == @cert_message
      # gen_smtp retries: more than one report is produced per delivery
      refute_received {:certificate_rejected, _, _}
    end

    test "a certificate from a trusted CA but issued for another host name is refused" do
      %{server: server, cacerts: cacerts} = SMTPTLSRelay.pki(["mail.example.org"])
      Application.put_env(:estimate, :smtp_cacerts, cacerts)
      port = SMTPTLSRelay.start!(:starttls, server)

      assert {:error, reason} = Mailer.deliver_with_org_smtp(email(), org_for("localhost", port))
      assert Mailer.describe_error(reason) == @cert_message
    end
  end

  describe "implicit TLS (the relay config of an organization on port 465)" do
    # Port 465 cannot be bound in a test: the real port-465 config is built from
    # the organization and only its port is pointed at the local relay.
    defp deliver_on_465(host, port) do
      org = org_for(host, 465)
      ref = make_ref()

      {:ok, config} = Mailer.smtp_config(org, SMTPTLSRelay.password(), ref)
      config = Keyword.put(config, :port, port)

      assert config[:ssl] == true
      Mailer.deliver_with_config(email(), config, ref)
    end

    test "a certificate from a CA the trust store holds, issued for the host name, is accepted" do
      %{server: server, cacerts: cacerts} = SMTPTLSRelay.pki(["localhost"])
      Application.put_env(:estimate, :smtp_cacerts, cacerts)
      port = SMTPTLSRelay.start!(:implicit, server)

      assert {:ok, receipt} = deliver_on_465("localhost", port)
      assert receipt =~ "queued as"
    end

    test "a certificate from an unknown CA is refused" do
      %{server: server} = SMTPTLSRelay.pki(["localhost"])
      %{cacerts: other_cacerts} = SMTPTLSRelay.pki(["localhost"])
      Application.put_env(:estimate, :smtp_cacerts, other_cacerts)
      port = SMTPTLSRelay.start!(:implicit, server)

      assert {:error, reason} = deliver_on_465("localhost", port)
      assert Mailer.describe_error(reason) == @cert_message
      refute_received {:certificate_rejected, _, _}
    end

    test "a certificate from a trusted CA but issued for another host name is refused" do
      %{server: server, cacerts: cacerts} = SMTPTLSRelay.pki(["mail.example.org"])
      Application.put_env(:estimate, :smtp_cacerts, cacerts)
      port = SMTPTLSRelay.start!(:implicit, server)

      assert {:error, reason} = deliver_on_465("localhost", port)
      assert Mailer.describe_error(reason) == @cert_message
    end
  end
end
