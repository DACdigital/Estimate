defmodule Estimate.MailerDeliveryTest do
  # async: false — the SMTP stub and the Logger level are global (see
  # Estimate.TestSupport.SMTPAdapterStub).
  use Estimate.DataCase, async: false

  import ExUnit.CaptureLog
  import Estimate.AccountsFixtures
  import Swoosh.Email, except: [from: 2]

  alias Estimate.{Mailer, Organizations, Repo}
  alias Estimate.TestSupport.SMTPAdapterStub

  @password "s3cr3t-smtp-pa55word"

  defp email do
    new()
    |> to("rcpt@example.com")
    |> Swoosh.Email.from("noreply@example.com")
    |> subject("hello")
    |> text_body("body")
  end

  defp smtp_attrs(attrs) do
    Map.merge(
      %{
        "smtp_host" => "smtp.example.com",
        "smtp_username" => "mailer",
        "smtp_from_email" => "noreply@example.com",
        "smtp_password" => @password
      },
      attrs
    )
  end

  defp org_with_smtp(attrs) do
    %{organization: org} = user_with_organization_fixture()
    {:ok, org} = Organizations.update_smtp_settings(org, smtp_attrs(attrs))
    org
  end

  describe "deliver_with_org_smtp/2" do
    test "builds the relay config from the organization and passes the decrypted password" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{"smtp_port" => "2525"})

      assert {:ok, "queued"} = Mailer.deliver_with_org_smtp(email(), org)

      assert_receive {:smtp_delivery, %Swoosh.Email{subject: "hello"}, config}
      assert config[:relay] == "smtp.example.com"
      assert config[:port] == 2525
      assert config[:username] == "mailer"
      assert config[:password] == @password
      assert config[:tls] == :always
      assert config[:auth] == :always
      assert config[:ssl] == false
    end

    test "the port defaults to 587 when none is configured" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{})
      assert org.smtp_port == nil

      assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)
      assert_receive {:smtp_delivery, _, config}
      assert config[:port] == 587
      assert config[:ssl] == false
    end

    test "port 465 switches to implicit SSL" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{"smtp_port" => "465"})

      assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)
      assert_receive {:smtp_delivery, _, config}
      assert config[:port] == 465
      assert config[:ssl] == true
    end

    test "STARTTLS (default port 587): the certificate and host name are verified through tls_options" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{})

      assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)
      assert_receive {:smtp_delivery, _, config}

      tls = config[:tls_options]
      assert tls[:verify] == :verify_peer
      assert [_ | _] = tls[:cacerts]
      assert tls[:server_name_indication] == ~c"smtp.example.com"
      assert tls[:versions] == [:"tlsv1.2", :"tlsv1.3"]
      assert tls[:depth] > 0
      assert [match_fun: match_fun] = tls[:customize_hostname_check]
      assert is_function(match_fun, 2)
      # no TLS options on the plain TCP connect that precedes the upgrade
      refute Keyword.has_key?(config, :sockopts)
    end

    test "implicit TLS (port 465): the same verification is passed as sockopts, the initial ssl:connect" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{"smtp_port" => "465"})

      assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)
      assert_receive {:smtp_delivery, _, config}

      assert config[:ssl] == true
      # already encrypted: gen_smtp must not demand a STARTTLS offer (missing_requirement)
      assert config[:tls] == :never
      assert config[:sockopts] == config[:tls_options]
      assert config[:sockopts][:verify] == :verify_peer
      assert config[:sockopts][:server_name_indication] == ~c"smtp.example.com"
      assert [_ | _] = config[:sockopts][:cacerts]
    end

    test "the trust store is the injected one when set, the operating system's otherwise" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{})
      previous = Application.get_env(:estimate, :smtp_cacerts)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:estimate, :smtp_cacerts, previous),
          else: Application.delete_env(:estimate, :smtp_cacerts)
      end)

      Application.put_env(:estimate, :smtp_cacerts, [:injected])
      assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)
      assert_receive {:smtp_delivery, _, config}
      assert config[:tls_options][:cacerts] == [:injected]

      Application.put_env(:estimate, :smtp_cacerts, fn -> [:loaded] end)
      assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)
      assert_receive {:smtp_delivery, _, config}
      assert config[:tls_options][:cacerts] == [:loaded]

      # unset: whatever the system loader gives (on a host without a CA store: an error)
      Application.delete_env(:estimate, :smtp_cacerts)

      expected =
        try do
          {:ok, :public_key.cacerts_get()}
        rescue
          _ -> {:error, :no_trust_store}
        end

      case {expected, Mailer.deliver_with_org_smtp(email(), org)} do
        {{:ok, cacerts}, {:ok, _}} ->
          assert_receive {:smtp_delivery, _, config}
          assert config[:tls_options][:cacerts] == cacerts

        {{:error, :no_trust_store}, result} ->
          assert result == {:error, :no_trust_store}
      end
    end

    test "a trust store that cannot be loaded is a delivery error; the adapter is not called" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{})
      previous = Application.get_env(:estimate, :smtp_cacerts)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:estimate, :smtp_cacerts, previous),
          else: Application.delete_env(:estimate, :smtp_cacerts)
      end)

      Application.put_env(:estimate, :smtp_cacerts, fn -> raise "no store" end)

      assert {:error, :no_trust_store} = Mailer.deliver_with_org_smtp(email(), org)
      refute_received {:smtp_delivery, _, _}

      assert Mailer.describe_error(:no_trust_store) ==
               "The system's certificate store could not be loaded"
    end

    test "the relay is the configured host: no MX lookup, on 587 and on 465" do
      SMTPAdapterStub.stub({:ok, "queued"})

      for attrs <- [%{}, %{"smtp_port" => "465"}] do
        assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org_with_smtp(attrs))
        assert_receive {:smtp_delivery, _, config}
        assert config[:no_mx_lookups] == true
      end
    end

    test "a trailing dot of the host name is not part of the name checked against the certificate" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{"smtp_host" => "smtp.example.com."})

      assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)
      assert_receive {:smtp_delivery, _, config}
      # connects to the host as stored, verifies the name without the dot
      assert config[:relay] == "smtp.example.com."
      assert config[:tls_options][:server_name_indication] == ~c"smtp.example.com"
    end

    test "the verify_fun rejects a bad certificate and accepts the rest of the path" do
      SMTPAdapterStub.stub({:ok, "queued"})
      org = org_with_smtp(%{})

      assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)
      assert_receive {:smtp_delivery, _, config}
      {verify_fun, state} = config[:tls_options][:verify_fun]

      assert {:fail, {:bad_cert, :unknown_ca}} =
               verify_fun.(:cert, {:bad_cert, :unknown_ca}, state)

      assert {:unknown, ^state} = verify_fun.(:cert, {:extension, :ext}, state)
      assert {:valid, ^state} = verify_fun.(:cert, :valid, state)
      assert {:valid, ^state} = verify_fun.(:cert, :valid_peer, state)
    end

    test "an adapter error is returned unchanged and describes without leaking" do
      reason = {:retries_exceeded, {:permanent_failure, ~c"smtp.example.com", :auth_failed}}
      SMTPAdapterStub.stub({:error, reason})
      org = org_with_smtp(%{})

      assert {:error, ^reason} = Mailer.deliver_with_org_smtp(email(), org)

      assert Mailer.describe_error(reason) ==
               "the SMTP server rejected the username or password"
    end

    test "the SMTP password appears in no log line, on success or on failure" do
      %{organization: org} = user_with_organization_fixture()

      previous_level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: previous_level) end)

      log =
        capture_log([level: :debug], fn ->
          # storing, delivering and reading the password back, at debug level
          # (including Ecto's query log), must never print it
          {:ok, org} = Organizations.update_smtp_settings(org, smtp_attrs(%{}))

          SMTPAdapterStub.stub({:ok, "queued"})
          assert {:ok, _} = Mailer.deliver_with_org_smtp(email(), org)

          SMTPAdapterStub.stub({:error, :no_credentials})
          assert {:error, :no_credentials} = Mailer.deliver_with_org_smtp(email(), org)

          # reading the password back (what the sender does) must not log it either
          assert Organizations.get_decrypted_smtp_password(org) == @password
        end)

      assert log =~ ~s(UPDATE "organizations")
      refute log =~ @password
    end

    test "an organization without a stored password is refused before the adapter is called" do
      SMTPAdapterStub.stub({:ok, "queued"})
      %{organization: org} = user_with_organization_fixture()

      assert {:error, :no_credentials} =
               Mailer.deliver_with_org_smtp(email(), %{org | smtp_host: "h"})

      refute_received {:smtp_delivery, _, _}
    end

    test "a password removed behind a stale struct's back is not used" do
      SMTPAdapterStub.stub({:ok, "queued"})
      stale = org_with_smtp(%{})
      {:ok, _} = Organizations.clear_smtp_password(Repo.reload!(stale))

      assert {:error, :no_credentials} = Mailer.deliver_with_org_smtp(email(), stale)
      refute_received {:smtp_delivery, _, _}
    end
  end

  describe "describe_error/1 fallback" do
    test "a known failure class with an unmapped failure/detail pair gets the generic text" do
      assert Mailer.describe_error({:send, {:no_such_failure, ~c"h", :whatever}}) ==
               "unexpected error — see the server log"
    end
  end
end
