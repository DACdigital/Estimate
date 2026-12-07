defmodule Estimate.AccessHelpers do
  @moduledoc """
  Changes a role, a membership or a collaborator row WITHOUT the context
  function and therefore without its "access changed" broadcast.

  The per-event check of `EstimateWeb.LiveAccess` is the guarantee; the push is
  best effort. These helpers simulate the lost (or not yet delivered) message so
  a test can prove the per-event check on its own.
  """

  import Ecto.Query

  alias Estimate.Accounts.Membership
  alias Estimate.Portfolio.ProjectCollaborator
  alias Estimate.Repo

  def set_role_silently(%Membership{id: id}, role) do
    {1, _} = Repo.update_all(from(m in Membership, where: m.id == ^id), set: [role: role])
    :ok
  end

  def remove_member_silently(%Membership{id: id}) do
    {1, _} = Repo.delete_all(from(m in Membership, where: m.id == ^id))
    :ok
  end

  def set_collaborator_role_silently(%ProjectCollaborator{id: id}, role) do
    {1, _} =
      Repo.update_all(from(c in ProjectCollaborator, where: c.id == ^id), set: [role: role])

    :ok
  end

  def remove_collaborator_silently(%ProjectCollaborator{id: id}) do
    {1, _} = Repo.delete_all(from(c in ProjectCollaborator, where: c.id == ^id))
    :ok
  end

  @doc """
  Runs `fun` with no request context in the test process, then restores it.

  A LiveView's disconnected render and an MCP tool call run in the test process
  and leave the visiting user's org/user ids in its process dictionary
  (`Repo.put_org_id/1`, `put_user_id/1`). Context functions called afterwards
  then act AS that user: collaborator writes are re-authorized against them
  (`Portfolio.add_collaborator/3`, `update_collaborator_role/2`,
  `remove_collaborator/1`). Wrap fixture writes and "someone else's action" in
  this to run them as the table owner, like any other fixture.
  """
  def without_request_context(fun) when is_function(fun, 0) do
    saved = for key <- [:rls_org_id, :rls_user_id], do: {key, Process.delete(key)}

    try do
      fun.()
    after
      for {key, value} <- saved, value != nil, do: Process.put(key, value)
    end
  end
end
