defmodule Estimate.FailingWritesTest do
  # async: false — these tests create triggers (DDL). CREATE TRIGGER takes a
  # ShareRowExclusiveLock on the table and CREATE FUNCTION a global name, so
  # running them next to other tests that write to the same tables deadlocks.
  # The sandbox rolls the DDL back with the test transaction.
  #
  # They simulate losing a race: the database refuses a write the code had every
  # reason to expect to succeed (a unique-violation naming the schema's
  # constraint is mapped by Ecto to a changeset error; a trigger returning NULL
  # makes a guarded UPDATE match zero rows).
  use Estimate.DataCase, async: false

  import Estimate.AccountsFixtures

  alias Estimate.Accounts
  alias Estimate.Accounts.Organization
  alias Estimate.Organizations

  defp fail_inserts_on(table, constraint) do
    Repo.query!(
      "CREATE FUNCTION fail_ins_fn() RETURNS trigger AS $$ BEGIN RAISE unique_violation USING CONSTRAINT = '#{constraint}'; END $$ LANGUAGE plpgsql",
      []
    )

    Repo.query!(
      "CREATE TRIGGER fail_ins_trg BEFORE INSERT ON #{table} FOR EACH ROW EXECUTE FUNCTION fail_ins_fn()",
      []
    )
  end

  # Swallows only the UPDATEs of rows matching `when_sql` (OLD row), so other
  # updates in the same transaction really succeed.
  defp skip_updates_on(table, when_sql) do
    Repo.query!(
      "CREATE FUNCTION skip_upd_fn() RETURNS trigger AS $$ BEGIN RETURN NULL; END $$ LANGUAGE plpgsql",
      []
    )

    Repo.query!(
      "CREATE TRIGGER skip_upd_trg BEFORE UPDATE ON #{table} FOR EACH ROW WHEN (#{when_sql}) EXECUTE FUNCTION skip_upd_fn()",
      []
    )
  end

  @membership_unique "memberships_user_id_organization_id_index"

  describe "organization seeding failures roll everything back" do
    test "register_user_with_organization/2 reports the failing currency step and persists nothing" do
      fail_inserts_on("currencies", "currencies_organization_id_code_index")
      attrs = valid_user_attributes()

      assert {:error, :currencies, %Ecto.Changeset{}} =
               Accounts.register_user_with_organization(attrs, %{name: "Seed Fail Org"})

      refute Accounts.get_user_by_email(attrs.email)
      refute Repo.get_by(Organization, name: "Seed Fail Org")
    end

    test "register_user_with_organization/2 reports a role-template seeding failure" do
      fail_inserts_on("role_templates", "role_templates_organization_id_abbreviation_index")
      attrs = valid_user_attributes()

      assert {:error, :role_templates, %Ecto.Changeset{}} =
               Accounts.register_user_with_organization(attrs, %{name: "Seed Fail Org 2"})

      refute Accounts.get_user_by_email(attrs.email)
      refute Repo.get_by(Organization, name: "Seed Fail Org 2")
    end

    test "create_organization_with_owner/2 returns the changeset and leaves no organization" do
      user = user_fixture()
      fail_inserts_on("currencies", "currencies_organization_id_code_index")

      assert {:error, %Ecto.Changeset{}} =
               Accounts.create_organization_with_owner(%{name: "Seed Fail Org 3"}, user.id)

      refute Repo.get_by(Organization, name: "Seed Fail Org 3")
    end

    test "seed_default_role_templates/1 surfaces a failing rate insert" do
      %{organization: org} = user_with_organization_fixture()
      Repo.delete_all(from(rt in Accounts.RoleTemplate, where: rt.organization_id == ^org.id))

      fail_inserts_on(
        "role_template_rates",
        "role_template_rates_role_template_id_currency_id_index"
      )

      assert {:error, %Ecto.Changeset{}} = Accounts.seed_default_role_templates(org.id)
    end
  end

  describe "invites and join requests when the membership insert loses a race" do
    setup do
      %{user: inviter, organization: org} = user_with_organization_fixture()
      %{inviter: inviter, org: org}
    end

    test "register_user_and_accept_invite/2 returns the changeset and rolls the user back", %{
      inviter: inviter,
      org: org
    } do
      invite = invite_fixture(org, inviter, %{email: "late@example.com"})
      fail_inserts_on("memberships", @membership_unique)
      attrs = %{email: "late@example.com", name: "Late", password: "a_valid_password!"}

      assert {:error, %Ecto.Changeset{}} =
               Accounts.register_user_and_accept_invite(attrs, Repo.reload!(invite))

      refute Accounts.get_user_by_email("late@example.com")
      assert Repo.reload!(invite).accepted_at == nil
    end

    test "accept_invite/2 returns the changeset and leaves the invite unaccepted", %{
      inviter: inviter,
      org: org
    } do
      user = user_fixture()
      invite = invite_fixture(org, inviter, %{email: user.email})
      fail_inserts_on("memberships", @membership_unique)

      assert {:error, %Ecto.Changeset{}} = Organizations.accept_invite(invite, user)
      assert Repo.reload!(invite).accepted_at == nil
    end

    test "approve_join_request/2 returns the changeset and leaves the request pending", %{
      inviter: inviter,
      org: org
    } do
      user = user_fixture()
      {:ok, request} = Organizations.create_join_request(user.id, org.id)
      fail_inserts_on("memberships", @membership_unique)

      assert {:error, %Ecto.Changeset{}} = Organizations.approve_join_request(request, inviter.id)
      assert Repo.reload!(request).status == "pending"
    end
  end

  describe "transfer_ownership/3 when a guarded write is lost" do
    test "the whole transfer is rolled back and reported as :not_a_member" do
      %{user: owner, organization: org} = user_with_organization_fixture()
      target = user_fixture()
      membership_fixture(target, org, "admin")
      # Only the previous owner's update is lost; the target's promotion to
      # owner (first write) really succeeds inside the transaction.
      skip_updates_on("memberships", "OLD.role = 'owner'")

      assert {:error, :not_a_member} =
               Organizations.transfer_ownership(org.id, owner.id, target.id)

      assert Organizations.get_user_membership(owner.id, org.id).role == "owner"
      assert Organizations.get_user_membership(target.id, org.id).role == "admin"
    end
  end
end
