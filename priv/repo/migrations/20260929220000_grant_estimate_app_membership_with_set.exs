defmodule Estimate.Repo.Migrations.GrantEstimateAppMembershipWithSet do
  use Ecto.Migration

  # ============================================================================
  # Ensure the migrating role can `SET ROLE estimate_app` at runtime.
  #
  # `EnforceRlsWithAppRole` (20260211080345) creates the estimate_app role but
  # does not explicitly grant it to the migrating user. Two scenarios diverge:
  #
  #   * Superuser migrator (docker-compose, chart's bundled Postgres) — SET
  #     ROLE always works, superusers bypass the membership check.
  #
  #   * Non-superuser CREATEROLE migrator (CloudNativePG app user, managed
  #     Postgres with a locked-down bootstrap user, etc.) — PG16+ auto-grants
  #     membership on CREATE ROLE, but WITHOUT the SET option by default. The
  #     first `SET ROLE estimate_app` in `Estimate.Repo.after_connect` then
  #     fails with `permission denied to set role "estimate_app"` and every
  #     org-context page returns 500.
  #
  # Fix: idempotently grant with SET TRUE + INHERIT TRUE to the current user.
  # No-op for superusers, unblocks non-superuser migrators.
  #
  # The grant is attempted ONLY when the migrating role cannot already
  # `SET ROLE estimate_app`. A plain DB owner whose membership was granted by a
  # DBA (SET allowed, no ADMIN OPTION) cannot re-grant the role to itself —
  # PG answers `permission denied to grant role` — and has nothing to fix.
  # PG < 16 has no `WITH SET` syntax and membership alone allows SET ROLE.
  # ============================================================================

  def up do
    execute """
    DO $$
    BEGIN
      IF current_setting('server_version_num')::int < 160000 THEN
        RETURN;
      END IF;

      IF pg_has_role(current_user, 'estimate_app', 'SET') THEN
        RETURN;
      END IF;

      EXECUTE format(
        'GRANT estimate_app TO %I WITH SET TRUE, INHERIT TRUE',
        current_user
      );
    END
    $$
    """
  end

  def down do
    # No-op: revoking SET on a live deployment would immediately break every
    # RLS-enforced query. If you're rolling back the estimate_app role itself,
    # the earlier migration's DROP ROLE cascade will strip the membership.
    :ok
  end
end
