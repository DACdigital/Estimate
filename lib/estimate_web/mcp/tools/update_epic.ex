defmodule EstimateWeb.MCP.Tools.UpdateEpic do
  @moduledoc "Update an epic's name/description (org admin or project owner/editor)."

  use Anubis.Server.Component, type: :tool

  alias Estimate.EstimationEngine
  alias EstimateWeb.MCP.{Authz, Params, Serializers, Write}

  schema do
    field :id, :string, required: true, description: "Epic UUID"
    field :name, :string
    field :description, :string
  end

  @impl true
  def execute(params, frame) do
    Write.execute(frame, Authz.edit_gate(:epic, params.id), fn %{org_id: org_id} ->
      epic = EstimationEngine.get_epic!(params.id, org_id)

      with {:ok, updated} <-
             EstimationEngine.update_epic(epic, Params.attrs(params, [:name, :description])) do
        pid = EstimationEngine.get_estimation_project_id(updated.estimation_id, org_id)

        {:ok,
         %{
           id: updated.id,
           name: updated.name,
           description: updated.description,
           position: updated.position,
           url: Serializers.estimation_url(org_id, pid, updated.estimation_id)
         }}
      end
    end)
  end
end
