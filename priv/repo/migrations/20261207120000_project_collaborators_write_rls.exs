defmodule Estimate.Repo.Migrations.ProjectCollaboratorsWriteRls do
  use Ecto.Migration

  # project_collaborators has had RLS disabled since 20260211210417 (its old
  # policy joined `projects`, whose policy reads project_collaborators: infinite
  # recursion). Since then WHO may add, re-role or remove a collaborator was an
  # application rule only. This puts the write side back under the database:
  #
  # - SELECT stays open (USING true), as it is today. The `projects` and
  #   `estimations` policies, Organizations.live_access/3 and the MCP gates read
  #   collaborator rows, some of them before any org context exists; a filtering
  #   read policy here is what caused the recursion. Rows hold ids and a role
  #   only; project names stay behind the `projects` policy.
  # - INSERT / UPDATE / DELETE need a manager of the project in the CURRENT
  #   organization: an org owner/admin, or an owner collaborator of that project.
  #   The check is a SECURITY DEFINER function owned by the table owner, so it
  #   reads `projects` and `project_collaborators` past RLS and cannot recurse.
  # - INSERT also lets the creator of a brand-new project (no collaborators yet)
  #   add themselves as its owner: Portfolio.create_project/4.
  # - DELETE also lets a user delete their own rows: leaving an organization.
  #
  # Referential actions (deleting a project, a user, an organization) are run
  # by Postgres as the table owner and are not affected.
  #
  # SELECT ... FOR UPDATE / FOR SHARE also needs the UPDATE policy: rows of a
  # project the caller does not manage are skipped by those locks, which only
  # managers take (Portfolio.guard_last_owner/3, lock_owner_rows_*).

  def up do
    execute """
    CREATE OR REPLACE FUNCTION can_manage_project_collaborators(p_project_id uuid)
    RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path = public, pg_temp
    AS $$
      SELECT EXISTS (
        SELECT 1 FROM projects p
        WHERE p.id = p_project_id
          AND p.organization_id = current_org_id()
          AND (
            is_org_admin()
            OR EXISTS (
              SELECT 1 FROM project_collaborators pc
              WHERE pc.project_id = p.id
                AND pc.user_id = current_user_id()
                AND pc.role = 'owner'
            )
          )
      )
    $$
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
          WHERE p.id = p_project_id AND p.organization_id = current_org_id()
        )
        AND NOT EXISTS (
          SELECT 1 FROM project_collaborators pc WHERE pc.project_id = p_project_id
        )
    $$
    """

    execute "ALTER TABLE project_collaborators ENABLE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY collaborators_read ON project_collaborators FOR SELECT
      USING (true)
    """

    execute """
    CREATE POLICY collaborators_insert ON project_collaborators FOR INSERT
      WITH CHECK (
        can_manage_project_collaborators(project_id)
        OR can_claim_new_project(project_id, user_id, role)
      )
    """

    execute """
    CREATE POLICY collaborators_update ON project_collaborators FOR UPDATE
      USING (can_manage_project_collaborators(project_id))
      WITH CHECK (can_manage_project_collaborators(project_id))
    """

    execute """
    CREATE POLICY collaborators_delete ON project_collaborators FOR DELETE
      USING (
        can_manage_project_collaborators(project_id)
        OR user_id = current_user_id()
      )
    """
  end

  def down do
    execute "DROP POLICY IF EXISTS collaborators_delete ON project_collaborators"
    execute "DROP POLICY IF EXISTS collaborators_update ON project_collaborators"
    execute "DROP POLICY IF EXISTS collaborators_insert ON project_collaborators"
    execute "DROP POLICY IF EXISTS collaborators_read ON project_collaborators"
    execute "ALTER TABLE project_collaborators DISABLE ROW LEVEL SECURITY"
    execute "DROP FUNCTION IF EXISTS can_claim_new_project(uuid, uuid, text)"
    execute "DROP FUNCTION IF EXISTS can_manage_project_collaborators(uuid)"
  end
end
