defmodule Estimate.EstimationEngine.Epic do
  @moduledoc "Ecto schema for an epic, an ordered group of tasks within an estimation."

  use Estimate.Schema
  import Ecto.Changeset
  alias Estimate.ChangesetHelpers

  @max_name_length 200

  schema "epics" do
    field :name, :string
    field :description, :string
    field :position, :integer, default: 0

    belongs_to :estimation, Estimate.EstimationEngine.Estimation
    has_many :tasks, Estimate.EstimationEngine.Task

    timestamps()
  end

  def changeset(epic, attrs) do
    epic
    |> cast(attrs, [:name, :description, :position, :estimation_id])
    |> validate_required([:name, :estimation_id])
    |> validate_length(:name, min: 1, max: @max_name_length, count: :codepoints)
  end

  @doc "Longest epic name the changesets accept, in characters."
  def max_name_length, do: @max_name_length

  def update_changeset(epic, attrs) do
    epic
    |> cast(attrs, [:name, :description, :position])
    |> ChangesetHelpers.validate_name(@max_name_length)
  end
end
