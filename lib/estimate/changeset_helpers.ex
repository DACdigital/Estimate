defmodule Estimate.ChangesetHelpers do
  @moduledoc """
  Cross-cutting changeset validations.
  """

  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]
  alias Estimate.Repo

  @doc """
  Adds an error on `field` when the changed value does not reference a row of
  `schema` owned by `org_id` ("does not belong to this organization"), or is not
  a UUID at all ("is invalid" — a `:binary_id` field casts any string, so a
  forged value would otherwise blow up in the query). Skips when the field is
  unchanged or nil. Runs inside the caller's RLS context: a row hidden by RLS
  also fails.
  """
  @spec validate_org_reference(Ecto.Changeset.t(), atom(), module(), Ecto.UUID.t()) ::
          Ecto.Changeset.t()
  def validate_org_reference(changeset, field, schema, org_id) do
    validate_change(changeset, field, fn ^field, id ->
      case Ecto.UUID.cast(id) do
        {:ok, uuid} ->
          exists? =
            Repo.exists?(from(r in schema, where: r.id == ^uuid and r.organization_id == ^org_id))

          if exists?, do: [], else: [{field, "does not belong to this organization"}]

        :error ->
          [{field, "is invalid"}]
      end
    end)
  end

  @doc """
  Adds "is invalid" on `field` when its changed value is not a UUID (a
  `:binary_id` field casts any string and only fails when it reaches the
  database). Skips an unchanged or nil field.
  """
  @spec validate_uuid(Ecto.Changeset.t(), atom()) :: Ecto.Changeset.t()
  def validate_uuid(changeset, field) do
    validate_change(changeset, field, fn ^field, value ->
      case Ecto.UUID.cast(value) do
        {:ok, _} -> []
        :error -> [{field, "is invalid"}]
      end
    end)
  end

  # Every user-supplied :string field is a varchar(255) column.
  @column_max 255

  @doc """
  Limits each of `fields` to the 255 characters of its varchar(255) column, so an
  oversized value is a field error instead of a database exception.
  """
  @spec validate_column_length(Ecto.Changeset.t(), [atom()]) :: Ecto.Changeset.t()
  def validate_column_length(changeset, fields) when is_list(fields) do
    Enum.reduce(fields, changeset, &validate_length(&2, &1, max: @column_max, count: :codepoints))
  end

  @doc """
  Trims and upper-cases the changed value of `field` so that a format rule that
  follows validates what will be stored. Call it BEFORE the validations.
  """
  @spec normalize_code(Ecto.Changeset.t(), atom()) :: Ecto.Changeset.t()
  def normalize_code(changeset, field) do
    update_change(changeset, field, fn
      value when is_binary(value) -> value |> String.trim() |> String.upcase()
      other -> other
    end)
  end

  @doc """
  The project's standard `:name` rule: required and 1..`max` characters.
  Callers that require other fields call `validate_required/2` for those first.
  """
  @spec validate_name(Ecto.Changeset.t(), pos_integer()) :: Ecto.Changeset.t()
  def validate_name(changeset, max) when is_integer(max) and max > 0 do
    changeset
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: max, count: :codepoints)
  end
end
