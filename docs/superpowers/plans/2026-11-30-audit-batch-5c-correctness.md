# Audit Batch 5C — Correctness Leftovers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close the thirteen small correctness items left over from audit batches 2–5B, each with a test that fails without its fix.

**Architecture:** Five independent tasks grouped by area: data layer, ordering, LiveView event safety, project-access leftovers, integrations. No new subsystem; one small new module (`EstimateWeb.SafeEvents`).

**Tech Stack:** Elixir 1.20 / Phoenix 1.8 / LiveView 1.1 / Ecto 3.14 / Postgres 17 (RLS) / anubis_mcp 1.9.

**Spec:** `docs/superpowers/specs/2026-11-30-audit-batch-5-deps-gates-coverage-design.md`, section 5C (items 1–13).

## Global Constraints

- Test first: every fix has a test that fails before it and passes after; the report shows both runs. A test that passes with the fix reverted is not accepted.
- Existing tests stay unmodified unless a task says a behaviour changes on purpose; each such edit is listed in the report with the reason.
- Gates must stay green: `mix precommit` (includes `credo --strict`) and `mix lint`; coverage must not drop below the 79% threshold (`mix test --cover`).
- Migrations: generate with `mix ecto.gen.migration <name>`; they must run as a plain non-superuser owner — verify with `bash priv/ci/prod_shape_check.sh`.
- MCP: no tool added, removed or renamed; no schema change except where a task says so.
- Never nest modules in one file. No `String.to_atom/1` on input. Predicates end in `?`.
- Known flake until Task 5 fixes it: `test/estimate_web/live/user_live/account_security_test.exs:54` — rerun once, report.
- Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **A malformed event payload from a browser** (missing key, unknown event) must not crash a LiveView — but a genuine bug (a function head that fails on something other than the client's payload) must still crash loudly. Task 3 tests both sides.
2. **Two people creating rows at the same moment** get the same `position`; ordering must stay stable (existing tie-breakers stay). Task 2 keeps them and says so.
3. **A member being removed while a project is being reassigned to them** — the lock in Task 4 must be taken inside the same transaction as the reassignment; a lock taken outside protects nothing.
4. **The model cache after a restart or clock quirk** — monotonic time is negative on most hosts; Task 5's test must run the real fetch-then-hit path, not a seeded entry.
5. **A new index on a table the app role writes to** — the migration must work as a plain owner and must not need superuser; Task 1 runs the prod-shape check.

---

### Task 1: data-layer leftovers (items 1, 4, 13, 8, 9)

**Files:**
- Create: one migration (`mix ecto.gen.migration add_oauth_client_id_indexes`), `test/estimate/schema_indexes_test.exs`
- Modify: `lib/estimate/crm/customer.ex`, `lib/estimate/portfolio/project.ex`, `lib/estimate/organizations.ex`, tests that call `get_join_request!/1`
- Possibly create (only if missing): tests for items 8 and 9

- [ ] **Step 1 (item 1):** Failing test `test/estimate/schema_indexes_test.exs`: query `pg_indexes` and assert an index exists on `oauth_codes (client_id)` and on `oauth_tokens (client_id)` (match on `indexdef` containing `(client_id)`). Then the migration: `create index(:oauth_codes, [:client_id])`, `create index(:oauth_tokens, [:client_id])` (plain indexes; tables are small). `bash priv/ci/prod_shape_check.sh` passes.
- [ ] **Step 2 (item 4):** `Estimate.ChangesetHelpers.validate_name/2` (= `validate_required([:name])` + `validate_length(:name, min: 1, max: max)`) replaces the hand-written name rule in `Customer.changeset` (max 200; `validate_required([:key])` stays for the key) and `Project.changeset` (max 200; `validate_required([:customer_id])` stays). Error messages and their order per field must not change: first add characterization tests (blank name, 201-character name, missing key / missing customer) asserting the exact `errors_on/1` maps, see them pass on the old code, refactor, see them still pass.
- [ ] **Step 3 (item 13):** Delete `Organizations.get_join_request!/1` (the arity without an organization). Its only callers are two tests in `test/estimate/accounts_test.exs`; switch them to `get_join_request!(id, org_id)`. `grep -rn "get_join_request!(" lib test` shows only the two-argument form.
- [ ] **Step 4 (item 8, verify and pin):** The OAuth consent page must identify the client by redirect host, never by the client-supplied `client_name`. Read `lib/estimate_web/controllers/oauth_authorize_html/consent.html.heex` and the controller. If a test already asserts that a registered `client_name` (e.g. `"Totally Legit Bank"`) does not appear in the rendered consent page and the redirect host does, name it in the report and do nothing. Otherwise add that test next to the existing consent tests. No template change expected; if `client_name` IS rendered, stop and report.
- [ ] **Step 5 (item 9, verify and pin):** `Estimate.Encryption.Rotation` — the update in `rotate_field` (org secrets) must carry the same version guard as `rotate_user` (`WHERE <version_field> == ^old_version`, 0 rows → `:unchanged`). Read it. If guarded and a test covers "row moved to the current version between read and update → `:unchanged`, stored ciphertext untouched" for an org field, name the test and do nothing. If guarded but untested, add the test. If not guarded, add the guard test-first.
- [ ] **Step 6:** `mix precommit`, `mix lint`. Commits: `perf(db): index oauth_codes.client_id and oauth_tokens.client_id`; `refactor: Customer and Project use validate_name/2; drop unscoped get_join_request!/1`; plus `test: pin consent client identification / rotation version guard` if Steps 4–5 added tests.

---

### Task 2: `position` assigned on create (item 2)

**Files:**
- Modify: `lib/estimate/estimation_engine/epics.ex`, `tasks.ex`, `roles.ex`, `lib/estimate_web/mcp/tools/add_epic.ex`, `add_task.ex`, `add_estimation_role.ex`
- Test: `test/estimate/estimation_engine/position_on_create_test.exs` (new), MCP tool tests (additions)

**Behaviour (intended change):** when the attrs given to `EstimationEngine.create_epic/1`, `create_task/1`, `create_task_with_estimates/3` or `create_role/1` carry no position (key absent, or `nil`), the row gets `max(position) + 1` among its siblings (epics and roles: same `estimation_id`; tasks: same `epic_id`), `0` when there are none. An explicit position (including `0`) is honoured unchanged. Computed inside the same `Repo.ensure_org_context/1` call as the insert. No lock: two simultaneous creates may get the same number, and the existing tie-breakers (`EstimatorLiveHelpers.by_order/0` and the `order_by` clauses) keep ordering stable — do not remove them.
MCP: `add_epic` and `add_task` stop defaulting to `0` (pass the position only when the client sent one); `add_estimation_role` stops sending `"position" => 0`. Tool schemas unchanged.
Other callers that pass explicit positions (import, copy, templates, `estimator_live/settings.ex` `position: length(estimation.roles)`) are untouched.

- [ ] **Step 1: Failing tests** (`use Estimate.DataCase`; fixtures as in `test/estimate/estimation_engine/` neighbours):
  - epic: with epics at positions 0 and 5 in an estimation, `create_epic(%{"estimation_id" => id, "name" => "N"})` → position 6; first epic of an empty estimation → 0; explicit `"position" => 0` with siblings present → 0; atom-keyed attrs behave the same.
  - task: same three cases per epic; siblings in another epic do not count; `create_task_with_estimates/3` same.
  - role: same three cases per estimation.
  - MCP: `add_epic` twice without `position` → second epic's `position` is the first's + 1 (assert on the JSON reply and the DB); `add_task` likewise; `add_estimation_role` → appended after existing roles.
- [ ] **Step 2:** Run → fail (positions are 0).
- [ ] **Step 3:** Implement one private helper per context module or a shared `Helpers.next_position(queryable, field, parent_id)`; keep attrs' key style (string vs atom) intact when putting the position.
- [ ] **Step 4:** Run → pass. Full suite: any existing test that asserted `position == 0` for a second created row is asserting the old default — list each, update the expectation, explain in the report.
- [ ] **Step 5:** `mix precommit`, `mix lint`. Commit: `feat: new epics, tasks and roles are appended (position = max + 1) instead of landing at 0`.

---

### Task 3: no client payload can crash a LiveView (item 3)

**Files:**
- Create: `lib/estimate_web/safe_events.ex`, `test/estimate_web/safe_events_test.exs`, `test/estimate_web/live/safe_events_integration_test.exs`
- Modify: `lib/estimate_web.ex` (`live_view/0` and `live_component/0` quote blocks)

**Design (binding):** a `__before_compile__` hook wraps the module's `handle_event/3`:

```elixir
defmodule EstimateWeb.SafeEvents do
  @moduledoc "…"
  require Logger

  defmacro __before_compile__(env) do
    if Module.defines?(env.module, {:handle_event, 3}) do
      quote do
        defoverridable handle_event: 3

        @impl true
        def handle_event(event, params, socket) do
          super(event, params, socket)
        rescue
          error in FunctionClauseError ->
            EstimateWeb.SafeEvents.recover(error, __STACKTRACE__, __MODULE__, event, params, socket)
        end
      end
    else
      quote do
        @impl true
        def handle_event(event, params, socket),
          do: EstimateWeb.SafeEvents.ignore(__MODULE__, event, params, socket)
      end
    end
  end

  # unmatched?/3, recover/6, ignore/4
end
```

- `unmatched?(%FunctionClauseError{}, stacktrace, params) :: boolean` — true only when the **top** stack frame is `{_mod, _fun, args, _}` with `args` a list (FunctionClauseError carries the arguments there) **and** `params` is one of those arguments (`Enum.any?(args, &(&1 === params))`). That is exactly "a function head did not match while being handed the client's payload" — the LiveView's own `handle_event/3` head or a handler function it delegates to with the raw params. Anything else (a mismatch deeper in the call tree on other arguments) is a real bug.
- `recover/6`: when `unmatched?` → `Logger.warning` with the LiveView module, the event name and the sorted param **keys** (never the values) → `{:noreply, socket}`; otherwise `reraise error, stacktrace`.
- `ignore/4` (module defines no `handle_event/3` at all): same warning → `{:noreply, socket}`.
- Wire it with `@before_compile EstimateWeb.SafeEvents` in both quote blocks of `lib/estimate_web.ex`. LiveComponents' `handle_event/3` has the same shape.

If `defoverridable` + `super` cannot be used this way with modules that define `handle_event/3` through several clauses and `@impl true` (compile error or warning under `--warnings-as-errors`), stop and report the exact message — do not switch to a different mechanism on your own.

- [ ] **Step 1: Failing unit tests** (`test/estimate_web/safe_events_test.exs`, `use ExUnit.Case, async: true`): build real `FunctionClauseError`s by calling small local functions inside `try/rescue` and capturing `__STACKTRACE__`:
  - head mismatch on the params map → `unmatched?` true;
  - head mismatch on a different term while params is not an argument → false;
  - a stacktrace whose top frame has an arity instead of args → false;
  - `recover/6` with an unmatched error returns `{:noreply, socket}` and logs a warning containing the event name and the param keys but **not** a param value (use `ExUnit.CaptureLog`; send `%{"secret" => "hunter2"}` and `refute log =~ "hunter2"`);
  - `recover/6` with any other `FunctionClauseError` re-raises it.
- [ ] **Step 2: Failing integration tests** (`test/estimate_web/live/safe_events_integration_test.exs`, using the estimator and one settings LiveView through the existing helpers in `test/support/`): for each LiveView — `render_hook(view, "no_such_event", %{})` and one real event with its required key missing (pick an event whose handler head destructures params, e.g. a `"delete_…"`/`"edit_…"` event sent with `%{}`) → the view process is still alive (`Process.alive?/1` is banned in tests: instead call `render(view)` afterwards and assert an element that proves it still renders, and assert the DB row the event would have changed is unchanged). Before the fix these crash the LiveView (the test process gets an exit) — capture that as the RED evidence.
- [ ] **Step 3:** Implement the module and wire it. `mix compile --warnings-as-errors` must be clean across all ~26 LiveViews and the LiveComponents.
- [ ] **Step 4:** Unit + integration tests pass. Full suite: an existing test that asserted a crash on a malformed payload (search for `catch_exit`, `assert_raise FunctionClauseError`, `trap_exit` in `test/estimate_web/live`) now needs the new expectation — list each change.
- [ ] **Step 5:** `mix precommit`, `mix lint`. Commit: `fix(web): a malformed or unknown LiveView event is logged and ignored instead of crashing the view`.

---

### Task 4: project-access leftovers (items 5, 6, 7)

**Files:**
- Modify: `lib/estimate_web/live/project_live/show/collaborators.ex` (+ its template/component), `lib/estimate/organizations.ex`, `lib/estimate_web/mcp/project_members.ex`, `lib/estimate_web/mcp/tools/remove_project_member.ex`
- Test: additions to `test/estimate_web/live/project_live/show_test.exs` (or its collaborators test file), `test/estimate/` membership tests, `test/estimate_web/mcp/tools/write_project_members_test.exs`

- [ ] **Step 1 (item 5 — role dropdown snaps back):** After a refused role change (last owner; not authorized) the server state is unchanged, so LiveView sends no diff and the browser keeps showing the role the user picked. Fix: the role `<select>` (or its wrapping form) gets a DOM id that includes a revision counter assign (`@collaborators_rev`, starts at 0) which every refused change increments, so the element is re-created with the persisted value. Test: after a refused change, the select for that collaborator has a different DOM id than before and its selected option is the persisted role; after a successful change the selected option is the new role. RED first.
- [ ] **Step 2 (item 6 — reassignment target cannot vanish mid-flight):** In `Organizations.delete_membership/2`, inside the `:validate` step of the Multi (i.e. inside the transaction, after `lock_owner_rows_of_projects_owned_by/2`), lock the membership rows of the reassignment targets: `from(m in Membership, where: m.organization_id == ^org_id and m.user_id in ^new_owner_ids, lock: "FOR UPDATE")`, and derive `member_ids` for the `:invalid_member` check from the locked rows (targets) — the full-organization member list query in `validate_reassignments/3` is then no longer needed for that check. Error atoms unchanged. Tests: (a) existing reassignment tests stay green; (b) a target who is not a member → `{:error, :invalid_member}` (keep/extend); (c) the lock is really issued inside the transaction: attach a telemetry handler for `[:estimate, :repo, :query]` during `delete_membership/2` with a reassignment and assert a `SELECT … FROM "memberships" … FOR UPDATE` statement was run between `begin` and `commit` (detach the handler in `on_exit`). (The Ecto sandbox gives one connection, so real contention cannot be tested; say so in the report.)
- [ ] **Step 3 (item 7 — leftover collaborator rows of ex-members):** `delete_membership/2` already deletes the removed user's collaborator rows in that organization. Rows from before that code existed may remain; they are inert (no membership → no org context → RLS hides the project) but clutter the member list and cannot be removed over MCP, because `ProjectMembers.resolve_user/2` only finds organization members. Change: for `remove_project_member` only, when no organization member has that e-mail, fall back to a collaborator **of that project** whose user has that e-mail (case-insensitive, trimmed — same normalisation as `Organizations.get_member_by_email/2`). Still subject to the manage gate, the self-change rule and the last-owner guard; reply shape unchanged. `add_project_member` and `update_project_member` keep requiring an organization member. Tests: a collaborator row whose user has no membership in the org is listed by `list_project_members` (assert current behaviour) and can be removed with `remove_project_member` (row gone); if it is the last owner → "cannot remove or demote the last project owner", row unchanged; `update_project_member` for the same e-mail still answers "no organization member with that email". No data migration.
- [ ] **Step 4:** `mix precommit`, `mix lint`. Commits: `fix(web): role select shows the persisted role again after a refused change`; `fix: lock reassignment targets' memberships while deleting a membership`; `fix(mcp): remove_project_member can remove a collaborator who is no longer an organization member`.

---

### Task 5: integrations and the flaky test (items 11, 12, 10)

**Files:**
- Modify: `lib/estimate/ai/open_router.ex`, `test/estimate/ai/open_router_test.exs`, `lib/estimate_web/live/settings_live/email.ex`, `lib/estimate/mailer.ex`, `test/estimate_web/live/user_live/account_security_test.exs` (and/or the fixture it uses)
- Test: additions

- [ ] **Step 1 (item 11 — model cache never hits):** `get_cached_models/0` matches `[{:models, models, expires_at}] when expires_at > 0`, but `System.monotonic_time(:millisecond)` is normally negative, so a freshly cached entry is never served and every model search refetches the list. Failing test first: stub the models endpoint once, call `list_models/0`, re-stub with `flunk/1`, call `list_models/0` again → same result, no request. Also: an entry whose `expires_at` is in the past (monotonic now − 1) is refetched. Fix: drop the `> 0` guard (compare only against `System.monotonic_time(:millisecond)`). Rename the existing test whose name claims "second call makes no request" to what it asserts, or fold it into the new one.
- [ ] **Step 2 (item 12 — SMTP error flash):** `settings_live/email.ex` `"test_email"` shows `"Email failed: #{inspect(reason)}"`. Replace with a human sentence and log the raw reason: add `Estimate.Mailer.describe_error/1 :: String.t()` mapping the error shapes `Swoosh.Adapters.SMTP` / `gen_smtp_client` actually return (read `deps/gen_smtp/src/gen_smtp_client.erl` and `deps/swoosh/lib/swoosh/adapters/smtp.ex` for the shapes: connection refused / host not found, timeout, TLS failure, authentication rejected, sender or recipient rejected) to short texts, with a fallback `"unexpected error — see the server log"`. The flash becomes `"Email failed: " <> describe_error(reason)`; `Logger.warning` gets `inspect(reason)` with `org_id` metadata. Apply the same helper where invites are sent (`settings_live/members/invites.ex`) if it also interpolates `inspect(reason)` into a flash. Tests: `describe_error/1` per shape (exact strings) and that no output contains `{`, `%` or `#PID`; a LiveView test for the fallback path is optional (SMTP cannot be stubbed without a seam — do not add one in this task).
- [ ] **Step 3 (item 10 — flaky 2FA test):** `test/estimate_web/live/user_live/account_security_test.exs:54` ("valid code enables TOTP…") has failed intermittently. Find the cause before changing anything (read `Estimate.Accounts.Totp` verification, the `since:`/last-used logic and how the test obtains its code): the suspected cause is a code generated in one 30-second window and verified in the next, but confirm it — e.g. by making the test fail on demand (generate the code for the previous period and submit it). Then make the test deterministic without weakening production checks (acceptable: the test computes the code at the moment of submission from the secret in the socket assigns and retries the *generation* if less than ~2 seconds remain in the current period; not acceptable: widening the verification window in `lib/`, or sleeping). Report the confirmed cause, the on-demand reproduction, and 50 consecutive green runs of that test file (`for i in $(seq 50); do mix test test/estimate_web/live/user_live/account_security_test.exs || break; done`, report how many passed). If the cause turns out to be in `lib/` (a real bug), stop and report instead of patching the test.
- [ ] **Step 4:** `mix precommit`, `mix lint`. Commits: `fix: AI model list is served from cache (monotonic time is negative on most hosts)`; `fix(web): SMTP failures show a readable reason; raw error goes to the log`; `test: make the TOTP enable test independent of the 30-second window`.

---

## Unresolved questions

None blocking. Calls taken (say if you disagree): leftover collaborator rows are handled by letting MCP remove them, with no data migration (I cannot see production data); the SMTP test flash keeps a readable cause instead of a fixed generic message; new rows are appended without a lock (ties broken by the existing ordering).
