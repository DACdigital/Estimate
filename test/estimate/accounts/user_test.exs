defmodule Estimate.Accounts.UserTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures

  alias Estimate.Accounts.User

  describe "totp_enabled?/1" do
    test "true only when totp_enabled_at is set on a User" do
      assert User.totp_enabled?(%User{totp_enabled_at: DateTime.utc_now()})
      refute User.totp_enabled?(%User{totp_enabled_at: nil})
    end

    test "anything that is not a User is not TOTP-enabled" do
      refute User.totp_enabled?(nil)
      refute User.totp_enabled?(%{totp_enabled_at: DateTime.utc_now()})
    end
  end

  describe "oauth_registration_changeset/2" do
    test "valid attrs: confirmed immediately, no password" do
      cs = User.oauth_registration_changeset(%User{}, %{email: unique_user_email(), name: "G"})

      assert cs.valid?
      assert %DateTime{} = Ecto.Changeset.get_change(cs, :confirmed_at)
      refute Ecto.Changeset.get_change(cs, :hashed_password)
    end

    test "rejects missing name, malformed e-mail and over-long e-mail" do
      assert %{name: ["can't be blank"]} =
               errors_on(User.oauth_registration_changeset(%User{}, %{email: "a@b.co"}))

      assert %{email: ["must have the @ sign and no spaces"]} =
               errors_on(User.oauth_registration_changeset(%User{}, %{email: "a b", name: "G"}))

      long = String.duplicate("a", 160) <> "@example.com"

      assert %{email: [_ | _]} =
               errors_on(User.oauth_registration_changeset(%User{}, %{email: long, name: "G"}))
    end

    test "rejects an e-mail that is already registered" do
      existing = user_fixture()

      assert %{email: ["has already been taken"]} =
               errors_on(
                 User.oauth_registration_changeset(%User{}, %{email: existing.email, name: "G"})
               )
    end
  end

  describe "email_changeset/3" do
    test "a different valid e-mail is accepted" do
      user = user_fixture()
      cs = User.email_changeset(user, %{email: unique_user_email()})

      assert cs.valid?
    end

    test "the same e-mail is refused as unchanged" do
      user = user_fixture()

      assert %{email: ["did not change"]} =
               errors_on(User.email_changeset(user, %{email: user.email}))
    end

    test "an e-mail taken by another account is refused" do
      user = user_fixture()
      other = user_fixture()

      assert %{email: ["has already been taken"]} =
               errors_on(User.email_changeset(user, %{email: other.email}))
    end
  end

  describe "confirm_changeset/1" do
    test "stamps confirmed_at" do
      user = user_fixture()

      cs = User.confirm_changeset(user)

      assert %DateTime{} = Ecto.Changeset.get_change(cs, :confirmed_at)
    end
  end
end
