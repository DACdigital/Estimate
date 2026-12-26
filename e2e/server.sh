#!/usr/bin/env bash
# Serves the application to the browser tests the way production runs it:
# MIX_ENV=prod, minified assets, and every database connection as estimate_app,
# so row-level security is in force.
#
# Env (optional):
#   E2E_DATABASE_URL  default ecto://postgres:postgres@localhost:5499/estimate_e2e
#   E2E_PORT          default 4010
# Only ever touches that database; it is created when missing and never cleaned
# (each test signs up its own organization).
set -euo pipefail

cd "$(dirname "$0")/.."

# Explicit prod runtime config; overrides anything inherited from the caller.
export MIX_ENV=prod
export DATABASE_URL="${E2E_DATABASE_URL:-ecto://postgres:postgres@localhost:5499/estimate_e2e}"
export SECRET_KEY_BASE="e2e-dummy-secret-key-base-not-a-secret-0123456789abcdefghijklmnopqrstuvwxyz"
export PHX_HOST="localhost"
export PORT="${E2E_PORT:-4010}"
# Every sign-up comes from the same address.
export RATE_LIMIT_LOGIN_IP=100000
unset SKIP_RLS_ROLE ENCRYPTION_KEY DATABASE_ROLE_PASSWORD

mix deps.get --only prod
npm ci --prefix assets --no-audit --no-fund
mix compile
# Not assets.deploy: its digested copies would litter priv/static.
mix do tailwind estimate --minify + esbuild estimate --minify

SKIP_RLS_ROLE=true mix do ecto.create + ecto.migrate

exec mix phx.server
