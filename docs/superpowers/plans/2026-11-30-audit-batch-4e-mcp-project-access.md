# Audit Batch 4E — MCP Project Access Tools Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let an MCP client see and change who has access to a project: list organization members, list a project's members, add a member with a role, change a role, remove a member.

**Architecture:** Three tasks. (1) Move the "a project keeps at least one owner" rule into `Estimate.Portfolio` (locked, transactional) and add an org-member-by-email lookup. (2) Two read tools plus the shared authorization, serializer and error-rendering pieces. (3) Three write tools on the existing `Write.execute/3` pipeline. Tools stay thin; all rules live in the context or in `EstimateWeb.MCP.Authz`.

**Tech Stack:** Elixir 1.20.4 / OTP 29, Phoenix 1.8.3 / LiveView 1.1, Ecto 3.13 / Postgres 17, anubis_mcp, ExUnit.

**Spec:** `docs/superpowers/specs/2026-09-18-audit-batch-4-clean-code-design.md` — section "4E — MCP project access tools". Read it first.

## Global Constraints

- **No RLS backstop:** `project_collaborators` has RLS disabled and `users`/`memberships` have none. Every tool must resolve the project through `Authz.ensure_project(project_id, claims.org_id)` before touching collaborators, and resolve people only through `Organizations.get_member_by_email(claims.org_id, email)`.
- People are addressed by **email**. Responses carry `user_id`, `name`, `email`, `role`.
- Manage gate = org `owner`/`admin` OR project collaborator with role `"owner"`. Editors/viewers refused with `not authorized`. Unknown or foreign-org project → `not found` before any authorization answer.
- Exact error texts (verbatim):
  - `"no organization member with that email"`
  - `"already a project member; use update_project_member to change the role"`
  - `"not a project member"`
  - `"you cannot change your own project access"`
  - `"cannot remove or demote the last project owner"`
  - `"project not found"` (read tool), `"not found"` / `"not authorized"` (write pipeline, existing)
- Web flashes (verbatim): `"Cannot remove the last project owner"` (existing), `"Cannot demote the last project owner"` (new).
- Existing tools' responses must not change. No migrations. No HEEx changes. No invites or org-membership changes through MCP.
- Tests: no `Process.sleep`; every denial test asserts the collaborator rows are unchanged, not only the error text. LiveViewTest never clears flash between events — a flash assertion must be the first flashing event on a fresh LV or be paired with a state assertion.
- `mix precommit` (format, `--warnings-as-errors`, full suite) green before every commit. Trailer exactly `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Worktree via EnterWorktree then `git reset --hard main`; copy `deps/`, `_build/`, `.env`. If `git commit` fails with "1Password: failed to fill whole buffer", stop and report.

## File structure after 4E

| File | Change |
|---|---|
| `lib/estimate/portfolio.ex` | `update_collaborator_role/2`, `remove_collaborator/1` guard the last owner (`{:error, :last_owner}`) |
| `lib/estimate/organizations.ex` | + `get_member_by_email/2` |
| `lib/estimate_web/live/project_live/show/collaborators.ex` | maps `:last_owner` to flashes; drops its own owner-count pre-check |
| `lib/estimate_web/mcp/authz.ex` | + `require_can_manage_project/2`, `require_can_view_project/2`, `manage_gate/1` |
| `lib/estimate_web/mcp/serializers.ex` | + `member/1`, `project_members_url/2` |
| `lib/estimate_web/mcp/write.ex` | renders the five new error atoms |
| `lib/estimate_web/mcp/project_members.ex` | NEW — shared steps for the member write tools |
| `lib/estimate_web/mcp/tools/{list_organization_members,list_project_members,add_project_member,update_project_member,remove_project_member}.ex` | NEW |
| `lib/estimate_web/mcp_server.ex` | registers the 5 tools |
| `README.md` | one line in "MCP access" |
| tests | new: `test/estimate/portfolio/collaborator_last_owner_test.exs`, `test/estimate/organizations_member_by_email_test.exs`, `test/estimate_web/mcp/tools/project_members_test.exs`, `test/estimate_web/mcp/tools/write_project_members_test.exs`; edited: `show_test.exs`, `authz_test.exs`, `mcp_server_integration_test.exs`, `write_catalog_test.exs` |

---

### Task 1: Last-owner rule in the context + member-by-email lookup

**Files:**
- Modify: `lib/estimate/portfolio.ex` (`update_collaborator_role/2`, `remove_collaborator/1`, new private `guard_last_owner/3`)
- Modify: `lib/estimate/organizations.ex` (new `get_member_by_email/2`, next to `list_organization_members/1`)
- Modify: `lib/estimate_web/live/project_live/show/collaborators.ex` (`change_collaborator_role/2`, `remove_collaborator/2`)
- Create: `test/estimate/portfolio/collaborator_last_owner_test.exs`, `test/estimate/organizations_member_by_email_test.exs`
- Modify: `test/estimate_web/live/project_live/show_test.exs` (+1 test)

**Interfaces:**
- Produces:
  - `Portfolio.update_collaborator_role(%ProjectCollaborator{}, role) :: {:ok, %ProjectCollaborator{}} | {:error, :last_owner} | {:error, Ecto.Changeset.t()}`
  - `Portfolio.remove_collaborator(%ProjectCollaborator{}) :: {:ok, %ProjectCollaborator{}} | {:error, :last_owner} | {:error, Ecto.Changeset.t()}`
  - `Organizations.get_member_by_email(org_id, email) :: %Membership{user: %User{}} | nil`

- [ ] **Step 1: Failing context tests**

`test/estimate/portfolio/collaborator_last_owner_test.exs`:

```elixir
defmodule Estimate.Portfolio.CollaboratorLastOwnerTest do
  use Estimate.DataCase, async: true

  import Estimate.{AccountsFixtures, PortfolioFixtures}
  alias Estimate.Portfolio
  alias Estimate.Portfolio.ProjectCollaborator

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    project = project_fixture(nil, owner)
    %{org: org, project: project, owner_collab: Portfolio.get_collaborator(project.id, owner.id)}
  end

  defp collab(org, project, role) do
    user = user_fixture()
    _ = membership_fixture(user, org)
    {:ok, collab} = Portfolio.add_collaborator(project.id, user.id, role)
    collab
  end

  defp role_of(collab), do: Repo.get!(ProjectCollaborator, collab.id).role

  test "demoting the only owner is refused and changes nothing", %{owner_collab: owner_collab} do
    assert {:error, :last_owner} = Portfolio.update_collaborator_role(owner_collab, "editor")
    assert role_of(owner_collab) == "owner"
  end

  test "removing the only owner is refused and changes nothing", %{owner_collab: owner_collab} do
    assert {:error, :last_owner} = Portfolio.remove_collaborator(owner_collab)
    assert Repo.get(ProjectCollaborator, owner_collab.id)
  end

  test "with two owners one may be demoted; the remaining one is then protected",
       %{org: org, project: project, owner_collab: first} do
    second = collab(org, project, "owner")

    assert {:ok, %ProjectCollaborator{role: "editor"}} =
             Portfolio.update_collaborator_role(first, "editor")

    # `second` was loaded while two owners existed; the guard reads the database, not the struct
    assert {:error, :last_owner} = Portfolio.remove_collaborator(second)
    assert {:error, :last_owner} = Portfolio.update_collaborator_role(second, "viewer")
    assert role_of(second) == "owner"
  end

  test "with two owners one may be removed", %{org: org, project: project, owner_collab: first} do
    _second = collab(org, project, "owner")
    assert {:ok, _} = Portfolio.remove_collaborator(first)
    refute Repo.get(ProjectCollaborator, first.id)
  end

  test "keeping the owner role on the only owner is allowed", %{owner_collab: owner_collab} do
    assert {:ok, %ProjectCollaborator{role: "owner"}} =
             Portfolio.update_collaborator_role(owner_collab, "owner")
  end

  test "non-owner rows are unaffected by the guard", %{org: org, project: project} do
    editor = collab(org, project, "editor")
    viewer = collab(org, project, "viewer")

    assert {:ok, %ProjectCollaborator{role: "viewer"}} =
             Portfolio.update_collaborator_role(editor, "viewer")

    assert {:ok, _} = Portfolio.remove_collaborator(viewer)
  end

  test "a project that already has no owner does not block non-owner changes, and can be given one",
       %{org: org, project: project, owner_collab: owner_collab} do
    editor = collab(org, project, "editor")
    viewer = collab(org, project, "viewer")
    # diverge: legacy data with zero owners (reachable before this rule existed)
    Repo.update_all(from(pc in ProjectCollaborator, where: pc.id == ^owner_collab.id),
      set: [role: "editor"]
    )

    assert {:ok, _} = Portfolio.remove_collaborator(viewer)

    assert {:ok, %ProjectCollaborator{role: "owner"}} =
             Portfolio.update_collaborator_role(editor, "owner")
  end

  test "an invalid role is still a changeset error", %{org: org, project: project} do
    editor = collab(org, project, "editor")
    assert {:error, %Ecto.Changeset{}} = Portfolio.update_collaborator_role(editor, "boss")
    assert role_of(editor) == "editor"
  end
