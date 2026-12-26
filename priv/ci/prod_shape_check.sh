#!/usr/bin/env bash
# Prod-shape database check:
#   1. every migration runs as a plain NOSUPERUSER owner of the database
#   2. under MIX_ENV=prod with `SET ROLE estimate_app` on every connection,
#      row-level security isolates organizations.
# Superuser tests cannot see either failure class. Needs no psql: the
# superuser setup goes through Postgrex via `mix run`.
#
# Scope - what this proves:
#   - all migrations apply as a plain NOSUPERUSER database owner
#   - under the prod runtime (MIX_ENV=prod, SET ROLE estimate_app), RLS isolates
#     two organizations on `projects`, including by-id probes and the
#     no-org-context case.
#   - search_index follows project access: a plain member of an org who
#     collaborates on nothing reads no project/estimation rows (raw query, RLS
#     only), while the org owner reads the project row the app indexed.
#   - join_requests is admins-of-the-current-organization only: an org admin
#     lists and rejects a request; a plain member reads none and updates 0 rows;
#     another org's admin and a connection without org context read none; the
#     requester-side functions (create, find my pending request, resolve it on
#     invite acceptance) still work for a non-member without org context.
#   - project_collaborators writes need a manager: a plain member cannot insert
#     themselves as owner, an editor's raw UPDATE changes 0 rows and the app path
#     answers :unauthorized, another org's admin changes nothing; the owner's
#     app-path add/demote and a user deleting their own row still work. The
#     new-project claim: a plain member creating a project becomes its owner,
#     but cannot claim a project left without collaborators (its only owner
#     deleted their row); an org admin can still give it an owner.
# - a catalog guard: every table in schema public with an organization_id column
#   has row-level security enabled, except an explicit, reasoned allowlist
#   (memberships, invites) in prod_shape_check.exs.
# What it does NOT prove: isolation is probed on `projects`, `search_index` and
# `join_requests` only; for other tables the guard proves RLS is enabled, not
# that each policy is correct. test/estimate/rls_isolation_test.exs checks the
# policies of every table.
#
# Env (optional):
#   PRODSHAPE_ADMIN_URL  superuser URL, default ecto://postgres:postgres@localhost:5499/postgres
# Only ever touches database estimate_prodshape and role estimate_prodshape_owner.
set -euo pipefail

cd "$(dirname "$0")/../.."

export PRODSHAPE_ADMIN_URL="${PRODSHAPE_ADMIN_URL:-ecto://postgres:postgres@localhost:5499/postgres}"
# Dummy, throwaway credentials for a scratch role in a scratch database.
export PRODSHAPE_OWNER_PASSWORD="prodshape_owner_pw"

# Explicit prod runtime config; overrides anything inherited from the caller.
export MIX_ENV=prod
export DATABASE_URL="ecto://estimate_prodshape_owner:${PRODSHAPE_OWNER_PASSWORD}@localhost:5499/estimate_prodshape"
export SECRET_KEY_BASE="prodshape-dummy-secret-key-base-not-a-secret-0123456789abcdefghijklmnopqrstuvwxyz"
export PHX_HOST="localhost"
export POOL_SIZE="5"
unset PHX_SERVER SKIP_RLS_ROLE ENCRYPTION_KEY DATABASE_ROLE_PASSWORD

step() { printf '\n==> %s\n' "$*"; }

step "Compile (MIX_ENV=prod)"
mix deps.get --only prod
mix compile

step "Setup: scratch owner role + database (as superuser)"
mix run --no-start priv/ci/prod_shape_setup.exs

step "Migrate as plain owner (SKIP_RLS_ROLE=true, as the release does)"
SKIP_RLS_ROLE=true mix ecto.migrate

step "RLS check (connections SET ROLE estimate_app)"
mix run priv/ci/prod_shape_check.exs

printf '\nProd-shape check passed.\n'
