defmodule Estimate.EncryptionRotationTest do
  use Estimate.DataCase, async: false

  import ExUnit.CaptureLog
  import Estimate.AccountsFixtures
  alias Estimate.Accounts.Totp
  alias Estimate.Accounts.User
  alias Estimate.{Encryption, Organizations, Repo}
  alias Estimate.Encryption.Rotation

  @v2 Base.encode64(:crypto.strong_rand_bytes(32))

  setup do
    prev = Application.get_env(:estimate, Estimate.Encryption, [])
    Application.put_env(:estimate, Estimate.Encryption, key: nil)
    Encryption.load_keys()

    on_exit(fn ->
      Application.put_env(:estimate, Estimate.Encryption, prev)
      Encryption.load_keys()
    end)

    :ok
  end

  test "rotates every v1 row to the current key and is idempotent" do
    %{user: user, secret: secret} = user_with_totp_fixture()
    %{organization: org} = user_with_organization_fixture()

    {:ok, org} =
      Organizations.update_smtp_settings(org, %{
        "smtp_host" => "smtp.example.com",
        "smtp_from_email" => "a@b.co",
        "smtp_password" => "pw-secret"
      })

    Application.put_env(:estimate, Estimate.Encryption, key: @v2)
    Encryption.load_keys()

    assert %{users: 1, users_failed: 0, organizations: 1, organizations_failed: 0} =
             Rotation.run()

    assert Estimate.Accounts.get_user!(user.id).totp_key_version == 2
    assert Repo.reload!(org).smtp_key_version == 2

    assert {:ok, ^secret} =
             Totp.get_decrypted_secret(Estimate.Accounts.get_user!(user.id))

    assert Organizations.get_decrypted_smtp_password(Repo.reload!(org)) == "pw-secret"

    assert %{users: 0, users_failed: 0, organizations: 0, organizations_failed: 0} =
             Rotation.run()
  end

  test "a row with a truncated ciphertext or empty nonce is failed; the next row is still rotated" do
    %{user: good_user} = user_with_totp_fixture()
    %{user: short_user} = user_with_totp_fixture()
    %{user: no_nonce_user} = user_with_totp_fixture()

    {1, _} =
      Repo.update_all(from(u in User, where: u.id == ^short_user.id),
        set: [encrypted_totp_secret: <<1, 2, 3>>]
      )

    {1, _} =
      Repo.update_all(from(u in User, where: u.id == ^no_nonce_user.id),
        set: [totp_secret_nonce: <<>>]
      )

    Application.put_env(:estimate, Estimate.Encryption, key: @v2)
    Encryption.load_keys()

    capture_log(fn ->
      assert %{users: 1, users_failed: 2} = Rotation.run()
    end)

    assert Estimate.Accounts.get_user!(good_user.id).totp_key_version == 2
    assert Estimate.Accounts.get_user!(short_user.id).totp_key_version == 1
    assert Estimate.Accounts.get_user!(no_nonce_user.id).totp_key_version == 1
  end

  test "a row with corrupt ciphertext is reported failed and does not stop the run" do
    %{user: good_user, secret: good_secret} = user_with_totp_fixture()
    %{user: bad_user} = user_with_totp_fixture()

    {1, _} =
      Repo.update_all(from(u in User, where: u.id == ^bad_user.id),
        set: [encrypted_totp_secret: :crypto.strong_rand_bytes(48)]
      )

    Application.put_env(:estimate, Estimate.Encryption, key: @v2)
    Encryption.load_keys()

    log =
      capture_log(fn ->
        assert %{users: 1, users_failed: 1, organizations: 0, organizations_failed: 0} =
                 Rotation.run()
      end)

    assert log =~ "rotate: could not re-encrypt users #{bad_user.id}"
    refute log =~ good_secret
    refute log =~ Base.encode32(good_secret)
    refute log =~ @v2

    assert Estimate.Accounts.get_user!(good_user.id).totp_key_version == 2
    assert Estimate.Accounts.get_user!(bad_user.id).totp_key_version == 1

    assert {:ok, ^good_secret} =
             Totp.get_decrypted_secret(Estimate.Accounts.get_user!(good_user.id))
  end

  describe "version guard" do
    test "a user row already rotated by the lazy read-path is left untouched and reported unchanged" do
      %{user: user} = user_with_totp_fixture()
      stale = Repo.get!(User, user.id)
      assert stale.totp_key_version == 1

      Application.put_env(:estimate, Estimate.Encryption, key: @v2)
      Encryption.load_keys()

      # Simulate the read path having re-encrypted the row to v2 already.
      {:ok, pt} = Encryption.decrypt(stale.totp_secret_nonce, stale.encrypted_totp_secret, 1)
      {:ok, n2, ct2, 2} = Encryption.encrypt(pt)

      {1, _} =
        Repo.update_all(from(u in User, where: u.id == ^user.id),
          set: [encrypted_totp_secret: ct2, totp_secret_nonce: n2, totp_key_version: 2]
        )

      assert Rotation.rotate_user(stale, 2) == :unchanged

      fresh = Repo.get!(User, user.id)
      assert fresh.encrypted_totp_secret == ct2
      assert fresh.totp_secret_nonce == n2
      assert fresh.totp_key_version == 2
    end

    test "an organization row already rotated by the lazy read-path is left untouched and reported unchanged" do
      %{organization: org} = user_with_organization_fixture()

      {:ok, org} =
        Organizations.update_smtp_settings(org, %{
          "smtp_host" => "smtp.example.com",
          "smtp_from_email" => "a@b.co",
          "smtp_password" => "pw-secret"
        })

      stale = Repo.reload!(org)
      assert stale.smtp_key_version == 1

      Application.put_env(:estimate, Estimate.Encryption, key: @v2)
      Encryption.load_keys()

      {:ok, pt} =
        Encryption.decrypt(stale.smtp_password_nonce, stale.encrypted_smtp_password, 1)

      {:ok, n2, ct2, 2} = Encryption.encrypt(pt)

      {1, _} =
        Repo.update_all(from(o in Estimate.Accounts.Organization, where: o.id == ^org.id),
          set: [encrypted_smtp_password: ct2, smtp_password_nonce: n2, smtp_key_version: 2]
        )

      assert Rotation.rotate_org(stale, 2) == :unchanged

      fresh = Repo.reload!(org)
      assert fresh.encrypted_smtp_password == ct2
      assert fresh.smtp_password_nonce == n2
      assert fresh.smtp_key_version == 2
    end

    test "a user row already on the current version is :unchanged and not touched" do
      %{user: user} = user_with_totp_fixture()
      Application.put_env(:estimate, Estimate.Encryption, key: @v2)
      Encryption.load_keys()
      row = Repo.get!(User, user.id)

      assert Rotation.rotate_user(row, 1) == :unchanged
      assert Repo.get!(User, user.id).encrypted_totp_secret == row.encrypted_totp_secret
      assert Repo.get!(User, user.id).totp_key_version == 1
    end
  end

  describe "an UPDATE that matches zero rows" do
    # A BEFORE UPDATE trigger returning NULL makes the guarded UPDATE affect
    # zero rows (what losing the race to the lazy read-path looks like to
    # run/0). These tests pin only the counting: zero rows updated is neither
    # "rotated" nor "failed". They say nothing about rollback. DDL is
    # transactional, so the sandbox rolls the trigger back.
    defp skip_all_updates(table) do
      Repo.query!(
        "CREATE FUNCTION skip_update_fn() RETURNS trigger AS $$ BEGIN RETURN NULL; END $$ LANGUAGE plpgsql",
        []
      )

      Repo.query!(
        "CREATE TRIGGER skip_update_trg BEFORE UPDATE ON #{table} FOR EACH ROW EXECUTE FUNCTION skip_update_fn()",
        []
      )
    end

    test "run/0 counts a user row whose UPDATE affects zero rows as neither rotated nor failed" do
      %{user: user} = user_with_totp_fixture()
      Application.put_env(:estimate, Estimate.Encryption, key: @v2)
      Encryption.load_keys()
      skip_all_updates("users")

      assert %{users: 0, users_failed: 0} = Rotation.run()
      assert Repo.get!(User, user.id).totp_key_version == 1
    end

    test "run/0 counts an organization row whose UPDATE affects zero rows as neither rotated nor failed" do
      %{organization: org} = user_with_organization_fixture()

      {:ok, org} =
        Organizations.update_smtp_settings(org, %{
          "smtp_host" => "smtp.example.com",
          "smtp_from_email" => "a@b.co",
          "smtp_password" => "pw-secret"
        })

      Application.put_env(:estimate, Estimate.Encryption, key: @v2)
      Encryption.load_keys()
      skip_all_updates("organizations")

      assert %{organizations: 0, organizations_failed: 0} = Rotation.run()
      assert Repo.reload!(org).smtp_key_version == 1
    end
  end

  describe "organizations with two secrets" do
    defp org_with_smtp_v1 do
      %{organization: org} = user_with_organization_fixture()

      {:ok, org} =
        Organizations.update_smtp_settings(org, %{
          "smtp_host" => "smtp.example.com",
          "smtp_from_email" => "a@b.co",
          "smtp_password" => "pw-secret"
        })

      org
    end

    test "only the secret that is behind is rotated; the current one keeps its ciphertext" do
      org = org_with_smtp_v1()
      Application.put_env(:estimate, Estimate.Encryption, key: @v2)
      Encryption.load_keys()

      {:ok, org} = Organizations.update_ai_settings(org, %{"openrouter_api_key" => "sk-or-new-1"})
      assert org.openrouter_key_version == 2
      assert org.smtp_key_version == 1

      assert Rotation.rotate_org(Repo.reload!(org), 2) == :ok

      fresh = Repo.reload!(org)
      assert fresh.smtp_key_version == 2
      assert fresh.encrypted_openrouter_api_key == org.encrypted_openrouter_api_key
      assert fresh.openrouter_api_key_nonce == org.openrouter_api_key_nonce
      assert Organizations.get_decrypted_smtp_password(fresh) == "pw-secret"
      assert Organizations.get_decrypted_api_key(fresh) == "sk-or-new-1"
    end

    test "an organization with no stored secrets is :unchanged" do
      %{organization: org} = user_with_organization_fixture()
      assert Rotation.rotate_org(Repo.reload!(org), 2) == :unchanged
    end

    test "a corrupt secret fails that organization (logged) but other organizations still rotate" do
      bad = org_with_smtp_v1()
      good = org_with_smtp_v1()

      {1, _} =
        Repo.update_all(from(o in Estimate.Accounts.Organization, where: o.id == ^bad.id),
          set: [encrypted_smtp_password: :crypto.strong_rand_bytes(40)]
        )

      Application.put_env(:estimate, Estimate.Encryption, key: @v2)
      Encryption.load_keys()

      log =
        capture_log(fn ->
          assert %{organizations: 1, organizations_failed: 1, users: 0, users_failed: 0} =
                   Rotation.run()
        end)

      assert log =~ "rotate: could not re-encrypt organizations #{bad.id}"
      refute log =~ "pw-secret"
      refute log =~ @v2
      assert Repo.reload!(bad).smtp_key_version == 1
      assert Repo.reload!(good).smtp_key_version == 2
      assert Organizations.get_decrypted_smtp_password(Repo.reload!(good)) == "pw-secret"
    end

    test "when one of two secrets is corrupt the organization is :failed and the good one is still rotated" do
      org = org_with_smtp_v1()
      {:ok, org} = Organizations.update_ai_settings(org, %{"openrouter_api_key" => "sk-or-keep"})

      {1, _} =
        Repo.update_all(from(o in Estimate.Accounts.Organization, where: o.id == ^org.id),
          set: [encrypted_smtp_password: :crypto.strong_rand_bytes(40)]
        )

      Application.put_env(:estimate, Estimate.Encryption, key: @v2)
      Encryption.load_keys()

      log =
        capture_log(fn ->
          assert Rotation.rotate_org(Repo.reload!(org), 2) == :failed
        end)

      assert log =~ "rotate: could not re-encrypt organizations #{org.id}"
      refute log =~ "pw-secret"
      refute log =~ "sk-or-keep"
      refute log =~ @v2

      fresh = Repo.reload!(org)
      assert fresh.openrouter_key_version == 2
      assert fresh.smtp_key_version == 1
      assert Organizations.get_decrypted_api_key(fresh) == "sk-or-keep"
    end
  end
end