end
```

`test/estimate/organizations_member_by_email_test.exs`:

```elixir
defmodule Estimate.OrganizationsMemberByEmailTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures
  alias Estimate.Organizations

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    member = user_fixture(%{email: "jan.kowalski@example.com"})
    _ = membership_fixture(member, org)
    %{owner: owner, org: org, member: member}
  end

  test "finds a member of the org with the user preloaded", %{org: org, member: member} do
    assert %{role: "member", user: %{id: id, email: "jan.kowalski@example.com"}} =
             Organizations.get_member_by_email(org.id, "jan.kowalski@example.com")

    assert id == member.id
  end

  test "matches case-insensitively and ignores surrounding whitespace", %{org: org, member: member} do
    assert %{user: %{id: id}} =
             Organizations.get_member_by_email(org.id, "  Jan.Kowalski@EXAMPLE.com \n")

    assert id == member.id
  end

  test "a user who exists but belongs to another org is not found", %{org: org} do
    %{user: outsider} = user_with_organization_fixture()
    assert Organizations.get_member_by_email(org.id, outsider.email) == nil
  end

  test "an unknown email is not found", %{org: org} do
    assert Organizations.get_member_by_email(org.id, "nobody@example.com") == nil
  end
end
```

If `user_fixture/1` does not accept an `email:` override, read `test/support/fixtures/accounts_fixtures.ex` (`valid_user_attributes/1`) and pass the override in the shape it merges.

- [ ] **Step 2: Run to verify they fail**

Run: `mix test test/estimate/portfolio/collaborator_last_owner_test.exs test/estimate/organizations_member_by_email_test.exs`
Expected: last-owner tests fail (demote/remove of the only owner currently succeed); `get_member_by_email/2` undefined.

- [ ] **Step 3: Implement the guard**

In `lib/estimate/portfolio.ex` replace `update_collaborator_role/2` and `remove_collaborator/1`:

```elixir
  @doc """
  Changes a collaborator's role. Returns `{:error, :last_owner}` when that would
  leave the project without an owner.
  """
  def update_collaborator_role(%ProjectCollaborator{} = collab, role) do
    Repo.ensure_org_context(fn ->
      guard_last_owner(collab, role != "owner", fn ->
        collab
        |> ProjectCollaborator.changeset(%{role: role})
        |> Repo.update()
      end)
    end)
  end

  @doc """
  Removes a collaborator. Returns `{:error, :last_owner}` when that would leave
  the project without an owner.
  """
  def remove_collaborator(%ProjectCollaborator{} = collab) do
    Repo.ensure_org_context(fn ->
      guard_last_owner(collab, true, fn -> Repo.delete(collab) end)
    end)
  end

  # Runs `write` unless it would strip the project of its last owner. The owner
  # rows are locked first, so concurrent demotions/removals serialize and the
  # second one sees the first one's result. Reads the database, not
  # `collab.role`, so a stale struct cannot slip through.
  # Do not call inside an outer `Repo.transaction/1`: a rollback here would
  # abort the outer transaction too.
  defp guard_last_owner(%ProjectCollaborator{} = collab, loses_owner?, write) do
    Repo.transaction(fn ->
      owner_ids =
        from(pc in ProjectCollaborator,
          where: pc.project_id == ^collab.project_id and pc.role == "owner",
          select: pc.id,
          lock: "FOR UPDATE"
        )
        |> Repo.all()

      if loses_owner? and owner_ids == [collab.id] do
        Repo.rollback(:last_owner)
      else
        case write.() do
          {:ok, result} -> result
          {:error, reason} -> Repo.rollback(reason)
        end
      end
    end)
  end
