# Audit Batch 5B — CI Gates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** CI turns red on a lint finding, a security finding, an advisory, a coverage drop, a migration that only works as superuser, or RLS not being enforced — and the `latest` image is published only after CI passed.

**Architecture:** Lint and security tools run through one `mix lint` alias; coverage is a ratchet in `mix.exs`; the prod-shape database check is a script run under `MIX_ENV=prod` against a scratch database owned by a plain role; `docker.yml` calls `ci.yml` as a reusable workflow and publishes only after it.

**Tech Stack:** Elixir 1.20 / Phoenix 1.8 / credo / sobelow / mix_audit / GitHub Actions / Postgres 17.

**Spec:** `docs/superpowers/specs/2026-11-30-audit-batch-5-deps-gates-coverage-design.md`, section 5B.

## Global Constraints

- No behaviour change in application code. Lint fixes are mechanical (alias order/usage, numeric literals, equivalent control-flow forms, module docs). Existing tests pass **unmodified**.
- Each ignore is one line with a reason. No blanket disables: a credo check is either satisfied, or configured with an explicit threshold/disable and a `# reason:` comment in `.credo.exs`.
- Gates block from day one: `mix credo --strict`, `mix sobelow --config`, `mix deps.audit`, `mix hex.audit`, coverage threshold, prod-shape check all exit non-zero on failure and run in CI.
- GitLab pipeline (`.gitlab-ci.yml`) untouched. No DB migration. No new runtime dependency (`credo`, `sobelow`: `only: [:dev, :test], runtime: false`).
- Never nest modules in one file. `mix precommit` green at the end of every task (baseline 985 passed). Known unrelated flake: `test/estimate_web/live/user_live/account_security_test.exs:54` — rerun once, report, do not touch.
- Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Baseline measured 2026-11-30 (main 7e1a60e)

`mix credo --strict` → 236 findings:

| Count | Check | Decision |
|---|---|---|
| 67 | `Refactor.Nesting` (default max 2; 49 at depth 3, 17 at 4, 1 at 5) | `max_nesting: 4` + refactor the one depth-5 function. Reason: lowering further is a structural refactor batch. |
| 51 | `Design.AliasUsage` | fix (alias at module top) |
| 47 | `Readability.ModuleDoc` | fix (real one-line `@moduledoc`; `@moduledoc false` only for test-support and purely internal helper modules) |
| 44 | `Readability.AliasOrder` | fix |
| 6 | `Readability.LargeNumbers` | fix |
| 5 | `Refactor.UnlessWithElse` | fix (`if` with swapped branches) |
| 4 | `Refactor.CyclomaticComplexity` (10, 11, 12, 12; default max 9) | `max_complexity: 12`. Reason: same as nesting. |
| 3 | `Refactor.NegatedConditionsWithElse` | fix |
| 3 | efficiency (`Enum.map_join`/`filter+count`-style) | fix |
| 2 | `Warning.ExpensiveEmptyEnumCheck` | fix (`== []` / pattern match) |
| 1 each | `Readability.WithSingleClause`, `Refactor.CondStatements`, `Readability.StringSigils`, `Warning.MissedMetadataKeyInLoggerConfig` | fix (Logger: add `:mcp_user_id`, `:mcp_org_id` to the formatter `metadata:` list in `config/config.exs`) |

`mix sobelow` → 3 findings, all judged false positives — skip each with a reason:
- `Config.CSP` at `lib/estimate_web/router.ex` (`:browser` pipeline) — CSP is set by `EstimateWeb.Plugs.ContentSecurityPolicy` two lines below `put_secure_browser_headers`.
- `SQL.Query` at `lib/estimate/repo.ex` (`"SET ROLE " <> prev_role`) — `prev_role` comes from `quote_ident(current_user)` selected in the same function; role names cannot be bind parameters.
- `XSS.Raw` at `lib/estimate_web/live/user_live/totp_setup.ex` (`Phoenix.HTML.raw(@qr_svg)`) — SVG generated server-side by `EQRCode` from the user's own TOTP URI; no client-supplied markup.

## Review Focus

