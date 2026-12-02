# Estimator Notes Lens Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Task notes in the estimation grid are always visible as one quiet line; the selected or pinned task shows its note in full across the grid's width, with a CSS-only open/close animation.

**Architecture:** The table stays one `<tr>` per stream item. A task's note is always rendered inside the task cell and laid out wider than the cell (overflowing right, under the row's number cells). Mode (`off|lens|all`), selection and pinning are browser-side state set with LiveView `JS` commands (attribute/classes that LiveView re-applies after patches); CSS turns that state into what is visible. The server-side `show_descriptions` state is removed.

**Tech Stack:** Phoenix 1.8.17, LiveView 1.1.34 (streams, `Phoenix.LiveView.JS`), Tailwind CSS v4.

**Spec:** `docs/superpowers/specs/2026-12-02-estimator-notes-lens-design.md` — read it first; it is the authority.

## Global Constraints

- One `<tr>` per stream item in `#epics-container`; `phx-update="stream"`, the `Sortable` hook, the sticky header / first column / footer, cell editing and every existing event keep working unchanged.
- No new JavaScript file, no new hook, no inline `<script>`. Only `Phoenix.LiveView.JS` commands in templates and CSS.
- No server event for selecting a row, pinning, or switching the mode.
- DOM ids: scope `#estimator-notes-scope` (carries `data-notes`, initial value `lens`), switch `#notes-mode` with buttons `#notes-mode-off`, `#notes-mode-lens`, `#notes-mode-all`; pin button `pin-<task id>`; note element `note-<task id>`.
- Row state classes: `lens-open` (selected; at most one row), `lens-pinned`.
- Animation: one-row grid `0fr` → `1fr`, child `min-height: 1lh; overflow: hidden`, 200 ms ease-out; disabled under `prefers-reduced-motion: reduce`.
- Works in the light and the dark theme (use the theme's colour tokens, no hard-coded colours).
- `AGENTS.md` rules: HEEx class lists (`class={[...]}`), `{}` interpolation, unique ids, never nest modules, no `@apply`.
- Removed server state: assign `show_descriptions`, event `toggle_descriptions`, `ViewState.toggle_descriptions/2`, the `show_descriptions` attrs of `estimation_table/1` and `grid_row/1`.
- Gates after the last commit: `mix precommit`, `mix lint`, `mix test --cover` (threshold 97), and the grid bench before/after.
- One git command per shell call. Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`. If signing fails: do not bypass — `git add -A`, `git write-tree`, report the tree id.

## Review Focus

1. A note longer than the Task column runs under the number cells without covering the numbers or the hour-cell buttons of its own row, and never overlaps the next row.
2. Clicking an hours cell still starts editing that cell (and selects the row); clicking the task name still opens the edit dialog; the delete and drag handle still work.
3. After the server re-renders a row (an hours edit saved, another user's edit arriving), the row keeps `lens-open` / `lens-pinned` and the scope keeps its `data-notes` value.
4. A task without a note renders no note element and no pin button and its row height is unchanged from today.
5. Horizontal scroll with many roles: the note stays attached to the sticky task cell and remains readable.

---

### Task 1: notes lens in the estimation grid

**Files:**
- Modify: `lib/estimate_web/live/estimator_live/components/estimation_table.ex` (`estimation_table/1`, the `%Rows.Task{}` clause of `grid_row/1` ~165-236), `lib/estimate_web/live/estimator_live/components/estimate_cell.ex` (the edit button's `phx-click`), `lib/estimate_web/live/estimator_live/index.ex` (toolbar ~89-101, mount assign ~219, handler ~288-289, the `estimation_table` call ~148), `lib/estimate_web/live/estimator_live/view_state.ex` (~34-37), `assets/css/app.css` (only if a CSS block is used)
- Test: `test/estimate_web/live/estimator_live/notes_lens_test.exs` (new), `test/estimate_web/live/estimator_live/mount_test.exs`, `test/estimate_web/live/estimator_live/view_state_test.exs`

**Interfaces:**
- Produces (private to the grid, in `estimation_table.ex`): `lens_select(js \\ %JS{}, row_dom_id) :: %JS{}` = `JS.remove_class(js, "lens-open", to: "#epics-container > tr.lens-open") |> JS.add_class("lens-open", to: "#" <> row_dom_id)`. Used as the row's own `phx-click`, and prepended to the existing clicks inside the row: task name (`lens_select(id) |> JS.push("edit_task", value: %{id: task.id})`), hours cell (`… |> JS.push("edit_estimate", value: %{key: editing_key})`), delete (`… |> JS.push("confirm_delete_task", value: %{id: task.id})`). `estimate_cell/1` gets a new required attr `row_id` (the stream DOM id). The pushed payload keys must be exactly what the handlers match today (`"id"`, `"key"`) — check each handler head.
- Pin: `phx-click={JS.toggle_class("lens-pinned", to: "#" <> row_dom_id)}`.
- Mode buttons: `phx-click={JS.set_attribute({"data-notes", "off" | "lens" | "all"}, to: "#estimator-notes-scope")}`.

- [ ] **Step 1: Baseline.** Run `mix test test/bench/estimator_grid_bench_test.exs --include bench` and keep the output for the report.
- [ ] **Step 2: Failing tests** in `notes_lens_test.exs` (use the helpers in `test/support/estimator_live_helpers.ex`; decode `phx-click` attributes with `Jason.decode!/1` — a `JS` command renders as a JSON list of `[op, args]` pairs):
  - scope: `#estimator-notes-scope[data-notes=lens]` contains both `#notes-mode` and `#epics-container`.
  - each mode button's decoded `phx-click` is exactly one `set_attr` op with `attr: ["data-notes", <mode>]` and `to: "#estimator-notes-scope"`; none of them pushes an event.
  - a task with a note: `#note-<id>` is rendered with the note's text **without any mode being switched on** (today nothing is rendered until "Show details" is ticked — this is the RED); `#pin-<id>` exists and its decoded `phx-click` is one `toggle_class` op with `names: ["lens-pinned"]` targeting the row's DOM id.
  - a task with a blank or nil note: no `#note-<id>`, no `#pin-<id>`.
  - the task row's own decoded `phx-click` is `remove_class` (`lens-open`, `to: "#epics-container > tr.lens-open"`) then `add_class` (`lens-open`, to the row's DOM id) and nothing else.
  - hours cell: decoded `phx-click` = the same two ops followed by `push` of `edit_estimate` with `value: %{"key" => "<task>-<role>"}`; and `element(view, "#…cell selector…") |> render_click()` still puts the cell into edit mode (`has_element?(view, "#hours-<key>")`).
  - task name: same two ops then `push` `edit_task` with the task id; `render_click` still opens the task dialog.
  - delete: same two ops then `push` `confirm_delete_task`; `render_click` still opens the confirmation.
  - a viewer (read-only collaborator) sees notes and pin buttons; the row select command is present.
  - a forged `toggle_descriptions` event changes nothing (the handler is gone; `SafeEvents`/LiveView ignore it — assert the rendered HTML is unchanged).
  - after `save_estimate` on a task (row re-streamed) `#note-<id>` and `#pin-<id>` are still rendered with the same commands.
  Update `mount_test.exs` and `view_state_test.exs` where they pin `show_descriptions` / `toggle_descriptions` (list every changed assertion old → new).