```

- [ ] **Step 4: Implement the lookup**

In `lib/estimate/organizations.ex`, right after `list_organization_members/1`:

```elixir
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
```

- [ ] **Step 5: Run context tests** — both files green.

- [ ] **Step 6: Web mapping + failing LV test**

Add to `test/estimate_web/live/project_live/show_test.exs`, inside `describe "collaborators tab: remove_collaborator admin/owner asymmetry fix"` (it already has `setup :setup_project`):

```elixir
    test "an org admin demoting the SOLE owner is blocked and the role is unchanged", %{
      conn: conn,
      org: org,
      owner: owner,
      project: project
    } do
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")

      {:ok, lv, _} =
        live(log_in_user(conn, admin), ~p"/org/#{org.id}/projects/#{project.id}/collaborators")

      owner_collab = Enum.find(assigns(lv).collaborators, &(&1.role == "owner"))

      html =
        render_click(lv, "change_collaborator_role", %{"id" => owner_collab.id, "role" => "editor"})

      assert html =~ "Cannot demote the last project owner"
      assert Portfolio.get_collaborator(project.id, owner.id).role == "owner"
    end
```

Run it: expected FAIL before the LV change (after Step 3 the context refuses, so the flash is `"Could not update role"`).

In `lib/estimate_web/live/project_live/show/collaborators.ex`:

`change_collaborator_role/2` — add a clause between `{:ok, _}` and `{:error, _}`:

```elixir
          {:error, :last_owner} ->
            {:noreply, put_flash(socket, :error, "Cannot demote the last project owner")}
```

`remove_collaborator/2` — delete the whole `collab.role == "owner" && Enum.count(...) <= 1 ->` clause from the `cond`, and add a clause to the `case Portfolio.remove_collaborator(collab)` between `{:ok, _}` and `{:error, _}`:

```elixir
          {:error, :last_owner} ->
            {:noreply,
             socket
             |> put_flash(:error, "Cannot remove the last project owner")
             |> assign(:removing_collaborator, nil)}
```

Update the module's moduledoc if it describes the owner-count pre-check.

- [ ] **Step 7: Covering tests + precommit**

Run: `mix test test/estimate/portfolio test/estimate/organizations_member_by_email_test.exs test/estimate_web/live/project_live/show_test.exs test/estimate/accounts_test.exs` then `mix precommit`.
The existing tests `"an org admin removing the SOLE owner is blocked (last-owner guard now active)"` and `"removing the LAST owner (yourself, ...) is blocked by the self-guard, not the last-owner message"` must pass unchanged. If a comment in `show_test.exs` cites the removed `cond` clause by line number, update the comment.

- [ ] **Step 8: Commit**

```bash
git add lib/estimate/portfolio.ex lib/estimate/organizations.ex lib/estimate_web/live/project_live/show/collaborators.ex test/estimate/portfolio/collaborator_last_owner_test.exs test/estimate/organizations_member_by_email_test.exs test/estimate_web/live/project_live/show_test.exs
git commit -m "feat(portfolio): last-owner rule lives in the context (locked); Organizations.get_member_by_email/2

Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>"
```

---

### Task 2: Read tools — `list_organization_members`, `list_project_members` + shared authz/serializer/error pieces

**Files:**
- Modify: `lib/estimate_web/mcp/authz.ex`, `lib/estimate_web/mcp/serializers.ex`, `lib/estimate_web/mcp/write.ex`, `lib/estimate_web/mcp_server.ex`
- Create: `lib/estimate_web/mcp/tools/list_organization_members.ex`, `lib/estimate_web/mcp/tools/list_project_members.ex`
- Create: `test/estimate_web/mcp/tools/project_members_test.exs`
- Modify: `test/estimate_web/mcp/authz_test.exs`, `test/estimate_web/mcp_server_integration_test.exs`

**Interfaces:**
- Consumes: `Portfolio.list_collaborators/1` (preloads `:user`), `Organizations.list_organization_members/1` (preloads `:user`), `Authz.ensure_project/2`.
- Produces:
  - `Authz.require_can_manage_project(project_id, claims) :: :ok | {:error, :unauthorized}`
  - `Authz.require_can_view_project(project_id, claims) :: :ok | {:error, :not_found}`
  - `Authz.manage_gate(project_id) :: (claims -> :ok | {:error, :not_found | :unauthorized})`
  - `Serializers.member(%{user: %User{}, role: binary}) :: %{user_id, name, email, role}`
  - `Serializers.project_members_url(org_id, project_id) :: String.t()`
  - `Write.render/1` clauses for `:last_owner`, `:member_not_found`, `:not_a_member`, `:not_a_project_member`, `:already_a_project_member`, `:self_change`

- [ ] **Step 1: Failing tests**

Append to `test/estimate_web/mcp/authz_test.exs` (inside the module; reuse its `claims/3` helper and `setup`):

```elixir
  describe "project member gates" do
    setup %{owner: owner, org: org} do
      project = project_fixture(nil, owner)

      member = fn role ->
        user = user_fixture()
        _ = membership_fixture(user, org, "member")
        if role, do: {:ok, _} = Estimate.Portfolio.add_collaborator(project.id, user.id, role)
        user
      end

      %{project: project, member: member}
    end

    test "require_can_manage_project: org admin and project owner pass; editor, viewer, outsider fail",
         %{owner: owner, org: org, project: project, member: member} do
      assert Authz.require_can_manage_project(project.id, claims(owner, org, "admin")) == :ok
      assert Authz.require_can_manage_project(project.id, claims(member.("owner"), org, "member")) == :ok

      for role <- ["editor", "viewer", nil] do
        assert Authz.require_can_manage_project(project.id, claims(member.(role), org, "member")) ==
                 {:error, :unauthorized}
      end
    end

    test "require_can_view_project: admin and any collaborator pass; a non-collaborator gets :not_found",
         %{owner: owner, org: org, project: project, member: member} do
      assert Authz.require_can_view_project(project.id, claims(owner, org, "admin")) == :ok
      assert Authz.require_can_view_project(project.id, claims(member.("viewer"), org, "member")) == :ok

      assert Authz.require_can_view_project(project.id, claims(member.(nil), org, "member")) ==
               {:error, :not_found}
    end

    test "manage_gate: a foreign-org project is :not_found even for an org owner", %{owner: owner, org: org} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert Authz.manage_gate(foreign.id).(claims(owner, org, "owner")) == {:error, :not_found}
      assert Authz.manage_gate("not-a-uuid").(claims(owner, org, "owner")) == {:error, :not_found}
    end
  end
