defmodule Estimate.Accounts.Invite do
  @moduledoc "Ecto schema for an organization invite: join token and code, invited role and expiry."

  use Estimate.Schema
  import Ecto.Changeset
  alias Estimate.Accounts.Membership

  @rand_size 32
  @code_alphabet ~c"ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

  schema "invites" do
    field :email, :string
    field :code, :string
    field :token, :string
    field :role, :string, default: "member"
    field :expires_at, :utc_datetime
    field :accepted_at, :utc_datetime

    belongs_to :organization, Estimate.Accounts.Organization
    belongs_to :invited_by, Estimate.Accounts.User

    timestamps()
  end

  def changeset(invite, attrs) do
    invite
    |> cast(attrs, [:email, :role, :organization_id, :invited_by_id])
    |> validate_required([:email, :role, :organization_id])
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/)
    |> validate_length(:email, max: 160, count: :codepoints)
    |> validate_inclusion(:role, Membership.assignable_roles())
    |> put_token()
    |> put_expires_at()
    |> unique_constraint(:token)
  end

  def code_changeset(invite, attrs) do
    invite
    |> cast(attrs, [:role, :organization_id, :invited_by_id])
    |> validate_required([:role, :organization_id])
    |> validate_inclusion(:role, Membership.assignable_roles())
    |> put_code()
    |> put_token()
    |> put_expires_at()
    |> unique_constraint(:token)
    |> unique_constraint(:code)
  end

  defp put_code(changeset) do
    if changeset.valid? do
      put_change(changeset, :code, generate_code())
    else
      changeset
    end
  end

  def generate_code(count \\ 8) do
    alphabet = @code_alphabet
    size = length(alphabet)

    :crypto.strong_rand_bytes(count)
    |> :binary.bin_to_list()
    |> Enum.map_join("", &<<Enum.at(alphabet, rem(&1, size))>>)
  end

  defp put_token(changeset) do
    if changeset.valid? do
      token = :crypto.strong_rand_bytes(@rand_size) |> Base.url_encode64(padding: false)
      put_change(changeset, :token, token)
    else
      changeset
    end
  end

  defp put_expires_at(changeset) do
    if changeset.valid? do
      expires_at =
        DateTime.utc_now()
        |> DateTime.add(7, :day)
        |> DateTime.truncate(:second)

      put_change(changeset, :expires_at, expires_at)
    else
      changeset
    end
  end

  def valid?(%__MODULE__{expires_at: expires_at, accepted_at: nil}) do
    DateTime.compare(DateTime.utc_now(), expires_at) == :lt
  end

  def valid?(_), do: false
end
