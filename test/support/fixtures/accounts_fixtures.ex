defmodule Estimate.AccountsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Estimate.Accounts` context.
  """
  import Ecto.Query
  alias Estimate.Accounts.Totp

  def unique_user_email, do: "user#{System.unique_integer()}@example.com"
  def valid_user_password, do: "hello_world!"

  def valid_user_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      email: unique_user_email(),
      name: "Test User",
      password: valid_user_password()
    })
  end

  def user_fixture(attrs \\ %{}) do
    {:ok, user} =
      attrs
      |> valid_user_attributes()
      |> Estimate.Accounts.register_user()

    user
  end

  def organization_fixture(attrs \\ %{}) do
    {:ok, organization} =
      attrs
      |> Enum.into(%{name: "Test Organization #{System.unique_integer()}"})
      |> Estimate.Organizations.create_organization()

    organization
  end

  def user_with_organization_fixture(user_attrs \\ %{}, org_attrs \\ %{}) do
    {:ok, result} =
      Estimate.Accounts.register_user_with_organization(
        valid_user_attributes(user_attrs),
        Enum.into(org_attrs, %{name: "Test Org #{System.unique_integer()}"})
      )

    result
  end

  def membership_fixture(user, organization, role \\ "member") do
    {:ok, membership} =
      Estimate.Organizations.create_membership(%{
        user_id: user.id,
        organization_id: organization.id,
        role: role
      })

    membership
  end

  def extract_user_token(fun) do
    {:ok, captured_email} = fun.(&"[TOKEN]#{&1}[TOKEN]")
    [_, token | _] = String.split(captured_email, "[TOKEN]")
    token
  end

  @doc "A registered user with TOTP enabled. Returns %{user:, secret:, backup_codes:}."
  def user_with_totp_fixture(attrs \\ %{}) do
    user = user_fixture(attrs)
    secret = Totp.generate_secret()
    {plain_codes, hashed_codes} = Totp.generate_backup_codes()
    {:ok, user} = Totp.enable_totp(user, secret, hashed_codes)
    %{user: user, secret: secret, backup_codes: plain_codes}
  end

  # A code is only valid inside its 30s period (production accepts no grace
  # window). If the period is about to end, the code could roll over between
  # generation here and verification in another process, so wait (via a timer
  # message, not a sleep) for the next period before generating.
  @totp_period 30
  @totp_min_remaining 3

  @doc """
  A currently-valid 6-digit TOTP code for the given raw secret, generated with
  at least #{@totp_min_remaining}s left in its period so it is still valid when
  the code under test verifies it.
  """
  def valid_totp_code(secret) do
    remaining = @totp_period - rem(System.os_time(:second), @totp_period)

    if remaining < @totp_min_remaining do
      # Wake just after the boundary (ms granularity), then regenerate.
      wait_ms = remaining * 1000 - rem(System.os_time(:millisecond), 1000) + 50
      Process.send_after(self(), :totp_next_period, wait_ms)

      receive do
        :totp_next_period -> :ok
      end

      valid_totp_code(secret)
    else
      NimbleTOTP.verification_code(secret)
    end
  end

  @doc """
  `enable_totp/3` stamps `totp_last_used_at` at enrollment time (the enrollment
  code counts as used, see `Estimate.Accounts.Totp`), so a code for the
  *current* period is no longer "newer" than that stamp. Tests that need to
  present a fresh `valid_totp_code/1` after `user_with_totp_fixture/1` should
  back the stamp off by a full period first.
  """
  def backdate_totp_last_used_at(user, seconds \\ 60) do
    backdated =
      DateTime.utc_now() |> DateTime.add(-seconds, :second) |> DateTime.truncate(:second)

    {1, _} =
      Estimate.Repo.update_all(
        from(u in Estimate.Accounts.User, where: u.id == ^user.id),
        set: [totp_last_used_at: backdated]
      )

    Estimate.Accounts.get_user!(user.id)
  end

  @doc "Overwrites the stored TOTP secret with bytes that cannot be decrypted (backup codes stay intact)."
  def corrupt_totp_secret(user) do
    user
    |> Ecto.Changeset.change(encrypted_totp_secret: :crypto.strong_rand_bytes(32))
    |> Estimate.Repo.update!()
  end

  @doc "A valid pending invite for `organization`, created by `inviter`."
  def invite_fixture(organization, inviter, attrs \\ %{}) do
    attrs = Enum.into(attrs, %{email: unique_user_email(), role: "member"})
    {:ok, invite} = Estimate.Organizations.create_invite(organization.id, attrs, inviter.id)
    invite
  end
end