```

`test/estimate_web/mcp/tools/project_members_test.exs`:

```elixir
defmodule EstimateWeb.MCP.Tools.ProjectMembersTest do
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, PortfolioFixtures, MCPFixtures, MCPTestHelpers}

  alias Anubis.Server.Response
  alias Estimate.Portfolio
  alias EstimateWeb.MCP.Tools.{ListOrganizationMembers, ListProjectMembers}

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture(%{name: "Olga Owner"})
    project = project_fixture(nil, owner)
    %{owner: owner, org: org, project: project}
  end

  defp member(org, attrs, org_role \\ "member") do
    user = user_fixture(attrs)
    _ = membership_fixture(user, org, org_role)
    user
  end

  describe "list_organization_members" do
    test "returns every member of the caller's org with org role, sorted by name", %{owner: owner, org: org} do
      zed = member(org, %{name: "Zed Zebra"})
      amy = member(org, %{name: "Amy Admin"}, "admin")
      %{user: outsider} = user_with_organization_fixture()

      assert {:reply, resp, _} = ListOrganizationMembers.execute(%{}, mcp_frame(zed, org, "member"))
      refute resp.isError
      assert %{"members" => members} = json_content(resp)

      assert Enum.map(members, & &1["name"]) == ["Amy Admin", "Olga Owner", "Zed Zebra"]

      assert %{"user_id" => amy.id, "name" => "Amy Admin", "email" => amy.email, "role" => "admin"} ==
               Enum.find(members, &(&1["user_id"] == amy.id))

      assert Enum.find(members, &(&1["user_id"] == owner.id))["role"] == "owner"
      refute outsider.id in Enum.map(members, & &1["user_id"])
    end
  end

  describe "list_project_members" do
    test "org admin sees members with project roles, owners first", %{owner: owner, org: org, project: project} do
      viewer = member(org, %{name: "Aaron Viewer"})
      {:ok, _} = Portfolio.add_collaborator(project.id, viewer.id, "viewer")

      assert {:reply, resp, _} =
               ListProjectMembers.execute(%{project_id: project.id}, mcp_frame(owner, org, "owner"))

      refute resp.isError
      body = json_content(resp)
      assert body["project_id"] == project.id

      assert [
               %{"name" => "Olga Owner", "role" => "owner"},
               %{"name" => "Aaron Viewer", "role" => "viewer", "email" => email, "user_id" => uid}
             ] = body["members"]

      assert email == viewer.email
      assert uid == viewer.id
    end

    test "a viewer collaborator can list", %{org: org, project: project} do
      viewer = member(org, %{name: "Vera"})
      {:ok, _} = Portfolio.add_collaborator(project.id, viewer.id, "viewer")

      assert {:reply, resp, _} =
               ListProjectMembers.execute(%{project_id: project.id}, mcp_frame(viewer, org, "member"))

      refute resp.isError
      assert length(json_content(resp)["members"]) == 2
    end

    test "an org member who is not a collaborator gets project not found", %{org: org, project: project} do
      stranger = member(org, %{name: "Sam"})

      assert {:reply, %Response{isError: true} = resp, _} =
               ListProjectMembers.execute(%{project_id: project.id}, mcp_frame(stranger, org, "member"))

      assert json_error(resp) == "project not found"
    end

    test "a foreign-org project is not found even for an org owner", %{owner: owner, org: org} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      for id <- [foreign.id, Ecto.UUID.generate(), "not-a-uuid"] do
        assert {:reply, %Response{isError: true} = resp, _} =
                 ListProjectMembers.execute(%{project_id: id}, mcp_frame(owner, org, "owner"))

        assert json_error(resp) == "project not found"
      end
    end

    test "a collaborator of a foreign project cannot list it through another org's token", %{org: org} do
      %{user: other_owner, organization: _other_org} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)
      # other_owner IS a collaborator of `foreign`, but the token is for `org`
      _ = membership_fixture(other_owner, org, "member")

      assert {:reply, %Response{isError: true} = resp, _} =
               ListProjectMembers.execute(%{project_id: foreign.id}, mcp_frame(other_owner, org, "member"))

      assert json_error(resp) == "project not found"
    end
  end
