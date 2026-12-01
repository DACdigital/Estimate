defmodule Estimate.EstimationEngine.Task do
  @moduledoc "Ecto schema for a task in an epic, with its MoSCoW priority and position."

  use Estimate.Schema
  import Ecto.Changeset
  alias Estimate.ChangesetHelpers

  @priorities ~w(must should could wont)
  # tasks.name is varchar(255): a longer name would raise at the database, so the
  # changesets must stop it first.
  @max_name_length 255

  schema "tasks" do
    field :name, :string
    field :description, :string
    field :position, :integer, default: 0
    field :priority, :string, default: "must"

    belongs_to :epic, Estimate.EstimationEngine.Epic
    has_many :estimates, Estimate.EstimationEngine.TaskEstimate

    timestamps()
  end

  def changeset(task, attrs) do
    task
    |> cast(attrs, [:name, :description, :position, :priority, :epic_id])
    |> validate_required([:name, :epic_id])
    |> validate_length(:name, min: 1, max: @max_name_length, count: :codepoints)
    |> validate_inclusion(:priority, @priorities)
  end

  def update_changeset(task, attrs) do
    task
    |> cast(attrs, [:name, :description, :position, :priority])
    |> ChangesetHelpers.validate_name(@max_name_length)
    |> validate_inclusion(:priority, @priorities)
  end

  def priorities, do: @priorities

  @doc "Longest task name the changesets accept, in characters."
  def max_name_length, do: @max_name_length
end
