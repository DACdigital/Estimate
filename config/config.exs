# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :estimate,
  ecto_repos: [Estimate.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

# Configure the endpoint
config :estimate, EstimateWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: EstimateWeb.ErrorHTML, json: EstimateWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Estimate.PubSub,
  live_view: [signing_salt: "FrmGzAfj"]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :estimate, Estimate.Mailer, adapter: Swoosh.Adapters.Local

# Configure rate limits for auth-sensitive endpoints (see Estimate.RateLimit)
config :estimate, Estimate.RateLimit,
  login_email: 10,
  login_ip: 60,
  totp_attempt: 5,
  oauth_ip: 20

# Hourly janitor for expired OAuth codes/tokens (see Estimate.MCP.OAuth.Janitor)
config :estimate, Estimate.MCP.OAuth.Janitor, enabled: true

# Content Security Policy (see EstimateWeb.Plugs.ContentSecurityPolicy). Enforced by
# default; report_only: true switches to the report-only header for a soak.
config :estimate, EstimateWeb.Plugs.ContentSecurityPolicy, report_only: false

# How many x-forwarded-for hops to trust (see EstimateWeb.ClientIP moduledoc).
# Default assumes the documented deployment: a single k8s ingress hop.
config :estimate, EstimateWeb.ClientIP, trusted_proxy_hops: 1

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  estimate: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=. --define:process.env.NODE_ENV=\"production\"),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  estimate: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :mcp_user_id, :mcp_org_id, :org_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Redact secrets from Phoenix's debug-level "Parameters:" request log line.
# filter_parameters keeps everything except these keys (Phoenix default is
# just ["password"]) -- the OAuth token endpoint receives `code`,
# `code_verifier` and `refresh_token` as plain form params, which would
# otherwise be logged verbatim.
config :phoenix, :filter_parameters, [
  "password",
  "code",
  "code_verifier",
  "refresh_token",
  "token"
]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
