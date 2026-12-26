# Architecture

Entry point for maintainers. The README has the long-form tour (data model diagram,
RLS policies, estimation math, configuration table); this file is the map, and links
there instead of repeating it. State as of `main` @ `29ce3e3` (2026-12-02).

## At a glance

- **One Phoenix 1.8 app** (LiveView 1.1, Bandit), **one PostgreSQL 17**. No queue, no
  cache server, no SPA. Real-time collaboration is Phoenix PubSub + LiveView.
- **Multi-tenant**: organizations are tenants, isolated by Postgres row-level security
  (RLS) on top of app-level scoping.
- **Size**: 208 source files in `lib/`, 234 test files, 64 migrations, 26 tables.
- **Repos**: GitHub `DACdigital/Estimate` (`main`, primary, public, MIT) and GitLab
  `dacdigital/tools/estimate` (`master`, internal). No mirror: every change lands on GitHub
  `main` first (protected, `test` check required) and reaches GitLab `master` only via
  `scripts/sync-gitlab.sh`: green GitHub CI on that commit, fast-forward only, identical
  history (README → "GitHub → GitLab sync").

## Supervision tree (`Estimate.Application`)

`EstimateWeb.Telemetry` → `Estimate.Repo` → `DNSCluster` (only with
`DNS_CLUSTER_QUERY`) → `Phoenix.PubSub` → `Task.Supervisor` (async search indexing) →
`Estimate.RateLimit` (Hammer, ETS) → `Estimate.MCP.OAuth.Janitor` (sweeps expired OAuth
codes/tokens/clients) → `EstimateWeb.Endpoint` → `EstimateWeb.MCPServer` (Anubis MCP,
streamable HTTP).

## Layers

```
Browser ──WebSocket──> LiveViews (thin event routers + per-feature handler modules)
MCP clients ──HTTP──> /mcp (Anubis) ──> EstimateWeb.MCP.Tools.*
                         │
                         ▼
             Domain contexts (lib/estimate/*.ex)  ──PubSub──> other LiveViews
                         │
                         ▼
             Estimate.Repo (SET ROLE estimate_app + app.current_org_id/user_id)
                         │
                         ▼
             PostgreSQL 17 with RLS policies, triggers, tsvector/trigram search
```

### Domain contexts (`lib/estimate/`)

| Context | Responsibility |
|---|---|
| `Accounts` | Users, password auth (Argon2), session tokens, TOTP 2FA + backup codes, organizations, memberships, invites, join requests, org defaults seeding |
| `Organizations` | Org settings: currencies + FX, AI (OpenRouter key/model/prompt), SMTP relay, 2FA policy |
| `CRM` | Customers, deletion-impact reporting |
| `Portfolio` | Projects, collaborators (`owner`/`editor`/`viewer`), project roles synced to estimations |
| `EstimationEngine` | Estimations, epics, tasks, per-role hours, `Decimal` calculator, copy, soft delete, JSON import |
| `Templates` | Reusable estimation blueprints |
| `Search` | Cross-entity `search_index` (tsvector + trigram), maintained by triggers, reindexed async; `mix search.reindex` |
| `ExchangeRates` | FX provider behaviour, default Frankfurter over `Req` |
| `AI` | `OpenRouter` client for "AI enhance" |
| `MCP` | API keys, OAuth 2.1 server for MCP clients (dynamic client registration, codes, tokens, scopes) |
| `Encryption` | AES-256-GCM for org secrets with a versioned key ring; `mix estimate.rotate_encryption` |
| `RateLimit`, `AccessEvents`, `HTTP`, `SafeDecimal` | Cross-cutting helpers |

Rule of the house (see `AGENTS.md`): side effects (PubSub broadcasts, reindexing) happen
inside contexts, so every caller gets them.

### Web layer (`lib/estimate_web/`)

- **Router scopes**: health + OAuth metadata/token endpoints (`:api`); `/oauth/authorize`
  (logged-in consent); `/mcp` (bearer API keys / OAuth tokens, no session);
  public auth pages (`/users/log_in`, `/users/register`, reset password, invites, join
  requests); logged-in user pages; `/org/:org_id/...` (everything tenant-scoped, one
  `live_session :org_scoped`); `/dev/*` in dev only.
- **LiveViews are event routers**: each `handle_event` delegates to a handler module
  (`ProjectLive.Show.{Details, Collaborators, Estimations, ...}`), authorization lives in
  dedicated modules (`Show.Authz`, `AuthHelpers`, `OrgAuth`, `LiveAccess`).
  `SafeEvents` guards event payloads.
- **Plugs**: CSP (`CSP_REPORT_ONLY`), client IP behind proxies (`TRUSTED_PROXY_HOPS`).

## Authentication

