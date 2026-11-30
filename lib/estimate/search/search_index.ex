defmodule Estimate.Search.SearchIndex do
  @moduledoc "Ecto schema for the full-text search index row of a customer, project or estimation."

  use Estimate.Schema
  import Ecto.Changeset

  @types ~w(customer project estimation)

  schema "search_index" do
    field :searchable_type, :string
    field :searchable_id, :binary_id
    field :project_id, :binary_id
    field :title, :string
    field :subtitle, :string
    field :path_ids, :map, default: %{}
    field :content, :string
    field :search_vector, :any, virtual: true

    belongs_to :organization, Estimate.Accounts.Organization

    timestamps()
  end

  def changeset(index, attrs) do
    index
    |> cast(attrs, [
      :organization_id,
      :searchable_type,
      :searchable_id,
      :project_id,
      :title,
      :subtitle,
      :path_ids,
      :content
    ])
    |> validate_required([:organization_id, :searchable_type, :searchable_id, :title, :content])
    |> validate_inclusion(:searchable_type, @types)
    |> validate_project_scoped()
    |> unique_constraint([:searchable_type, :searchable_id])
    |> check_constraint(:project_id, name: :search_index_project_scoped)
    # A reindex racing the project's deletion returns an error instead of raising.
    |> foreign_key_constraint(:project_id)
  end

  # Project and estimation rows carry the project whose access governs who may
  # read them (search_index SELECT policy); only customer rows are unscoped.
  defp validate_project_scoped(changeset) do
    case get_field(changeset, :searchable_type) do
      "customer" -> changeset
      _ -> validate_required(changeset, [:project_id])
    end
  end

  def types, do: @types
end