end
```

Note on that last test: `project_fixture(nil, user)` resolves the org through the user's first membership, so create the foreign project BEFORE adding the second membership (as written).

In `test/estimate_web/mcp_server_integration_test.exs`: rename the test to `"tools/list exposes the 26-tool catalog"`, change `assert length(tool_names) == 24` to `== 26`, and add `list_organization_members list_project_members` to the `~w(...)` list.

- [ ] **Step 2: Run to verify they fail**

Run: `mix test test/estimate_web/mcp/authz_test.exs test/estimate_web/mcp/tools/project_members_test.exs test/estimate_web/mcp_server_integration_test.exs`
Expected: compile error / undefined modules and functions.

- [ ] **Step 3: Authz**

Append to `lib/estimate_web/mcp/authz.ex` (public functions, above the `defp`s; update the moduledoc's first sentence to "Authorization for MCP tools."):

```elixir
  @doc """
  Org admins and project owners may manage a project's collaborators — the
  web's `:can_manage_collaborators`. `project_collaborators` has no RLS, so the
  caller must have verified `project_id` against its org first (`ensure_project/2`).
  """
  def require_can_manage_project(project_id, %{role: role, user_id: user_id}) do
    cond do
      role in Membership.admin_roles() -> :ok
      collaborator_role(project_id, user_id) == "owner" -> :ok
      true -> {:error, :unauthorized}
    end
  end

  @doc """
  Read visibility of a project's collaborators: org admins and any collaborator.
  Everyone else gets `:not_found`, the same answer as for a missing project.
  """
  def require_can_view_project(project_id, %{role: role, user_id: user_id}) do
    if role in Membership.admin_roles() or collaborator_role(project_id, user_id) != nil,
      do: :ok,
      else: {:error, :not_found}
  end

  @doc "Gate for the project-member write tools: the project is in the caller's org and the caller may manage it."
  def manage_gate(project_id) do
    fn claims ->
      with {:ok, pid} <- ensure_project(project_id, claims.org_id) do
        require_can_manage_project(pid, claims)
      end
    end
  end
```

- [ ] **Step 4: Serializers + Write rendering**

`lib/estimate_web/mcp/serializers.ex` — add after `project_role/1`:

```elixir
  @doc "An org membership or a project collaborator (both carry `:user` and `:role`)."
  def member(%{user: user, role: role}) do
    %{user_id: user.id, name: user.name, email: user.email, role: role}
  end
```

and next to `project_url/2`:

```elixir
  def project_members_url(org_id, id), do: url_for(org_id, "/projects/#{id}/collaborators")
```

`lib/estimate_web/mcp/write.ex` — add these clauses immediately before `defp render({:error, msg}) when is_binary(msg)`:

```elixir
  defp render({:error, :last_owner}),
    do: Response.error(Response.tool(), "cannot remove or demote the last project owner")

  defp render({:error, reason}) when reason in [:member_not_found, :not_a_member],
    do: Response.error(Response.tool(), "no organization member with that email")

  defp render({:error, :not_a_project_member}),
    do: Response.error(Response.tool(), "not a project member")

  defp render({:error, :already_a_project_member}),
    do:
      Response.error(
        Response.tool(),
        "already a project member; use update_project_member to change the role"
      )

  defp render({:error, :self_change}),
    do: Response.error(Response.tool(), "you cannot change your own project access")
```

- [ ] **Step 5: The two tools**

`lib/estimate_web/mcp/tools/list_organization_members.ex`:

```elixir
defmodule EstimateWeb.MCP.Tools.ListOrganizationMembers do
  @moduledoc "List the organization's members (name, email, organization role). Use an email with add_project_member to grant project access."

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Response
  alias EstimateWeb.MCP.{Scope, Serializers}

  schema do
  end

  @impl true
  def execute(_params, frame) do
    members =
      Scope.with_scope(frame, fn %{org_id: org_id} ->
        Estimate.Organizations.list_organization_members(org_id)
      end)
      |> Enum.sort_by(&{String.downcase(&1.user.name || ""), &1.user.email})
      |> Enum.map(&Serializers.member/1)

    {:reply, Response.json(Response.tool(), %{members: members}), frame}
  end
end
```

`lib/estimate_web/mcp/tools/list_project_members.ex`:

```elixir
defmodule EstimateWeb.MCP.Tools.ListProjectMembers do
  @moduledoc "List who has access to a project and with which role (owner / editor / viewer). Visible to org admins and to the project's own members."

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Response
  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, Scope, Serializers}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
  end

  @impl true
  def execute(%{project_id: project_id}, frame) do
    result =
      Scope.with_scope(frame, fn claims ->
        with {:ok, pid} <- Authz.ensure_project(project_id, claims.org_id),
             :ok <- Authz.require_can_view_project(pid, claims) do
          {:ok, Portfolio.list_collaborators(pid)}
        end
      end)

    case result do
      {:ok, collaborators} ->
        members =
          collaborators
          |> Enum.sort_by(&{&1.role != "owner", String.downcase(&1.user.name || ""), &1.user.email})
          |> Enum.map(&Serializers.member/1)

        {:reply, Response.json(Response.tool(), %{project_id: project_id, members: members}), frame}

      {:error, :not_found} ->
        {:reply, Response.error(Response.tool(), "project not found"), frame}
    end
  end
end
```

Register both in `lib/estimate_web/mcp_server.ex` after `component(EstimateWeb.MCP.Tools.Search)`:

```elixir
  component(EstimateWeb.MCP.Tools.ListOrganizationMembers)
  component(EstimateWeb.MCP.Tools.ListProjectMembers)
