# Dashboard Workbench Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The dashboard shows what the team is working on and what needs attention, instead of three counters, four alarm cards and two lists that are always the same.

**Architecture:** (1) Work inside an estimation (epics, tasks, hours, roles) moves the estimation's `updated_at`, at most once a minute, in a statement of its own after the change has committed. (2) `DashboardLive.Index` is re-laid out: a quiet stat line, two actions, one "Recent work" list with a browser-side Updated / New switch, and — for admins — one "Needs attention" list.

**Tech Stack:** Phoenix 1.8.17, LiveView 1.1.34, Ecto 3.14 / Postgres (row-level security), Tailwind CSS v4.

**Spec:** this file is the design (chosen by the owner on 2026-12-02 from three clickable prototypes: "A — Workbench").

## Why

- **Bug:** "Recently Updated" orders by `estimations.updated_at`, but editing hours, tasks, epics or roles writes other tables and never touches that column. The list is therefore "recently created" in a slightly different order — the same five estimations as "Newest Estimations". The project page's estimation list orders by the same column.
- **Screen:** three large counters carry no information; four orange cards look equally urgent although "deleted estimations" is not a quality problem and "members without 2FA" is a security one; the two lists show no hours, cost or which version is current; there is no way to start anything.

## Approaches considered

- **A — Workbench (chosen):** recent work + needs attention + actions.
- B — Numbers (estimated value, hours, largest projects): needs agreed definitions across currencies; deferred, possibly as tiles on top of A.
- C — Launcher (search-first): duplicates the header search; rejected.

Activity time, two options: a database trigger on the child tables, or an explicit call from the context functions. **Chosen: explicit call** (visible in code, testable, no hidden writes). It runs AFTER the change's transaction, as its own single statement, so it adds no lock inside the edit transaction (the lock-order rule "project row → its estimation rows" stays intact: an edit never holds a child row and then waits for the estimation row).

## Design

### Activity time (Task 1)

- `Estimate.EstimationEngine.Estimations.touch_activity(estimation_id) :: :ok` — one statement: set `updated_at` to now where `id` matches, the estimation is not deleted, and `updated_at` is older than 60 seconds. Never raises to the caller's detriment: a failure is logged and `:ok` returned (the edit already succeeded). Runs inside `Repo.ensure_org_context/1` (RLS: the editor has access to the estimation's project).
- Called after every successful change to an estimation's content: epics (create, update, delete, reorder), tasks (create, create with estimates, update, delete, reorder), task estimates (upsert), roles (create, update, delete, reorder). LiveView and MCP tools go through these context functions, so both are covered. Not called for failed changes, nor by bulk creation paths that already insert the estimation in the same operation (copy, import, templates).
- Throttle rationale: a burst of cell edits costs one extra write per minute per estimation, not one per edit.

### Dashboard (Task 2) — `#dashboard`

Top row:
- left: stat line `#dashboard-stats` — "23 customers · 31 projects · 42 estimations", small muted text; "customers" and "projects" are links (same targets as today), "estimations" plain text.
- right: `#dashboard-actions` — "New project" (secondary, link to the new-project page, same permission as that page) and "New estimation" (`#new-estimation`, the only strong button) opening a menu `#new-estimation-menu` (LiveView `JS.toggle`, click-away and Escape close it — same pattern as `#more-actions` in the estimator toolbar) that lists up to five projects the user may EDIT, most recently worked on first (name + customer), each linking to that project's new-estimation page, and a last item "Other project…" linking to the projects list. If the user may edit no project, the button is not rendered.

