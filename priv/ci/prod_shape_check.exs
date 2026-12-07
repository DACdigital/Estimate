# RLS check for the prod-shape run (see prod_shape_check.sh). Runs under
# MIX_ENV=prod WITHOUT SKIP_RLS_ROLE, so every pooled connection performs
# `SET ROLE estimate_app` in Estimate.Repo.after_connect/1 like production.
#
# Isolation is exercised through the app's own wrapper, Repo.ensure_org_context/1
# (org/user taken from Repo.put_org_id/1 + put_user_id/1), exactly as the context
# modules do. A bare Repo.all/1 carries no org context and must see nothing.

import Ecto.Query

alias Estimate.{Accounts, CRM, Organizations, Portfolio, Repo, Search}
alias Estimate.Accounts.JoinRequest
alias Estimate.Portfolio.{Project, ProjectCollaborator}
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

# --- join_requests: admins of the current organization only --------------------
# Requester-side functions run for a non-member (no org context at all): they
# must still work, past RLS, with their own ids fixed in the statement.
no_context = fn fun ->
  Process.delete(:rls_org_id)
  Process.delete(:rls_user_id)
  Process.delete(:rls_ctx)
  fun.()
end

# The request shape for admin-side context functions: ids only in the process
# dictionary (as OrgAuth leaves them), NO surrounding ensure_org_context — the
# function must set the database context itself, or the probe fails.
in_request = fn %{org: org, user: user}, fun ->
  Process.delete(:rls_ctx)
  Repo.put_org_id(org.id)
  Repo.put_user_id(user.id)
  fun.()
end

register = fn tag ->
  {:ok, user} =
    Accounts.register_user(%{
      email: "#{tag}-#{suffix}@prodshape.invalid",
      name: "Requester #{tag}",
      password: "prodshape-pw-#{suffix}"
    })

  user
end

requester = register.("requester")
invitee = register.("invitee")

{:ok, request} =
  no_context.(fn -> Organizations.create_join_request(requester.id, a.org.id) end)

{:ok, invitee_request} =
  no_context.(fn -> Organizations.create_join_request(invitee.id, a.org.id) end)

expect.(
  "requester (no org context) finds their own pending request",
  request.id,
  no_context.(fn -> Organizations.get_pending_join_request(requester.id, a.org.id) end).id
)

expect.(
  "no org context sees no join_requests rows",
  [],
  no_context.(fn -> JoinRequest |> Repo.all() |> Enum.map(& &1.id) end)
)

expect.(
  "org A admin lists A's pending join requests",
  Enum.sort([request.id, invitee_request.id]),
  in_request.(a, fn ->
    a.org.id |> Organizations.list_pending_join_requests() |> Enum.map(& &1.id) |> Enum.sort()
  end)
)

expect.(
  "org A plain member sees no join_requests rows",
  [],
  as.(a_plain, fn -> JoinRequest |> Repo.all() |> Enum.map(& &1.id) end)
)

expect.(
  "org A plain member's UPDATE of a join request changes 0 rows",
  0,
  as.(a_plain, fn ->
    {count, _} =
      Repo.update_all(from(j in JoinRequest, where: j.id == ^request.id),
        set: [status: "approved"]
      )

    count
  end)
)

expect.(
  "org B admin sees no join_requests rows",
  [],
  as.(b, fn -> JoinRequest |> Repo.all() |> Enum.map(& &1.id) end)
)

expect.(
  "org B admin cannot fetch A's join request by id",
  nil,
  in_request.(b, fn -> Organizations.get_join_request(request.id, a.org.id) end)
)

expect.(
  "org A admin rejects the request",
  "rejected",
  in_request.(a, fn ->
    case Organizations.reject_join_request(request, a.user.id) do
      {:ok, rejected} -> rejected.status
      other -> other
    end
  end)
)

approvee = register.("approvee")

{:ok, approvee_request} =
  no_context.(fn -> Organizations.create_join_request(approvee.id, a.org.id) end)

expect.(
  "org A admin approves a request",
  :ok,
  in_request.(a, fn ->
    case Organizations.approve_join_request(approvee_request, a.user.id) do
      {:ok, %{membership: _}} -> :ok
      other -> other
    end
  end)
)

expect.(
  "the approved request is stored as approved",
  "approved",
  as.(a, fn -> Repo.get(JoinRequest, approvee_request.id).status end)
)

expect.(
  "the approved requester is a member of org A",
  "member",
  no_context.(fn ->
    case Organizations.get_user_membership(approvee.id, a.org.id) do
      nil -> nil
      membership -> membership.role
    end
  end)
)

{:ok, invite} =
  Organizations.create_invite(a.org.id, %{email: invitee.email, role: "member"}, a.user.id)

{:ok, _} = no_context.(fn -> Organizations.accept_invite(invite, invitee) end)

expect.(
  "accepting an invite (no org context) resolves the invitee's pending request",
  "approved",
  as.(a, fn -> Repo.get(JoinRequest, invitee_request.id).status end)
)

# --- project_collaborators: who may add, re-role and remove ------------------
# SELECT is open; writes need a manager of the project in the current org (org
# owner/admin or project owner). Raw statements inside `as` carry the context
# but skip every application check, so only the policies answer them.
collab_rows = fn project_id ->
  as.(a, fn ->
    from(pc in ProjectCollaborator,
      where: pc.project_id == ^project_id,
      select: {pc.user_id, pc.role}
    )
    |> Repo.all()
    |> Enum.sort()
  end)
