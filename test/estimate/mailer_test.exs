defmodule Estimate.MailerTest do
  use ExUnit.Case, async: true

  alias Estimate.Mailer

  # Shapes as returned by Swoosh.Adapters.SMTP.deliver/2 (see the adapter and
  # deps/gen_smtp/src/gen_smtp_client.erl: smtp_session_error/0, failure/0,
  # validate_options_error/0).
  @host ~c"smtp.example.com"
  @fallback "unexpected error — see the server log"

  @cases [
    {{:retries_exceeded, {:network_failure, @host, {:error, :timeout}}},
     "the SMTP server did not respond in time"},
    {{:retries_exceeded, {:network_failure, @host, {:error, :econnrefused}}},
     "the SMTP server refused the connection (check host and port)"},
    {{:retries_exceeded, {:network_failure, @host, {:error, :nxdomain}}},
     "the SMTP host name could not be found"},
    {{:retries_exceeded, {:network_failure, @host, {:error, :ehostunreach}}},
     "could not connect to the SMTP server"},
    {{:send, {:network_failure, @host, {:error, :closed}}},
     "could not connect to the SMTP server"},
    {{:no_more_hosts, {:permanent_failure, @host, :auth_failed}},
     "the SMTP server rejected the username or password"},
    {:certificate_rejected, "The mail server's certificate could not be verified"},
    {:no_trust_store, "The system's certificate store could not be loaded"},
    {{:retries_exceeded, {:temporary_failure, @host, :tls_failed}},
     "the TLS handshake with the SMTP server failed"},
    {{:no_more_hosts, {:permanent_failure, @host, :ssl_not_started}},
     "the TLS handshake with the SMTP server failed"},
    {{:retries_exceeded, {:missing_requirement, @host, :tls}},
     "the SMTP server does not offer TLS, which is required"},
    {{:retries_exceeded, {:missing_requirement, @host, :auth}},
     "the SMTP server does not offer authentication, which is required"},
    {{:send, {:permanent_failure, @host, "550 5.1.1 user unknown <secret@x>\r\n"}},
     "the SMTP server rejected the message (code 550)"},
    {{:no_more_hosts, {:permanent_failure, @host, "garbage"}},
     "the SMTP server rejected the message"},
    {{:send, {:temporary_failure, @host, "451 try later\r\n"}},
     "the SMTP server temporarily refused the message, try again later"},
    {{:retries_exceeded, {:unexpected_response, @host, ["220 hello\r\n"]}},
     "the SMTP server sent an unexpected response"},
    {:no_relay, "no SMTP host is configured"},
    {:invalid_port, "the SMTP port is invalid"},
    {:no_credentials, "SMTP username and password are required"},
    {{:weird, %{a: 1}}, @fallback},
    {:something_else, @fallback},
    {"a string with 535 credentials", @fallback}
  ]

  for {{reason, text}, i} <- Enum.with_index(@cases) do
    test "describe_error/1 shape ##{i}" do
      assert Mailer.describe_error(unquote(Macro.escape(reason))) == unquote(text)
    end
  end

  test "describe_error/1 never leaks a raw term" do
    for {reason, _} <- @cases do
      out = Mailer.describe_error(reason)
      refute out =~ "{"
      refute out =~ "%"
      refute out =~ "#PID"
      refute out =~ "secret"
    end
  end
end