Main area, two columns on wide screens (about 5:3), one column on narrow:
- **Recent work** `#recent-work`: header "Recent work" + a segmented switch `#recent-sort` with `#recent-sort-updated` "Updated" and `#recent-sort-new` "New" (same look as the estimator's notes switch; state `data-sort="updated|new"` on `#recent-work`, set with `JS.set_attribute`, default `updated`; CSS shows the matching list — no server event). Two lists are rendered: `#recent-updated` (by `updated_at`) and `#recent-new` (by `inserted_at`), eight rows each.
  Row (`id="recent-updated-<estimation id>"` / `recent-new-<id>`), a link to the estimator:
  - customer avatar (the entity avatar component the customers/projects lists use);
  - line 1: estimation name, and a small "current" chip when `is_current`;
  - line 2, muted: "Project · Customer · updated 2 h ago" (or "created …" in the New list), relative time: "just now", "N min ago", "N h ago", "yesterday", "N days ago", then the date ("Nov 27, 2026") from 7 days on;
  - right, mono: base cost in the estimation's currency (as the project page shows it) and total hours below, muted.
  Empty state: "No estimations yet" and, if the user may create one, the same "New estimation" entry point.
- **Needs attention** `#needs-attention` (admins only — as the Quality Watchtower today; non-admins get Recent work at full width): one card, one row per non-zero item, each a link to where it is fixed today, with icon, label and count:
  1. "Members without 2FA" (danger icon colour) → members settings;
  2. "Projects missing a description" (warning) → projects;
  3. "Customers missing a description" (warning) → customers;
  4. "In trash" (muted) → trash settings.
  All zero → a single line "All clear" with a check icon.

Removed: the three big counter cards, the four watchtower cards, the two separate list cards.

## Global Constraints

- Permissions unchanged: what a user can see is still decided by the existing queries (estimations are filtered by project access in the database); "Needs attention" stays admin-only; no link leads a user to a "Not authorized" page.
- The hours and cost of a row equal what the project page shows for that estimation (same `Calculator` functions, same currency formatting, all priorities).
- Neutral colours for neutral states (no brand `primary`); theme tokens only; light and dark theme. Sentence case. Exact labels as written in the Design section.
- No new JavaScript file or hook; LiveView `JS` commands and CSS only.
- `AGENTS.md`: HEEx class lists, `{}` interpolation, unique ids, no `@apply`, never nest modules, no `String.to_atom/1` on input.
- Test first: every behaviour change has a test that fails before and passes after; a test that passes with the change reverted is not accepted. RLS-dependent behaviour is tested in the request shape (`Repo.assume_app_role()` + `Repo.put_org_id/1` + `Repo.put_user_id/1`).
- Gates after the last commit of each task: `mix precommit`, `mix lint`, `mix test --cover` (threshold 97); Task 1 also `bash priv/ci/prod_shape_check.sh`.
- One git command per shell call. Trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`. If signing fails: do not bypass — stage, write the tree, report the tree id.

## Review Focus

1. Editing hours in an estimation created last week puts it at the top of "Updated" while "New" keeps the creation order.
2. A burst of 50 cell edits writes `estimations.updated_at` once, and the edit's own transaction contains no statement on `estimations`.
3. A member who cannot see project P sees none of P's estimations on the dashboard and no P in the "New estimation" menu.
4. A read-only collaborator sees recent work but no "New estimation" for projects they cannot edit.
5. An organization with no estimations, and an admin with nothing needing attention, both get sensible empty states.

---

### Task 1: work inside an estimation moves its `updated_at`

**Files:**
- Modify: `lib/estimate/estimation_engine/estimations.ex` (new `touch_activity/1`), `lib/estimate/estimation_engine/epics.ex`, `tasks.ex`, `estimates.ex`, `roles.ex` (call sites), possibly `lib/estimate/estimation_engine/helpers.ex` if a shared post-change hook already exists there (search re-indexing is triggered after changes — look for it and reuse the same choke point if it covers every function above)
- Test: `test/estimate/estimation_engine/touch_activity_test.exs` (new)

**Interfaces:**
- Produces: `Estimate.EstimationEngine.Estimations.touch_activity(estimation_id :: Ecto.UUID.t()) :: :ok` and a delegate `Estimate.EstimationEngine.touch_activity/1` if the facade delegates the other functions.

- [ ] **Step 1: Audit.** List every public function in `epics.ex`, `tasks.ex`, `estimates.ex`, `roles.ex` that changes data, how it learns the estimation id, and whether it runs inside a transaction. Table in the report.
- [ ] **Step 2: Failing tests:**
  - for EACH function in the audit: an estimation whose `updated_at` was set two hours back (`Repo.update_all`) → after the call `updated_at` is within a few seconds of now (RED today);
  - throttle: two changes within a minute → the second leaves `updated_at` untouched (compare exact values);
  - a failed change (invalid attrs) does not touch;
  - a soft-deleted estimation is not touched;
  - Repo query telemetry (pattern: `test/estimate/organizations/delete_membership_lock_test.exs`): for `upsert_task_estimate` the `UPDATE "estimations"` statement comes AFTER the edit's `commit` (or, if the edit is a single statement without an explicit transaction, after it) — never between `begin` and `commit`;
  - request shape: an editor (non-admin collaborator) edits hours → touched; `touch_activity/1` for an estimation of a project the caller cannot access changes nothing and returns `:ok`;
  - ordering: `list_recent_estimations_for_org/1` returns an old estimation first after its hours were edited; `list_newest_estimations_for_org/1` is unchanged;
  - an MCP write tool that edits effort (`set_task_effort`) also touches (reuse the MCP test helpers).
- [ ] **Step 3:** Run — expect FAIL.
- [ ] **Step 4: Implement.**
- [ ] **Step 5:** Tests green; full suite green; gates incl. prod-shape.
- [ ] **Step 6: Commit** — `fix: working on an estimation's epics, tasks, hours or roles updates its "last updated" time`

### Task 2: dashboard workbench

**Files:**
- Modify: `lib/estimate_web/live/dashboard_live/index.ex`; `assets/css/app.css` (a few lines for the sort switch, next to the notes-switch rules); possibly `lib/estimate_web/format.ex` (relative time helper, if none exists — look at how the members page prints "Active just now") and `lib/estimate/estimation_engine/estimations.ex` (preloads needed for totals; list limit 8)
- Test: `test/estimate_web/live/dashboard_live/index_test.exs` (extend), `test/estimate_web/format_test.exs` if a helper is added

**Interfaces:**
- Consumes: Task 1's ordering (the Updated list is meaningful only with it).
- Produces (if added): `EstimateWeb.Format.time_ago(datetime, now \\ DateTime.utc_now()) :: String.t()` with the wording in the Design section.

- [ ] **Step 1: Read** the current module, the customers/projects list rows (entity avatar component), `lib/estimate_web/live/project_live/components/estimation_dashboard.ex` (how hours and base cost are computed and formatted), the estimator toolbar's `#more-actions` menu (pattern to copy), and the notes switch CSS.
- [ ] **Step 2: Failing tests** (ids from the Design section):
  - structure: `#dashboard-stats` text and links; `#dashboard-actions`; `#recent-work[data-sort=updated]` containing `#recent-sort`, `#recent-updated`, `#recent-new`; the old cards are gone (no "Total Customers", no "Quality Watchtower");
  - sort switch: each button's decoded `phx-click` is one `set_attr` op on `#recent-work` with `["data-sort", "updated" | "new"]`, no event pushed;
  - rows: for an estimation with known hours and rates the row shows the same cost and hours strings as the project page's dashboard for it; "current" chip only on `is_current`; line 2 contains project, customer and the relative time; the row links to the estimator;
  - order: after editing hours in an older estimation it is first in `#recent-updated` and keeps its place in `#recent-new`;
  - limit: with 10 estimations each list has 8 rows;
  - access: a plain member sees no row and no menu entry of a project they are not a collaborator of (request shape or the existing access fixtures);
  - "New estimation" menu: hidden by default, toggled by `JS.toggle`, lists only editable projects (max 5) + "Other project…"; a read-only collaborator with no editable project has no `#new-estimation`;
  - needs attention: admin with non-zero counts sees four rows in the order of the Design section with counts and the same link targets as today's cards; rows with zero are absent; all zero → "All clear"; a plain member has no `#needs-attention`;
  - empty organization: "No estimations yet";
  - `time_ago/2` (if added): each wording boundary with a fixed `now`.
- [ ] **Step 3:** Run — expect FAIL.
- [ ] **Step 4: Implement** per the Design section. Control heights and type sizes consistent with the estimator toolbar (32 px controls, 13 px text); cards `bg-base-100 border border-base-300 rounded-xl`.
- [ ] **Step 5:** Tests green; full suite green; gates.
- [ ] **Step 6: README** — one short paragraph where the dashboard is described (or under the estimator notes): what "Updated" means now.
- [ ] **Step 7: Commit** — `feat(dashboard): workbench — recent work with hours and cost, one "needs attention" list, quick actions`

In the report: a browser checklist for the controller (both themes, admin and plain member, menu behaviour, sort switch, narrow width).
