# RLS check for the prod-shape run (see prod_shape_check.sh). Runs under
# MIX_ENV=prod WITHOUT SKIP_RLS_ROLE, so every pooled connection performs
# `SET ROLE estimate_app` in Estimate.Repo.after_connect/1 like production.
#
# Isolation is exercised through the app's own wrapper, Repo.ensure_org_context/1
# (org/user taken from Repo.put_org_id/1 + put_user_id/1), exactly as the context
# modules do. A bare Repo.all/1 carries no org context and must see nothing.

import Ecto.Query

alias Estimate.{Accounts, CRM, Organizations, Portfolio, Repo, Search}
alias Estimate.Portfolio.Project
alias Estimate.Search.SearchIndex

fail = fn msg ->
  IO.puts(:stderr, "PROD-SHAPE CHECK FAILED: #{msg}")
  System.halt(1)
end

expect = fn label, expected, seen ->
  if expected != seen do
    fail.("#{label}: expected #{inspect(expected)}, saw #{inspect(seen)}")
  end

  IO.puts("ok  #{label}")
end

scalar = fn sql ->
  %{rows: [[v]]} = Repo.query!(sql, [])
  v
end

# --- Preconditions: the check must not pass vacuously -------------------------
expect.("running under MIX_ENV=prod", :prod, Mix.env())
expect.("SKIP_RLS_ROLE is not set", nil, System.get_env("SKIP_RLS_ROLE"))
expect.("connected database", "estimate_prodshape", scalar.("SELECT current_database()"))

expect.(
  "session_user is the plain owner",
  "estimate_prodshape_owner",
  scalar.("SELECT session_user::text")
)

expect.(
  "session user is not a superuser",
  false,
  scalar.("SELECT rolsuper FROM pg_roles WHERE rolname = session_user")
)

expect.(
  "app connection runs as estimate_app (after_connect SET ROLE)",
  "estimate_app",
  scalar.("SELECT current_user::text")
)

# --- Data: two orgs, one project each -----------------------------------------
suffix = System.unique_integer([:positive])

make_org = fn tag ->
  {:ok, %{user: user, organization: org}} =
    Accounts.register_user_with_organization(
      %{
        email: "#{tag}-#{suffix}@prodshape.invalid",
        name: "Org #{tag}",
        password: "prodshape-pw-#{suffix}"
      },
      %{name: "Prodshape #{tag} #{suffix}"}
    )

  Repo.put_org_id(org.id)
  Repo.put_user_id(user.id)

  {:ok, customer} =
    CRM.create_customer(org.id, %{"key" => "C#{tag}", "name" => "Customer #{tag}"})

  {:ok, project} =
    Portfolio.create_project(%{"name" => "Project #{tag}"}, customer.id, user.id, org.id)

  %{org: org, user: user, project: project}
end

a = make_org.("A")
b = make_org.("B")

as = fn %{org: org, user: user}, fun ->
  Repo.put_org_id(org.id)
  Repo.put_user_id(user.id)
  Repo.ensure_org_context(fun)
end

visible_ids = fn who ->
  as.(who, fn -> Repo.all(Project) |> Enum.map(& &1.id) |> Enum.sort() end)
end

# Each org really has its own project, so "does not see the other's" is meaningful.
expect.("org A sees exactly its own project", [a.project.id], visible_ids.(a))
expect.("org B sees exactly its own project", [b.project.id], visible_ids.(b))

# Cross-org probes by primary key.
expect.(
  "org A cannot fetch B's project by id",
  nil,
  as.(a, fn -> Repo.get(Project, b.project.id) end)
)

expect.(
  "org B cannot fetch A's project by id",
  nil,
  as.(b, fn -> Repo.get(Project, a.project.id) end)
)

# --- search_index: project rows follow project access --------------------------
# A plain member of org A who collaborates on nothing. A's project row was
# written by the app's own path (Portfolio.create_project -> Search.index_project)
# on an estimate_app connection, so this also proves the indexer satisfies the
# policy for its writer.
{:ok, a_member} =
  Accounts.register_user(%{
    email: "A-member-#{suffix}@prodshape.invalid",
    name: "Org A member",
    password: "prodshape-pw-#{suffix}"
  })

{:ok, _} =
  Organizations.create_membership(%{
    user_id: a_member.id,
    organization_id: a.org.id,
    role: "member"
  })

a_plain = %{org: a.org, user: a_member}

index_rows = fn who ->
  as.(who, fn ->
    from(s in SearchIndex, select: {s.searchable_type, s.searchable_id})
    |> Repo.all()
    |> Enum.sort()
  end)
end

project_rows = fn rows -> for {type, _} = row <- rows, type != "customer", do: row end

expect.(
  "org A owner sees A's project row in search_index",
  [{"project", a.project.id}],
  project_rows.(index_rows.(a))
)

expect.(
  "org A plain non-collaborator sees no project/estimation rows in search_index",
  [],
  project_rows.(index_rows.(a_plain))
)

expect.(
  "org A plain non-collaborator still sees A's customer row",
  true,
  Enum.any?(index_rows.(a_plain), fn {type, _} -> type == "customer" end)
)

expect.(
  "org A plain non-collaborator's Search.search finds no project",
  [],
  as.(a_plain, fn ->
    %{org_id: a.org.id, user_id: a_member.id, role: "member"}
    |> Search.search("Project A")
    |> Enum.reject(&(&1.type == "customer"))
  end)
)

# No org context at all: a bare query on an estimate_app connection sees nothing.
Process.delete(:rls_org_id)
Process.delete(:rls_user_id)
Process.delete(:rls_ctx)
expect.("no org context sees no projects", [], Repo.all(Project))

# --- Whole-schema guard: every organization_id table must have RLS ----------
# Isolation above is probed on `projects` only; this catalog check covers the rest.
# Allowlist = tables the schema deliberately leaves without RLS.
rls_exempt = %{
  # RLS removed on purpose in migration 20260211080345: cross-org auth flows
  # (listing my organizations).
  "memberships" => "cross-org auth flows (listing my organizations)",
  # RLS removed on purpose in migration 20260211080345: cross-org auth flows
  # (accepting an invite by token).
  "invites" => "cross-org auth flows (accepting an invite by token)",
  # Created by a signed-in non-member (no org context exists for the requester);
  # reads go through Organizations functions scoped by organization id and review
  # actions are admin-gated in SettingsLive.Members.JoinRequests. Never had RLS
  # (migration 20240101000005).
  "join_requests" =>
    "requester is not yet a member; access gated in Organizations + admin LiveView"
}

%{rows: org_tables} =
  Repo.query!(
    """
    SELECT c.relname::text, c.relrowsecurity
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'organization_id' AND NOT a.attisdropped
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    ORDER BY c.relname
    """,
    []
  )

expect.("catalog found organization_id tables", true, org_tables != [])

for [table, true] <- org_tables, Map.has_key?(rls_exempt, table) do
  IO.puts("note: #{table} now has RLS; its allowlist entry in prod_shape_check.exs is stale")
end

missing =
  for [table, false] <- org_tables, not Map.has_key?(rls_exempt, table), do: table

expect.("every organization_id table has RLS (except allowlist)", [], missing)

IO.puts("PROD-SHAPE CHECK PASSED")
