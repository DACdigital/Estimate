# Superuser-side setup for the prod-shape check (see prod_shape_check.sh).
#
# Mirrors how a DBA provisions production: a login role that OWNS the database
# but is NOSUPERUSER NOCREATEDB NOCREATEROLE, plus a pre-created `estimate_app`
# role (a plain owner cannot create roles) that the owner may SET ROLE to.
#
# Only ever touches database `estimate_prodshape` and role
# `estimate_prodshape_owner`; `estimate_app` is created if missing, never
# dropped or altered. Run with `mix run --no-start`; no psql needed.

admin_url = System.fetch_env!("PRODSHAPE_ADMIN_URL")
owner_password = System.fetch_env!("PRODSHAPE_OWNER_PASSWORD")
app_password = System.get_env("DATABASE_ROLE_PASSWORD", "estimate_app_dev")

{:ok, _} = Application.ensure_all_started(:postgrex)

{:ok, conn} = Postgrex.start_link(Ecto.Repo.Supervisor.parse_url(admin_url))

run = fn sql -> Postgrex.query!(conn, sql, []) end

%{rows: [[is_super]]} =
  Postgrex.query!(conn, "SELECT rolsuper FROM pg_roles WHERE rolname = session_user", [])

unless is_super do
  IO.puts(:stderr, "prod-shape setup: PRODSHAPE_ADMIN_URL must be a superuser connection")
  System.halt(1)
end

# Passwords are escaped as SQL literals; role/database names are constants.
lit = fn s -> "'" <> String.replace(s, "'", "''") <> "'" end

run.("DROP DATABASE IF EXISTS estimate_prodshape WITH (FORCE)")
run.("DROP ROLE IF EXISTS estimate_prodshape_owner")

run.("""
DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'estimate_app') THEN
    CREATE ROLE estimate_app WITH LOGIN PASSWORD #{lit.(app_password)} NOSUPERUSER NOCREATEDB NOCREATEROLE;
  END IF;
END
$$
""")

run.("""
CREATE ROLE estimate_prodshape_owner WITH LOGIN PASSWORD #{lit.(owner_password)}
  NOSUPERUSER NOCREATEDB NOCREATEROLE
""")

# What a DBA does on PG16+: membership with SET so `SET ROLE estimate_app` works.
run.("GRANT estimate_app TO estimate_prodshape_owner WITH SET TRUE, INHERIT TRUE")
run.("CREATE DATABASE estimate_prodshape OWNER estimate_prodshape_owner")

IO.puts("prod-shape setup: database estimate_prodshape and role estimate_prodshape_owner ready")
