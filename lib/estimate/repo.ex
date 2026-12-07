defmodule Estimate.Repo do
  use Ecto.Repo,
    otp_app: :estimate,
    adapter: Ecto.Adapters.Postgres

  import Ecto.Query
  require Logger

  # ---------------------------------------------------------------------------
  # Init — skip after_connect during migrations so DDL runs as superuser
  # ---------------------------------------------------------------------------

  @impl true
  def init(_type, config) do
    if skip_after_connect?() do
      {:ok, Keyword.delete(config, :after_connect)}
    else
      {:ok, config}
    end
  end

  # Skip SET ROLE during migrations (DDL runs as the table-owning login role) and tests
  # (run as postgres by default; tests opt into RLS via DataCase.setup_rls/1).
  # `setup` is the `mix setup` alias (it runs ecto.setup), but System.argv/0 only
  # carries the top-level task name, so it must be listed explicitly.
  defp skip_after_connect? do
    Application.get_env(:estimate, :env) == :test or
      System.get_env("SKIP_RLS_ROLE") == "true" or
      System.argv()
      |> Enum.any?(
        &(&1 in ~w(setup ecto.migrate ecto.rollback ecto.reset ecto.setup ecto.create ecto.drop))
      )
  end

  # ---------------------------------------------------------------------------
  # prepare_query — app-level org scoping (defense-in-depth alongside RLS)
  # ---------------------------------------------------------------------------

  @impl true
  def prepare_query(_operation, query, opts) do
    case Keyword.get(opts, :org_id) do
      nil -> {query, opts}
      org_id -> {from(r in query, where: r.organization_id == ^org_id), opts}
    end
  end

  # ---------------------------------------------------------------------------
  # Connection lifecycle
  # ---------------------------------------------------------------------------

  @doc """
  Postgrex after_connect callback. Called once per new DB connection.
  Sets the non-superuser `estimate_app` role (subject to RLS policies)
  and clears any stale org context.

  Skipped during migrations (via init/2) so DDL runs as superuser.
  """
  def after_connect(conn) do
    Postgrex.query!(conn, "SET ROLE estimate_app", [])
    Postgrex.query!(conn, "SELECT set_config('app.current_org_id', '', false)", [])
    Postgrex.query!(conn, "SELECT set_config('app.current_user_id', '', false)", [])
  end

  # ---------------------------------------------------------------------------
  # Org-scoped RLS API
  # ---------------------------------------------------------------------------

  @doc """
  Stores org_id in the process dictionary. Called once per LiveView mount.
  Context functions use `ensure_org_context/1` to automatically wrap
  DB operations with the correct RLS context.
  """
  def put_org_id(org_id) when is_binary(org_id) do
    Process.put(:rls_org_id, org_id)
  end

  @doc """
  Stores user_id in the process dictionary. Called once per LiveView mount.
  Used by with_org_context to set RLS user context for collaborator policies.
  """
  def put_user_id(user_id) when is_binary(user_id) do
    Process.put(:rls_user_id, user_id)
  end

  @doc """
  Checks out a connection, assumes the `estimate_app` role and pins the RLS
  org (and user) context for the duration of `fun`.

  Three statements per call: capture prior state, set role+org+user in one
  `SELECT set_config(...)`, restore. A call nested inside another
  `with_org_context` on the same process with the *same* `{org_id, user_id}`
  runs `fun` directly with zero statements — `checkout/1` pins the connection
  to this process, so the outer context is still in force. A nested call with
  a different context runs the full path and restores the outer one.

  State-neutral: pooled connections never check back in polluted.
  """
  def with_org_context(org_id, fun) when is_binary(org_id) and is_function(fun, 0) do
    user_id = Process.get(:rls_user_id)
    ctx = {org_id, user_id}

    case Process.get(:rls_ctx) do
      ^ctx -> fun.()
      prev_ctx -> enter_org_context(ctx, prev_ctx, fun)
    end
  end

  # `set_config('role', ...)` is SET ROLE; role names are legal bind params here.
  # Shared by the "set" and "restore" statements in enter_org_context/3.
  @ctx_sql "SELECT set_config('role', $1, false), set_config('app.current_org_id', $2, false), set_config('app.current_user_id', $3, false)"

  defp enter_org_context({org_id, user_id} = ctx, prev_ctx, fun) do
    checkout(fn ->
      %{rows: [[prev_role, prev_org, prev_user]]} =
        query!(
          "SELECT current_user::text, current_setting('app.current_org_id', true), current_setting('app.current_user_id', true)",
          []
        )

      # When no user_id is pinned for this process, keep whatever the connection had.
      query!(@ctx_sql, ["estimate_app", org_id, user_id || prev_user || ""])

      Process.put(:rls_ctx, ctx)

      try do
        fun.()
      after
        # :rls_ctx must reflect only a state the connection actually has, so
        # the restore statement runs BEFORE the marker is flipped back. If it
        # raises, the connection's context is unknown — clear the marker
        # entirely (never leave a stale one behind) and re-raise.
        try do
          query!(@ctx_sql, [prev_role, prev_org || "", prev_user || ""])
          if prev_ctx, do: Process.put(:rls_ctx, prev_ctx), else: Process.delete(:rls_ctx)
        rescue
          e ->
            Process.delete(:rls_ctx)

            Logger.error(
              "with_org_context: restore failed, marker cleared: #{Exception.message(e)}"
            )

            reraise e, __STACKTRACE__
        end
      end
    end)
  end

  @doc """
  Wraps `fun` with RLS org context if org_id is in the process dictionary
  (set by `put_org_id/1` during LiveView mount). If no org_id is stored
  (e.g. during migrations or tests without setup_rls), runs without context.

  This is the primary API for context modules. It's transparent to callers
  and backward-compatible with tests that don't opt into RLS.
  """
  def ensure_org_context(fun) when is_function(fun, 0) do
    case Process.get(:rls_org_id) do
      nil -> fun.()
      org_id -> with_org_context(org_id, fun)
    end
  end

  @doc """
  Checks out a connection and drops back to the login role, which owns every
  table and therefore bypasses RLS (Postgres exempts table owners unless
  `FORCE ROW LEVEL SECURITY` is set). For system-level operations like
  search reindexing, activity timestamps and MCP/OAuth token bookkeeping.

  Asserts that the bypass actually holds — the login role must own (or be a
  member of the owner of) every RLS-enabled table, and none may force RLS —
  and raises otherwise, so a mis-provisioned database fails loudly instead of
  silently returning empty results.

  State-neutral: captures the connection's role and RLS context first and
  restores both afterward, so pooled connections never check back in polluted.

  Also invalidates the `:rls_ctx` fast-path marker for the duration of `fun`:
  the connection is under the bypass role here, not any `with_org_context`
  org, so a `with_org_context` call nested inside `fun` must not mistake a
  stale marker for still being in that org's context and skip its setup.
  """
  # prev_role comes from quote_ident(current_user) selected in this function; role names cannot be bind parameters.
  # sobelow_skip ["SQL.Query"]
  def without_rls(fun) when is_function(fun, 0) do
    checkout(fn ->
      %{rows: [[prev_role, prev_org, prev_user]]} =
        query!(
          "SELECT quote_ident(current_user), current_setting('app.current_org_id', true), current_setting('app.current_user_id', true)",
          []
        )

      prev_ctx = Process.get(:rls_ctx)
      Process.delete(:rls_ctx)

      query!("RESET ROLE", [])

      try do
        # The assertion must run inside the try (not between RESET ROLE and
        # this block) so that if it raises the after-clause still restores
        # prev_role/org/user before the exception propagates. Otherwise a
        # pooled connection would be checked back in with RLS bypassed: the
        # exact leak this wrapper exists to prevent.
        assert_rls_bypassed!()
        fun.()
      after
        # Role names cannot be bind params; quote_ident (in the SELECT above)
        # already returns prev_role safely quoted, so no extra wrapping here.
        query!("SET ROLE " <> prev_role, [])
        query!("SELECT set_config('app.current_org_id', $1, false)", [prev_org || ""])
        query!("SELECT set_config('app.current_user_id', $1, false)", [prev_user || ""])

        if prev_ctx, do: Process.put(:rls_ctx, prev_ctx)
      end
    end)
  end

  # True when current_user bypasses RLS on every RLS-enabled table in public:
  # it has the owner's privileges (`pg_has_role(..., 'USAGE')` is exactly the
  # check Postgres' owner exemption uses; superusers pass trivially) and the
  # table does not FORCE ROW LEVEL SECURITY. Vacuous truth if no table has RLS.
  @rls_bypass_sql """
  SELECT coalesce(
           bool_and(pg_has_role(current_user, c.relowner, 'USAGE') AND NOT c.relforcerowsecurity),
           true
         )
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind = 'r' AND c.relrowsecurity
  """

  defp assert_rls_bypassed! do
    %{rows: [[bypass]]} = query!(@rls_bypass_sql, [])

    unless bypass do
      raise "without_rls: role #{current_role!()} does not bypass RLS " <>
              "(it must own every RLS-enabled table and none may FORCE ROW LEVEL SECURITY)"
    end
  end

  defp current_role! do
    %{rows: [[role]]} = query!("SELECT current_user", [])
    role
  end

  # ---------------------------------------------------------------------------
  # Batch persistence helpers
  # ---------------------------------------------------------------------------

  @doc """
  Inserts one changeset per item, in order, halting on the first error.

  Returns `{:ok, [struct]}` in input order, or `{:error, changeset}` for the
  first failing changeset (items after it are not attempted). Opens no
  transaction of its own — call it inside `transaction/1` or an
  `Ecto.Multi.run/3` step when partial inserts must roll back.
  """
  @spec insert_each(Enumerable.t(), (term -> Ecto.Changeset.t())) ::
          {:ok, [struct()]} | {:error, Ecto.Changeset.t()}
  def insert_each(items, changeset_fun) when is_function(changeset_fun, 1) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case insert(changeset_fun.(item)) do
        {:ok, record} -> {:cont, {:ok, [record | acc]}}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
    |> case do
      {:ok, records} -> {:ok, Enum.reverse(records)}
      error -> error
    end
  end

  @doc """
  Rewrites `position` for the children of one parent to match `ids` order.

  Guards against a stale client: when `length(ids)` differs from the number
  of children the parent currently has, nothing is written and
  `{:error, :stale_reorder}` is returned. Ids that do not belong to the
  parent are ignored. Runs inside `ensure_org_context/1` and a transaction.

  The check is on length only: an id that does not belong to the parent
  still consumes a slot, so a padded list can reorder a subset and leave
  duplicate positions. A set-equality guard is a possible follow-up.
  """
  @spec reorder_children(module(), atom(), binary(), [binary()]) ::
          :ok | {:error, :stale_reorder}
  def reorder_children(schema, parent_field, parent_id, ids) do
    ensure_org_context(fn ->
      actual_count =
        from(s in schema, where: field(s, ^parent_field) == ^parent_id) |> aggregate(:count)

      if length(ids) != actual_count do
        {:error, :stale_reorder}
      else
        transaction(fn ->
          ids
          |> Enum.with_index()
          |> Enum.each(fn {id, position} ->
            from(s in schema, where: s.id == ^id and field(s, ^parent_field) == ^parent_id)
            |> update_all(set: [position: position])
          end)

          :ok
        end)
        |> then(fn {:ok, :ok} -> :ok end)
      end
    end)
  end

  @doc """
  Reorders the children of one parent when the client sees only some of them
  (the estimator's priority filter hides tasks and whole epics).

  `ids` is the new order of the visible children. Hidden children keep their
  slots; the visible ones fill the remaining slots in the order given. For
  example, children `[a, H, b, c]` with `H` hidden and `ids = [c, a, b]`
  become `[c, H, a, b]`. A full list behaves exactly like
  `reorder_children/4`.

  The children are read in the grid's read order (position, inserted_at, id)
  under `FOR UPDATE`, so two concurrent reorders of one parent serialize, and
  positions are rewritten as 0..n-1 (normalizing any ties left behind).

  Returns `{:ok, full_ids}` with the merged order of all children, or
  `{:error, :stale_reorder}` with nothing written when `ids` has a duplicate
  or an id that is not (or no longer) a child of the parent. A child the
  client has not seen yet (added elsewhere) is treated as hidden.
  """
  @spec reorder_visible_children(module(), atom(), binary(), [binary()]) ::
          {:ok, [binary()]} | {:error, :stale_reorder}
  def reorder_visible_children(schema, parent_field, parent_id, ids) when is_list(ids) do
    ensure_org_context(fn ->
      transaction(fn ->
        current =
          from(s in schema,
            where: field(s, ^parent_field) == ^parent_id,
            order_by: [asc: s.position, asc: s.inserted_at, asc: s.id],
            lock: "FOR UPDATE",
            select: {s.id, s.position}
          )
          |> all()

        case merge_visible_order(Enum.map(current, &elem(&1, 0)), ids) do
          {:ok, merged} ->
            old_positions = Map.new(current)

            merged
            |> Enum.with_index()
            |> Enum.reject(fn {id, position} -> old_positions[id] == position end)
            |> Enum.each(fn {id, position} ->
              from(s in schema, where: s.id == ^id) |> update_all(set: [position: position])
            end)

            merged

          :error ->
            rollback(:stale_reorder)
        end
      end)
    end)
  end

  @doc false
  # Puts `visible` (in its order) into the slots `current` gives those ids,
  # leaving every other id where it is. `:error` on duplicates or unknown ids.
  @spec merge_visible_order([term()], [term()]) :: {:ok, [term()]} | :error
  def merge_visible_order(current, visible) do
    visible_set = MapSet.new(visible)

    if MapSet.size(visible_set) == length(visible) and
         MapSet.subset?(visible_set, MapSet.new(current)) do
      {merged, []} =
        Enum.map_reduce(current, visible, fn id, queue ->
          if MapSet.member?(visible_set, id), do: {hd(queue), tl(queue)}, else: {id, queue}
        end)

      {:ok, merged}
    else
      :error
    end
  end

  @doc """
  Runs `fun` over `items` in order and stops at the first `{:error, _}`.
  Returns `:ok` when every call returned `:ok` or `{:ok, _}`. Opens no
  transaction — use inside `transaction/1` or an `Ecto.Multi.run/3` step when
  the calls must roll back together.
  """
  @spec each_ok(Enumerable.t(), (term() -> :ok | {:ok, term()} | {:error, term()})) ::
          :ok | {:error, term()}
  def each_ok(items, fun) when is_function(fun, 1) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case fun.(item) do
        :ok -> {:cont, :ok}
        {:ok, _} -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "Sets RLS org context on current connection. For test helper."
  def set_org_context(org_id) when is_binary(org_id) do
    query("SELECT set_config('app.current_org_id', $1, false)", [org_id])
  end

  @doc "Sets RLS user context on current connection. For test helper."
  def set_user_context(user_id) when is_binary(user_id) do
    query("SELECT set_config('app.current_user_id', $1, false)", [user_id])
  end

  @doc "Clears the RLS org context."
  def clear_org_context do
    query("SELECT set_config('app.current_org_id', '', false)")
  end

  @doc "SET ROLE estimate_app on current connection. For test helper."
  def assume_app_role do
    query!("SET ROLE estimate_app", [])
  end
end
