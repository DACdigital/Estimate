defmodule Estimate.Accounts do
  @moduledoc """
  The Accounts context handles users, sessions, authentication, and org registration.
  Organization management is in `Estimate.Organizations`.
  Currency management is in `Estimate.Organizations.Currencies`.
  """

  import Ecto.Query
  alias Estimate.MCP.OAuth
  alias Estimate.Organizations.Currencies
  alias Estimate.Repo

  alias Estimate.Accounts.{
    Currency,
    Membership,
    Organization,
    RoleTemplate,
    RoleTemplateRate,
    User,
    UserToken
  }

  @dialyzer :no_opaque

  ## User queries

  def get_user!(id), do: Repo.get!(User, id)

  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = get_user_by_email(email)
    if User.valid_password?(user, password), do: user
  end

  ## Registration with organization

  def register_user_with_organization(user_attrs, org_attrs) do
    Ecto.Multi.new()
    |> Ecto.Multi.insert(:user, User.registration_changeset(%User{}, user_attrs))
    |> Ecto.Multi.insert(:organization, Organization.changeset(%Organization{}, org_attrs))
    |> Ecto.Multi.insert(:membership, fn %{user: user, organization: org} ->
      Membership.changeset(%Membership{}, %{
        user_id: user.id,
        organization_id: org.id,
        role: "owner"
      })
    end)
    |> seed_org_defaults()
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user, organization: org, membership: membership}} ->
        {:ok, %{user: user, organization: org, membership: membership}}

      {:error, failed_op, changeset, _} ->
        {:error, failed_op, changeset}
    end
  end

  @doc """
  Atomically registers a user and accepts a pending invite (user rolled back if invite step fails).
  """
  def register_user_and_accept_invite(user_attrs, %Estimate.Accounts.Invite{} = invite) do
    Ecto.Multi.new()
    |> Ecto.Multi.insert(:user, User.registration_changeset(%User{}, user_attrs))
    |> Ecto.Multi.merge(fn %{user: user} ->
      Estimate.Organizations.invite_acceptance_multi(invite, fn _ -> user end)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user, membership: membership}} ->
        org = Estimate.Organizations.get_organization!(invite.organization_id)
        Estimate.Organizations.set_2fa_deadline_if_needed(membership, org)
        {:ok, user}

      {:error, :user, changeset, _} ->
        {:error, changeset}

      {:error, :check_invite, reason, _} ->
        {:error, reason}

      {:error, :claim, :expired, _} ->
        {:error, :expired}

      {:error, _op, changeset, _} ->
        {:error, changeset}
    end
  end

  @doc """
  Atomically registers a user and creates a pending join request for an organization.
  """
  def register_user_and_request_join(user_attrs, org_id) do
    Ecto.Multi.new()
    |> Ecto.Multi.insert(:user, User.registration_changeset(%User{}, user_attrs))
    |> Ecto.Multi.run(:join_request, fn _repo, %{user: user} ->
      Estimate.Organizations.create_join_request(user.id, org_id)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user}} -> {:ok, user}
      {:error, :user, changeset, _} -> {:error, changeset}
      {:error, :join_request, changeset, _} -> {:error, changeset}
    end
  end

  @doc """
  Creates an organization with the given user as owner.
  Also seeds default currencies and role templates.
  """
  def create_organization_with_owner(org_attrs, user_id) do
    Ecto.Multi.new()
    |> Ecto.Multi.insert(:organization, Organization.changeset(%Organization{}, org_attrs))
    |> Ecto.Multi.insert(:membership, fn %{organization: org} ->
      Membership.changeset(%Membership{}, %{
        user_id: user_id,
        organization_id: org.id,
        role: "owner"
      })
    end)
    |> seed_org_defaults()
    |> Repo.transaction()
    |> case do
      {:ok, %{organization: org}} -> {:ok, org}
      {:error, _failed_op, changeset, _} -> {:error, changeset}
    end
  end

  defp seed_org_defaults(multi) do
    multi
    |> Ecto.Multi.run(:set_org_context, fn _repo, %{organization: org} ->
      # Sets the org GUC transaction-locally WITHOUT touching Repo's
      # `:rls_ctx` marker. Safe only because this runs outside any
      # `with_org_context` (OrganizationLive is not org-scoped); if org
      # creation ever moves under an org-scoped route, wrap the seeding in
      # `Repo.with_org_context(org.id, ...)` instead.
      Repo.query!("SELECT set_config('app.current_org_id', $1, true)", [org.id])
      {:ok, :context_set}
    end)
    |> Ecto.Multi.run(:currencies, fn _repo, %{organization: org} ->
      case seed_default_currencies(org.id) do
        :ok -> {:ok, :seeded}
        {:error, changeset} -> {:error, changeset}
      end
    end)
    |> Ecto.Multi.run(:role_templates, fn _repo, %{organization: org} ->
      case seed_default_role_templates(org.id) do
        :ok -> {:ok, :seeded}
        {:error, changeset} -> {:error, changeset}
      end
    end)
  end

  def find_or_create_oauth_user(%{email: email} = attrs) do
    case get_user_by_email(email) do
      %User{} = user ->
        {:ok, user}

      nil ->
        %User{}
        |> User.oauth_registration_changeset(attrs)
        |> Repo.insert()
    end
  end

  def register_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  def change_user_registration(%User{} = user, attrs \\ %{}) do
    User.registration_changeset(user, attrs, hash_password: false, validate_email: false)
  end

  ## Last org + activity tracking

  def touch_user_activity(%User{last_org_id: org_id} = user, org_id) do
    maybe_touch_last_active(user)
  end

  def touch_user_activity(%User{} = user, org_id) do
    now = DateTime.utc_now(:second)

    Repo.without_rls(fn ->
      user
      |> Ecto.Changeset.change(last_org_id: org_id, last_active_at: now)
      |> Repo.update()
    end)
  end

  defp maybe_touch_last_active(%User{} = user) do
    now = DateTime.utc_now(:second)

    if is_nil(user.last_active_at) or DateTime.diff(now, user.last_active_at, :minute) >= 15 do
      Repo.without_rls(fn ->
        user |> Ecto.Changeset.change(last_active_at: now) |> Repo.update()
      end)
    else
      :ok
    end
  end

  ## Session

  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  def delete_user_session_token(token) do
    Repo.delete_all(UserToken.by_token_and_context_query(token, "session"))
    :ok
  end

  ## Confirmation

  def deliver_user_confirmation_instructions(%User{} = user, confirmation_url_fun)
      when is_function(confirmation_url_fun, 1) do
    if user.confirmed_at do
      {:error, :already_confirmed}
    else
      {encoded_token, user_token} = UserToken.build_email_token(user, "confirm")
      Repo.insert!(user_token)
      {:ok, encoded_token}
    end
  end

  def confirm_user(token) do
    with {:ok, query} <- UserToken.verify_email_token_query(token, "confirm"),
         %User{} = user <- Repo.one(query),
         {:ok, %{user: user}} <- Repo.transaction(confirm_user_multi(user)) do
      {:ok, user}
    else
      _ -> :error
    end
  end

  defp confirm_user_multi(user) do
    Ecto.Multi.new()
    |> Ecto.Multi.update(:user, User.confirm_changeset(user))
    |> Ecto.Multi.delete_all(:tokens, UserToken.by_user_and_contexts_query(user, ["confirm"]))
  end

  ## Reset password

  def deliver_user_reset_password_instructions(%User{} = user, reset_password_url_fun)
      when is_function(reset_password_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "reset_password")
    Repo.insert!(user_token)
    {:ok, encoded_token}
  end

  def get_user_by_reset_password_token(token) do
    with {:ok, query} <- UserToken.verify_email_token_query(token, "reset_password"),
         %User{} = user <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  def reset_user_password(user, attrs) do
    user
    |> User.password_changeset(attrs)
    |> update_password_and_delete_tokens(user)
  end

  ## Settings — Name

  def change_user_name(user, attrs \\ %{}) do
    User.name_changeset(user, attrs)
  end

  def update_user_name(user, attrs) do
    user
    |> User.name_changeset(attrs)
    |> Repo.update()
  end

  ## Settings — Password (OAuth users, no current-password check)

  def set_user_password(user, attrs, opts \\ []) do
    user
    |> User.password_changeset(attrs)
    |> update_password_and_delete_tokens(user, opts)
  end

  ## Settings — Email

  def change_user_email(user, attrs \\ %{}) do
    User.email_changeset(user, attrs, validate_email: false)
  end

  def apply_user_email(user, password, attrs) do
    user
    |> User.email_changeset(attrs)
    |> User.validate_current_password(password)
    |> Ecto.Changeset.apply_action(:update)
  end

  def change_user_password(user, attrs \\ %{}) do
    User.password_changeset(user, attrs, hash_password: false)
  end

  @doc """
  Changes the password after checking the current one, deletes every token of
  the user and closes the LiveViews of every deleted session.

  Option `:except_session` is the raw token of the session a LiveView is acting
  from: its "disconnect" is NOT sent here, the caller sends it with
  `disconnect_session/1` after its reply went out.
  """
  def update_user_password(user, password, attrs, opts \\ []) do
    user
    |> User.password_changeset(attrs)
    |> User.validate_current_password(password)
    |> update_password_and_delete_tokens(user, opts)
  end

  defp update_password_and_delete_tokens(changeset, user, opts \\ []) do
    Ecto.Multi.new()
    |> Ecto.Multi.update(:user, changeset)
    |> Ecto.Multi.delete_all(
      :tokens,
      from(t in UserToken.by_user_and_contexts_query(user, :all), select: {t.context, t.token})
    )
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user, tokens: {_count, deleted}}} ->
        OAuth.revoke_all_for_user(user.id)
        disconnect_sessions(deleted, Keyword.get(opts, :except_session))
        {:ok, user}

      {:error, :user, changeset, _} ->
        {:error, changeset}
    end
  end

  # Closes the LiveViews of every deleted session (the acting one included: a
  # stolen cookie shares its session id), exactly as logout does for one.
  # Session tokens are stored raw. Runs after the commit. A LiveView caller
  # passes its own token as `except_session`: broadcasting from inside the
  # acting LiveView would stop its transport before the event's reply (the
  # redirect and flash) is delivered, so it calls `disconnect_session/1` itself
  # afterwards.
  defp disconnect_sessions(deleted_tokens, except_session) do
    for {"session", token} <- deleted_tokens, token != except_session do
      disconnect_session(token)
    end

    :ok
  end

  @doc "Closes the LiveViews of the session with this raw token."
  def disconnect_session(token) do
    topic = UserToken.live_socket_id(token)

    _ =
      Phoenix.PubSub.broadcast(Estimate.PubSub, topic, %Phoenix.Socket.Broadcast{
        topic: topic,
        event: "disconnect",
        payload: %{}
      })

    :ok
  end

  ## Role Templates

  def list_role_templates(org_id) do
    Repo.ensure_org_context(fn ->
      from(rt in RoleTemplate,
        where: rt.organization_id == ^org_id,
        preload: [rates: :currency],
        order_by: [asc: rt.position, asc: rt.name]
      )
      |> Repo.all()
    end)
  end

  def get_role_template!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(rt in RoleTemplate, where: rt.id == ^id and rt.organization_id == ^org_id)
      |> Repo.one!()
      |> Repo.preload(rates: :currency)
    end)
  end

  @doc "The organization's role template with this id (rates preloaded), or `nil` (unknown, foreign or malformed id)."
  def get_role_template(id, org_id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        Repo.ensure_org_context(fn ->
          from(rt in RoleTemplate, where: rt.id == ^uuid and rt.organization_id == ^org_id)
          |> Repo.one()
          |> Repo.preload(rates: :currency)
        end)

      :error ->
        nil
    end
  end

  def list_role_templates_by_ids(template_ids) when is_list(template_ids) do
    Repo.ensure_org_context(fn ->
      from(rt in RoleTemplate,
        where: rt.id in ^template_ids,
        preload: [rates: :currency],
        order_by: [asc: rt.position, asc: rt.name]
      )
      |> Repo.all()
    end)
  end

  def create_role_template(org_id, attrs) do
    Repo.ensure_org_context(fn ->
      next_position =
        from(rt in RoleTemplate,
          where: rt.organization_id == ^org_id,
          select: coalesce(max(rt.position), -1) + 1
        )
        |> Repo.one()

      %RoleTemplate{}
      |> RoleTemplate.changeset(
        attrs
        |> Map.put("organization_id", org_id)
        |> Map.put("position", next_position)
      )
      |> Repo.insert()
      |> case do
        {:ok, template} -> {:ok, Repo.preload(template, rates: :currency)}
        error -> error
      end
    end)
  end

  def update_role_template(%RoleTemplate{} = template, attrs) do
    Repo.ensure_org_context(fn ->
      template
      |> RoleTemplate.changeset(attrs)
      |> Repo.update()
      |> case do
        {:ok, template} -> {:ok, Repo.preload(template, [rates: :currency], force: true)}
        error -> error
      end
    end)
  end

  def delete_role_template(%RoleTemplate{} = template) do
    Repo.ensure_org_context(fn ->
      Repo.delete(template)
    end)
  end

  def reorder_role_templates(org_id, ids),
    do: Repo.reorder_children(RoleTemplate, :organization_id, org_id, ids)

  def change_role_template(%RoleTemplate{} = template, attrs \\ %{}) do
    RoleTemplate.changeset(template, attrs)
  end

  ## Role Template Rates

  def get_role_template_rate!(id, org_id) do
    Repo.ensure_org_context(fn ->
      from(r in RoleTemplateRate,
        join: rt in RoleTemplate,
        on: r.role_template_id == rt.id,
        where: r.id == ^id and rt.organization_id == ^org_id
      )
      |> Repo.one!()
    end)
  end

  @doc "The rate with this id of one of the organization's role templates, or `nil` (unknown, foreign or malformed id)."
  def find_role_template_rate(id, org_id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        Repo.ensure_org_context(fn ->
          from(r in RoleTemplateRate,
            join: rt in RoleTemplate,
            on: r.role_template_id == rt.id,
            where: r.id == ^uuid and rt.organization_id == ^org_id
          )
          |> Repo.one()
        end)

      :error ->
        nil
    end
  end

  def get_role_template_rate(template_id, currency_id) do
    Repo.ensure_org_context(fn ->
      Repo.get_by(RoleTemplateRate, role_template_id: template_id, currency_id: currency_id)
    end)
  end

  @doc """
  Creates a rate for a template in a currency. Both must belong to `org_id`,
  otherwise `{:error, :not_found}` (a forged, foreign or malformed id answers like an
  unknown one).
  """
  def create_role_template_rate(org_id, template_id, currency_id, hourly_rate) do
    Repo.ensure_org_context(fn ->
      if get_role_template(template_id, org_id) && Currencies.get_currency(currency_id, org_id) do
        %RoleTemplateRate{}
        |> RoleTemplateRate.changeset(%{
          role_template_id: template_id,
          currency_id: currency_id,
          hourly_rate: hourly_rate
        })
        |> Repo.insert()
      else
        {:error, :not_found}
      end
    end)
  end

  def update_role_template_rate(%RoleTemplateRate{} = rate, attrs) do
    Repo.ensure_org_context(fn ->
      rate
      |> RoleTemplateRate.changeset(attrs)
      |> Repo.update()
    end)
  end

  def delete_role_template_rate(%RoleTemplateRate{} = rate) do
    Repo.ensure_org_context(fn -> Repo.delete(rate) end)
  end

  ## Seeding (used during org creation)

  def seed_default_currencies(org_id) do
    with {:ok, _} <-
           Repo.insert_each(Currency.default_currencies(), fn attrs ->
             Currency.changeset(%Currency{}, Map.put(attrs, :organization_id, org_id))
           end) do
      :ok
    end
  end

  def seed_default_role_templates(org_id) do
    main_currency = Currencies.get_main_currency(org_id)
    defaults = RoleTemplate.default_templates()

    with {:ok, templates} <-
           Repo.insert_each(defaults, fn attrs ->
             RoleTemplate.changeset(%RoleTemplate{}, %{
               name: attrs.name,
               abbreviation: attrs.abbreviation,
               position: attrs.position,
               pm_overhead: attrs.pm_overhead,
               qa_overhead: attrs.qa_overhead,
               risk_buffer: attrs.risk_buffer,
               organization_id: org_id
             })
           end) do
      defaults
      |> Enum.zip(templates)
      |> Repo.each_ok(fn {attrs, template} ->
        maybe_create_template_rate(template, main_currency, attrs.default_rate)
      end)
    end
  end

  defp maybe_create_template_rate(_template, nil, _rate), do: :ok

  defp maybe_create_template_rate(template, currency, default_rate) do
    %RoleTemplateRate{}
    |> RoleTemplateRate.changeset(%{
      role_template_id: template.id,
      currency_id: currency.id,
      hourly_rate: Decimal.new(default_rate)
    })
    |> Repo.insert()
    |> case do
      {:ok, _} -> :ok
      {:error, changeset} -> {:error, changeset}
    end
  end
end
