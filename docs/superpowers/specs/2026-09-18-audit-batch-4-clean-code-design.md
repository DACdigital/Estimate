# Audit batch 4 — clean code: persistence helpers, templates LiveView, small cleanups, MCP tools

Date: 2026-09-18. Follows batches 1–3 (`docs/superpowers/specs/2026-09-02-audit-batch-1-security-design.md`, `…-batch-2-security-design.md`, `2026-09-16-audit-batch-3-followups-decomposition-perf-design.md`). Addresses the audit's DRY/clean-code findings and the follow-ups carried from batch 3. Password-reset / email-confirmation work stays parked.

Four sub-batches, in order, each on its own branch with its own plan, subagent-driven, reviewed, then **merged locally to `main` (not pushed)**:

- **4A** persistence helpers — `Repo.insert_each/2`, `Repo.reorder_children/4`, adopted everywhere.
- **4B** `templates_live/show.ex` — characterize (0 tests today) → decompose like the estimator → close the authorization gaps.
- **4C** small cleanups — changeset helper, `Settings` idiom, `filtered_epics` home, `Grid.refresh_editing` fallback, shared test sort helper.
- **4D** MCP tools — `Read` wrapper, `Authz.edit_gate/2`, `Serializers.attrs/2`.

Test rules from `AGENTS.md` apply throughout: no `Process.sleep`, diverge-then-assert for characterization tests. No schema migrations in this batch. Every sub-batch except the named behaviour changes below is behaviour-preserving and gated by the existing suite (791 tests at `8529d80`).

---

## 4A — persistence helpers

### A1. `Estimate.Repo.insert_each/2`

```elixir
@spec insert_each(Enumerable.t(), (term -> Ecto.Changeset.t())) ::
        {:ok, [struct]} | {:error, Ecto.Changeset.t()}
```

Inserts each changeset in order, returns the inserted structs in the same order, halts on the first `{:error, changeset}`. No transaction of its own: callers already run inside `Repo.transaction`/`Ecto.Multi.run` or accept partial inserts today (no behaviour change). Lives on `Estimate.Repo` next to `ensure_org_context/1` — the module already hosts cross-cutting persistence helpers, and every caller aliases `Repo`. (Rejected: a separate `Estimate.Repo.Batch` module — one more alias for two functions.)