```

- [ ] **Step 6: Covering tests + precommit**

Run: `mix test test/estimate_web/mcp test/estimate_web/mcp_server_integration_test.exs test/estimate_web/mcp_server_auth_test.exs` then `mix precommit`.

- [ ] **Step 7: Commit**

```bash
git add lib/estimate_web/mcp lib/estimate_web/mcp_server.ex test/estimate_web/mcp test/estimate_web/mcp_server_integration_test.exs
git commit -m "feat(mcp): list_organization_members + list_project_members; manage/view gates, member serializer, member error rendering

Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>"
```

---

### Task 3: Write tools — `add_project_member`, `update_project_member`, `remove_project_member`

**Files:**
- Create: `lib/estimate_web/mcp/project_members.ex`
- Create: `lib/estimate_web/mcp/tools/add_project_member.ex`, `update_project_member.ex`, `remove_project_member.ex`
- Modify: `lib/estimate_web/mcp_server.ex`, `README.md`
- Create: `test/estimate_web/mcp/tools/write_project_members_test.exs`
- Modify: `test/estimate_web/mcp/tools/write_catalog_test.exs`, `test/estimate_web/mcp_server_integration_test.exs`

**Interfaces:**
- Consumes (Task 1): `Portfolio.update_collaborator_role/2`, `Portfolio.remove_collaborator/1` returning `{:error, :last_owner}`; `Organizations.get_member_by_email/2`. (Task 2): `Authz.manage_gate/1`, `Serializers.member/1`, `Serializers.project_members_url/2`, `Write.render/1` atoms. Existing: `Write.execute(frame, gate_fun, run_fun)` — `run_fun` receives claims `%{org_id, user_id, role, scopes}` and returns `{:ok, map} | {:error, atom | binary | changeset}`; `Portfolio.add_collaborator(project_id, user_id, role)` returns `{:ok, collab} | {:error, :not_a_member} | {:error, changeset}`; `Portfolio.get_collaborator(project_id, user_id)`.
- Produces: `EstimateWeb.MCP.ProjectMembers.resolve_user/2`, `fetch_other/3`, `reply/4`.

- [ ] **Step 1: Failing tests**

`test/estimate_web/mcp/tools/write_project_members_test.exs`:

```elixir
defmodule EstimateWeb.MCP.Tools.WriteProjectMembersTest do
  use Estimate.DataCase, async: false

  import Estimate.{AccountsFixtures, PortfolioFixtures, MCPFixtures, MCPTestHelpers}

  alias Anubis.Server.Response
  alias Estimate.MCP.OAuth.Scopes
  alias Estimate.Portfolio
  alias EstimateWeb.MCP.Tools.{AddProjectMember, RemoveProjectMember, UpdateProjectMember}

  setup do
    %{user: owner, organization: org} = user_with_organization_fixture()
    org = enable_mcp_write(org)
    project = project_fixture(nil, owner)
    target = user_fixture(%{name: "Tara Target"})
    _ = membership_fixture(target, org, "member")
    %{owner: owner, org: org, project: project, target: target}
  end

  defp member(org, project_and_role \\ nil) do
    user = user_fixture()
    _ = membership_fixture(user, org, "member")

    with {project, role} <- project_and_role do
      {:ok, _} = Portfolio.add_collaborator(project.id, user.id, role)
    end

    user
  end

  # %{user_id => role} for the whole project — the state every denial must leave untouched
  defp roles(project) do
    project.id |> Portfolio.list_collaborators() |> Map.new(&{&1.user_id, &1.role})
  end

  defp error(reply) do
    assert {:reply, %Response{isError: true} = resp, _} = reply
    json_error(resp)
  end

  describe "add_project_member" do
    test "project owner adds an org member by email with a role", %{owner: owner, org: org, project: project, target: target} do
      assert {:reply, resp, _} =
               AddProjectMember.execute(
                 %{project_id: project.id, email: String.upcase(target.email), role: "editor"},
                 mcp_frame(owner, org, "member")
               )

      refute resp.isError
      body = json_content(resp)

      assert %{"user_id" => uid, "name" => "Tara Target", "email" => email, "role" => "editor"} = body
      assert uid == target.id
      assert email == target.email
      assert body["project_id"] == project.id
      assert body["url"] =~ "/projects/#{project.id}/collaborators"
      assert roles(project)[target.id] == "editor"
    end

    test "role defaults to viewer", %{owner: owner, org: org, project: project, target: target} do
      assert {:reply, resp, _} =
               AddProjectMember.execute(%{project_id: project.id, email: target.email}, mcp_frame(owner, org))

      refute resp.isError
      assert roles(project)[target.id] == "viewer"
    end

    test "an org admin who is not on the project may add, including themselves", %{org: org, project: project} do
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")

      assert {:reply, resp, _} =
               AddProjectMember.execute(
                 %{project_id: project.id, email: admin.email, role: "owner"},
                 mcp_frame(admin, org, "admin")
               )

      refute resp.isError
      assert roles(project)[admin.id] == "owner"
    end

    test "editor, viewer and non-collaborator callers are refused", %{org: org, project: project, target: target} do
      for spec <- [{project, "editor"}, {project, "viewer"}, nil] do
        caller = member(org, spec)
        before = roles(project)

        assert error(
                 AddProjectMember.execute(
                   %{project_id: project.id, email: target.email, role: "viewer"},
                   mcp_frame(caller, org, "member")
                 )
               ) == "not authorized"

        assert roles(project) == before
      end
    end

    test "an email outside the org is refused with the same text as an unknown one", %{owner: owner, org: org, project: project} do
      %{user: outsider} = user_with_organization_fixture()
      before = roles(project)

      for email <- [outsider.email, "nobody@example.com"] do
        assert error(
                 AddProjectMember.execute(%{project_id: project.id, email: email}, mcp_frame(owner, org))
               ) == "no organization member with that email"
      end

      assert roles(project) == before
    end

    test "adding an existing member is refused and keeps the role", %{owner: owner, org: org, project: project} do
      existing = member(org, {project, "viewer"})

      assert error(
               AddProjectMember.execute(
                 %{project_id: project.id, email: existing.email, role: "owner"},
                 mcp_frame(owner, org)
               )
             ) == "already a project member; use update_project_member to change the role"

      assert roles(project)[existing.id] == "viewer"
    end

    test "a foreign-org project is not found, even for an org owner", %{owner: owner, org: org, target: target} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert error(
               AddProjectMember.execute(%{project_id: foreign.id, email: target.email}, mcp_frame(owner, org))
             ) == "not found"

      assert roles(foreign) == %{other_owner.id => "owner"}
    end

    test "writes disabled and read-only scope are refused", %{owner: owner, org: org, project: project, target: target} do
      assert error(
               AddProjectMember.execute(
                 %{project_id: project.id, email: target.email},
                 mcp_frame(owner, org, "owner", Scopes.read_only())
               )
             ) =~ "read-only"

      {:ok, _} = Estimate.Organizations.update_mcp_write_settings(org, %{mcp_write_enabled: false})

      assert error(
               AddProjectMember.execute(%{project_id: project.id, email: target.email}, mcp_frame(owner, org))
             ) =~ "writes are disabled"

      refute Map.has_key?(roles(project), target.id)
    end
  end

  describe "update_project_member" do
    setup %{org: org, project: project} do
      %{editor: member(org, {project, "editor"})}
    end

    test "project owner changes a role", %{owner: owner, org: org, project: project, editor: editor} do
      assert {:reply, resp, _} =
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: editor.email, role: "viewer"},
                 mcp_frame(owner, org, "member")
               )

      refute resp.isError
      assert %{"user_id" => uid, "role" => "viewer", "url" => _} = json_content(resp)
      assert uid == editor.id
      assert roles(project)[editor.id] == "viewer"
    end

    test "an editor cannot change roles", %{org: org, project: project, editor: editor, owner: owner} do
      before = roles(project)

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: owner.email, role: "viewer"},
                 mcp_frame(editor, org, "member")
               )
             ) == "not authorized"

      assert roles(project) == before
    end

    test "you cannot change your own role", %{owner: owner, org: org, project: project} do
      _second_owner = member(org, {project, "owner"})

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: owner.email, role: "viewer"},
                 mcp_frame(owner, org)
               )
             ) == "you cannot change your own project access"

      assert roles(project)[owner.id] == "owner"
    end

    test "an org admin cannot demote the only owner", %{owner: owner, org: org, project: project} do
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: owner.email, role: "editor"},
                 mcp_frame(admin, org, "admin")
               )
             ) == "cannot remove or demote the last project owner"

      assert roles(project)[owner.id] == "owner"
    end

    test "an org member who is not on the project is refused as not a project member", %{owner: owner, org: org, project: project, target: target} do
      assert error(
               UpdateProjectMember.execute(
                 %{project_id: project.id, email: target.email, role: "editor"},
                 mcp_frame(owner, org)
               )
             ) == "not a project member"

      refute Map.has_key?(roles(project), target.id)
    end

    test "a foreign-org project is not found", %{owner: owner, org: org} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert error(
               UpdateProjectMember.execute(
                 %{project_id: foreign.id, email: other_owner.email, role: "viewer"},
                 mcp_frame(owner, org)
               )
             ) == "not found"

      assert roles(foreign) == %{other_owner.id => "owner"}
    end
  end

  describe "remove_project_member" do
    setup %{org: org, project: project} do
      %{viewer: member(org, {project, "viewer"})}
    end

    test "project owner removes a member", %{owner: owner, org: org, project: project, viewer: viewer} do
      assert {:reply, resp, _} =
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: viewer.email},
                 mcp_frame(owner, org, "member")
               )

      refute resp.isError

      assert json_content(resp) == %{
               "removed" => true,
               "project_id" => project.id,
               "user_id" => viewer.id,
               "email" => viewer.email
             }

      refute Map.has_key?(roles(project), viewer.id)
    end

    test "a viewer cannot remove anyone", %{org: org, project: project, viewer: viewer, owner: owner} do
      before = roles(project)

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: owner.email},
                 mcp_frame(viewer, org, "member")
               )
             ) == "not authorized"

      assert roles(project) == before
    end

    test "you cannot remove yourself", %{owner: owner, org: org, project: project} do
      _second_owner = member(org, {project, "owner"})

      assert error(
               RemoveProjectMember.execute(%{project_id: project.id, email: owner.email}, mcp_frame(owner, org))
             ) == "you cannot change your own project access"

      assert roles(project)[owner.id] == "owner"
    end

    test "an org admin cannot remove the only owner", %{owner: owner, org: org, project: project} do
      admin = user_fixture()
      _ = membership_fixture(admin, org, "admin")

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: project.id, email: owner.email},
                 mcp_frame(admin, org, "admin")
               )
             ) == "cannot remove or demote the last project owner"

      assert roles(project)[owner.id] == "owner"
    end

    test "removing someone who is not on the project is refused", %{owner: owner, org: org, project: project, target: target} do
      before = roles(project)

      assert error(
               RemoveProjectMember.execute(%{project_id: project.id, email: target.email}, mcp_frame(owner, org))
             ) == "not a project member"

      assert roles(project) == before
    end

    test "a foreign-org project is not found and untouched", %{owner: owner, org: org} do
      %{user: other_owner} = user_with_organization_fixture()
      foreign = project_fixture(nil, other_owner)

      assert error(
               RemoveProjectMember.execute(
                 %{project_id: foreign.id, email: other_owner.email},
                 mcp_frame(owner, org)
               )
             ) == "not found"

      assert roles(foreign) == %{other_owner.id => "owner"}
    end
  end
