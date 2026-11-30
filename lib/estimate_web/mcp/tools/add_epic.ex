defmodule EstimateWeb.MCP.Tools.AddEpic do
  @moduledoc "Add an epic (workstream) to an estimation (org admin or project owner/editor)."

  use Anubis.Server.Component, type: :tool

  alias Estimate.EstimationEngine
  alias EstimateWeb.MCP.{Authz, Serializers, Write}

  schema do
    field :estimation_id, :string, required: true
    field :name, :string, required: true
    field :description, :string

    field :position, :integer,
      min: 0,
      description: "Sort order; defaults to appended after the last epic"
  end

  @impl true
  def execute(params, frame) do
    Write.execute(frame, Authz.edit_gate(:estimation, params.estimation_id), fn %{org_id: org_id} ->
      attrs =
        maybe_put_position(
          %{
            "estimation_id" => params.estimation_id,
            "name" => params.name,
            "description" => params[:description]
          },
          params[:position]
        )

      with {:ok, epic} <- EstimationEngine.create_epic(attrs) do
        pid = EstimationEngine.get_estimation_project_id(params.estimation_id, org_id)

        {:ok,
         %{
           id: epic.id,
           name: epic.name,
           description: epic.description,
           position: epic.position,
           url: Serializers.estimation_url(org_id, pid, params.estimation_id)
         }}
      end
    end)
  end

  # Absent position -> the context appends (max + 1).
  defp maybe_put_position(attrs, nil), do: attrs
  defp maybe_put_position(attrs, position), do: Map.put(attrs, "position", position)
end