| Path | How |
|---|---|
| Email + password | `phx.gen.auth`-style, Argon2, session tokens in `users_tokens` |
| TOTP 2FA | `nimble_totp`, backup codes, org-level enforcement |
| Google | `GoogleAuthController` + Assent. Enabled when `GOOGLE_CLIENT_ID`/`SECRET` are set. Requires `email_verified`; `Accounts.find_or_create_oauth_user/1` signs into the existing account with the same email or creates one. Who may use it is decided by the Google Cloud OAuth client (an "Internal" client blocks accounts outside the Workspace before the app is reached, see GitHub issue #4). |
| MCP | Per-user API keys (`mcp_api_keys`) or OAuth 2.1 with dynamic client registration (`oauth_clients`, `oauth_codes`, `oauth_tokens`) |

## Multi-tenancy and RLS

- Every connection outside tests and migrations runs `SET ROLE estimate_app` (a
  non-superuser role created by the first migration) in `Repo.after_connect/1`.
  `Repo.init/2` skips that for `mix setup`/`ecto.*` tasks, for `SKIP_RLS_ROLE=true` (the
  release migration wrapper) and in the test env (tests opt in via
  `DataCase.setup_rls/1`).
- Contexts wrap queries in `Repo.with_org_context/…`, which sets
  `app.current_org_id` / `app.current_user_id`; policies read them. `prepare_query/3`
  adds `organization_id` filters as a second line of defence.
- `priv/ci/prod_shape_check.sh` proves migrations run as a plain owner and RLS isolates
  orgs under `MIX_ENV=prod`; it runs in CI.

Long version: README, "Multi-tenancy: RLS all the way down".

## Data model

26 tables, UUID keys, `:utc_datetime` timestamps. Core chain:
`organizations → customers → projects → estimations → epics → tasks → task_estimates`,
with `estimation_roles` (rate + overheads) as the columns of the estimation grid.
Supporting: `users`, `users_tokens`, `memberships`, `invites`, `join_requests`,
`project_collaborators`, `project_roles`, `role_templates`, `role_template_rates`,
`currencies`, `estimation_templates` (+ `_epics`, `_tasks`), `search_index`,
`mcp_api_keys`, `oauth_clients`, `oauth_codes`, `oauth_tokens`.
ER diagram and invariants: README, "Data model".

## External integrations

| Service | Use | Config |
|---|---|---|
| Google OAuth | Sign-in | env `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` |
| OpenRouter | AI enhance of estimations | per org, encrypted in DB |
| Frankfurter | FX rates | none (public API) |
| SMTP | Invites, password reset | per org, encrypted in DB; Swoosh |
| MCP clients | Read/write estimations from AI tools | `/mcp`, API keys or OAuth |

## Build and deployment

- **Image**: multi-stage `Dockerfile` (hexpm/elixir 1.20.4 / OTP 29.1.1 / Debian
  bookworm) builds a Mix release; `GIT_SHA` build arg is shown in the UI
  (`Estimate.BuildInfo`). The release scripts are generated at build time
  (`mix phx.gen.release`); the image's `CMD` is `bin/migrate_and_server`, written by the
  Dockerfile, which runs `SKIP_RLS_ROLE=true bin/migrate` and then `bin/server`.
- **GitHub Actions** (`.github/workflows/`):
  - `ci.yml` (pull requests, weekly on Mondays 05:17 UTC, manual, and called by `docker.yml`): deps, unused-lock check,
    format, `compile --warnings-as-errors`, `mix lint` (credo, sobelow, deps.audit,
    hex.audit), `mix test --cover` (fails below 97%), prod-shape RLS check,
    browser tests (`e2e/`).
  - `docker.yml` (every push and tag): runs `ci.yml`, then builds and pushes
    `docker.io/dacinfomotion/estimate` (`latest` from `main`, branch and tag names
    otherwise); on tags, also lints and publishes the Helm chart to Docker Hub OCI.
- **GitLab CI** (`.gitlab-ci.yml`): company Docker build template (internal image), plus
  a **manual** `trigger_job` that starts the `dacdigital/tools/deployment/estimate-deployment`
  pipeline. That manual trigger is the production deploy path; GitLab CI does not run
  the tests.
- **Self-host**: `deploy/docker/` (Compose stack + Makefile + README) and
  `deploy/helm/estimate/` (chart on top of `helm-framework` 1.5.0, optional bundled
  Postgres or external DB).
- Production SaaS: `estimate.dac.systems`.

## Where to read next

- `README.md`: feature tour, configuration variables, RLS, deployment details, roadmap.
- `AGENTS.md`: standing engineering rules (also for AI pair-programmers).
- `docs/superpowers/specs` and `plans`: dated design decisions and executed plans.
- `docs/local-setup.md`: running it locally.
- `docs/handover/2026-12-takeover-status.md`: test, coverage, CI and branch status at
  takeover.