end
```

Notes: `mcp_frame(user, org)` defaults to role `"owner"` and full scope; pass `"member"` as the third argument to exercise the project-owner (non-admin) path — the role claim, not the fixture's real membership, is what the gates read. The `with {project, role} <- project_and_role` in `member/2` simply skips adding when `nil` is passed.

In `test/estimate_web/mcp/tools/write_catalog_test.exs`: add `add_project_member update_project_member remove_project_member` to `@write_tools` and rename the test to `"tools/list exposes all 16 write tools"`.

In `test/estimate_web/mcp_server_integration_test.exs`: rename to `"tools/list exposes the 29-tool catalog"`, `== 29`, and add the three names to the `~w(...)` list.

- [ ] **Step 2: Run to verify they fail** — undefined tool modules.

- [ ] **Step 3: Shared steps**

`lib/estimate_web/mcp/project_members.ex`:

```elixir
defmodule EstimateWeb.MCP.ProjectMembers do
  @moduledoc """
  Shared steps for the project-member write tools. People are addressed by
  email and must already belong to the caller's organization.

  `project_collaborators` has no RLS: callers pass only a `project_id` that
  `Authz.manage_gate/1` has already verified against the caller's org.
  """

  alias Estimate.{Organizations, Portfolio}
  alias EstimateWeb.MCP.Serializers

  @doc "The org member behind `email`. Same answer for a foreign and an unknown address."
  def resolve_user(email, org_id) do
    case Organizations.get_member_by_email(org_id, email) do
      %{user: user} -> {:ok, user}
      nil -> {:error, :member_not_found}
    end
  end

  @doc "The target's collaborator row on the project; never the caller's own (mirrors the web's self-guards)."
  def fetch_other(project_id, user, %{user_id: caller_id}) do
    case Portfolio.get_collaborator(project_id, user.id) do
      nil -> {:error, :not_a_project_member}
      %{user_id: ^caller_id} -> {:error, :self_change}
      collab -> {:ok, collab}
    end
  end

  @doc "Success body for add/update: the member plus where to see them."
  def reply(org_id, project_id, user, role) do
    %{user: user, role: role}
    |> Serializers.member()
    |> Map.put(:project_id, project_id)
    |> Map.put(:url, Serializers.project_members_url(org_id, project_id))
  end
