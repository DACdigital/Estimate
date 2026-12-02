# Estimator Toolbar Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The row of controls above the estimation grid becomes a grouped toolbar: how you see the grid on the left, what you do on the right, every control the same height.

**Architecture:** Markup and styling only, in `EstimatorLive.Index.render/1`. No event, assign, hook or handler changes; the two rare actions move into a small menu opened and closed with LiveView `JS` commands.

**Tech Stack:** Phoenix 1.8.17, LiveView 1.1.34, Tailwind CSS v4.

**Spec:** this file is the design (a small change). Chosen by the owner on 2026-12-02 from three clickable prototypes ("direction A — grouped toolbar"). Context: `docs/superpowers/specs/2026-12-02-estimator-notes-lens-design.md`.

## Why

The current row (`#estimator-toolbar`) mixes five kinds of control at different heights and weights — icon links, a checkbox, a label with loose words, coloured squares, a large button — with no grouping between "view" settings and actions. The owner: "I am not a fan of this row's UI/UX".

## Approaches considered

- **A — Grouped toolbar (chosen):** view controls left, actions right, rare actions behind a "more" menu, one control height.
- B — Quiet toolbar: one "View" button with a summary, settings in a panel. Calmest, but two clicks to change a filter.
- C — No toolbar: controls inside the table header, click a rate to flip base/all-in. Bolder; header gets busier. Deferred.

## Design

Layout of `#estimator-toolbar`: one row, `justify-between`, wraps on narrow widths; all controls 2rem (32 px) high; text 13 px (`text-[13px]`); sentence case.

**Left group `#toolbar-view`** (in this order, groups separated by a thin vertical divider):
1. Notes switch `#notes-mode`: a quiet caption "Notes" OUTSIDE the track, then a segmented track (`bg-base-200`, rounded, 2 px inner padding) with buttons `#notes-mode-off` "Off", `#notes-mode-lens` "Lens", `#notes-mode-all` "All" (label shortened from "All open"; `title="All notes open"`). The active segment (from `data-notes` on `#estimator-notes-scope`, CSS only, as today) is a raised pill: `bg-base-100`, hairline ring, primary text colour. Commands unchanged (`JS.set_attribute`).
2. Priority filter `#priority-filter` (keeps `phx-hook="PriorityFilter"`, `data-estimation-id`, `phx-click="toggle_priority"`, `phx-value-priority`): four square toggles 26 px, letters M S C W, `title` = full label, `aria-pressed` true/false. On = today's filled colours. Off = transparent with a hairline border and muted letter (clearly "switched off", not a pale version of the colour).
3. All-in rates `#toggle-all-in-rates`: a switch (track 28×16 px, knob 12 px) + label "All-in rates", `role="switch"`, `aria-checked`; off = neutral track, muted label; on = dark track (`bg-neutral`), primary label. Event unchanged (`toggle_all_in_rates`).

**Right group `#toolbar-actions`:**
1. More menu: icon button `#more-actions` (hero `ellipsis-horizontal`, 32 px square, hairline border, `aria-label="More actions"`, `aria-haspopup="menu"`) toggling `#more-actions-menu` (absolutely positioned under the button, right-aligned, `bg-base-100`, hairline border, rounded, small shadow, `z-30`, hidden by default) with LiveView `JS` (`JS.toggle` on click; `phx-click-away` and Escape hide it; choosing an item hides it). Items (`role="menuitem"`, full-width rows, icon + label, hover `bg-base-200`):
   - `#copy-json` "Copy JSON" — event `copy_json`, for everyone (as today);
   - `#save-as-template` "Save as template" — event `open_save_as_template`, only when `@can_edit` (as today).
2. `#add-epic` "Add epic" — the only strong button (`bg-neutral text-neutral-content`, 32 px high), only when `@can_edit`, event unchanged.

Nothing else on the page changes. Light and dark theme; theme tokens only.

## Global Constraints