- [ ] **Step 3:** Run — expect FAIL.
- [ ] **Step 4: Implement** per the spec's Design section and the Interfaces above:
  - toolbar: replace the "Show details" checkbox button with the `#notes-mode` switch; the active button is styled from the scope's `data-notes` (Tailwind `group-data-[notes=…]/notes:` variants or CSS) — no server assign.
  - `#estimator-notes-scope` wraps toolbar + table (find the smallest existing element containing both in `index.ex`; add the id and `data-notes="lens"` to it, or a wrapper that does not change layout).
  - task row: note always rendered when not blank (`id="note-<task id>"`), laid out from the name's left edge to the right edge of the visible grid — width from the scroll container via container-query units (`container-type: inline-size` on the `overflow-auto` wrapper; verify in `assets/css` / Tailwind v4 docs how to express `cqw`), overflowing the task cell to the right; the row's height must include the note.
  - left mark: separate 2 px rounded element as tall as the text; the note block has bottom space equal to the top space of the name line, inside the row background — the mark must not touch the row's bottom edge.
  - states and animation exactly as the Global Constraints say; closed = one line with a right-edge fade (`mask-image`), open = full text, `white-space: pre-line`.
  - selected-row background on every cell of the row, opaque on the sticky task cell, different from the epic-header band, in both themes.
  - numbers/totals of task rows top-aligned to the name line (name line as tall as an hours cell, 2 rem); hairline between task rows.
  - remove the server state listed in Global Constraints.
- [ ] **Step 5:** Tests green; full suite green.
- [ ] **Step 6: Bench + gates.** Bench again (both outputs in the report), `mix precommit`, `mix lint`, `mix test --cover`.
- [ ] **Step 7: README.** One short paragraph in the estimator section (find it with `grep -n -i "estimator\|estimation grid" README.md`): notes modes, selection and pinning are browser-side state (not remembered, not shared), editing a note is in the task dialog.
- [ ] **Step 8: Commit** — `feat(estimator): notes lens — one-line notes, the selected or pinned task opens in full across the grid`

In the report, write for the controller's browser check: exact clicks and what must be seen for each Review Focus item, in both themes.