end
```

- [ ] **Step 4: The three tools**

`lib/estimate_web/mcp/tools/add_project_member.ex`:

```elixir
defmodule EstimateWeb.MCP.Tools.AddProjectMember do
  @moduledoc "Give an existing organization member access to a project (org admin or project owner). Find emails with list_organization_members. Cannot invite people outside the organization."

  use Anubis.Server.Component, type: :tool

  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, ProjectMembers, Write}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
    field :email, :string, required: true, description: "Email of an existing organization member"

    field :role, :enum,
      values: ["owner", "editor", "viewer"],
      default: "viewer",
      description: "owner: manage access; editor: edit estimations; viewer: read-only"
  end

  @impl true
  def execute(params, frame) do
    role = params[:role] || "viewer"

    Write.execute(frame, Authz.manage_gate(params.project_id), fn %{org_id: org_id} ->
      with {:ok, user} <- ProjectMembers.resolve_user(params.email, org_id),
           :ok <- ensure_new(params.project_id, user),
           {:ok, _collab} <- Portfolio.add_collaborator(params.project_id, user.id, role) do
        {:ok, ProjectMembers.reply(org_id, params.project_id, user, role)}
      end
    end)
  end

  defp ensure_new(project_id, user) do
    if Portfolio.get_collaborator(project_id, user.id),
      do: {:error, :already_a_project_member},
      else: :ok
  end
end
```

`lib/estimate_web/mcp/tools/update_project_member.ex`:

```elixir
defmodule EstimateWeb.MCP.Tools.UpdateProjectMember do
  @moduledoc "Change a project member's role (org admin or project owner). You cannot change your own role, and a project always keeps at least one owner."

  use Anubis.Server.Component, type: :tool

  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, ProjectMembers, Write}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
    field :email, :string, required: true, description: "Email of the project member"
    field :role, :enum, values: ["owner", "editor", "viewer"], required: true
  end

  @impl true
  def execute(params, frame) do
    Write.execute(frame, Authz.manage_gate(params.project_id), fn %{org_id: org_id} = claims ->
      with {:ok, user} <- ProjectMembers.resolve_user(params.email, org_id),
           {:ok, collab} <- ProjectMembers.fetch_other(params.project_id, user, claims),
           {:ok, updated} <- Portfolio.update_collaborator_role(collab, params.role) do
        {:ok, ProjectMembers.reply(org_id, params.project_id, user, updated.role)}
      end
    end)
  end
end
```

`lib/estimate_web/mcp/tools/remove_project_member.ex`:

```elixir
defmodule EstimateWeb.MCP.Tools.RemoveProjectMember do
  @moduledoc "Remove a member's access to a project (org admin or project owner). You cannot remove yourself, and a project always keeps at least one owner. Undo by adding the member again."

  use Anubis.Server.Component, type: :tool

  alias Estimate.Portfolio
  alias EstimateWeb.MCP.{Authz, ProjectMembers, Write}

  schema do
    field :project_id, :string, required: true, description: "Project UUID"
    field :email, :string, required: true, description: "Email of the project member"
  end

  @impl true
  def execute(params, frame) do
    Write.execute(frame, Authz.manage_gate(params.project_id), fn %{org_id: org_id} = claims ->
      with {:ok, user} <- ProjectMembers.resolve_user(params.email, org_id),
           {:ok, collab} <- ProjectMembers.fetch_other(params.project_id, user, claims),
           {:ok, _removed} <- Portfolio.remove_collaborator(collab) do
        {:ok,
         %{removed: true, project_id: params.project_id, user_id: user.id, email: user.email}}
      end
    end)
  end
end
```

Register in `lib/estimate_web/mcp_server.ex` after `component(EstimateWeb.MCP.Tools.SetTaskEffort)`:

```elixir
  component(EstimateWeb.MCP.Tools.AddProjectMember)
  component(EstimateWeb.MCP.Tools.UpdateProjectMember)
  component(EstimateWeb.MCP.Tools.RemoveProjectMember)
```

- [ ] **Step 5: README**

In `README.md`, section "### MCP access: API keys, OAuth scopes and connected apps", add one paragraph after the two bullets:

```markdown
Project access can be managed over MCP as well: `list_organization_members` and `list_project_members` (read), and `add_project_member` / `update_project_member` / `remove_project_member` (write; org admins and project owners only). People are addressed by email and must already be members of the organization — MCP cannot invite anyone — and a project always keeps at least one owner.
```

- [ ] **Step 6: Covering tests + precommit**

Run: `mix test test/estimate_web/mcp test/estimate_web/mcp_server_integration_test.exs` then `mix precommit`.

- [ ] **Step 7: Commit**

```bash
git add lib/estimate_web/mcp lib/estimate_web/mcp_server.ex README.md test/estimate_web/mcp test/estimate_web/mcp_server_integration_test.exs
git commit -m "feat(mcp): add_project_member, update_project_member, remove_project_member (org admin or project owner; email-addressed; last owner protected)

Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>"
```

---

## Done criteria

- `tools/list` returns 29 tools; the five new names are present.
- No tool touches `project_collaborators` before `Authz.ensure_project/2` succeeded for the same `project_id`.
- `grep -n "Enum.count(socket.assigns.collaborators" lib/estimate_web/live/project_live/show/collaborators.ex` → empty (rule lives in the context).
- Every error text in Global Constraints appears verbatim in a test assertion.
- `mix precommit` green; no migrations; existing MCP tool tests unchanged.

## Unresolved questions

None.
