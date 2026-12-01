defmodule Estimate.Portfolio.ProjectRole do
  @moduledoc "Ecto schema for a role defined at project level with its rate, overheads and risk buffer."

  use Estimate.Schema
  import Ecto.Changeset

  schema "project_roles" do
    field :name, :string
    field :abbreviation, :string
    field :hourly_rate, :decimal, default: Decimal.new(0)
    field :position, :integer, default: 0
    field :pm_overhead, :decimal, default: Decimal.new(0)
    field :qa_overhead, :decimal, default: Decimal.new(0)
    field :risk_buffer, :decimal, default: Decimal.new(0)

    belongs_to :project, Estimate.Portfolio.Project

    timestamps()
  end

  def changeset(role, attrs) do
    role
    |> cast(attrs, [
      :name,
      :abbreviation,
      :hourly_rate,
      :position,
      :pm_overhead,
      :qa_overhead,
      :risk_buffer,
      :project_id
    ])
    |> Estimate.ChangesetHelpers.normalize_code(:abbreviation)
    |> validate_required([:name, :abbreviation, :project_id])
    |> Estimate.ChangesetHelpers.validate_column_length([:name])
    |> validate_length(:abbreviation, min: 1, max: 5, count: :codepoints)
    |> validate_number(:hourly_rate, greater_than_or_equal_to: 0, less_than: 1_000_000_000)
    |> validate_number(:pm_overhead, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_number(:qa_overhead, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_number(:risk_buffer, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> unique_constraint([:project_id, :abbreviation])
  end
end
