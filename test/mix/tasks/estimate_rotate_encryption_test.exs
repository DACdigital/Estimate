defmodule Mix.Tasks.Estimate.RotateEncryptionTest do
  # async: false — flips the global encryption key ring and swaps the Mix shell.
  use Estimate.DataCase, async: false

  import ExUnit.CaptureLog
  import Estimate.AccountsFixtures

  alias Estimate.Accounts.{Organization, Totp, User}
  alias Estimate.{Encryption, Organizations}
  alias Mix.Tasks.Estimate.RotateEncryption

  @v2 Base.encode64(:crypto.strong_rand_bytes(32))

  setup do
    prev_key = Application.get_env(:estimate, Estimate.Encryption, [])
    prev_shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    Application.put_env(:estimate, Estimate.Encryption, key: nil)
    Encryption.load_keys()

    on_exit(fn ->
      Mix.shell(prev_shell)
      Application.put_env(:estimate, Estimate.Encryption, prev_key)
      Encryption.load_keys()
    end)

    :ok
  end

  defp enable_v2 do
    Application.put_env(:estimate, Estimate.Encryption, key: @v2)
    Encryption.load_keys()
  end

  test "without ENCRYPTION_KEY it says there is nothing to rotate and touches nothing" do
    %{user: user} = user_with_totp_fixture()

    RotateEncryption.run([])

    assert_received {:mix_shell, :info, ["ENCRYPTION_KEY not configured; nothing to rotate"]}
    refute_received {:mix_shell, :error, _}
    assert Repo.get!(User, user.id).totp_key_version == 1
  end

  test "with a key it rotates user and organization secrets and reports the counts" do
    %{user: user, secret: secret} = user_with_totp_fixture()
    %{organization: org} = user_with_organization_fixture()

    {:ok, org} =
      Organizations.update_smtp_settings(org, %{
        "smtp_host" => "smtp.example.com",
        "smtp_from_email" => "a@b.co",
        "smtp_password" => "pw-secret"
      })

    enable_v2()
    RotateEncryption.run([])

    assert_received {:mix_shell, :info, [summary]}
    assert summary == "Rotated 1 user secret(s) and 1 organization(s) to key v2."
    refute_received {:mix_shell, :error, _}

    assert Repo.get!(User, user.id).totp_key_version == 2
    assert {:ok, ^secret} = Totp.get_decrypted_secret(Repo.get!(User, user.id))
    assert Repo.reload!(org).smtp_key_version == 2
    assert Organizations.get_decrypted_smtp_password(Repo.reload!(org)) == "pw-secret"
  end

  test "is idempotent: a second run rotates nothing" do
    user_with_totp_fixture()
    enable_v2()

    RotateEncryption.run([])
    assert_received {:mix_shell, :info, ["Rotated 1 user secret(s) and 0 organization(s)" <> _]}

    RotateEncryption.run([])

    assert_received {:mix_shell, :info,
                     ["Rotated 0 user secret(s) and 0 organization(s) to key v2."]}
  end

  test "a row that fails to re-encrypt is reported on the error channel and the task raises" do
    %{user: good} = user_with_totp_fixture()
    %{user: bad} = user_with_totp_fixture()
    %{organization: org} = user_with_organization_fixture()

    {:ok, org} =
      Organizations.update_smtp_settings(org, %{
        "smtp_host" => "smtp.example.com",
        "smtp_from_email" => "a@b.co",
        "smtp_password" => "pw-secret"
      })

    {1, _} =
      Repo.update_all(from(u in User, where: u.id == ^bad.id),
        set: [encrypted_totp_secret: :crypto.strong_rand_bytes(48)]
      )

    {1, _} =
      Repo.update_all(from(o in Organization, where: o.id == ^org.id),
        set: [encrypted_smtp_password: :crypto.strong_rand_bytes(40)]
      )

    enable_v2()

    log =
      capture_log(fn ->
        assert_raise Mix.Error, ~r/2 row\(s\) failed to rotate/, fn ->
          RotateEncryption.run([])
        end
      end)

    assert log =~ "could not re-encrypt users #{bad.id}"
    assert log =~ "could not re-encrypt organizations #{org.id}"
    refute log =~ "pw-secret"
    refute log =~ @v2

    assert_received {:mix_shell, :info,
                     ["Rotated 1 user secret(s) and 0 organization(s) to key v2."]}

    assert_received {:mix_shell, :error,
                     [
                       "1 user secret(s) and 1 organization(s) failed to re-encrypt; see logs for details."
                     ]}

    assert Repo.get!(User, good.id).totp_key_version == 2
    assert Repo.get!(User, bad.id).totp_key_version == 1
  end
end
