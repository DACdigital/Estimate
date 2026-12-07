defmodule Estimate.Repo.Migrations.NarrowNewProjectClaim do
  use Ecto.Migration

  # 20261207120000 let anyone in the current organization add themselves as
  # owner of a project that has no collaborators (`can_claim_new_project`), so
  # that Portfolio.create_project/4 can insert the creator's owner row. It did
  # not check that the caller created the project. A project can lose all its
  # collaborators (the only owner deletes their own row, which RLS allows; the
  # last-owner guard is application code; a user is deleted and their rows
  # cascade), and then any member of the organization could claim it.
  #
  # The claim now only works in the transaction that inserted the project:
  #
  # - `projects.created_xact` holds the top-level transaction id (xid8) of the
  #   INSERT. A BEFORE INSERT OR UPDATE trigger sets it and keeps it, so no
  #   statement can write it: not the app role, not a forged UPDATE.
  # - `can_claim_new_project` requires `created_xact = pg_current_xact_id()`.
  #   xid8 is 64-bit and never wraps, so an old project can never match a later
  #   transaction. Existing rows get NULL and cannot be claimed.
  #
  # Why not `projects.xmin`: a row inserted inside a savepoint carries the
  # subtransaction's xid as xmin, while pg_current_xact_id() returns the
  # top-level one, so the check would fail whenever create_project/4 runs inside
  # a savepoint (every Repo.transaction/1 in the test sandbox, or any nested
  # caller). `xmin` also changes on every UPDATE of the row.
  #
  # Orphaned projects stay manageable by org owners/admins
  # (`can_manage_project_collaborators`), who can add an owner. The last owner
  # is still not guarded in the database: a deferred check would make deleting a
  # user who solely owns a project fail, where today it orphans the project; with
  # the claim narrowed an orphan is no longer up for grabs, so that trade is not
  # needed for this fix.

  def up do
    execute "ALTER TABLE projects ADD COLUMN created_xact xid8"

    execute """
    CREATE OR REPLACE FUNCTION projects_stamp_created_xact()
    RETURNS trigger
    LANGUAGE plpgsql
    SET search_path = public, pg_temp
    AS $$
    BEGIN
      IF TG_OP = 'INSERT' THEN
        NEW.created_xact := pg_current_xact_id();
      ELSE
        NEW.created_xact := OLD.created_xact;
      END IF;
      RETURN NEW;
    END
    $$
    """

    execute """
    CREATE TRIGGER projects_stamp_created_xact
      BEFORE INSERT OR UPDATE ON projects
      FOR EACH ROW EXECUTE FUNCTION projects_stamp_created_xact()
    """

    execute """
    CREATE OR REPLACE FUNCTION can_claim_new_project(p_project_id uuid, p_user_id uuid, p_role text)
    RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path = public, pg_temp
    AS $$
      SELECT p_user_id = current_user_id()
        AND p_role = 'owner'
        AND EXISTS (
          SELECT 1 FROM projects p
          WHERE p.id = p_project_id
            AND p.organization_id = current_org_id()
            AND p.created_xact = pg_current_xact_id()
        )
        AND NOT EXISTS (
          SELECT 1 FROM project_collaborators pc WHERE pc.project_id = p_project_id
        )
    $$
    """
  end

  def down do
    execute """
    CREATE OR REPLACE FUNCTION can_claim_new_project(p_project_id uuid, p_user_id uuid, p_role text)
    RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path = public, pg_temp
    AS $$
      SELECT p_user_id = current_user_id()
        AND p_role = 'owner'
        AND EXISTS (
          SELECT 1 FROM projects p
          WHERE p.id = p_project_id AND p.organization_id = current_org_id()
        )
        AND NOT EXISTS (
          SELECT 1 FROM project_collaborators pc WHERE pc.project_id = p_project_id
        )
    $$
    """

    execute "DROP TRIGGER IF EXISTS projects_stamp_created_xact ON projects"
    execute "DROP FUNCTION IF EXISTS projects_stamp_created_xact()"
    execute "ALTER TABLE projects DROP COLUMN IF EXISTS created_xact"
  end
end