**Adoption (11 loops → one call each; the caller's `with` composes children):**

| Site | Today | After |
|---|---|---|
| `accounts.ex` `seed_default_currencies/1` | `reduce_while :ok` | `with {:ok, _} <- Repo.insert_each(defaults, &Currency.changeset(%Currency{}, Map.put(&1, :organization_id, org_id))), do: :ok` |
| `accounts.ex` `seed_default_role_templates/1` | `reduce_while` with nested rate insert | `insert_each` for the templates, then `Enum.zip(defaults, templates)` and `maybe_create_template_rate/3` per pair with `Enum.find_value(pairs, :ok, fn pair -> match?({:error, _}, result = rate.(pair)) && result end)`-style first-error short-circuit (private `first_error/2` in `Accounts`) |
| `templates.ex` `create_template_with_epics/2` (`:epics_tasks` Multi step) + `insert_template_tasks/2` | two `reduce_while` | epics via `insert_each`, then per epic `insert_each` of its tasks inside the same Multi step |
| `portfolio.ex` `copy_roles_from_templates/2` | `reduce_while :ok` | `with {:ok, _} <- Repo.insert_each(...)`, `:ok` |
| `estimation_engine/copy.ex` `:roles` step | `reduce_while` building `old_id => new_id` | `insert_each` then `Map.new(Enum.zip(old_roles, new_roles), fn {o, n} -> {o.id, n.id} end)` |
| `copy.ex` `copy_epics_with_estimates/3`, `copy_tasks_with_estimates/3`, `copy_estimates/3` | three nested `reduce_while` | `insert_each` per level; children in the callback's `with` |
| `estimation_engine/tasks.ex` `create_task_with_estimates` `:estimates` step | `reduce_while` | `insert_each` (keeps the `foreign_key_constraint(:estimation_role_id)` in the changeset fn) |
| `estimation_engine/import.ex` `insert_epics_and_tasks/2`, `insert_tasks/2` | two `reduce_while` | `insert_each` per level |
| `estimation_engine/estimations.ex` `create_estimation/1` default roles | `reduce_while` | `insert_each` over `Enum.with_index(defaults)` |
| `estimation_engine/roles.ex` `insert_roles/2` | `reduce_while` + reverse | `insert_each` (already ordered) |

`json_import.ex`'s `reduce_while` loops are validation, not inserts — untouched.

Tests: `test/estimate/repo_insert_each_test.exs` — ordered success; halt on first failing changeset returns that changeset and inserted nothing after it; empty input → `{:ok, []}`. Existing context/LV tests are the behaviour gate for every adoption.

### A2. `Estimate.Repo.reorder_children/4`

```elixir
@spec reorder_children(module, atom, binary, [binary]) :: :ok | {:error, :stale_reorder | term}
```

Moved from `Estimate.EstimationEngine.Helpers.reorder_children/5` (which is deleted). Semantics unchanged: count check → `{:error, :stale_reorder}`; transactional `update_all` per id scoped to the parent; `:ok`. The broadcast callback argument is dropped — engine callers do `with :ok <- Repo.reorder_children(...) do broadcast; :ok end`.

**Adoption:** `epics.ex`, `roles.ex`, `tasks.ex` (already via the helper); **new:** `templates.ex` `reorder_template_epics/2`, `reorder_template_tasks/2`; `accounts.ex` `reorder_role_templates/2`.

**Behaviour change (intended, flagged):** the three new adopters gain the stale-reorder guard; today a partial id list silently reorders a subset. Their LV callers (`TemplatesLive.Show` reorder handlers, `RolesLive.Index` role-template reorder) handle `{:error, :stale_reorder}` with flash `"Order changed elsewhere; reloaded"` + reload.

Tests: `test/estimate/repo_reorder_children_test.exs` (happy path, stale count, cross-parent id ignored); one test per new adopter proving the guard; the estimator's existing reorder tests are the gate for the engine callers.

---

## 4B — `templates_live/show.ex` (603 lines, 0 tests)

### B1. Characterization first
`test/estimate_web/live/templates_live/show_test.exs` (+ `test/support/templates_live_helpers.ex` mirroring `EstimatorLiveHelpers`: `setup_template/1` seeding one template with one epic and two tasks, mounting as the org owner; `mount_as/2` for a non-admin member). Covers: mount perimeter (admin vs member `is_admin`), every `handle_event` (update_template, add/edit/save-create/save-update/confirm/delete epic; add/edit/save-create/save-update/confirm/delete task; reorder_epics/tasks; close_modal; cancel_delete), modal state, and **today's** gating (member denied on saves/deletes/reorders; member *allowed* to open modals — characterized as-is, changed in B3). Diverge-then-assert. Expected ~35 tests, green on the unmodified LV before any split.

### B2. Decompose (behaviour-preserving)
Mirror `EstimatorLive`: `TemplatesLive.Show.Authz` (`find_epic/2`, `find_task/3`, `reload_template/1`, `reload_and_close/1`, `not_found/1`; `require_admin/2` keeps coming from `AuthHelpers` via `:live_handlers`), `Show.Epics` (add/edit/save ×2/confirm/delete/reorder), `Show.Tasks` (same seven), `Show.Template` (`update_template`, `close_modal`, `cancel_delete`). Handler modules `use EstimateWeb, :live_handlers` with `Reads:`/`Writes:` moduledocs. `Show` = `mount/3`, `render/1` (HEEx unchanged, ~315 lines), delegations. Reorders switch to `Repo.reorder_children/4` via the `Templates` context (4A) with the stale-reorder flash. Gate: B1 suite + precommit after every move.

### B3. Close the gaps (behaviour change, own commit, tests diverged then asserted)
- `require_admin` on `add_epic`, `edit_epic`, `confirm_delete_epic`, `add_task`, `edit_task`, `confirm_delete_task` (today a member can open modals and stage a delete; the save/delete is denied, but the UI state is wrong and `deleting_*` assigns are set). Denial flash: the existing `require_admin` text.
- `find_epic/2` / `find_task/3` return `nil` safely; handlers flash `"Not found"` (today an unknown epic id crashes `find_task` on `nil.tasks`).
- `update_template` error branch flashes `"Could not save template"` instead of silently returning.
- B1 tests that characterized the old gating are updated in this commit with the new expectations (and a comment naming B3).

Rejected: a generic epic/task outline editor shared with the estimator — different schemas and contexts, streams on one side only.

---

## 4C — small cleanups

- **C1** `Estimate.ChangesetHelpers.validate_name(changeset, max)` = `validate_required([:name]) |> validate_length(:name, min: 1, max: max)`; adopted by the three template schemas (`max: 200/200/500`). The engine schemas' `update_changeset/2` clauses (`Epic` 200, `Task` 500, `Estimation` 200: `validate_required([:name])` + `validate_length(:name, min: 1, max: n)`) are byte-identical in effect and adopt it too; their `changeset/2` clauses require extra fields and stay as they are.
- **C2** `EstimatorLive.Settings.save_settings/2` and `delete_estimation_role/2` resolve roles from `@estimation.roles` (`Enum.find` after `Authz.belongs_to_estimation?(estimation, :role, id)`), removing the `EstimationEngine.get_role!/2` round-trip and the `NoResultsError` path for a foreign-org id; denial stays `{:error, :unauthorized_role}` → flash "Could not update roles" / "Not authorized" as today. Existing settings tests (incl. the foreign-role denial) are the gate.
- **C3** `ViewState.filtered_epics/2` moves to `Rows.filtered_epics/2`; `ViewState` keeps a `defdelegate`. Removes the pure-module → handler-module dependency.
- **C4** `Grid.upsert_task_rows_only/2` (used by `refresh_editing/3`) gets the same `[] -> reset(socket)` fallback as `upsert_task/2`; test: editing key for a task hidden by the priority filter resets instead of no-op.
- **C5** `EstimatorLiveHelpers.by_order/0` returns `&{&1.position, NaiveDateTime.to_erl(&1.inserted_at), &1.id}`; the four duplicated sort keys (`epics_test`, `tasks_test`, `realtime_test`, `estimations_current_test`) use it. Test-support only.
- **C6** Dead code: the plugin scanner flagged 11 functions; all are false positives (`?`/`!`-suffixed names, HEEx `<.component>` calls, `plug :atom`). Nothing to delete. Recorded here so the next audit does not re-investigate.

---

## 4D — MCP tools (29 files after 4E; behaviour-preserving)

*Amended 2026-11-30 (after 4E): covers the five project-access tools; param helpers move to a new `Params` module; `edit_gate` gains a `:project` kind; project check loses its preloads.*

- **D1** `EstimateWeb.MCP.Read`:
  - `fetch(frame, not_found_label, fun)` — `Scope.fetch/2`; `fun` returns the ready JSON map (tools move their serialization into `fun`) or `{:error, :not_found}`. Map → `Response.json(Response.tool(), map)`; `{:error, :not_found}` / `Ecto.NoResultsError` / `Ecto.Query.CastError` → `Response.error(Response.tool(), not_found_label)`; returns `{:reply, resp, frame}`.
  - `list(frame, fun)` — `Scope.with_scope/2` + `Response.json`.
  - Adopted by every read tool (13: `get_*`, `list_*` incl. `list_organization_members` and `list_project_members`, `search`); entity-specific messages (`"customer not found"`, `"project not found"`, …) preserved verbatim.
- **D2** `EstimateWeb.MCP.Authz.edit_gate(kind, id) :: (claims -> :ok | {:error, _})` = the closure `fn claims -> with {:ok, pid} <- project_id_for(kind, id, claims.org_id), do: require_can_edit_project(pid, claims) end`, `kind in [:project, :estimation, :epic, :role, :task]`; adopted by the ten write tools that spell it out: `add_task`, `add_estimation_role`, `add_epic`, `set_task_effort`, `update_epic`, `update_estimation_role`, `update_task`, `update_estimation`, `update_project`, `create_estimation`.
  - `project_id_for(:project, id, org_id)` uses new `Portfolio.project_in_org?/2` (`Repo.exists?`, same `where` as `get_project!/2`, org context); `ensure_project/2` delegates to it — no more three preload queries per project-gated call (4E follow-up). `manage_gate/1` unchanged.
- **D3** `EstimateWeb.MCP.Params` (tool params → context attrs; not `Serializers`, which is structs → JSON):
  - `attrs(params, keys)` = `params |> Map.take(keys) |> Map.new(fn {k, v} -> {to_string(k), v} end)`; adopted in `update_epic`, `update_task`, `update_customer`, `update_project`, `update_estimation`.
  - `currency_change(params, org_id, attr_key)` — replaces three private copies (`update_customer` → `"default_currency_id"`; `update_estimation`, `update_project` → `"currency_id"`).
  - `num(n)` — whole-number float → integer; replaces five private copies (`add_estimation_role`, `update_estimation_role`, `create_estimation`, `add_task`, `set_task_effort`).
- Gate: existing MCP tests (`test/estimate_web/mcp/**`, incl. `catalog_test`, and `mcp_server_integration_test.exs`) pass unmodified; new `read_test.exs` (found / not found / CastError), `params_test.exs`, `project_in_org_test.exs` (incl. app-role RLS case), `authz_test.exs` additions for `edit_gate/2`.

---

## 4E — MCP project access tools (NEW feature; runs BEFORE 4D)

Added 2026-11-30 on request (Discord thread "EstiMate MCP: zarządzanie dostępem do projektu", 2026-11-26): an assistant that creates an estimation must be able to see and change who has access to the project. Approved in chat: 4E before 4D; include the org-member lookup tool; removal allowed; last-owner rule moves into the context (web behaviour change).

**Security baseline.** `project_collaborators` has RLS **disabled** (migration `20260211210417`), and `users`/`memberships` have none. Nothing below may rely on RLS: every tool resolves the project through `Portfolio.get_project!(id, claims.org_id)` (or `get_project_for_user!/2`) first, and resolves people only through a membership in `claims.org_id`.

### E1 — context (`Estimate.Portfolio`, `Estimate.Organizations`)
- `Portfolio.update_collaborator_role/2` and `Portfolio.remove_collaborator/1` return `{:error, :last_owner}` when the change would leave the project with no `"owner"` collaborator. Check and write run in one `Repo.transaction`, with the project's owner rows locked `FOR UPDATE` first, so two concurrent demotions/removals cannot both pass.
- A project that already has zero owners is not blocked from non-owner changes.
- Both return `{:error, :not_found}` when the collaborator row no longer exists (a concurrent caller removed it); the write is applied to the row re-read under the lock.
- `Organizations.delete_membership/2` and `leave_organization/2` take the same owner-row lock (`Portfolio.lock_owner_rows_of_projects_owned_by/2`, run under the org context) before deciding whether the user is a project's last owner, so they cannot race the two functions above.
- `Organizations.get_member_by_email(org_id, email) :: %Membership{user: %User{}} | nil` — membership in that org whose user has that email (`users.email` is `citext`, so the match is case-insensitive); input is trimmed.
- Web (`ProjectLive.Show.Collaborators`): `remove_collaborator` drops its own owner-count pre-check and maps `{:error, :last_owner}` to the existing flash `"Cannot remove the last project owner"`; `change_collaborator_role` maps it to `"Cannot demote the last project owner"`. **Behaviour change:** an org admin can no longer demote a project's only owner.

### E2 — authorization (`EstimateWeb.MCP.Authz`)
- `require_can_manage_project(project_id, claims) :: :ok | {:error, :unauthorized}` — org `owner`/`admin`, or a project collaborator with role `"owner"`. Mirrors the web's `:can_manage_collaborators`. Editors and viewers are refused.
- Write tools gate with `ensure_project/2` then `require_can_manage_project/2` (unknown or foreign project → `not found`, before any authorization answer), on top of `Write.execute/3`'s write-scope and org write-toggle checks.
- An org member who is not on the project also gets `not found` (the `projects` RLS policy hides the project from them, so the lookup fails first and no project existence leaks); only editors and viewers of the project get `not authorized`.

### E3 — tools (5 new; catalog 24 → 29, write tools 13 → 16)
People are addressed by **email**; responses carry `user_id`, `name`, `email`, `role`.

| Tool | Kind | Params | Who | Result |
|---|---|---|---|---|
| `list_organization_members` | read | — | any org member | `%{members: [%{user_id, name, email, role}]}` (org role), ordered by name then email |
| `list_project_members` | read | `project_id` | org admin, or any collaborator of that project (same split as `get_project`); otherwise `project not found` | `%{project_id, members: [%{user_id, name, email, role}]}` (project role), owners first, then name |
| `add_project_member` | write | `project_id`, `email`, `role` (enum owner/editor/viewer, default `viewer`) | manage gate | the member map + `url` |
| `update_project_member` | write | `project_id`, `email`, `role` (required) | manage gate | the member map + `url` |
| `remove_project_member` | write | `project_id`, `email` | manage gate | `%{removed: true, project_id, user_id, email}` |

Rules and error text (all rendered as tool errors, no state change):
- email is not a member of the caller's org → `"no organization member with that email"` — same text whether or not the address exists elsewhere (no cross-org oracle). No invites through MCP.
- `add` when already a collaborator → `"already a project member; use update_project_member to change the role"`.
- `update`/`remove` when not a collaborator → `"not a project member"`.
- `update`/`remove` targeting the caller's own row → `"you cannot change your own project access"` (mirrors `Portfolio.can_change_role?/3` and `can_remove_collaborator?/4`). Adding yourself is allowed (org admin joining a project).
- `{:error, :last_owner}` → `"cannot remove or demote the last project owner"`.
- New atoms are rendered centrally in `Write.render/1` (`:last_owner`, `:member_not_found`, `:not_a_project_member`, `:already_a_project_member`, `:self_change`).
- `url` = `Serializers.project_url(org_id, project_id) <> "/collaborators"`.

### E4 — gate
- Context tests: last-owner on demote and on remove (blocked), allowed when a second owner exists, allowed for non-owner rows on a zero-owner project; `get_member_by_email` (hit, case-insensitive hit, other-org user → nil).
- Web tests: existing last-owner tests stay green; new test for the demote flash.
- MCP tests (`test/estimate_web/mcp/tools/project_members_test.exs`, `write_project_members_test.exs`): each tool's happy path; viewer/editor/non-collaborator denied; foreign-org project → not found for every tool; foreign-org email refused; self-change refused; last owner refused; writes disabled and read-only scope refused; every denial asserts the collaborator rows are unchanged.
- Catalog tests updated: `tools/list` = 29 tools; write catalog lists the 3 new write tools.
- README "MCP access" section gains one line on project access tools.

---

## Non-goals
- No changes to `Calculator`, RLS policies, migrations, CSP, or JS.
- No decomposition of the other 400–500-line LiveViews (`project_live/index`, `settings_live/currencies`, `roles_live/index`, `account_settings`) — candidates for a later batch.
- 4D adds no MCP tools and changes no response shapes. (4E is the one deliberate exception: five new tools; existing tools' responses unchanged.)
- No invites or org-membership changes through MCP; no audit-log table.

## Risks & mitigations
- **`insert_each` in Multi steps** — the callback runs on the same connection; no new transaction. Reviewer checks every adopted site still returns the shape its Multi/`with` expects.
- **Stale-reorder guard on templates/role-templates** — intended behaviour change; LV callers handle the error; one test per adopter.
- **4B B3 changes gating** — done in its own commit after the preserving split, with tests updated deliberately.
- **MCP `Read` wrapper** — response bytes must not change; existing tool tests assert on rendered JSON.
