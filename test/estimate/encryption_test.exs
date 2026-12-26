defmodule Estimate.EncryptionTest do
  use Estimate.DataCase, async: false

  import ExUnit.CaptureLog
  import Estimate.AccountsFixtures
  alias Estimate.Accounts.Totp
  alias Estimate.{Encryption, Organizations, Repo}

  @v2 Base.encode64(:crypto.strong_rand_bytes(32))

  setup do
    prev = Application.get_env(:estimate, Estimate.Encryption, [])

    on_exit(fn ->
      Application.put_env(:estimate, Estimate.Encryption, prev)
      Encryption.load_keys()
    end)

    :ok
  end

  defp set_key(nil), do: Application.put_env(:estimate, Estimate.Encryption, key: nil)
  defp set_key(k), do: Application.put_env(:estimate, Estimate.Encryption, key: k)

  test "without ENCRYPTION_KEY the ring has only v1" do
    set_key(nil)
    Encryption.load_keys()
    assert Encryption.current_version() == 1
    {:ok, n, ct, 1} = Encryption.encrypt("s3cret")
    assert {:ok, "s3cret"} = Encryption.decrypt(n, ct, 1)

    capture_log(fn ->
      assert {:error, :unknown_key_version} = Encryption.decrypt(n, ct, 2)
    end)
  end

  test "with ENCRYPTION_KEY new data is v2 and v1 data still decrypts" do
    set_key(nil)
    Encryption.load_keys()
    {:ok, n1, ct1, 1} = Encryption.encrypt("old")
    set_key(@v2)
    Encryption.load_keys()
    assert Encryption.current_version() == 2
    {:ok, n2, ct2, 2} = Encryption.encrypt("new")
    assert {:ok, "old"} = Encryption.decrypt(n1, ct1, 1)
    assert {:ok, "new"} = Encryption.decrypt(n2, ct2, 2)

    capture_log(fn ->
      assert {:error, :decrypt_failed} = Encryption.decrypt(n2, ct2, 1)
    end)
  end

  test "ENCRYPTION_KEY with surrounding whitespace (e.g. a trailing newline from a mounted secret file) still loads" do
    set_key("  #{@v2}\n")
    Encryption.load_keys()
    assert Encryption.current_version() == 2
    {:ok, n, ct, 2} = Encryption.encrypt("padded-key-secret")
    assert {:ok, "padded-key-secret"} = Encryption.decrypt(n, ct, 2)
  end

  test "TOTP secret is lazily re-encrypted to the current key on read" do
    set_key(nil)
    Encryption.load_keys()
    %{user: user, secret: secret} = user_with_totp_fixture()
    assert user.totp_key_version == 1
    set_key(@v2)
    Encryption.load_keys()
    assert {:ok, ^secret} = Totp.get_decrypted_secret(user)
    reloaded = Estimate.Accounts.get_user!(user.id)
    assert reloaded.totp_key_version == 2
    assert {:ok, ^secret} = Totp.get_decrypted_secret(reloaded)
  end

  test "org API key is lazily re-encrypted on read" do
    set_key(nil)
    Encryption.load_keys()
    %{organization: org} = user_with_organization_fixture()

    {:ok, org} =
      Organizations.update_ai_settings(org, %{"openrouter_api_key" => "sk-or-abc123456789"})

    assert org.openrouter_key_version == 1
    set_key(@v2)
    Encryption.load_keys()
    assert Organizations.get_decrypted_api_key(org) == "sk-or-abc123456789"
    assert Repo.reload!(org).openrouter_key_version == 2
  end

  # The rotation writes by query, so a missing id filter would hand one
  # organization's key (or one user's secret) to all the others.
  test "re-encrypting one row leaves the others' secrets alone" do
    set_key(nil)
    Encryption.load_keys()
    %{user: user} = user_with_totp_fixture()
    %{user: other_user, secret: other_secret} = user_with_totp_fixture()

    [org, other_org] =
      for key <- ["sk-or-first", "sk-or-second"] do
        {:ok, org} =
          Organizations.update_ai_settings(organization_fixture(), %{"openrouter_api_key" => key})

        org
      end

    set_key(@v2)
    Encryption.load_keys()
    assert {:ok, _} = Totp.get_decrypted_secret(user)
    assert Organizations.get_decrypted_api_key(org) == "sk-or-first"

    assert {:ok, ^other_secret} = Totp.get_decrypted_secret(Repo.reload!(other_user))
    assert Organizations.get_decrypted_api_key(other_org) == "sk-or-second"
  end

  test "a stale org struct cannot clobber a row already rotated by a concurrent read" do
    set_key(nil)
    Encryption.load_keys()
    %{organization: stale} = user_with_organization_fixture()

    {:ok, stale} =
      Organizations.update_ai_settings(stale, %{"openrouter_api_key" => "sk-or-abc123456789"})

    assert stale.openrouter_key_version == 1
    set_key(@v2)
    Encryption.load_keys()

    # A first read rotates the row to v2 for real.
    assert Organizations.get_decrypted_api_key(stale) == "sk-or-abc123456789"
    rotated = Repo.reload!(stale)
    assert rotated.openrouter_key_version == 2

    # A second, concurrently-held struct that still believes v1 (`stale`, not
    # reloaded) triggers another lazy re-encrypt from its own stale
    # nonce/ciphertext. Without the version check in the update_all WHERE,
    # this blindly overwrites the row that's already on v2 with a fresh
    # (but redundant, and racy against any writer using the real v2 row)
    # re-encryption — the guard makes it a no-op (0 rows matched) instead.
    assert Organizations.get_decrypted_api_key(stale) == "sk-or-abc123456789"
    unchanged = Repo.reload!(stale)
    assert unchanged.openrouter_api_key_nonce == rotated.openrouter_api_key_nonce
    assert unchanged.encrypted_openrouter_api_key == rotated.encrypted_openrouter_api_key
    assert unchanged.openrouter_key_version == 2
  end

  test "decrypt failures are logged with the key version and reason, never plaintext or ciphertext" do
    set_key(nil)
    Encryption.load_keys()
    {:ok, n, ct, 1} = Encryption.encrypt("s3cret-value")

    log =
      capture_log(fn ->
        assert {:error, :unknown_key_version} = Encryption.decrypt(n, ct, 2)
      end)

    assert log =~ "encryption: decrypt failed"
    assert log =~ "unknown_key_version"
    assert log =~ "v2"
    refute log =~ "s3cret-value"
    refute log =~ Base.encode64(ct)

    log2 =
      capture_log(fn ->
        assert {:error, :decrypt_failed} = Encryption.decrypt(n, <<0::128>>, 1)
      end)

    assert log2 =~ "encryption: decrypt failed"
    assert log2 =~ "decrypt_failed"
    assert log2 =~ "v1"
  end

  test "an empty-string ENCRYPTION_KEY counts as not configured (v1 only)" do
    set_key("")
    Encryption.load_keys()
    assert Encryption.current_version() == 1
  end

  test "an ENCRYPTION_KEY that is not base64 of exactly 32 bytes is refused at load" do
    set_key(Base.encode64(:crypto.strong_rand_bytes(16)))

    assert_raise ArgumentError, ~r/ENCRYPTION_KEY must be base64 of exactly 32 bytes/, fn ->
      Encryption.load_keys()
    end

    set_key("not base64 !!")

    assert_raise ArgumentError, ~r/ENCRYPTION_KEY must be base64/, fn ->
      Encryption.load_keys()
    end
  end

  test "a failed load leaves the previously loaded ring in force" do
    set_key(nil)
    Encryption.load_keys()
    {:ok, n, ct, 1} = Encryption.encrypt("kept")

    set_key("bad")
    assert_raise ArgumentError, fn -> Encryption.load_keys() end

    assert Encryption.current_version() == 1
    assert {:ok, "kept"} = Encryption.decrypt(n, ct, 1)
  end

  test "the ring is loaded lazily from config when nothing has loaded it yet" do
    set_key(@v2)
    :persistent_term.erase({Encryption, :ring})

    assert Encryption.current_version() == 2
    {:ok, n, ct, 2} = Encryption.encrypt("lazy")
    assert {:ok, "lazy"} = Encryption.decrypt(n, ct, 2)
  end

  test "decrypt/3 with non-binary or non-integer arguments is a plain :decrypt_failed (no raise, no log)" do
    set_key(nil)
    Encryption.load_keys()

    log =
      capture_log(fn ->
        assert {:error, :decrypt_failed} = Encryption.decrypt(nil, <<0::128>>, 1)
        assert {:error, :decrypt_failed} = Encryption.decrypt(<<0::96>>, nil, 1)
        assert {:error, :decrypt_failed} = Encryption.decrypt(<<0::96>>, <<0::128>>, "1")
      end)

    assert log == ""
  end

  test "ciphertext tampering is detected (GCM tag) and nonces are never reused" do
    set_key(nil)
    Encryption.load_keys()
    {:ok, n1, ct1, 1} = Encryption.encrypt("same")
    {:ok, n2, ct2, 1} = Encryption.encrypt("same")
    refute n1 == n2
    refute ct1 == ct2

    <<first, rest::binary>> = ct1
    flipped = <<Bitwise.bxor(first, 1), rest::binary>>

    capture_log(fn ->
      assert {:error, :decrypt_failed} = Encryption.decrypt(n1, flipped, 1)
      assert {:error, :decrypt_failed} = Encryption.decrypt(n2, ct1, 1)
    end)
  end

  test "non-ASCII plaintext round-trips byte for byte" do
    set_key(nil)
    Encryption.load_keys()
    text = "zażółć gęślą jaźń 🔐"
    {:ok, n, ct, 1} = Encryption.encrypt(text)
    assert {:ok, ^text} = Encryption.decrypt(n, ct, 1)
  end

  describe "corrupt input never raises" do
    for {label, nonce_size, ct_size} <- [
          {"empty ciphertext", 12, 0},
          {"3-byte ciphertext", 12, 3},
          {"15-byte ciphertext (shorter than the GCM tag)", 12, 15},
          {"empty nonce", 0, 32},
          {"5-byte nonce", 5, 32},
          {"13-byte nonce", 13, 32}
        ] do
      test "#{label} is {:error, :decrypt_failed}, on v1 and v2 keys" do
        for key <- [nil, @v2] do
          set_key(key)
          Encryption.load_keys()
          version = Encryption.current_version()

          capture_log(fn ->
            assert {:error, :decrypt_failed} =
                     Encryption.decrypt(
                       :binary.copy(<<7>>, unquote(nonce_size)),
                       :binary.copy(<<9>>, unquote(ct_size)),
                       version
                     )
          end)
        end
      end
    end

    test "failure is logged with version and reason only" do
      set_key(nil)
      Encryption.load_keys()

      log = capture_log(fn -> Encryption.decrypt(<<>>, <<1, 2, 3>>, 1) end)

      assert log =~ "encryption: decrypt failed (decrypt_failed) for key v1"
    end

    test "valid round-trip still works for v1 and v2" do
      for key <- [nil, @v2] do
        set_key(key)
        Encryption.load_keys()
        {:ok, n, ct, version} = Encryption.encrypt("round-trip")
        assert {:ok, "round-trip"} = Encryption.decrypt(n, ct, version)
      end
    end
  end

  test "a nonce of the wrong (non-empty) length is a plain :decrypt_failed" do
    set_key(nil)
    Encryption.load_keys()
    {:ok, n, ct, 1} = Encryption.encrypt("x")
    <<short::binary-size(5), _::binary>> = n

    capture_log(fn ->
      assert {:error, :decrypt_failed} = Encryption.decrypt(short, ct, 1)
      assert {:error, :decrypt_failed} = Encryption.decrypt(n <> <<0>>, ct, 1)
    end)
  end

  test "key version columns exist with default 1" do
    for {t, c} <- [
          {"users", "totp_key_version"},
          {"organizations", "openrouter_key_version"},
          {"organizations", "smtp_key_version"}
        ] do
      %{rows: [[default, nullable]]} =
        Repo.query!(
          "SELECT column_default, is_nullable FROM information_schema.columns WHERE table_name = $1 AND column_name = $2",
          [t, c]
        )

      assert default == "1" and nullable == "NO"
    end
  end
end