end

expect.(
  "org A plain non-collaborator cannot insert themselves as owner of A's project",
  :refused,
  as.(a_plain, fn ->
    try do
      Repo.insert!(%ProjectCollaborator{
        project_id: a.project.id,
        user_id: a_member.id,
        role: "owner"
      })
    rescue
      e in Postgrex.Error -> if e.postgres.code == :insufficient_privilege, do: :refused
    end
  end)
)

expect.(
  "org A owner adds the plain member as editor (app path)",
  "editor",
  in_request.(a, fn ->
    case Portfolio.add_collaborator(a.project.id, a_member.id, "editor") do
      {:ok, collab} -> collab.role
      other -> other
    end
  end)
)

a_editor_collab = as.(a, fn -> Portfolio.get_collaborator(a.project.id, a_member.id) end)

expect.(
  "org A editor's raw UPDATE promoting anyone changes 0 rows",
  0,
  as.(a_plain, fn ->
    {count, _} =
      Repo.update_all(from(pc in ProjectCollaborator, where: pc.project_id == ^a.project.id),
        set: [role: "owner"]
      )

    count
  end)
)

expect.(
  "org A editor promoting themselves through the app is unauthorized",
  {:error, :unauthorized},
  in_request.(a_plain, fn -> Portfolio.update_collaborator_role(a_editor_collab, "owner") end)
)

expect.(
  "org B admin's raw UPDATE/DELETE of A's collaborators changes 0 rows",
  {0, 0},
  as.(b, fn ->
    q = from(pc in ProjectCollaborator, where: pc.project_id == ^a.project.id)
    {updated, _} = Repo.update_all(q, set: [role: "viewer"])
    {deleted, _} = Repo.delete_all(q)
    {updated, deleted}
  end)
)

expect.(
  "A's collaborators are unchanged by the refused writes",
  Enum.sort([{a.user.id, "owner"}, {a_member.id, "editor"}]),
  collab_rows.(a.project.id)
)

expect.(
  "org A owner demotes the editor to viewer (app path)",
  "viewer",
  in_request.(a, fn ->
    case Portfolio.update_collaborator_role(a_editor_collab, "viewer") do
      {:ok, collab} -> collab.role
      other -> other
    end
  end)
)

expect.(
  "a collaborator may delete their own row (leaving)",
  1,
  as.(a_plain, fn ->
    {count, _} =
      Repo.delete_all(from(pc in ProjectCollaborator, where: pc.id == ^a_editor_collab.id))

    count
  end)
)

# --- project_collaborators: the new-project claim ------------------------------
# The creator's owner row is inserted by Portfolio.create_project/4 under the
# claim exception, which only holds in the transaction that inserted the
# project. A project left without collaborators later is not up for grabs.
a_customer_id = as.(a, fn -> Repo.one(from(c in CRM.Customer, select: c.id, limit: 1)) end)

expect.(
  "org A plain member creating a project becomes its owner (app path)",
  "owner",
  in_request.(a_plain, fn ->
    {:ok, project} =
      Portfolio.create_project(
        %{"name" => "Project A plain"},
        a_customer_id,
        a_member.id,
        a.org.id
      )

    Portfolio.get_collaborator(project.id, a_member.id).role
  end)
)

orphan =
  in_request.(a, fn ->
    {:ok, project} =
      Portfolio.create_project(
        %{"name" => "Project A orphan"},
        a_customer_id,
        a.user.id,
        a.org.id
      )

    project
  end)

expect.(
  "org A's only owner of a project deletes their own row (raw, leaves it without collaborators)",
  {1, []},
  as.(a, fn ->
    {count, _} =
      Repo.delete_all(
        from(pc in ProjectCollaborator,
          where: pc.project_id == ^orphan.id and pc.user_id == ^a.user.id
        )
      )

    {count, collab_rows.(orphan.id)}
  end)
)

expect.(
  "org A plain member cannot claim the project without collaborators",
  :refused,
  as.(a_plain, fn ->
    try do
      Repo.insert!(%ProjectCollaborator{
        project_id: orphan.id,
        user_id: a_member.id,
        role: "owner"
      })
    rescue
      e in Postgrex.Error -> if e.postgres.code == :insufficient_privilege, do: :refused
    end
  end)
)

expect.(
  "org A admin gives the project an owner (app path)",
  [{a_member.id, "owner"}],
  in_request.(a, fn ->
    {:ok, _} = Portfolio.add_collaborator(orphan.id, a_member.id, "owner")
    collab_rows.(orphan.id)
  end)
)

# --- Whole-schema guard: every organization_id table must have RLS ----------
# Isolation above is probed on `projects` only; this catalog check covers the rest.
# Allowlist = tables the schema deliberately leaves without RLS.
rls_exempt = %{
  # RLS removed on purpose in migration 20260211080345: cross-org auth flows
  # (listing my organizations).
  "memberships" => "cross-org auth flows (listing my organizations)",
  # RLS removed on purpose in migration 20260211080345: cross-org auth flows
  # (accepting an invite by token).
  "invites" => "cross-org auth flows (accepting an invite by token)"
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
