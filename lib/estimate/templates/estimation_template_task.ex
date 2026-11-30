defmodule Estimate.Templates.EstimationTemplateTask do
  @moduledoc "Ecto schema for a task within a template epic, with its MoSCoW priority."

  use Estimate.Schema
  import Ecto.Changeset
  alias Estimate.ChangesetHelpers

  @priorities ~w(must should could wont)

  schema "estimation_template_tasks" do
    field :name, :string
    field :description, :string
    field :position, :integer, default: 0
    field :priority, :string, default: "must"

    belongs_to :estimation_template_epic, Estimate.Templates.EstimationTemplateEpic

    timestamps()
  end

  def changeset(task, attrs) do
    task
    |> cast(attrs, [:name, :description, :position, :priority, :estimation_template_epic_id])
    |> validate_required([:estimation_template_epic_id])
    |> ChangesetHelpers.validate_name(Estimate.EstimationEngine.Task.max_name_length())
    |> validate_inclusion(:priority, @priorities)
  end

  def priorities, do: @priorities
end
