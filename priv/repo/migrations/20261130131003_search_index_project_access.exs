defmodule Estimate.Repo.Migrations.SearchIndexProjectAccess do
  use Ecto.Migration

  # search_index rows of projects and estimations were readable by every member
  # of the organization (single org-only policy), so the global search and the
  # MCP `search` tool disclosed project/estimation names, ids and — through
  # keyword matching — epic/task names to members who are neither org admins nor
  # collaborators on the project. Rows now carry their project_id; every policy
  # (read and write) mirrors `project_access` on projects.
  #
  # project_id is a foreign key ON DELETE CASCADE: deleting a project (directly,
  # or through its customer) removes its and its estimations' index rows as a
  # referential action, which is not subject to RLS. An application-level DELETE
  # after the project is gone would match nothing: the deleter's collaborator row
  # cascades away with the project, so the row is no longer visible to them.
  #
  # The index is a rebuildable cache (mix search.reindex): rows that cannot be
  # scoped or whose project no longer exists are deleted, never block the deploy.
  # In production (a release has no Mix) rebuild afterwards with:
  #   bin/estimate rpc "Estimate.Search.reindex_all()"

  @doc false
  def backfill_sql do
    """
    UPDATE search_index
    SET project_id = (path_ids->>'project_id')::uuid
    WHERE searchable_type IN ('project', 'estimation')
      AND project_id IS NULL
      AND path_ids ? 'project_id'
    """
  end

  @doc false
  def delete_unscoped_sql do
    """
    DO $$
    DECLARE deleted bigint;
    BEGIN
      DELETE FROM search_index
      WHERE searchable_type <> 'customer' AND project_id IS NULL;
      GET DIAGNOSTICS deleted = ROW_COUNT;
      RAISE NOTICE 'search_index: deleted % project/estimation row(s) without a project id', deleted;
    END
    $$
    """
  end

  @doc false
  def delete_orphans_sql do
    """
    DO $$
    DECLARE deleted bigint;
    BEGIN
      DELETE FROM search_index s
      WHERE s.project_id IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM projects p WHERE p.id = s.project_id);
      GET DIAGNOSTICS deleted = ROW_COUNT;
      RAISE NOTICE 'search_index: deleted % row(s) of projects that no longer exist', deleted;
    END
    $$
    """
  end

  # organization AND (customer row OR org admin OR collaborator on the row's
  # project) — the expression of project_access (20260212054718).
  @visible """
  organization_id = current_org_id()
  AND (
    project_id IS NULL
    OR is_org_admin()
    OR EXISTS (
      SELECT 1 FROM project_collaborators pc
      WHERE pc.project_id = search_index.project_id AND pc.user_id = current_user_id()
    )
  )
  """

  def up do
    alter table(:search_index) do
      add :project_id, :uuid
    end

    execute backfill_sql()
    execute delete_unscoped_sql()
    execute delete_orphans_sql()

    execute """
    ALTER TABLE search_index
      ADD CONSTRAINT search_index_project_id_fkey
      FOREIGN KEY (project_id) REFERENCES projects (id) ON DELETE CASCADE
    """

    create index(:search_index, [:project_id])

    create constraint(:search_index, :search_index_project_scoped,
             check: "searchable_type = 'customer' OR project_id IS NOT NULL"
           )

    execute "DROP POLICY IF EXISTS org_isolation ON search_index"

    execute "CREATE POLICY search_index_select ON search_index FOR SELECT USING (#{@visible})"

    execute "CREATE POLICY search_index_insert ON search_index FOR INSERT WITH CHECK (#{@visible})"

    execute """
    CREATE POLICY search_index_update ON search_index FOR UPDATE
      USING (#{@visible})
      WITH CHECK (#{@visible})
    """

    execute "CREATE POLICY search_index_delete ON search_index FOR DELETE USING (#{@visible})"
  end

  def down do
    execute "DROP POLICY IF EXISTS search_index_delete ON search_index"
    execute "DROP POLICY IF EXISTS search_index_update ON search_index"
    execute "DROP POLICY IF EXISTS search_index_insert ON search_index"
    execute "DROP POLICY IF EXISTS search_index_select ON search_index"

    execute """
    CREATE POLICY org_isolation ON search_index FOR ALL
      USING (organization_id = current_org_id())
      WITH CHECK (organization_id = current_org_id())
    """

    drop constraint(:search_index, :search_index_project_scoped)
    drop index(:search_index, [:project_id])
    execute "ALTER TABLE search_index DROP CONSTRAINT search_index_project_id_fkey"

    alter table(:search_index) do
      remove :project_id
    end
  end
end
