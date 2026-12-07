defmodule Estimate.Organizations do
  @moduledoc """
  Context for organizations, memberships, invites, and join requests.
  """

  import Ecto.Query
  alias Estimate.AccessEvents
  alias Estimate.MCP.OAuth
  alias Estimate.Repo

  alias Estimate.Accounts.{
    Invite,
    JoinRequest,
    Membership,
    Organization
  }

  alias Estimate.MCP.APIKey
  alias Estimate.Portfolio.{Project, ProjectCollaborator}

  @dialyzer :no_opaque

  ## Organization

  def get_organization!(id), do: Repo.get!(Organization, id)

  def list_user_organizations(user_id) do
    from(o in Organization,
      join: m in Membership,
      on: m.organization_id == o.id,
      where: m.user_id == ^user_id,
      select: {o, m.role}
    )
    |> Repo.all()
  end

  @doc "The user's membership of the organization, or `nil` (not a member, or a malformed user id)."
  def get_user_membership(user_id, org_id) do
    case Ecto.UUID.cast(user_id) do
      {:ok, uuid} -> Repo.get_by(Membership, user_id: uuid, organization_id: org_id)
      :error -> nil
    end
  end

  @doc """
  The user's current access, read live in ONE query: `{organization_role,
  project_role}`.

  `organization_role` is `nil` when the user is not a member (then
  `project_role` is `nil` too). `project_role` is the user's collaborator role
  on `project_id`, or `nil` when no project is given or they are not a
  collaborator. `memberships` has no row-level security and
  `project_collaborators` none for reads, so no organization context is needed.
  """
  def live_access(user_id, org_id, project_id \\ nil)

  def live_access(user_id, org_id, nil) do
    from(m in Membership,
      where: m.user_id == ^user_id and m.organization_id == ^org_id,
      select: {m.role, nil}
    )
    |> run_live_access()
  end

  def live_access(user_id, org_id, project_id) do
    from(m in Membership,
      left_join: c in ProjectCollaborator,
      on: c.project_id == ^project_id and c.user_id == m.user_id,
      where: m.user_id == ^user_id and m.organization_id == ^org_id,
      select: {m.role, c.role}
    )
    |> run_live_access()
  end

  defp run_live_access(query), do: Repo.one(query) || {nil, nil}

  def create_organization(attrs) do
    %Organization{}
    |> Organization.changeset(attrs)
    |> Repo.insert()
  end

  def update_organization(%Organization{} = org, attrs) do
    org
    |> Organization.changeset(attrs)
    |> Repo.update()
  end

  def change_organization(%Organization{} = org, attrs \\ %{}) do
    Organization.changeset(org, attrs)
  end

  ## AI Settings

  def update_ai_settings(%Organization{} = org, attrs) do
    org
    |> Organization.ai_settings_changeset(attrs)
    |> Repo.update()
  end

  @doc "Removes the stored OpenRouter key; model and system prompt stay."
  def clear_ai_key(%Organization{} = org) do
    org
    |> Ecto.Changeset.change(
      encrypted_openrouter_api_key: nil,
      openrouter_api_key_nonce: nil,
      openrouter_key_version: 1
    )
    |> Repo.update()
  end

  def get_decrypted_api_key(%Organization{} = org),
    do:
      decrypt_field(
        org,
        :openrouter_api_key_nonce,
        :encrypted_openrouter_api_key,
        :openrouter_key_version
      )

  def mask_api_key(%Organization{} = org),
    do: org |> get_decrypted_api_key() |> mask_secret()

  ## MCP Settings

  def update_mcp_settings(%Organization{} = org, attrs) do
    org
    |> Organization.mcp_settings_changeset(attrs)
    |> Repo.update()
  end

  def update_mcp_write_settings(%Organization{} = org, attrs) do
    org
    |> Organization.mcp_write_settings_changeset(attrs)
    |> Repo.update()
  end

  def mcp_write_enabled?(org_id) when is_binary(org_id) do
    Repo.ensure_org_context(fn ->
      from(o in Organization, where: o.id == ^org_id, select: o.mcp_write_enabled)
      |> Repo.one()
    end) == true
  end

  ## SMTP Settings

  def update_smtp_settings(%Organization{} = org, attrs) do
    org
    |> Organization.smtp_settings_changeset(attrs)
    |> Repo.update()
  end

  @doc "Removes the stored SMTP password; host, port, username and sender stay."
  def clear_smtp_password(%Organization{} = org) do
    org
    |> Ecto.Changeset.change(
      encrypted_smtp_password: nil,
      smtp_password_nonce: nil,
      smtp_key_version: 1
    )
    |> Repo.update()
  end

  def get_decrypted_smtp_password(%Organization{} = org),
    do: decrypt_field(org, :smtp_password_nonce, :encrypted_smtp_password, :smtp_key_version)

  def mask_smtp_password(%Organization{} = org),
    do: org |> get_decrypted_smtp_password() |> mask_secret()

  # A stored secret is read from the database at the moment of use, never from
  # `org`: a struct captured at mount (an open LiveView, a long-lived caller)
  # would keep decrypting a secret that was removed or replaced since. Only the
  # id is taken from `org`. `organizations` has no RLS, so no org context needed.
  defp decrypt_field(%Organization{id: org_id}, nonce_field, cipher_field, version_field) do
    row =
      from(o in Organization,
        where: o.id == ^org_id,
        select: {field(o, ^nonce_field), field(o, ^cipher_field), field(o, ^version_field)}
      )
      |> Repo.one()

    case row do
      {nonce, ciphertext, version} when not is_nil(nonce) and not is_nil(ciphertext) ->
        case Estimate.Encryption.decrypt(nonce, ciphertext, version) do
          {:ok, plaintext} ->
            maybe_reencrypt_field(
              org_id,
              plaintext,
              version,
              nonce_field,
              cipher_field,
              version_field
            )

            plaintext

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  defp maybe_reencrypt_field(org_id, plaintext, version, nonce_field, cipher_field, version_field) do
    if version < Estimate.Encryption.current_version() do
      {:ok, nonce, ciphertext, new_version} = Estimate.Encryption.encrypt(plaintext)

      # Re-check the version in the WHERE, not just the id: a concurrent
      # request may have rotated this row since the read above, in
      # which case this stale write must not go through (0 rows matched)
      # rather than clobbering the already-current row with a redundant
      # re-encryption derived from the old (but still-valid) plaintext.
      from(o in Organization, where: o.id == ^org_id and field(o, ^version_field) == ^version)
      |> Repo.update_all(
        set: [
          {nonce_field, nonce},
          {cipher_field, ciphertext},
          {version_field, new_version}
        ]
      )
    end

    :ok
  end

  defp mask_secret(nil), do: nil
  defp mask_secret(s) when byte_size(s) <= 8, do: "****"
  defp mask_secret(s), do: String.slice(s, 0, 4) <> "..." <> String.slice(s, -4, 4)

  def smtp_configured?(%Organization{} = org) do
    org.smtp_host not in [nil, ""] and
      org.smtp_from_email not in [nil, ""] and
      org.encrypted_smtp_password != nil
  end

  ## Security Settings (2FA enforcement)

  def update_security_settings(%Organization{} = org, attrs) do
    changeset = Organization.security_settings_changeset(org, attrs)

    case Repo.update(changeset) do
      {:ok, updated_org} ->
        handle_2fa_enforcement_change(updated_org, org.enforce_2fa)
        {:ok, updated_org}

      error ->
        error
    end
  end

  defp handle_2fa_enforcement_change(%Organization{enforce_2fa: true} = org, false) do
    # Toggled ON: set deadline on members without TOTP
    Repo.ensure_org_context(fn ->
      deadline =
        DateTime.utc_now()
        |> DateTime.add(org.enforce_2fa_grace_period_days * 86_400, :second)
        |> DateTime.truncate(:second)

      from(m in Membership,
        where: m.organization_id == ^org.id,
        join: u in assoc(m, :user),
        where: is_nil(u.totp_enabled_at) and is_nil(m.totp_required_by)
      )
      |> Repo.update_all(set: [totp_required_by: deadline])
    end)
  end

  defp handle_2fa_enforcement_change(%Organization{enforce_2fa: false} = org, true) do
    # Toggled OFF: clear all deadlines
    Repo.ensure_org_context(fn ->
      from(m in Membership, where: m.organization_id == ^org.id)
      |> Repo.update_all(set: [totp_required_by: nil])
    end)
  end

  defp handle_2fa_enforcement_change(_org, _prev), do: :ok

  @doc "Set totp_required_by on a membership joining an enforcing org."
  def set_2fa_deadline_if_needed(%Membership{} = membership, %Organization{} = org) do
    if org.enforce_2fa do
      deadline =
        DateTime.utc_now()
        |> DateTime.add(org.enforce_2fa_grace_period_days * 86_400, :second)
        |> DateTime.truncate(:second)

      membership
      |> Ecto.Changeset.change(totp_required_by: deadline)
      |> Repo.update()
    else
      {:ok, membership}
    end
  end

  @doc "Clear totp_required_by on all memberships for a user who enabled TOTP."
  def clear_2fa_deadlines_for_user(user_id) do
    from(m in Membership, where: m.user_id == ^user_id and not is_nil(m.totp_required_by))
    |> Repo.update_all(set: [totp_required_by: nil])
  end

  def count_members_without_2fa(org_id) do
    Repo.ensure_org_context(fn ->
      from(m in Membership,
        join: u in assoc(m, :user),
        where: m.organization_id == ^org_id and is_nil(u.totp_enabled_at)
      )
      |> Repo.aggregate(:count)
    end)
  end

  ## Membership

  def create_membership(attrs) do
    %Membership{}
    |> Membership.changeset(attrs)
    |> Repo.insert()
  end

  def list_organization_members(org_id) do
    from(m in Membership,
      where: m.organization_id == ^org_id,
      preload: [:user]
    )
    |> Repo.all()
  end

  @doc """
  The membership (user preloaded) of the org member with this email, or `nil`.
  `users.email` is `citext`, so the match is case-insensitive. Never reveals
  users outside `org_id`.
  """
  def get_member_by_email(org_id, email) when is_binary(email) do
    email = String.trim(email)

    from(m in Membership,
      join: u in assoc(m, :user),
      where: m.organization_id == ^org_id and u.email == ^email,
      preload: [user: u]
    )
    |> Repo.one()
  end

  @doc """
  Changes a member's role (to an assignable one; never to or from "owner").

  The row is re-read under a single-row lock (by id, within the membership's
  organization) so a struct from a stale list cannot update a vanished row or
  demote someone who became the owner meanwhile.

  Returns `{:ok, membership} | {:error, :invalid_role} | {:error, :target_is_owner} | {:error, :not_found} | {:error, Ecto.Changeset.t()}`
  (`:target_is_owner`: the fresh row is the owner's).
  """
  def update_membership_role(%Membership{} = membership, role) do
    if role in Membership.assignable_roles() do
      Repo.ensure_org_context(fn ->
        Repo.transaction(fn ->
          case lock_membership(membership) do
            nil -> Repo.rollback(:not_found)
            %Membership{role: "owner"} -> Repo.rollback(:target_is_owner)
            fresh -> update_locked_role(fresh, role)
          end
        end)
      end)
      |> AccessEvents.broadcast_on_ok(&[&1.user_id])
    else
      {:error, :invalid_role}
    end
  end

  defp update_locked_role(fresh, role) do
    case fresh |> Membership.changeset(%{role: role}) |> Repo.update() do
      {:ok, updated} -> updated
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  # Single-row FOR UPDATE on the membership itself (no collaborator rows, so no
  # new lock ordering); must run inside a transaction.
  defp lock_membership(%Membership{id: id, organization_id: org_id}) do
    Repo.one(
      from(m in Membership,
        where: m.id == ^id and m.organization_id == ^org_id,
        lock: "FOR UPDATE"
      )
    )
  end

  @doc """
  Whether `actor_user_id` may change/remove the given membership:
  not an owner, and not the actor themselves. False for a nil/non-membership.
  """
  def manageable_member?(%Membership{} = membership, actor_user_id),
    do: membership.role != "owner" and membership.user_id != actor_user_id

  def manageable_member?(_membership, _actor_user_id), do: false

  @doc """
  Owner-only: makes `target_user_id` the owner and demotes the actor to admin, atomically.

  Both writes are row-counted inside one transaction (re-checking role/org in the WHERE
  clause) so a concurrent change to either membership (e.g. the target being removed from
  the org between the pre-check and the write) rolls the whole transfer back instead of
  silently leaving the org with zero owners. That race surfaces as `{:error, :not_a_member}`.
  """
  def transfer_ownership(org_id, actor_user_id, target_user_id) do
    if actor_user_id == target_user_id do
      {:error, :same_user}
    else
      actor = get_user_membership(actor_user_id, org_id)
      target = get_user_membership(target_user_id, org_id)

      cond do
        is_nil(actor) or actor.role != "owner" -> {:error, :not_owner}
        is_nil(target) -> {:error, :not_a_member}
        true -> do_transfer(org_id, actor, target)
      end
    end
  end

  defp do_transfer(org_id, actor, target) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Ecto.Multi.new()
    |> Ecto.Multi.run(:lock, fn _repo, _ ->
      # Lock order everywhere: join-request rows, then membership rows (both in
      # one statement ORDER BY id, same as delete_membership/2), then
      # project-collaborator rows; project row, then its estimation rows. So a
      # concurrent removal cannot deadlock us.
      locked = lock_memberships(org_id, [actor.user_id, target.user_id])
      if map_size(locked) == 2, do: {:ok, :locked}, else: {:error, :stale}
    end)
    |> Ecto.Multi.update_all(
      :new_owner,
      from(m in Membership, where: m.id == ^target.id and m.organization_id == ^org_id),
      set: [role: "owner", updated_at: now]
    )
    |> Ecto.Multi.update_all(
      :previous_owner,
      from(m in Membership,
        where: m.id == ^actor.id and m.organization_id == ^org_id and m.role == "owner"
      ),
      set: [role: "admin", updated_at: now]
    )
    |> Ecto.Multi.run(:verify, fn _repo, changes -> verify_transfer_counts(changes) end)
    |> Repo.transaction()
    |> case do
      {:ok, _} ->
        {:ok,
         %{
           new_owner: get_user_membership(target.user_id, org_id),
           previous_owner: get_user_membership(actor.user_id, org_id)
         }}

      {:error, step, :stale, _} when step in [:lock, :verify] ->
        {:error, :not_a_member}

      {:error, _op, changeset, _} ->
        {:error, changeset}
    end
    |> AccessEvents.broadcast_on_ok(fn %{new_owner: new, previous_owner: previous} ->
      [new.user_id, previous.user_id]
    end)
  end

  defp verify_transfer_counts(%{new_owner: {n1, _}, previous_owner: {n2, _}}) do
    if n1 == 1 and n2 == 1, do: {:ok, :ok}, else: {:error, :stale}
  end

  @doc "Self-service leave. Refused for the org's only owner and for sole owners of any project."
  def leave_organization(user_id, org_id) do
    # The owner count and the removal must happen in one transaction with the
    # owner rows locked (FOR UPDATE): otherwise two owners leaving at the same
    # moment can both pass the "not the sole owner" check before either row is
    # deleted, and the org ends up with zero owners. remove_membership/3 opens
    # its own Repo.transaction + ensure_org_context checkout; nested inside an
    # already-open transaction, Ecto reuses the same connection, so this is safe.
    Repo.transaction(fn ->
      # One ordered query: the leaver's row plus every owner row of the org,
      # locked before the project owner rows (same order as delete_membership/2).
      locked =
        from(m in Membership,
          where: m.organization_id == ^org_id and (m.user_id == ^user_id or m.role == "owner"),
          order_by: m.id,
          lock: "FOR UPDATE"
        )
        |> Repo.all()

      case Enum.find(locked, &(&1.user_id == user_id)) do
        nil ->
          Repo.rollback(:not_a_member)

        membership ->
          owners = Enum.filter(locked, &(&1.role == "owner"))

          # Same locks as Portfolio.remove_collaborator/1, so the sole-project-owner
          # check below cannot race a concurrent owner removal/demotion.
          _locked = Estimate.Portfolio.lock_owner_rows_of_projects_owned_by(user_id, org_id)

          cond do
            membership.role == "owner" and length(owners) == 1 ->
              Repo.rollback(:sole_owner)

            Estimate.Portfolio.list_sole_owned_projects(user_id, org_id) != [] ->
              Repo.rollback(:sole_project_owner)

            true ->
              case remove_membership(membership, %{}, true) do
                {:ok, m} -> m
                {:error, reason} -> Repo.rollback(reason)
              end
          end
      end
    end)
    # After the OUTER transaction committed (remove_membership/3 ran nested in it).
    |> AccessEvents.broadcast_on_ok(&[&1.user_id])
  end

  @doc "Number of owners in `org_id`."
  def count_owners(org_id) do
    from(m in Membership, where: m.organization_id == ^org_id and m.role == "owner")
    |> Repo.aggregate(:count)
  end

  @doc """
  Deletes membership with optional ownership reassignment.
  `reassignments` is a map of `%{project_id => new_owner_user_id}`.
  Validates all project_ids belong to the org and all new owners are org members.

  The row is re-read under lock: if it is the owner's NOW (the caller's struct may be
  stale, e.g. ownership was transferred meanwhile) nothing is deleted and
  `{:error, :target_is_owner}` is returned. An owner leaves through `leave_organization/2`.
  """
  def delete_membership(%Membership{} = membership, reassignments \\ %{})
      when is_map(reassignments) do
    membership
    |> remove_membership(reassignments, false)
    # the removed user, and every user who was made owner of a project
    |> AccessEvents.broadcast_on_ok(&[&1.user_id | Map.values(reassignments)])
  end

  # `allow_owner?`: only leave_organization/2 (which has already checked that
  # another owner remains) may remove an owner's row.
  defp remove_membership(%Membership{} = membership, reassignments, allow_owner?) do
    Repo.ensure_org_context(fn ->
      org_id = membership.organization_id
      removed_user_id = membership.user_id

      org_project_ids =
        from(p in Project, where: p.organization_id == ^org_id, select: p.id)

      # Lock the owner rows first, then validate: the "is the removed user a
      # sole project owner?" decision must not race
      # Portfolio.remove_collaborator/1 / update_collaborator_role/2.
      multi =
        Ecto.Multi.new()
        |> Ecto.Multi.run(:validate, fn _repo, _ ->
          # Lock order everywhere: join-request rows, then membership rows, then
          # project-collaborator rows; project row, then its estimation rows.
          locked = lock_memberships(org_id, [removed_user_id | Map.values(reassignments)])

          _locked =
            Estimate.Portfolio.lock_owner_rows_of_projects_owned_by(removed_user_id, org_id)

          # The locked row must be THIS membership: a removed-and-re-invited user
          # has a new row id, and the delete below is by primary key.
          case Map.get(locked, removed_user_id) do
            %Membership{id: id, role: "owner"} when id == membership.id and not allow_owner? ->
              {:error, :target_is_owner}

            %Membership{id: id} when id == membership.id ->
              member_ids = locked |> Map.delete(removed_user_id) |> Map.keys() |> MapSet.new()

              with :ok <-
                     validate_reassignments(reassignments, org_id, removed_user_id, member_ids),
                   do: {:ok, :valid}

            _ ->
              # the membership was deleted concurrently
              {:error, :not_found}
          end
        end)

      multi =
        reassignments
        |> Enum.reduce(multi, fn {project_id, new_owner_id}, multi ->
          Ecto.Multi.run(multi, {:reassign, project_id}, fn _repo, _ ->
            upsert_owner(project_id, new_owner_id)
          end)
        end)
        |> Ecto.Multi.delete_all(
          :collaborators,
          from(pc in ProjectCollaborator,
            where: pc.user_id == ^removed_user_id and pc.project_id in subquery(org_project_ids)
          )
        )
        |> Ecto.Multi.run(:revoke_mcp_key, fn _repo, _changes ->
          # Otherwise a rejoin silently resurrects the old key (verify_api_key
          # rejects while removed, but the row outlives the membership).
          # An admin deleting ANOTHER user's key row hits the mcp_api_keys
          # own-key RLS policy (user_id = current_user_id()), which would
          # silently filter this out under the acting admin's org context —
          # bypass via without_rls, same system-level escape hatch as
          # MCP.verify_api_key/1. Delete directly rather than through
          # MCP.revoke_api_key/2: that function wraps itself in
          # ensure_org_context, which would re-set the blocking role/context
          # right back inside this without_rls block.
          Repo.without_rls(fn ->
            Repo.delete_all(
              from(k in APIKey,
                where: k.user_id == ^removed_user_id and k.organization_id == ^org_id
              )
            )

            OAuth.revoke_for_membership(removed_user_id, org_id)
          end)

          {:ok, :revoked}
        end)
        |> Ecto.Multi.delete(:membership, membership)

      case Repo.transaction(multi) do
        {:ok, %{membership: m}} -> {:ok, m}
        {:error, _op, changeset, _} -> {:error, changeset}
      end
    end)
  end

  defp validate_reassignments(reassignments, org_id, removed_user_id, member_ids) do
    sole_owned_ids =
      Estimate.Portfolio.list_sole_owned_projects(removed_user_id, org_id)
      |> Enum.map(fn {p, _count} -> p.id end)
      |> MapSet.new()

    mapped_ids = reassignments |> Map.keys() |> MapSet.new()
    project_ids = Map.keys(reassignments)
    new_owner_ids = reassignments |> Map.values() |> Enum.uniq()

    org_project_ids =
      from(p in Project,
        where: p.id in ^project_ids and p.organization_id == ^org_id,
        select: p.id
      )
      |> Repo.all()
      |> MapSet.new()

    cond do
      not MapSet.subset?(sole_owned_ids, mapped_ids) ->
        {:error, :incomplete_reassignment}

      Enum.any?(project_ids, &(not MapSet.member?(org_project_ids, &1))) ->
        {:error, :invalid_project}

      Enum.any?(new_owner_ids, &(&1 == removed_user_id)) ->
        {:error, :self_reassignment}

      Enum.any?(new_owner_ids, &(not MapSet.member?(member_ids, &1))) ->
        {:error, :invalid_member}

      true ->
        :ok
    end
  end

  # FOR UPDATE, ordered by id, on the membership rows of `user_ids` (must run
  # inside the transaction): none of them can be removed from the org until it
  # ends. Returns `%{user_id => %Membership{}}` for those that really are members. Non-UUID ids are
  # dropped before the query (they are simply not members).
  defp lock_memberships(org_id, user_ids) do
    castable = user_ids |> Enum.uniq() |> Enum.filter(&match?({:ok, _}, Ecto.UUID.cast(&1)))

    from(m in Membership,
      where: m.organization_id == ^org_id and m.user_id in ^castable,
      order_by: m.id,
      select: {m.user_id, m},
      lock: "FOR UPDATE"
    )
    |> Repo.all()
    |> Map.new()
  end

  defp upsert_owner(project_id, user_id) do
    case Repo.get_by(ProjectCollaborator, project_id: project_id, user_id: user_id) do
      nil ->
        %ProjectCollaborator{}
        |> ProjectCollaborator.changeset(%{
          project_id: project_id,
          user_id: user_id,
          role: "owner"
        })
        |> Repo.insert()

      existing ->
        existing
        |> ProjectCollaborator.changeset(%{role: "owner"})
        |> Repo.update()
    end
  end

  ## Invites

  def create_invite(org_id, attrs, invited_by_id) do
    %Invite{}
    |> Invite.changeset(
      Map.merge(attrs, %{organization_id: org_id, invited_by_id: invited_by_id})
    )
    |> Repo.insert()
  end

  def get_valid_invite_by_token(token) do
    invite =
      from(i in Invite,
        where: i.token == ^token,
        preload: [:organization]
      )
      |> Repo.one()

    if invite && Invite.valid?(invite), do: invite
  end

  @doc "Composable Ecto.Multi steps for accepting an invite; user resolved via `user_getter`."
  def invite_acceptance_multi(%Invite{} = invite, user_getter) when is_function(user_getter, 1) do
    Ecto.Multi.new()
    |> Ecto.Multi.run(:check_invite, fn _repo, changes ->
      user = user_getter.(changes)

      cond do
        not Invite.valid?(invite) -> {:error, :expired}
        invite.email != nil and invite.email != user.email -> {:error, :email_mismatch}
        get_user_membership(user.id, invite.organization_id) -> {:error, :already_member}
        true -> {:ok, user}
      end
    end)
    |> Ecto.Multi.run(:lock_join_requests, fn _repo, %{check_invite: user} ->
      # Lock order everywhere: join-request rows, then membership rows, then
      # project-collaborator rows (approve_join_request/2 takes them in this
      # order). Requester side: the accepting user is not a member yet, so the
      # lock runs past RLS with both ids fixed (under RLS it would lock nothing).
      locked =
        Repo.without_rls(fn ->
          Repo.all(
            from(jr in pending_join_requests_query(user.id, invite.organization_id),
              order_by: jr.id,
              select: jr.id,
              lock: "FOR UPDATE"
            )
          )
        end)

      {:ok, locked}
    end)
    |> Ecto.Multi.run(:claim, fn repo, _ ->
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      case repo.update_all(
             from(i in Invite,
               where: i.id == ^invite.id and is_nil(i.accepted_at) and i.expires_at > ^now
             ),
             set: [accepted_at: now]
           ) do
        {1, _} -> {:ok, :claimed}
        _ -> {:error, :expired}
      end
    end)
    |> Ecto.Multi.insert(:membership, fn %{check_invite: user} ->
      Membership.changeset(%Membership{}, %{
        user_id: user.id,
        organization_id: invite.organization_id,
        role: invite.role
      })
    end)
    |> Ecto.Multi.run(:resolve_join_requests, fn _repo, %{check_invite: user} ->
      # An admin's invite is a pre-approval: resolve any pending join request
      # so it can't linger and make approve_join_request collide with the
      # membership created here. Requester side: the accepting user has no
      # organization context, so it runs past RLS with both ids fixed.
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {count, _} =
        Repo.without_rls(fn ->
          Repo.update_all(
            pending_join_requests_query(user.id, invite.organization_id),
            set: [
              status: "approved",
              reviewed_by_id: invite.invited_by_id,
              reviewed_at: now,
              updated_at: now
            ]
          )
        end)

      {:ok, count}
    end)
  end

  def accept_invite(%Invite{} = invite, %{id: _, email: _} = user) do
    invite
    |> invite_acceptance_multi(fn _ -> user end)
    |> Repo.transaction()
    |> case do
      {:ok, result} ->
        org = get_organization!(invite.organization_id)
        set_2fa_deadline_if_needed(result.membership, org)
        {:ok, result}

      {:error, :check_invite, reason, _} ->
        {:error, reason}

      {:error, :claim, :expired, _} ->
        {:error, :expired}

      {:error, _op, changeset, _} ->
        {:error, changeset}
    end
  end

  def list_organization_invites(org_id) do
    from(i in Invite,
      where: i.organization_id == ^org_id and is_nil(i.accepted_at),
      preload: [:invited_by]
    )
    |> Repo.all()
  end

  def create_invite_code(org_id, role, invited_by_id) do
    %Invite{}
    |> Invite.code_changeset(%{
      organization_id: org_id,
      role: role,
      invited_by_id: invited_by_id
    })
    |> Repo.insert()
  end

  def get_valid_invite_by_code(code) when is_binary(code) do
    code = String.upcase(String.trim(code))

    invite =
      from(i in Invite,
        where: i.code == ^code,
        preload: [:organization]
      )
      |> Repo.one()

    if invite && Invite.valid?(invite), do: invite
  end

  def get_valid_invite_by_code(_), do: nil

  def delete_invite(%Invite{} = invite) do
    Repo.delete(invite)
  end

  ## Join Requests
  #
  # join_requests has one RLS policy: admins of the current organization only
  # (read and write). Admin-side functions run in the organization context
  # (Repo.ensure_org_context/1), so the database enforces the organization and
  # the live admin role. Requester-side functions run for a user who is not a
  # member yet (no organization context exists for them): Repo.without_rls/1
  # with the user id and organization id fixed in the statement.

  @doc "Requester side: files `user_id`'s pending request to join `org_id`."
  def create_join_request(user_id, org_id) do
    changeset =
      JoinRequest.changeset(%JoinRequest{}, %{user_id: user_id, organization_id: org_id})

    Repo.without_rls(fn -> Repo.insert(changeset) end)
  end

  @doc "Requester side: `user_id`'s pending request to join `org_id`, or `nil` (also for a malformed id)."
  def get_pending_join_request(user_id, org_id) do
    with {:ok, user_id} <- Ecto.UUID.cast(user_id),
         {:ok, org_id} <- Ecto.UUID.cast(org_id) do
      Repo.without_rls(fn -> Repo.one(pending_join_requests_query(user_id, org_id)) end)
    else
      :error -> nil
    end
  end

  defp pending_join_requests_query(user_id, org_id) do
    from(jr in JoinRequest,
      where: jr.user_id == ^user_id and jr.organization_id == ^org_id and jr.status == "pending"
    )
  end

  @doc """
  Approves a pending join request. The row is re-read under lock first (before
  anything else is touched), so a struct read before another admin approved or
  rejected the request, or before it was deleted, cannot be approved a second
  time: answers `{:error, :not_pending}`. Admin side: in the organization
  context the lock finds no row unless the caller is a live admin of the
  request's organization, so a caller demoted (or of another organization)
  gets the same `{:error, :not_pending}` and nothing is written.
  """
  def approve_join_request(%JoinRequest{id: id}, reviewer_id) do
    Repo.ensure_org_context(fn -> do_approve_join_request(id, reviewer_id) end)
  end

  defp do_approve_join_request(id, reviewer_id) do
    Ecto.Multi.new()
    |> Ecto.Multi.run(:locked_request, fn _repo, _ ->
      case lock_pending_join_request(id) do
        %JoinRequest{} = locked -> {:ok, locked}
        nil -> {:error, :not_pending}
      end
    end)
    |> Ecto.Multi.run(:request, fn _repo, %{locked_request: request} ->
      request |> JoinRequest.review_changeset("approved", reviewer_id) |> Repo.update()
    end)
    |> Ecto.Multi.run(:existing_membership, fn _repo, %{locked_request: request} ->
      # The requester may have become a member since requesting (e.g. redeemed
      # an invite code) — approving must resolve the request, not fail on the
      # memberships unique index.
      {:ok, get_user_membership(request.user_id, request.organization_id)}
    end)
    |> Ecto.Multi.run(:membership, fn _repo,
                                      %{locked_request: request, existing_membership: existing} ->
      case existing do
        nil ->
          create_membership(%{
            user_id: request.user_id,
            organization_id: request.organization_id,
            role: "member"
          })

        %Membership{} = membership ->
          {:ok, membership}
      end
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{existing_membership: nil, locked_request: request} = result} ->
        org = get_organization!(request.organization_id)
        set_2fa_deadline_if_needed(result.membership, org)
        {:ok, result}

      {:ok, result} ->
        {:ok, result}

      {:error, :locked_request, :not_pending, _} ->
        {:error, :not_pending}

      {:error, _op, changeset, _} ->
        {:error, changeset}
    end
  end

  defp lock_pending_join_request(id) do
    Repo.one(
      from(jr in JoinRequest, where: jr.id == ^id and jr.status == "pending", lock: "FOR UPDATE")
    )
  end

  @doc """
  Rejects a pending join request. The row is re-read under lock, so a struct
  read before another admin approved/rejected it (or before it was deleted)
  cannot overwrite that outcome: answers `{:error, :not_pending}` — as it does
  for a caller who is not a live admin of the request's organization.
  """
  def reject_join_request(%JoinRequest{id: id}, reviewer_id) do
    Repo.ensure_org_context(fn ->
      Repo.transaction(fn ->
        locked = lock_pending_join_request(id)

        with %JoinRequest{} <- locked,
             {:ok, rejected} <-
               locked |> JoinRequest.review_changeset("rejected", reviewer_id) |> Repo.update() do
          rejected
        else
          nil -> Repo.rollback(:not_pending)
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)
    end)
  end

  @doc "Admin side: the organization's pending requests, requesters preloaded."
  def list_pending_join_requests(org_id) do
    Repo.ensure_org_context(fn ->
      from(jr in JoinRequest,
        where: jr.organization_id == ^org_id and jr.status == "pending",
        preload: [:user]
      )
      |> Repo.all()
    end)
  end

  @doc """
  Admin side: the organization's join request with this id, or `nil` (unknown,
  foreign or malformed id, or the caller is not an admin of the organization).
  """
  def get_join_request(id, org_id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        Repo.ensure_org_context(fn ->
          Repo.one(
            from(jr in JoinRequest, where: jr.id == ^uuid and jr.organization_id == ^org_id)
          )
        end)

      :error ->
        nil
    end
  end

  def get_join_request!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(jr in JoinRequest, where: jr.id == ^id and jr.organization_id == ^org_id)
      |> Repo.one!()
    end)
  end
end
