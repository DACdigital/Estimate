# Estimator grid — notes lens

Date: 2026-12-02. Base: `main` @ `a592c9d`.

## Why

On the estimation screen task descriptions ("notes") are shown with the "Show details" checkbox. When a note is long the grid becomes unreadable: the note is 12 px at 40 % opacity, squeezed into the Task column so it wraps to three lines; numbers are vertically centred and drift away from the task name; task rows have no separators; and the checkbox is all or nothing. The owner wants to keep notes visible while working, and to read a long one comfortably.

## Goals

1. Every note is visible as one quiet line under its task; the task the user is working on shows its note in full.
2. A note uses the full width of the grid, not the Task column.
3. Opening and closing is a gentle animation.
4. Numbers stay on the task-name line whatever the note's length.
5. No new JavaScript file or hook; no server round trip for opening a note or switching modes.

## Non-goals

- Editing a note in place (editing stays in the task dialog, opened by clicking the task name as today).
- Keyboard arrow navigation between rows.
- Remembering the chosen mode between visits.
- Structured notes (client range as data), a review/presentation view — explored and deferred.
- Any change to estimation data, totals, exports or the epic-header and subtotal rows.

## Anti-goals

- A slower grid: per-row stream updates, drag-and-drop and cell editing must behave and perform as today.
- Layout that only works in one theme (the app has a light and a dark theme).

## Approaches considered

- **A — Calm rows**: fix type, alignment and separators in place, clamp to two lines. Cheapest, but long notes still wrap in a narrow column.
- **B — Notes lane**: the note runs under the row across the whole grid. Chosen direction.
  - **B1 Annotated lane** (tokens recognised from text), **B3 Two lenses** (Estimate / Review views): deferred.
  - **B2 Reading lens** (chosen by the owner): all notes one line, the selected row opens fully; pinning keeps a note open.
- **C — Inspector side panel**, **D — Structured notes**: rejected for now (one note at a time; needs a data change).

How the lane is built — two options:
- Rework the table into a CSS grid with sub-grid rows. Clean, but rewrites the perf-critical grid.
- **Chosen: keep the table.** The note stays inside the task cell but is laid out wider than the cell (it overflows to the right, under the number cells of its own row), sized from the scroll container's width with container-query units. One `<tr>` per stream item, sticky column, Sortable and per-row updates stay exactly as they are.

## Design

> As built differs in two places — see "As built" at the end: selecting and pinning are done by one colocated hook (not by `JS` commands on each element), and the grid card is capped to the window.

### Modes

The "Show details" checkbox is replaced by a three-way switch **Off · Lens · All open** (`#notes-mode`, buttons `#notes-mode-off`, `#notes-mode-lens`, `#notes-mode-all`), default **Lens**.

- The mode lives in the browser: a `data-notes="off|lens|all"` attribute on an element that contains both the switch and the grid (`#estimator-notes-scope`), set with LiveView `JS.set_attribute/2` (LiveView re-applies attributes and classes set by `JS` commands after every patch).
- The server no longer knows the mode: the `show_descriptions` assign, the `toggle_descriptions` event and its full grid re-stream are removed. A task's note is always rendered when it is not blank; CSS decides what is visible.
- The switch shows the active mode from the same attribute (CSS only).

### Rows

- **Selecting**: a click anywhere in a task row selects it — the row gets the class `lens-open` and any other row loses it (`JS.remove_class` on the previously selected row + `JS.add_class`). Elements in the row that already handle clicks (task name → edit dialog, hour cells → edit, delete, drag handle) keep doing what they do **and** select the row.
- **Pinning**: a pin button (`id="pin-<task id>"`, hero `map-pin` style icon consistent with the app's icon buttons, shown next to the delete icon on row hover, always visible while pinned, only rendered for tasks with a note) toggles the class `lens-pinned` on its row. Available to viewers too.
- A note is **open** when: mode is All open, or (mode is Lens and its row is selected or pinned). Otherwise in Lens it is **closed** (one line). In Off it is not shown.
- Selected row: a quiet background on the whole row including the sticky task cell (opaque there), visibly different from the epic-header band.

### The note

- Placement: under the task name, starting at the name's left edge, running to the right edge of the visible grid (under the number cells of its own row).
- Left mark: a 2 px rounded bar beside the text, as tall as the text only. It never touches the row's edges: the note has the same space below it as the task name has above it, inside the row's background. Neutral when closed, accent colour when open.
- Type: 13 px, comfortable line height; muted when closed, near-primary when open. Line breaks typed in the note are kept when open.
- Closed: exactly one line; text that continues fades out at the right edge (no ellipsis — the text must not re-flow between closed and open).
- Animation: height via a one-row grid going from `0fr` (child `min-height: 1lh`) to `1fr`, ~200 ms ease-out; colour eases with it; none when the user prefers reduced motion. CSS only.

### Grid polish that the lane needs

- Numbers and totals of a task row are top-aligned so they sit on the task-name line (the name line is as tall as an hours cell).
- A hairline separates task rows.

### What stays

Epic header and subtotal rows, totals footer, sticky header/first column, drag-and-drop, cell editing, AI enhance in the dialog, exports, permissions.

## Constraints

- `AGENTS.md` rules (HEEx class lists, `{}` interpolation, no inline scripts, unique DOM ids, never nest modules). Styling with Tailwind classes or a small block of custom CSS in `assets/css/app.css` (no `@apply`).
- The grid is rendered with LiveView streams, one `<tr>` per item (`EstimationTable.grid_row/1`); this must not change.
- Tests: `Phoenix.LiveViewTest` cannot execute `JS` commands or CSS — tests pin the rendered structure and the exact commands; behaviour and looks are checked in a real browser by the controller, in both themes.
- `mix precommit`, `mix lint`, coverage threshold 97 hold.

## Left to the builder

Exact class names beyond the ones named here, the opaque highlight colour, whether the lane's rules live in Tailwind variants or in a short CSS block, and the icon.

## As built

Two deviations from the design above, both decided during review:

1. **One colocated hook instead of none.** Prepending a `JS` select command to every click target in a task row (row, name, delete, each hours cell) doubled a row's HTML (~4.5 KB more per row at 8 roles) and slowed the grid bench, which breaks the "no slower grid" anti-goal. Selection and pinning now come from one colocated hook (`.NotesLens` in `EstimationTable`, ~12 lines) on the grid's scroll box: a delegated click listener finds `tr[data-lens-row]`, toggles `lens-pinned` when the click hit `[data-lens-pin]`, and moves `lens-open` to the row. It changes classes through the hook's `this.js()` API, which records them as sticky operations, so stream patches keep them. It never stops or prevents the event; inner bindings and the row markup are as on `main`. The mode switch still uses `JS.set_attribute` (no hook).
2. **The grid card fits the window.** The scroll box's `max-h-[calc(100vh-12rem)]` (a magic number equal to everything above the table) is gone. Breadcrumb, toolbar and grid card form one `max-h-full flex flex-col` box that is a direct child of `<main>`; the card and scroll box shrink with `min-h-0` and the grid scrolls inside. On a long estimation the card ends at main's bottom padding; cost breakdown and modals follow in a second `max-w-7xl mx-auto` box.
