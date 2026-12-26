# Local setup

Exact steps to run EstiMate and its full test suite on a developer machine.
Verified on 2026-12-07 on a clean Linux box (Ubuntu, x86_64) against `main` @ `29ce3e3`.

## 1. Toolchain

| Tool | Version | Where it is pinned |
|---|---|---|
| Erlang/OTP | 29.1.1 | `.tool-versions`, `Dockerfile`, `.github/workflows/ci.yml` |
| Elixir | 1.20.4 (otp-29) | same three files — keep them in sync |
| PostgreSQL | 17 | `docker-compose.yml`, CI service, Helm chart |
| Node.js + npm | any recent (Dockerfile uses 22) | only for `npm install` of `sortablejs`; bundling is esbuild |

With [asdf](https://asdf-vm.com) or [mise](https://mise.jdx.dev): `asdf install` / `mise install` in the repo root.

Without a version manager (or without root), the precompiled builds the Hex team
publishes work out of the box:

```bash
mkdir -p ~/tools/otp ~/tools/elixir && cd ~/tools
curl -fLO https://builds.hex.pm/builds/otp/amd64/ubuntu-24.04/OTP-29.1.1.tar.gz
tar xzf OTP-29.1.1.tar.gz -C otp --strip-components=1 && (cd otp && ./Install -minimal "$PWD")
curl -fLO https://builds.hex.pm/builds/elixir/v1.20.4-otp-29.zip
(cd elixir && unzip -q ../v1.20.4-otp-29.zip)
export PATH=~/tools/elixir/bin:~/tools/otp/bin:$PATH
mix local.hex --force && mix local.rebar --force
```

A C compiler (`cc`) is needed once, to build the `argon2_elixir` NIF.

## 2. Database

`config/dev.exs` and `config/test.exs` both expect PostgreSQL on **`localhost:5499`**,
user `postgres` / password `postgres`.

```bash
docker compose up -d     # postgres:17, bound to 127.0.0.1:5499 only
```

No Docker? Any PostgreSQL 17 listening on 5499 with that superuser works, e.g. a
user-level cluster:

```bash
printf postgres > /tmp/pwfile
initdb -D ~/pgdata -U postgres --pwfile=/tmp/pwfile -A scram-sha-256
pg_ctl -D ~/pgdata -o "-p 5499 -c listen_addresses=127.0.0.1" -l ~/pg.log start
```

The migrations create a cluster-wide role `estimate_app`. Every app connection
(outside tests and migrations) runs `SET ROLE estimate_app`, so row-level security
applies in dev exactly as in production. See [architecture](architecture.md#multi-tenancy-and-rls).

## 3. Run the app

```bash
npm install --prefix assets   # sortablejs
mix setup                     # deps.get, DB create + migrate + seeds, tailwind/esbuild download + build
mix phx.server                # or: iex -S mix phx.server
```

| URL | What |
|---|---|
| http://localhost:4000 | app (redirects to `/users/log_in`) |
| http://localhost:4000/users/register | create the first user and organization |
| http://localhost:4000/dev/mailbox | outgoing mail in dev (sign-up/invite emails) |
| http://localhost:4000/dev/dashboard | Phoenix LiveDashboard |
| http://localhost:4000/health, `/healthz`, `/readyz` | health endpoints |

Optional: Google sign-in. Put `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` in a
git-ignored `.env` in the repo root (Dotenvy loads it in dev/test only). The redirect URI
to register in Google Cloud is `http://localhost:4000/auth/google/callback`.

## 4. Tests and checks (same as CI)

```bash
mix test --cover                  # full suite + coverage gate (fails below 97%)
mix format --check-formatted
mix compile --warnings-as-errors
mix lint                          # credo --strict, sobelow, deps.audit, hex.audit
MIX_ENV=prod bash priv/ci/prod_shape_check.sh   # migrations as plain owner + RLS isolation
(cd e2e && npm ci && npx playwright install chromium && npx playwright test)   # browser tests
mix test --only bench             # 2 performance benchmarks, excluded by default
mix precommit                     # the pre-push bundle from AGENTS.md
```

`mix test` creates and migrates `estimate_test` itself. Results on 2026-12-07:
2,488 passed, 0 failures, 2 excluded (`:bench`), ~60 s on 4 cores; coverage 98.24%.
Details in [handover status](handover/2026-12-takeover-status.md).

The browser tests need Node 20 or newer. They start the production build on port 4010 with
its own database, `estimate_e2e` (see `e2e/server.sh`); a server already listening there is
reused, so stop it after changing the code. `npx playwright test --ui` shows each step.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `mix setup` fails with `permission denied to create database` or `permission denied for schema public` | Happened when `mix setup` was re-run (or run after `mix test`) once the `estimate_app` role existed: `SET ROLE` was not skipped for the `setup` alias. Fixed on `main`; on older checkouts run `SKIP_RLS_ROLE=true mix setup` or `mix ecto.setup`. |
| Dev log repeats `Could not create schema migrations table` on page loads | Known noise: the dev-only pending-migrations check runs under `estimate_app`, which cannot create tables. The app works; tracked in the backlog. |
| `inotify-tools is needed to run file_system` | Live reload is off. Install `inotify-tools` (Linux) to get it; not needed for anything else. |
| `mix lint` fails on `deps.audit` | A new advisory was published for a dependency. `mix deps.update <pkg>` and re-run. |
| Connection refused on 5499 | Postgres is not up or listens on 5432; the port is hard-coded in `config/dev.exs` and `config/test.exs`. |
