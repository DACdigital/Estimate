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
end