1. **A mechanical lint fix that is not behaviour-neutral** — an `unless/else` → `if` swap with branches not swapped, a negated condition inverted wrongly, `length(x) == 0` → `x == []` on a non-list, an alias that shadows another module. No new test can prove neutrality; the reviewer reads every such hunk, and the existing 985 tests must pass unmodified.
2. **The prod-shape check passing vacuously** — e.g. it connects as a superuser after all, or asserts on an empty table. Task 3 requires two sabotage runs (RLS disabled; a migration needing superuser) that must fail.
3. **Coverage threshold set above what CI measures** (CI and local differ by a fraction) — threshold is the integer floor, and the CI command is the same one used to measure.
4. **`docker.yml` change breaking image publication** — cannot be executed locally; validated with `actionlint` if available and checked on the first push.
5. **A sobelow/credo skip hiding a real finding later** — skips are per-line with the finding type, never file- or project-wide.

---

### Task 1: credo, strict and green

**Files:**
- Modify: `mix.exs` (dep + `precommit` alias), `mix.lock`, `config/config.exs` (Logger metadata), ~90 files under `lib/` and `test/` (mechanical fixes)
- Create: `.credo.exs`

**Interfaces:**
- Produces: `mix credo --strict` exits 0. `precommit` alias = `["compile --warnings-as-errors", "deps.unlock --unused", "format", "credo --strict", "test"]`.

- [ ] **Step 1:** Add `{:credo, "~> 1.7", only: [:dev, :test], runtime: false}`; `mix deps.get`. Generate `.credo.exs` with `mix credo gen.config`, set `strict: true`, keep the default check list. Run `mix credo --strict`; save the per-check counts in the report (expect the table above ±).
- [ ] **Step 2:** Configure the two thresholds in `.credo.exs`, each preceded by a `# reason:` comment as worded in the table: `{Credo.Check.Refactor.Nesting, [max_nesting: 4]}`, `{Credo.Check.Refactor.CyclomaticComplexity, [max_complexity: 12]}`.
- [ ] **Step 3:** Refactor the single depth-5 function to depth ≤ 4 by extracting a private function (no logic change); name the function and file in the report.
- [ ] **Step 4:** Fix every remaining finding per the table. Rules:
  - `ModuleDoc`: read the module, write one accurate sentence about what it is responsible for. No "This module…" boilerplate, no restating the name.
  - `AliasUsage`: add the alias at the top with the existing aliases; if the short name would collide with another alias or a local module, use `as:` or leave that one site and add `# credo:disable-for-next-line Credo.Check.Design.AliasUsage` with the reason.
  - Control-flow rewrites keep the exact same branch bodies; list each rewritten function in the report (file:function, before → after shape).
  - Do not touch code a finding does not point at.
- [ ] **Step 5:** `mix credo --strict` → exits 0, "found no issues". Add `credo --strict` to the `precommit` alias. `mix precommit` green with **no test file logic changed** (alias reorderings inside test files are fine; `git diff --stat -- test/` goes in the report with a note on what kind of edits they are).
- [ ] **Step 6:** Commit in two commits so the reviewer can separate noise from substance:
  1. `chore(lint): credo strict — config, module docs, alias order/usage` (dep, `.credo.exs`, ModuleDoc, AliasOrder, AliasUsage, LargeNumbers, Logger metadata)
  2. `refactor(lint): equivalent control-flow forms credo asks for` (UnlessWithElse, NegatedConditionsWithElse, efficiency, empty-enum checks, WithSingleClause, CondStatements, StringSigils, the nesting extraction) + the `precommit` alias change

---

### Task 2: sobelow, `mix lint`, coverage ratchet, CI steps

**Files:**
- Modify: `mix.exs` (dep, `lint` alias, `test_coverage`), `mix.lock`, `.github/workflows/ci.yml`, the three files with sobelow findings
- Create: `.sobelow-conf`

**Interfaces:**
- Consumes: Task 1's green credo.
- Produces: alias `lint: ["credo --strict", "sobelow --config", "deps.audit", "hex.audit"]` (add `lint: :test` to `cli/0` `preferred_envs`). `mix test --cover` enforces the threshold.

- [ ] **Step 1:** Add `{:sobelow, "~> 0.13", only: [:dev, :test], runtime: false}`; `mix deps.get`. Create `.sobelow-conf`:

