defmodule Estimate.Repo.Migrations.JoinRequestsRls do
  use Ecto.Migration

  # join_requests was the last organization-scoped table without row-level
  # security. Pending requests (requester name and e-mail) are visible to the
  # organization's admins and owners only (owner's decision, audit batch 6);
  # until now every member saw them on Settings -> Members.
  #
  # One policy for every command: organization context AND live admin role
  # (is_org_admin() reads memberships, which has no RLS). The requester is not a
  # member, so requester-side statements (create my request, find my pending
  # request, resolve it when I accept an invite) run as the table owner via
  # Repo.without_rls/1 with user id and organization id fixed in the statement.
  #
  # Deploy: pods of the previous release have no context wrappers around
  # join-request statements and see/write nothing once this has run — Recreate
  # rollout.

  @admin_of_current_org "organization_id = current_org_id() AND is_org_admin()"

  def up do
    execute "ALTER TABLE join_requests ENABLE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY join_requests_admin ON join_requests FOR ALL
      USING (#{@admin_of_current_org})
      WITH CHECK (#{@admin_of_current_org})
    """
  end

  def down do
    execute "DROP POLICY IF EXISTS join_requests_admin ON join_requests"
    execute "ALTER TABLE join_requests DISABLE ROW LEVEL SECURITY"
  end
end
