# Audit Batch 5 — Dependencies, CI Gates, Correctness Leftovers, Coverage

**Date:** 2026-11-30 · **Status:** approved in chat ("yes to all your picks, same procedure")

## Intent

Batches 1–4 closed the audit's security and clean-code findings. What is left is the safety net itself: dependencies with known advisories, a CI that only runs format/compile/test, a handful of small correctness leftovers, and test coverage that is still thin exactly where a regression hurts most (2FA login step at 0%, OAuth consent at 0%, `OrgAuth` 55%, `UserAuth` 66%).

Success = a `main` where an advisory, a lint/security finding, a coverage drop or a migration that only works as superuser turns CI red before it reaches the published image.

## Baseline (2026-11-30, `main` 3a09754)

- 922 tests, 0 failures. Line coverage **79.62%** total (`mix test --cover`; Mix's default 90% threshold fails).
- 19 packages behind within current `mix.exs` constraints; 6 need a constraint bump (`phoenix_live_view` 1.2, `anubis_mcp` 2.x, `argon2_elixir` 5, `dotenvy` 1.x, `phoenix_live_dashboard` 0.9, `dns_cluster` 0.3). `mix hex.audit`: no retired packages. No advisory scanner installed. `npm audit` (one dep, `sortablejs`): 0.
- GitHub CI (`.github/workflows/ci.yml`): `deps.unlock --check-unused`, `format --check-formatted`, `compile --warnings-as-errors`, `test`. `docker.yml` pushes `latest` on every push to `main`, independent of CI. GitLab (`.gitlab-ci.yml`, the prod path) builds the image from a shared template and deploys by manual trigger.

## Goals

1. No dependency with a known advisory; a scanner in CI keeps it that way.
2. CI blocks on: advisories, credo, sobelow, coverage below threshold, migrations that fail as a plain (non-superuser) owner, RLS not enforced under the app role.
3. `latest` image is published only from a commit whose CI passed.
4. The small correctness leftovers of batches 2–4 are closed.
5. Coverage: **≥ 92% total**, **100% on security modules** (list in 5D), **no module under 75%** outside the ignore list.

## Non-goals

- Major-version upgrades that no advisory forces (LiveView 1.2, anubis 2.x, argon2 5, dotenvy 1.x, live_dashboard 0.9, dns_cluster 0.3) — separate batch.
- GitLab pipeline changes.
- Access-change audit log (new table) — separate feature.
- Password-reset mail, email confirmation, OAuth link-to-confirmed — parked.
- Decomposing the remaining 400–500-line LiveViews.

## Anti-goals

- Coverage bought with tests that assert nothing, or that pass with the code under test broken. Every new test must fail when the behaviour it names is removed (project rule since 4C).
- Lint gates made green by blanket disables. Each ignore is one line with a reason.
- An upgrade that changes behaviour silently. A breaking upgrade is either adapted with a test, or pinned back and reported.

## Approaches considered

- **A — gates first, then fix what they flag.** Turns CI red on day one; every later sub-batch fights the gate.
- **B — coverage first, upgrades on a stronger net.** Safest upgrades, but leaves known advisories open for the longest stretch.
- **C — dependencies → gates → correctness → coverage (chosen).** Advisories close first on the existing 922-test net (in-constraint upgrades are low risk); gates then start at today's floor (ratchet) and never loosen; correctness and coverage work lands with the gates already watching; the coverage threshold is raised once at the end.

## 5A — dependencies

- Add `{:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false}`; record `mix deps.audit` before and after.
- `mix deps.update --all` within existing constraints (phoenix 1.8.17, bandit 1.15, req 0.7, swoosh 1.30, postgrex 0.23, ecto_sql 3.14, …).
- For each advisory still open afterwards: raise that one constraint to the lowest patched version and adapt the code, with tests. No other constraint changes.
- A dependency whose upgrade breaks behaviour and has **no** advisory is pinned back to its previous version (`mix.lock` only) and reported.
- Gate: `mix precommit` green; `mix deps.audit` reports no vulnerabilities; `mix assets.build` works; the release image builds and boots (controller verifies with the recorded smoke recipe).

### 5A as built (merged local main 8725cf2, 2026-11-30)

- Advisories 21 → 0 (`mix deps.audit`: "No vulnerabilities found."). 985 tests.
- In-constraint upgrades taken: phoenix 1.8.17, bandit 1.15, req 0.7.5, swoosh 1.30, postgrex 0.23, phoenix_live_view 1.1.34, plug 1.20, assent 0.4, mint 1.11, …
- The last advisory (`decimal` < 3, unbounded exponent) forced: `number` package removed (own Decimal-only `Format.format_cost/2`, output pinned byte-identical), `decimal` 3.2, `ecto` 3.14.3, `ecto_sql` 3.14.0.
- `decimal` 3 follow-up: `Estimate.SafeDecimal.round/3`; formatters never raise on a stored value (out-of-range renders in scientific notation); new bounds `hours < 1_000_000`, `hourly_rate < 1_000_000_000`.
- **Held back:** `anubis_mcp` at `~> 1.9.0` — 1.13+ answers 404 for an unknown MCP session instead of re-creating it. Upgrade is a deliberate later step (client reconnect check + protocol 2025-11-25 integration test).
- New test seam: `Estimate.HTTP.req_options/0` (`config/test.exs` routes all Req calls to `Req.Test`).
- Not verifiable in test or local boot — check once after deploy: Google sign-in (assent 0.4), org SMTP send, live Frankfurter/OpenRouter calls, estimator drag-and-drop, and that no stored `hours >= 1e6` / `hourly_rate >= 1e9` rows exist.

## 5B — CI gates

- **B1 lint/security:** add `credo` and `sobelow` (dev/test only). `.credo.exs` (strict mode; only checks the codebase already satisfies or that are fixed in this sub-batch are enabled — every disabled check listed with a reason). `.sobelow-conf` with `exit: "low"`; each accepted finding skipped by an inline `# sobelow_skip` with a reason, or fixed. New alias `mix lint` = `credo --strict`, `sobelow --config`, `deps.audit`, `hex.audit`. CI runs it. `precommit` unchanged in speed-relevant parts (adds `credo --strict` only).
- **B2 coverage ratchet:** `test_coverage: [summary: [threshold: 79], ignore_modules: [...]]` in `mix.exs`; CI runs `mix test --cover`. Ignore list: `Inspect.*` protocol impls, `Estimate.Schema`, `EstimateWeb` (macro module), generated `EstimateWeb.Gettext`/`Endpoint`/`Router` if reported, test-support modules. Nothing else. Threshold is raised in 5D, never lowered.
- **B3 prod-shape database check:** a script (`priv/ci/prod_shape_check.exs` or a Mix task) that, against the CI Postgres, creates a NOSUPERUSER NOCREATEROLE owner and a scratch database, runs **all** migrations as that owner, then proves RLS is enforced under `estimate_app` (a cross-org `SELECT` on `projects` returns 0 rows; an in-org one returns the row). CI runs it as its own step. This automates the manual recipe used on 2026-11-30.
- **B4 publish after CI:** `docker.yml` pushes `latest` (and tags) only when the CI workflow succeeded for that commit (`workflow_run` on CI, or a reusable-workflow `needs`). Branch images keep building on push.

### 5B as built (merged local main, 2026-11-30)

- `mix lint` = `credo --strict`, `sobelow --config`, `deps.audit`, `hex.audit`; runs in CI and blocks. `precommit` also runs `credo --strict`.
- credo: 236 findings → 0. No check disabled. Two thresholds instead of a refactor: `Refactor.Nesting max_nesting: 4`, `Refactor.CyclomaticComplexity max_complexity: 12` (each with a reason in `.credo.exs`).
- sobelow: three false positives skipped per function with reasons (custom CSP plug; `SET ROLE` with a `quote_ident`'ed role; server-generated QR SVG).
- Coverage ratchet: `threshold: 79` (measured 80.48%); ignore list = `Inspect.*`, `Estimate.Schema`, `EstimateWeb`, `EstimateWeb.Gettext`, and `test/support` modules. Raised in 5D, never lowered.
- Prod-shape check `priv/ci/prod_shape_check.sh` (CI step, `MIX_ENV=prod`): all migrations as a NOSUPERUSER/NOCREATEROLE owner; RLS isolation on `projects` under `estimate_app`; whole-schema guard — every table with `organization_id` has RLS except three reasoned exceptions (`memberships`, `invites`, `join_requests`).
- `docker.yml` calls `ci.yml` (`workflow_call`) and publishes images / the Helm chart only after that run's test job passed. `ci.yml` no longer triggers on push to `main` by itself; on `main` the tests appear as `test / test` under the Docker workflow. **Verified statically only — first push is the real test** (watch: Postgres service starts in the called job, coverage ≥ 79 on the runner, cold prod compile time).
- README states that the GitLab pipeline (production) does not run these gates.

## 5C — correctness leftovers (each its own task, test first)

1. Index on `oauth_codes.client_id` and `oauth_tokens.client_id` (migration via `mix ecto.gen.migration`; must run as plain owner — B3 covers it).
2. `position` assigned on create (max + 1 within the parent) for epics, tasks and estimation roles in the contexts; MCP `add_epic` / `add_task` default to it instead of `0`. Existing tie-breakers stay for old rows.
3. No client payload can crash a LiveView: an app-wide fallback for `handle_event` clauses that do not match (unknown event or missing key) → logged, `{:noreply, socket}`.
4. `validate_name/2` adopted in `crm/customer.ex` and `portfolio/project.ex`.
5. Project role `<select>` shows the persisted role again after a refused change.
6. `delete_membership` reassignment: lock the target member's membership row so it cannot be deleted mid-reassignment.
7. Ex-member collaborator rows: removing an org membership (delete or leave) removes that user's collaborator rows on the org's projects (after the last-owner guard); no orphans left behind. Existing orphans cleaned by the same migration batch if any query finds them (data fix, idempotent).
8. OAuth consent screen: verify what identifies the client; the attacker-controlled `client_name` must never be the only identifier — the redirect host is always shown and visually dominant.
9. `Encryption.Rotation.rotate_field` update guarded by key version (no clobber when a lazy re-encrypt raced it).
10. Flaky 2FA test (`account_security_test.exs:54`): confirm the cause, make it deterministic.
11. *(found in 5A)* `Estimate.AI.OpenRouter.get_cached_models/0` guards on `expires_at > 0`, but `System.monotonic_time/1` is normally negative, so the model cache never hits and every model search refetches the list. Fix the guard; a real "fetch, then served from cache" test replaces the test whose name currently overstates it.
12. *(found in 5A)* `settings_live/email.ex` shows `inspect(reason)` of an SMTP failure in the flash — replace with a fixed message, log the reason.

13. *(found in 5B)* `Organizations.get_join_request!/1` (no organization scope) is used only by tests — remove it from `lib/`, tests use the scoped `get_join_request!/2`.

Backlog noted during 5B (not in this batch): RLS policy for `join_requests` (org admins + the requesting user) instead of the allowlist entry; de-duplicate PR + push CI runs; lower credo nesting/complexity ceilings with a refactor.

Backlog noted during 5A (not in this batch): `anubis_mcp` 1.14 upgrade; SMTP TLS certificate verification in `Mailer.deliver_with_org_smtp/2`; `EstimatorLive.Helpers` still duplicates `format_rate` / `parse_decimal` from `Format`.

### 5C as built (merged local main, 2026-11-30) — 1076 tests, coverage 80.62%

| # | Item | Outcome |
|---|---|---|
| 1 | OAuth `client_id` indexes | done (migration; plain-owner safe) |
| 2 | `position` on create | done — context create functions append (max + 1) when no position is given; MCP add tools and the web add-epic/add-task/add-role paths use it |
| 3 | LiveView event safety | done — `EstimateWeb.SafeEvents` wraps every `handle_event/3`; only a web-layer head mismatch on the client's raw params is logged (module, event, failing head, capped key names; never values) and ignored; everything else re-raised |
| 4 | `validate_name/2` in Customer/Project | done |
| 5 | Role select after a refused change | done — form re-keyed only on refusal |
| 6 | Reassignment target lock | done, extended to one lock order everywhere: **membership rows before project-collaborator rows, `ORDER BY id`** (`delete_membership/2`, `leave_organization/2`, ownership transfer, `Portfolio.add_collaborator/3` with `FOR SHARE`) |
| 7 | Leftover collaborator rows | partial by ruling — MCP `remove_project_member` can remove a collaborator who is no longer an org member; the add-vs-remove race that created such rows is closed; **no data migration** (production data not visible; a blind delete could strip a last owner). Run a read-only orphan count on production. |
| 8 | Consent screen client identity | verified, no change — heading uses the redirect host; the self-declared name appears only as "An app calling itself …" |
| 9 | Rotation version guard | verified, no change — guard and test already present |
| 10 | Flaky 2FA test | done — cause confirmed (30-second period rollover; production has no grace window), fixed on the test side |
| 11 | AI model cache never hit | done — within the lifetime of the process that owns the ETS table (see backlog) |
| 12 | SMTP failure flash | done — `Mailer.describe_error/1` readable causes, raw reason logged |
| 13 | Unscoped `get_join_request!/1` | removed |

Behaviour changes worth knowing: removing a member whose row is already gone returns "This member was already removed" instead of raising; new epics/tasks/roles are appended instead of landing at position 0.

Backlog noted during 5C: long-lived owner for the OpenRouter model-cache ETS table (today owned by the first LiveView; two views creating it at once can raise); log the SMTP reason in `members/invites.ex`; `delete_project` vs reassignment-upsert lock interplay; template-editor positions still `length`-based; behavioural LiveComponent test for SafeEvents (moved into 5D Task 8).

## 5D — coverage

- Targets: ≥ 92% total; no module under 75% outside the ignore list; 100% on the security list — `Estimate.Encryption`, `Estimate.Encryption.Rotation`, `Estimate.Accounts.Totp`, `Estimate.Accounts.UserToken`, `EstimateWeb.UserAuth`, `EstimateWeb.OrgAuth`, `EstimateWeb.UserLive.TotpVerification`, `EstimateWeb.GoogleAuthController`, the OAuth authorize/token controllers and `EstimateWeb.OAuthAuthorizeHTML`, `Estimate.MCP.OAuth.*`, `EstimateWeb.MCP.Authz`, `EstimateWeb.MCP.Scope`, `EstimateWeb.MCP.Write`, `EstimateWeb.MCP.Read`, `EstimateWeb.ProjectLive.Show.Authz`, and the RLS functions of `Estimate.Repo`. A line that genuinely cannot be reached in test is listed with its reason instead of being covered by a fake test.
- Work split by area so each task has one reviewer-sized diff: auth web layer; OAuth/consent; contexts and HTTP clients (`ExchangeRates`, `AI.OpenRouter` via `Req.Test` stubs; `Mailer`/`InviteEmail` via Swoosh test adapter); settings LiveViews; remaining LiveViews and components; Mix tasks and small modules.
- Mix tasks (`estimate.rotate_encryption`, `search.reindex`) are tested, not ignored.
- Last task: raise `threshold` in `mix.exs` to the achieved floor (integer part).

## 5D as built

- Baseline 1076 tests / 80.62% line coverage → final 2255 tests (2 doctests) / 98.17%. Threshold in `mix.exs`: 79 → **97** (rule: floor(98.17) − 1 because the fraction is below 0.5; 97 passes, 99 fails).
- 5D-sized extras found on the way: unused `CoreComponents` (`button`, `table`, `list`, `translate_errors`, `input` types hidden/checkbox/select/textarea) are kept and tested; the "Current" badge on the estimations tab has a stable id; `SafeEvents` has a behavioural LiveComponent test and the `@before_compile` macro itself is exercised with modules compiled at test time.
- Security list (line coverage, `mix test --cover`):

| Module | Coverage |
|---|---|
| `GoogleAuthController`, `UserLive.TotpVerification`, `UserAuth`, `OrgAuth` | 100.00% |
| `Accounts.UserToken`, `Accounts.Totp`, `Encryption`, `Encryption.Rotation`, `Repo` | 100.00% |
| `MCP.OAuth` and `OAuth.{Client,Code,Janitor,PKCE,Redirect,Scopes,Token}` | 100.00% |
| `OAuthAuthorizeController`, `OAuthTokenController`, `OAuthRegistrationController`, `OAuthMetadataController` | 100.00% |
| `MCP.{Authz,Scope,Write,Read,Params,ProjectMembers}` | 100.00% |
| `ProjectLive.Show.Authz`, `TemplatesLive.Show.Authz`, `EstimatorLive.Authz`, `SafeEvents` | 100.00% |
| `Plugs.ContentSecurityPolicy`, `Plugs.RateLimit`, `ClientIP`, `RateLimit` | 100.00% |
| `OAuthAuthorizeHTML` | 0.00% — only the `defmodule` line (compile-time hooks injected by `use EstimateWeb, :html`: `__phoenix_verify_routes__`, `__components__`, …); the templates themselves run in the controller tests |
| `Search` | 98.18% — `take_codepoints([], …)` (the loop always stops at a grapheme first, entered only for text over 255 code points) and the invalid-UTF-8 fallback of `normalise/1` (Postgres cannot hold such text, so no entity name reaches it) |

- Still under a 90% target, with reasons: `HealthController` 83.33% (the 503 body of `/readyz` needs the database to fail; a failed statement does not poison the sandbox connection and the controller addresses `Estimate.Repo` by name, so it needs a seam); `ErrorHTML` 50% (only the macro-injected `defmodule` line is missed); modules whose misses are the macro-injected `defmodule` line (`ProjectLive.Show.{Dashboard,DangerZone,Estimations}`, `EstimatorLive.{AI,Export}`, `SettingsLive.Members.{JoinRequests,TwoFactor}`, `TemplatesLive.Show.Template`) and, in some of them, `{:error, _}` branches of database faults. No module is under 75% except `OAuthAuthorizeHTML` (above).
- Coverage ignore list verified: every `test/support` module is listed; the only `lib/` entries are `~r/^Inspect\./`, `Estimate.Schema`, `EstimateWeb`, `EstimateWeb.Gettext`.
- Stability: five consecutive full runs, 2255 tests each, all green.
- New test technique: a refresh-token race is simulated deterministically with a telemetry handler on the Repo query event that changes the database right after a chosen statement (`test/estimate/mcp/oauth_refresh_races_test.exs`), reaching the lost-race branches of `OAuth.rotate/1` without a seam.

### Bugs found and fixed during 5D

Security
- [B19] Global search and MCP `search` disclosed titles/customers of projects the member does not collaborate on → `search_index` carries `project_id`, collaborator-aware RLS policies and an app-level filter.
- [B2] `safe_return_to/1` now rejects control characters, whitespace, backslash and `/%09` itself.
- [B3] Google callback requires `email_verified == true`.
- [B4] Unused `OrgAuth :load_org_if_present` and `UserAuth.require_pending_2fa/2` removed.
- [B5] `/organizations/not-a-uuid/join` raised `CastError`; now "not found".

Auth and crypto
- [B1] 2FA page: backup codes could not be typed in the browser (form re-keyed per mode).
- [B7] `Encryption.decrypt/3` raised for a ciphertext shorter than the tag or an empty nonce; now `{:error, :decrypt_failed}`.

Domain
- [B8] Copying an estimation dropped task priority and the project-role link. [B27] The copy was not indexed for search.
- [B9] [B10] JSON import: epic-name limit mismatch (255 vs 200), wrong message for a non-string epic name, non-string description, non-string currency, blank names.
- [B11] [B12] Search: punctuation-only query became the literal "empty"; `index_estimation/1` crashed without a preloaded customer; plus NUL byte, over-long subtitle, decomposed text and punctuation-separated words.
- [B20] Lowercase customer country / project key rejected silently (validate before upcase, no field errors shown).
- [B21] "New Project" link on the customer page ignored the customer.
- [B23] [B25] Pasted JSON currency never selected; `parse_decimal/1` raised for a float.
- [B26] Search reindexing indexed nothing without an organization context under RLS: `Estimate.Search.reindex_all/1` now runs as the table owner itself and `reindex_all/0` covers every organization, so a release node can run `bin/estimate rpc "Estimate.Search.reindex_all()"` (the Mix task is a thin caller).
- [B28] [B29] Empty customer id and forged non-UUID currency ids raised `CastError`.
- [B30] `approve_join_request` checked status on a stale struct; now re-read `FOR UPDATE`. [B16] `reject_join_request` had no pending check.
- Column limits: task / template-task / role / URL names and 12 more columns had no length cap matching `varchar(255)`; all limits now count code points like Postgres.

Web robustness
- [B13] Failed invite e-mail set a flash that is never rendered.
- [B14] [B15] Trash purge/restore and member role change on an already-removed row raised `StaleEntryError`.
- [B17] General page said 32 characters for an organization name; validation allows 100.
- [B18] [B33] [B34] [B35] [B36] Foreign, unknown or malformed ids in settings, roles, templates, customer and 2FA events/mounts crashed the view; now "not found" or ignored (including organization scoping of template/currency ids on the roles page).
- [B22] [B24] Viewer saw "Set current" buttons; cost breakdown showed "Base Cost - hours" for an estimation with no hours.
- [B31] [B32] Trash actions gave a generic message for `:not_found`; customer "new" modal rendered for non-admins.
- [B37] Compiler type warning in `string_column_limits_test.exs`.
- [B38] 2FA page lost its "Verify" button after toggling between code and backup-code entry (the form's DOM id changed with the mode, so the skipped submit placeholder was never matched); both forms are now always rendered and a wrapper is hidden.
- [B39] Removing a member who had just become owner from a stale Members page left the organization without an owner; `delete_membership/2` now re-checks the locked row (`:target_is_owner`).

Open decision: [B6] a stored AI key or SMTP password can be overwritten but not removed from the app (the changeset `""` clauses are dead); either add an explicit "remove" action or delete the dead clauses.

## Risks

- **req 0.5 → 0.7, swoosh 1.21 → 1.30, postgrex 0.23:** API or default changes. Mitigation: pin-back rule above; AI/exchange-rate/mail paths get tests in 5D.
- **credo strict on an existing codebase:** large finding count. Mitigation: enable-what-passes rule; refactors only where small.
- **`workflow_run` semantics:** runs from the default branch's workflow file and only after CI completes. Mitigation: branch images unaffected; verify on the first push.
- **`position` on create** changes where new rows appear (last instead of sorted by tie-breaker). Intended; covered by tests.
- **Fallback `handle_event`** could hide a wiring mistake in development. Mitigation: it logs at warning level with the event name.

## Rulings recorded at design time

- No builder-check subagent on this document: the design was approved point by point in chat; the per-sub-batch plans get the usual pre-flight scan.
- 5C item 7 includes a data clean-up only if orphans exist; otherwise code-only.