- No change to events, assigns, handlers, hooks, permissions (`@can_edit` conditions as today), or to anything outside `#estimator-toolbar`. `git diff` must touch only `lib/estimate_web/live/estimator_live/index.ex`, tests, and at most a few lines in `assets/css/app.css` (the selector that styles the active notes segment, if it needs adjusting).
- No new JavaScript, no new hook, no inline `<script>`.
- `AGENTS.md`: HEEx class lists (`class={[...]}`), `{}` interpolation, unique ids, no `@apply`; icon buttons follow the app convention (colour-only hover, icons `w-4 h-4`).
- Exact labels: "Notes", "Off", "Lens", "All", "All-in rates", "Copy JSON", "Save as template", "Add epic".
- Existing tests keep passing; a test that pinned the old labels/markup is updated and listed (old → new).
- Gates: `mix precommit`, `mix lint`, `mix test --cover` (threshold 97).
- One git command per shell call. Trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`. If signing fails: do not bypass — stage, write the tree, report the tree id.

## Review Focus

1. Copy JSON still copies (the handler pushes an event to the browser — the element or hook it relies on must still be reachable when the menu is closed).
2. The menu closes on click-away, on Escape and after choosing an item; it does not stay open across a LiveView patch in a broken state.
3. A viewer (read-only) sees: notes switch, priority filter, all-in rates, the more menu with only "Copy JSON"; no "Add epic".
4. The priority filter's saved state (`PriorityFilter` hook) still restores on reload.
5. At 1100 px content width with all controls, the row stays on one line; narrower, it wraps without overlapping.

---

### Task 1: grouped toolbar

**Files:**
- Modify: `lib/estimate_web/live/estimator_live/index.ex` (the `#estimator-toolbar` block, ~69-150)
- Possibly modify: `assets/css/app.css` (active notes segment rule in the "Estimator notes lens" block)
- Test: `test/estimate_web/live/estimator_live/toolbar_test.exs` (new); update `notes_lens_test.exs` / `mount_test.exs` where they pin "All open" or the old toolbar markup

- [ ] **Step 1: Read** the current block and find every consumer of its elements: `grep -rn "copy_json\|open_save_as_template\|toggle_all_in_rates\|toggle_priority\|PriorityFilter\|add_epic" lib assets/js test | head -40` (how Copy JSON reaches the clipboard; what the `PriorityFilter` hook reads).
- [ ] **Step 2: Failing tests** in `toolbar_test.exs` (helpers in `test/support/estimator_live_helpers.ex`):
  - structure: `#estimator-toolbar > #toolbar-view` contains `#notes-mode`, `#priority-filter`, `#toggle-all-in-rates` in that order; `#estimator-toolbar > #toolbar-actions` contains `#more-actions`, `#more-actions-menu`, `#add-epic`.
  - labels: the three notes buttons read "Off", "Lens", "All"; `#notes-mode-all[title="All notes open"]`.
  - priority toggles: four buttons with `aria-pressed`; clicking one (`render_click`) flips its `aria-pressed` and the grid's rows follow as today (reuse an existing priority-filter assertion).
  - all-in switch: `#toggle-all-in-rates[role=switch][aria-checked=false]` → after `render_click` `aria-checked=true` and the page behaves as today (cost breakdown hidden).
  - menu: `#more-actions-menu` is rendered hidden; `#more-actions`' decoded `phx-click` toggles `#more-actions-menu`; `#copy-json` and `#save-as-template` are inside the menu; `render_click` on each triggers what it triggers today (copy: the same push event the existing copy test asserts; save: the save-as-template dialog opens).
  - viewer: no `#add-epic`, no `#save-as-template`; `#copy-json` present.
  - the old standalone buttons are gone: no element with text "Save as Template" (capital T), no checkbox markup for all-in rates.
- [ ] **Step 3:** Run — expect FAIL.
- [ ] **Step 4: Implement** per the Design section.
- [ ] **Step 5:** Tests green; full suite green; gates.
- [ ] **Step 6: Commit** — `feat(estimator): grouped toolbar — view controls left, actions right, rare actions in a menu`

In the report: the list of changed assertions (old → new), and a short browser checklist for the controller (both themes, viewer, menu behaviour, wrap at narrow width).