```elixir
[
  verbose: false,
  private: false,
  skip: true,
  router: "lib/estimate_web/router.ex",
  exit: "low",
  format: "txt",
  out: "",
  threshold: "low",
  ignore: [],
  ignore_files: []
]
```

  Run `mix sobelow --config`; paste the output in the report (expect the three findings above; if there are others, stop and report them — do not skip an unexpected finding on your own).
- [ ] **Step 2:** For each of the three: add `# sobelow_skip ["<Type>"]` directly above the function/pipeline (sobelow's documented placement), with a preceding comment line giving the reason as worded above. `mix sobelow --config` → exits 0.
- [ ] **Step 3:** Add the `lint` alias and `preferred_envs`. `mix lint` → exits 0. Prove each part blocks (one at a time, reverting after each; record outcomes in the report): remove one `# sobelow_skip` → `mix lint` exits non-zero; reintroduce one unordered alias → exits non-zero.
- [ ] **Step 4: Coverage ratchet.** Add to `project/0`:

```elixir
test_coverage: [
  summary: [threshold: THRESHOLD],
  ignore_modules: [
    ~r/^Inspect\./,
    Estimate.Schema,
    EstimateWeb,
    EstimateWeb.Gettext,
    Estimate.DataCase,
    EstimateWeb.ConnCase
  ]
]
```

  Add to the ignore list any other module under `test/support` that the coverage table reports (list them in the report); nothing from `lib/` beyond the entries above. Run `mix test --cover`, read the `Total` line, set `THRESHOLD` to its integer floor (e.g. 81.37% → 81). Run again → passes. Then set `THRESHOLD` one higher → must fail with "threshold not met"; set it back. Record the measured total.
- [ ] **Step 5: CI.** In `.github/workflows/ci.yml` replace the `mix test` step with `mix test --cover` (keep its comment) and add, before it, `- run: mix lint`. Keep step order: deps.get → deps.unlock --check-unused → format --check-formatted → compile --warnings-as-errors → lint → test --cover.
- [ ] **Step 6:** `mix precommit` green. Commit: `ci: lint gate (credo, sobelow, advisories) and coverage ratchet at <N>%`.

---

### Task 3: prod-shape database check

**Files:**
- Create: `priv/ci/prod_shape_setup.sql`, `priv/ci/prod_shape_check.exs`, `priv/ci/prod_shape_check.sh`
- Modify: `.github/workflows/ci.yml`

**What it must prove, against the CI Postgres (superuser `postgres`/`postgres` on `localhost:5499`):**
1. All migrations run to completion as a **NOSUPERUSER NOCREATEDB NOCREATEROLE** login role that owns the database — the production shape. (`estimate_app` is pre-created, as a DBA would: the first RLS migration creates it only `IF NOT EXISTS`, and a plain owner cannot create roles. The owner is granted membership in `estimate_app` so `SET ROLE` works.)
2. With the application running the way production does (`MIX_ENV=prod`, connections doing `SET ROLE estimate_app` in `after_connect`), row-level security isolates organizations: data created for organization A is invisible under organization B's context and vice versa, while each sees its own.

**Interfaces:**
- Produces: `bash priv/ci/prod_shape_check.sh` — exits 0 on success, non-zero with a clear message otherwise; idempotent (drops and recreates its scratch database `estimate_prodshape` and role `estimate_prodshape_owner`); needs only `psql`-free tooling (use `mix run` + `Postgrex` for the superuser setup, or `psql` if you first confirm it is present on `ubuntu-latest` runners — say which you chose and why).

- [ ] **Step 1: Setup** — as superuser: create `estimate_app` if missing (same attributes as migration `20260211080345`: `LOGIN PASSWORD … NOSUPERUSER NOCREATEDB NOCREATEROLE`), (re)create `estimate_prodshape_owner` `LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE`, `GRANT estimate_app TO estimate_prodshape_owner`, (re)create database `estimate_prodshape` owned by it.
- [ ] **Step 2: Migrate as the owner** under `MIX_ENV=prod` with `DATABASE_URL=ecto://estimate_prodshape_owner:<pw>@localhost:5499/estimate_prodshape`, `SECRET_KEY_BASE`, `PHX_HOST=localhost` (and whatever else `config/runtime.exs` requires — read it) using the same switch the release uses (`SKIP_RLS_ROLE=true`; see `Dockerfile` `migrate_and_server` and `Estimate.Repo.skip_after_connect?/0`). A failing migration fails the script.
- [ ] **Step 3: RLS check** — `MIX_ENV=prod mix run priv/ci/prod_shape_check.exs` with the same env but **without** `SKIP_RLS_ROLE` (connections become `estimate_app`). The script, using the app's own context functions (`Estimate.Accounts.register_user_with_organization/2`, `Estimate.Portfolio.create_project/…` — read their current signatures): creates org A with a project and org B with a project; asserts `current_user` on a Repo connection is `estimate_app` and that the session user is not a superuser (`SELECT rolsuper FROM pg_roles WHERE rolname = session_user` is false); under A's context (`Repo.put_org_id/1`, `Repo.put_user_id/1`) a raw `Repo.all(Estimate.Portfolio.Project)` returns exactly A's project; under B's exactly B's; with no org context it returns none. On any mismatch: print what was expected and seen, `System.halt(1)`.
- [ ] **Step 4: Prove it bites** (record both outcomes in the report, restore after each):
  1. In the scratch DB, as superuser: `ALTER TABLE projects DISABLE ROW LEVEL SECURITY` → re-run only the RLS check → must exit non-zero.
  2. Temporarily add a scratch migration containing `execute "CREATE ROLE prodshape_probe"` → the migrate step must exit non-zero ("permission denied to create role"). Delete the scratch migration.
- [ ] **Step 5: CI** — add a step after `mix test --cover`: `- name: Prod-shape database check (plain owner migrations + RLS under estimate_app)` running the script with `MIX_ENV` overridden for that step (the job-level `MIX_ENV: test` must not leak into it). Note in the report how long the extra prod compile takes locally.
- [ ] **Step 6:** `mix precommit` green (the script is not part of precommit). Commit: `ci: prod-shape database check — migrations as a plain owner, RLS enforced under estimate_app`.

If production's runtime config cannot be satisfied in CI without real secrets, stop and report what it needs — do not weaken the check to `MIX_ENV=dev` silently.

---

### Task 4: publish images only after CI

**Files:**
- Modify: `.github/workflows/ci.yml`, `.github/workflows/docker.yml`

**Interfaces:**
- `ci.yml` triggers become `pull_request` and `workflow_call` (its `push: branches: [main]` trigger is removed — pushes are covered through `docker.yml`, which runs on every branch and tag push).
- `docker.yml` gains a first job `test: uses: ./.github/workflows/ci.yml`; `build-push` gets `needs: test`. `helm-publish` already `needs: build-push`. Triggers, permissions, concurrency, tags and the image name are unchanged.

- [ ] **Step 1:** Make the two edits. Keep the security comment at the top of `ci.yml` accurate (fork PRs still run without secrets; `workflow_call` is only reachable from this repo's workflows). Update the header comment of `docker.yml`: an image is published only when the test job of the same run passed.
- [ ] **Step 2:** The `concurrency` group in `ci.yml` (`ci-${{ github.ref }}`) must not cancel a called run against a PR run on the same ref — when called, the caller's group applies; verify against the GitHub Actions docs for reusable workflows and adjust (e.g. include `github.workflow` in the group) if needed; explain in the report.
- [ ] **Step 3:** Validate: `actionlint` if installed (`which actionlint`; do not install system packages), otherwise parse both files with a YAML parser (`python3 -c "import yaml,sys; yaml.safe_load(open(f))"` or `mix run -e` with `YamlElixir`, which is in deps via mix_audit) and re-read the diff against the reusable-workflow syntax rules (`on: workflow_call:`; job-level `uses:` with no `steps`; `needs`).
- [ ] **Step 4:** Add to the README's CI/Deployment section two sentences: what `mix lint` runs, and that the Docker image for a commit is published only after that commit's tests, lint, coverage and prod-shape checks passed.
- [ ] **Step 5:** Commit: `ci: publish Docker images only after the CI job of the same run passed`.

---

## Unresolved questions

None blocking. Calls taken (say if you disagree): credo nesting ceiling set to 4 and complexity to 12 instead of refactoring 70 functions; the three sobelow findings skipped as false positives with reasons; `ci.yml` no longer triggers on push to `main` by itself (it runs through `docker.yml`).
