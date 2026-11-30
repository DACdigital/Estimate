# Audit Batch 5D — Test Coverage to 92% Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Raise line coverage from ~80.6% to at least 92% with tests that would fail if the behaviour they name broke; 100% on the security-critical modules; no module under 75%; then lock it in by raising the CI threshold.

**Architecture:** Eight tasks grouped by area, tests only, plus three narrowly scoped test seams in `lib/` (Google strategy, SMTP adapter, nothing else). Each task measures its modules before and after and proves a sample of its tests bite.

**Tech Stack:** ExUnit, Phoenix.LiveViewTest, LazyHTML, Req.Test, Swoosh test adapter, Mix coverage (`mix test --cover`).

**Spec:** `docs/superpowers/specs/2026-11-30-audit-batch-5-deps-gates-coverage-design.md`, section 5D (and Anti-goals).

## Global Constraints

- **Targets:** every module a task lists reaches its stated target. Default target for a listed module is **≥ 90%**; modules marked **S** (security list) must reach **100%**. A line that genuinely cannot be reached in test is listed in the report with file:line and the reason — never covered by a test that asserts nothing.
- **Tests must bite.** Every test asserts an outcome a user or caller can observe (return value, DB state, rendered element, redirect, flash, log line, sent e-mail). No test whose only assertion is that a function returned, that a process is alive, or that HTML contains a word that is always there. For each new test file the implementer performs **at least two mutation checks** — temporarily break two different behaviours in the code under test and show a test fails — and records them (what was broken, which test failed), then reverts.
- **No behaviour change in `lib/`.** Allowed `lib/` edits are only the seams named in a task. If a test reveals a bug (the code does something clearly wrong), do not fix it and do not pin the wrong behaviour: describe it under "Bugs found" in the report (input, expected, actual, file:line) and leave that path untested for the controller to rule on.
- **Project test rules:** `start_supervised!/1` for processes; avoid `Process.sleep/1` and `Process.alive?/1`; LiveView tests use `element/2`, `has_element?/2`, `render_click/2`, `render_submit/2`, `render_change/2` against DOM ids — if a template lacks a stable id for an element a test needs, add the id (`id="…"` only; no other template change) and say so. No raw-HTML string matching where an element assertion is possible.
- **No network, no real SMTP.** HTTP goes through `Req.Test` (`config/test.exs` already routes every Req call there; stub with `Req.Test.stub(Estimate.HTTP, fn conn -> … end)`).
- **RLS awareness:** context tests run as table owner (no RLS). Where the behaviour under test IS the isolation (org scoping, collaborator visibility), use the request-shape idiom from `test/estimate/portfolio/owner_lock_rls_test.exs` (`Repo.assume_app_role()` + `Repo.put_org_id/1` + `Repo.put_user_id/1`).
- New `test/support` modules are added to `ignore_modules` in `mix.exs`. Never nest modules in one file. No `String.to_atom/1` on input.
- Gates: `mix precommit` (includes `credo --strict`) and `mix lint` green; `mix test --cover` total reported at the end of every task with the per-module table rows for the task's modules (before → after).
- The suite must stay fast and deterministic: no test over ~2 s without a stated reason; no order dependence; `async: true` unless the test touches global state (named ETS tables, Application env, Logger level) — then `async: false` with the reason in a comment.
- Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`. One commit per task (plus one per seam if a seam is added): `test(<area>): …`.

## Baseline (after 5C, 2026-11-30)

Total 80.58%. Per-module numbers for each task are in its table (from `mix test --cover`).

## Review Focus

1. **Coverage bought with empty tests** — the anti-goal. Reviewers sample tests per file and ask "what breaks this?"; the mutation log is evidence, not a formality.
2. **Security modules at 100% but with the deny paths untested** — a line can be executed without its refusal being asserted. For every **S** module the reviewer checks that each authorization/verification branch has an assertion on the refused outcome (redirect target, flash, error atom, unchanged DB), not just on the happy path.
3. **Tests that depend on wall-clock, ordering or shared global state** (TOTP periods, the `:openrouter_models` ETS table, Logger capture, Application env seams) — flaky tests cost more than missing ones.
4. **Seams that change production behaviour** — each seam must default to exactly today's module/behaviour when unset.
5. **LiveView tests that pass because the event is ignored** — since 5C a malformed event no longer crashes a view, so a test sending the wrong payload "succeeds" silently. Tests must assert the effect of the event, not merely the absence of a crash.

---

### Task 1: authentication and session plumbing (security list)

| Module | Before | Target |
|---|---|---|
| `EstimateWeb.GoogleAuthController` **S** | 0% | 100% |
| `EstimateWeb.UserLive.TotpVerification` **S** | 0% | 100% |
| `EstimateWeb.UserAuth` **S** | 65.6% | 100% |
| `EstimateWeb.OrgAuth` **S** | 54.6% | 100% |
| `Estimate.Accounts.UserToken` **S** | 71.4% | 100% |
| `Estimate.Accounts.Totp` **S** | (measure) | 100% |
| `Estimate.Accounts.User` | 72.7% | ≥ 95% |
| `EstimateWeb.UserSessionController`, `EstimateWeb.UserLive.Login` | (measure) | ≥ 95% |

**Seam (own commit `refactor(auth): Google strategy module is configurable (test seam)`):** `EstimateWeb.GoogleAuthController` uses `@strategy Assent.Strategy.Google` (compile-time). Replace with a private `strategy/0` = `Application.get_env(:estimate, :google_strategy, Assent.Strategy.Google)`. `config/test.exs` sets a stub module in `test/support` (e.g. `Estimate.TestSupport.GoogleStrategyStub`) whose `authorize_url/1` and `callback/2` return what the test put in the process dictionary / an Agent-free per-test mechanism (the controller runs in the test process under `ConnCase` — the process dictionary works; say what you chose). Production default unchanged.

- [ ] Google: `request` success (redirect to the provider URL, session params stored, `return_to` stored only when safe — test an external URL is NOT stored); `request` error → flash + redirect to log-in; `callback` — verified e-mail, new user → created and logged in; existing user → logged in; user with TOTP enabled → pending-2FA redirect, NOT logged in (assert no session token); `email_verified` false → refused, no user created; strategy error → refused; account creation failure → refused. The session params are deleted from the session in every callback outcome.
- [ ] TOTP verification LiveView: mount without a pending-2FA session → redirect; valid code → logged in; invalid code → error, still pending, attempt counted if the view rate-limits (read it); backup code path if present (consumed once — second use refused); replayed code refused (`totp_last_used_at`).
- [ ] `UserAuth` / `OrgAuth`: every plug and `on_mount` hook, each with its allow and its deny outcome (redirect target + flash): unauthenticated, authenticated, sudo/2FA-required-by-org deadline passed vs not, organization missing / not a member / wrong role, `safe_return_to` accepting local paths and rejecting `//evil`, `https://evil`, and backslash variants; `log_out_user` invalidates the token and broadcasts the disconnect.
- [ ] `UserToken`: session token build/verify/expiry; hashed e-mail tokens — valid, expired, wrong context, e-mail changed since issue.
- [ ] Mutation checks, gates, coverage rows. Commit: `test(auth): Google sign-in, 2FA verification, session and organization guards at 100%`.

---

### Task 2: account and onboarding LiveViews

| Module | Before | Target |
|---|---|---|
| `EstimateWeb.UserLive.Registration` | 70.9% | ≥ 92% |
| `EstimateWeb.UserLive.AccountSettings` | 81.3% | ≥ 92% |
| `EstimateWeb.UserLive.TotpSetup` | 87.2% | ≥ 95% |
| `EstimateWeb.InviteLive.Accept` | 80.0% | ≥ 95% |
| `EstimateWeb.JoinRequestLive.New` | 52.1% | ≥ 92% |
| `EstimateWeb.OrganizationLive.Index` | 66.7% | ≥ 92% |
| `EstimateWeb.DashboardLive.Index` | (measure) | ≥ 90% |

- [ ] Registration: with a new organization; with an invite code (valid, expired, wrong e-mail, already member); validation errors rendered per field; duplicate e-mail.
- [ ] Account settings: profile, e-mail change request, password change (wrong current password refused), disable 2FA (wrong code refused), backup-code regeneration, connected apps list + revoke (another user's grant cannot be revoked), leave organization outcomes (`:sole_owner`, `:sole_project_owner`, success).
- [ ] Invite accept: logged-out visitor, logged-in matching user, mismatching e-mail, expired, already accepted.
- [ ] Join request: valid code, unknown code, already a member, duplicate pending request.
- [ ] Organization picker: list, create (validation), join by code, switching sets the org context for the next page.
- [ ] Mutation checks, gates, coverage rows. Commit: `test(web): registration, account settings, invites, join requests and organization picker`.

---

### Task 3: identity and organization contexts, crypto, mail

| Module | Before | Target |
|---|---|---|
| `Estimate.Accounts` | 60.7% | ≥ 92% |
| `Estimate.Organizations` | 84.5% | ≥ 95% |
| `Estimate.Organizations.Currencies` | 37.2% | ≥ 92% |
| `Estimate.ExchangeRates` | 0% | 100% |
| `Estimate.Mailer` | 71.4% | ≥ 95% |
| `Estimate.Encryption` **S** | (measure) | 100% |
| `Estimate.Encryption.Rotation` **S** | 82.1% | 100% |
| `Mix.Tasks.Estimate.RotateEncryption` | 0% | ≥ 90% |
| `Estimate.Repo` (RLS functions **S**: `with_org_context/2`, `ensure_org_context/1`, `without_rls/1`, `assume_app_role/0`, `put_*`) | 84.4% | 100% on those functions, ≥ 92% module |
| `Estimate.Accounts.Organization`, `.Currency`, `.Membership`, `.JoinRequest`, `.Invite`, `.RoleTemplate*` | 80–82% | ≥ 92% |

**Seam (own commit `refactor(mail): SMTP adapter is configurable (test seam)`):** `Estimate.Mailer.deliver_with_org_smtp/2` calls `Swoosh.Adapters.SMTP.deliver/2` directly. Route through `Application.get_env(:estimate, :smtp_adapter, Swoosh.Adapters.SMTP)`; in test set a stub adapter module in `test/support` that sends `{:smtp_delivery, email, config}` to the test process and returns what the test configured (`{:ok, _}` or an error tuple). Production default unchanged. With it, test: the config built from the org (host, port default 587, `ssl: true` only for 465, TLS/auth always, the DECRYPTED password passed — and assert the password never appears in a log line under `capture_log`), and both result shapes.

- [ ] `Accounts`: every public function's success and failure branches not yet covered (run the cover table first, then target the red lines: registration variants, OAuth user find-or-create, role templates CRUD + reorder + default seeding, password/e-mail change, token delivery functions).
- [ ] `Currencies`: CRUD, main-currency switch, exchange-rate refresh through the provider seam (`:exchange_rate_provider`) — success, provider error, no target currencies; rate rows updated/untouched accordingly.
- [ ] `Rotation` + Mix task: nothing to rotate; user secret rotated; org secrets rotated; row already current → `:unchanged`; decrypt failure → `:failed`, logged, other rows still processed; the task's exit/summary output.
- [ ] `Repo`: context applied and restored (role, org id, user id) on success AND when the function raises; nested contexts; `without_rls/1` refuses when the connection cannot bypass (the ownership assertion); `:rls_ctx` marker.
- [ ] Mutation checks, gates, coverage rows. Commit: `test(core): accounts, organizations, currencies, rotation, RLS context and mail delivery`.

---

### Task 4: estimation domain contexts and search

| Module | Before | Target |
|---|---|---|
| `Estimate.Portfolio` | 80.6% | ≥ 95% |
| `Estimate.EstimationEngine.Calculator` | 73.2% | ≥ 97% |
| `Estimate.EstimationEngine.Estimations` | 77.9% | ≥ 92% |
| `Estimate.EstimationEngine.Roles` | 58.1% | ≥ 92% |
| `Estimate.EstimationEngine.JsonImport` | 54.4% | ≥ 95% |
| `Estimate.EstimationEngine.Import` | 72.5% | ≥ 92% |
| `Estimate.EstimationEngine.Copy`, `.Epics`, `.Tasks`, `.Estimates` | (measure) | ≥ 92% |
| `Estimate.Templates` | 82.4% | ≥ 92% |
| `Estimate.CRM` | 81.6% | ≥ 92% |
| `Estimate.Search`, `Estimate.Search.SearchIndex` | 73.9% / 66.7% | ≥ 92% |
| `Mix.Tasks.Search.Reindex` | 0% | ≥ 90% |
| `Estimate.Portfolio.Project`, `Estimate.CRM.Customer`, `Estimate.EstimationEngine.Task`, `Estimate.Templates.*` schemas | 66–75% | ≥ 92% |

- [ ] `Calculator`: exact totals for a hand-computed estimation (hours × rate × (1 + pm + qa + risk), per role, per epic, per priority filter; MoSCoW breakdown; zero and missing estimates; all-in rates; weighted overhead) — expected values written out in the test as literals, with the arithmetic in a comment.
- [ ] `JsonImport` / `Import`: a valid document imports the exact tree (positions, priorities, role mapping by abbreviation); each validation failure returns its specific error (missing keys, wrong types, unknown role, empty epics, oversized input if there is a cap); a failed import leaves nothing behind (transaction).
- [ ] `Portfolio`: remaining branches — soft delete / restore / purge (trash), status transitions, role copy from templates, list filters per org role (admin vs collaborator vs outsider — with the app-role idiom where the difference is RLS), sole-owner listing.
- [ ] `Search`: indexing on create/update/delete, query by type, limit, org isolation (app-role idiom), reindex task rebuilds an emptied index.
- [ ] Mutation checks, gates, coverage rows. Commit: `test(domain): calculator, import, portfolio, templates, CRM and search`.

---

### Task 5: settings LiveViews

| Module | Before | Target |
|---|---|---|
| `EstimateWeb.SettingsLive.Ai` | 33.9% | ≥ 92% |
| `EstimateWeb.SettingsLive.Currencies` | 66.2% | ≥ 92% |
| `EstimateWeb.SettingsLive.Trash` | 17.5% | ≥ 92% |
| `EstimateWeb.SettingsLive.Email` | 52.5% | ≥ 92% |
| `EstimateWeb.SettingsLive.Index` | 60.6% | ≥ 92% |
| `EstimateWeb.SettingsLive.Mcp` | (measure) | ≥ 92% |
| `EstimateWeb.SettingsLive.Components.MemberComponents` | 61.8% | ≥ 90% |
| `EstimateWeb.SettingsLive.Members.*` (`Invites`, `Roster`, `JoinRequests`, `Removal`) | 77–82% | ≥ 92% |

- [ ] Every page: admin sees and can act; a plain member is refused (the pages that are admin-only redirect or hide — assert which) and a forged event from a member changes nothing in the DB.
- [ ] AI: save/clear API key (stored encrypted — assert the DB column is not the plaintext), model search through `Req.Test` (results rendered, error rendered), key info/balance display, system prompt save.
- [ ] Email: save SMTP settings (password masked on re-render, kept when the field is left blank), test e-mail through the SMTP seam from Task 3 (success flash; failure flash shows `Mailer.describe_error/1` text).
- [ ] Trash: list soft-deleted projects/estimations, restore, purge (confirm step), empty state.
- [ ] Currencies: add/edit/delete, set main, refresh rates via the provider seam.
- [ ] Members: role change (last-owner refused), invites (create, copy code, revoke, e-mail delivery failure text), join requests (approve/reject), removal with reassignment dialog.
- [ ] Mutation checks, gates, coverage rows. Commit: `test(web): settings pages — AI, e-mail, currencies, trash, members, MCP`.

---

### Task 6: catalogue LiveViews

| Module | Before | Target |
|---|---|---|
| `EstimateWeb.RolesLive.Index` | 52.0% | ≥ 92% |
| `EstimateWeb.TemplatesLive.Index` | 32.5% | ≥ 92% |
| `EstimateWeb.CustomerLive.Index` / `.Show` | 77.9% / 66.2% | ≥ 92% |
| `EstimateWeb.ProjectLive.Index` | 77.9% | ≥ 92% |
| `EstimateWeb.Components.SearchComponent` | 21.3% | ≥ 90% |

- [ ] Roles: add/edit/delete role template, rate per currency, overhead edits (bounds), reorder (stale-reorder flash), admin-only actions refused for members.
- [ ] Templates index: create from scratch, duplicate, delete (confirm), navigation to show.
- [ ] Customers: list search/filter, create/edit validation, show page tabs, delete refused when projects exist (if that is the rule — read it).
- [ ] Projects index: filters (status, customer), create with customer + currency + role copy, visibility for admin vs collaborator vs non-collaborator.
- [ ] Global search component: typing renders grouped results, keyboard/click navigation targets, empty state, results limited to the current organization.
- [ ] Mutation checks, gates, coverage rows. Commit: `test(web): roles, templates, customers, projects list and global search`.

---

### Task 7: project and estimator components

| Module | Before | Target |
|---|---|---|
| `EstimateWeb.ProjectLive.Components.EstimationDashboard` | 42.2% | ≥ 90% |
| `EstimateWeb.CoreComponents` | 65.1% | ≥ 90% |
| `EstimateWeb.EstimatorLive.Components.CostBreakdown` | 69.7% | ≥ 92% |
| `EstimateWeb.ProjectLive.Show.EstimationModal`, `.Estimations`, `.Dashboard`, `.DangerZone` | 75–88% | ≥ 92% |
| `EstimateWeb.ProjectLive.Components.EstimationsTab` | 86.4% | ≥ 92% |
| `EstimateWeb.EstimatorLive.Helpers`, `.AI`, `EstimateWeb.Components.JsonImportComponent` | 77–81% | ≥ 92% |
| `EstimateWeb.FormClasses`, `EstimateWeb.Format` | 0% / (measure) | ≥ 95% |

- [ ] Function components (`CoreComponents`, dashboard, cost breakdown): render each with `Phoenix.LiveViewTest.render_component/2` (or `rendered_to_string/1` on `~H`) for every attr/slot variant that changes output; assert on elements (LazyHTML selectors), not on incidental class strings. Components or variants that nothing in `lib/` uses: list them under "Unused" in the report instead of testing them (candidates for deletion — do not delete).
- [ ] Dashboard: numbers shown equal `Calculator` output for a seeded estimation (exact formatted strings), empty project, multiple estimations, current-estimation marker.
- [ ] Estimation modal / tab / danger zone: create (from template, from JSON import, blank), rename, set current, duplicate, delete with confirmation, archive/trash; viewer refused.
- [ ] AI enhance: success replaces the description, provider error shows the flash, no key configured hides/disabled the action (through the `:ai_enhancer` seam already present).
- [ ] Mutation checks, gates, coverage rows. Commit: `test(web): project dashboard, estimation management, shared components`.

---

### Task 8: MCP/OAuth security list, remaining modules, and the ratchet

| Module | Before | Target |
|---|---|---|
| `Estimate.MCP.OAuth` and `Estimate.MCP.OAuth.*` **S** | 94.1% | 100% |
| `EstimateWeb.OAuthAuthorizeController`, `OAuthTokenController`, `OAuthRegistrationController`, `OAuthMetadataController`, `OAuthAuthorizeHTML` **S** | 0–89% | 100% |
| `EstimateWeb.MCP.Authz`, `.Scope`, `.Write`, `.Read`, `.Params`, `.ProjectMembers` **S** | (measure) | 100% |
| `EstimateWeb.ProjectLive.Show.Authz`, `EstimateWeb.TemplatesLive.Show.Authz` **S** | (measure) | 100% |
| `EstimateWeb.SafeEvents` **S** | 83.3% | 100% (incl. a behavioural LiveComponent test) |
| `EstimateWeb.Plugs.*` (CSP, rate limit, client IP) **S** | (measure) | 100% |
| `EstimateWeb.HealthController`, `ErrorHTML`, `ErrorJSON`, `Telemetry`, `Estimate.Application`, `Estimate.BuildInfo` | 50–80% | ≥ 90% |
| every other module still under 75% | — | ≥ 75% |

- [ ] Run `mix test --cover`; list every module below its target or below 75%; cover them.
- [ ] OAuth: each refusal in the authorize/token/registration flows asserted (bad `redirect_uri`, PKCE mismatch, reused/expired code, wrong client, scope downgrade, refresh rotation + reuse detection, revoked grant, org with MCP disabled).
- [ ] **Security-list verification:** produce a table (module → coverage %) for every **S** module of Tasks 1, 3 and 8; all must read 100.00% or have their uncovered lines listed with a reason accepted in the report.
- [ ] **Ratchet:** `mix test --cover` → total `T`. Require `T ≥ 92.0`; if not, list the largest remaining gaps and continue covering until it is, or stop and report why it cannot be. Set `threshold:` in `mix.exs` to `floor(T) - 1` if `T - floor(T) < 0.5`, else `floor(T)` (a half-point margin against runner jitter; never below 91). Verify: threshold + 2 fails, the set value passes.
- [ ] README: replace the "79% coverage threshold" mention with the new number; add one sentence naming the security modules held at 100%.
- [ ] Spec: append "5D as built" to the spec (total, threshold, security table, bugs found, unused components listed).
- [ ] Mutation checks, gates. Commit: `test: OAuth/MCP guards at 100%, remaining gaps; coverage threshold raised to <N>%`.

---

## Unresolved questions

None blocking. Calls taken (say if you disagree): two new test seams in `lib/` (Google strategy module, SMTP adapter) that default to today's behaviour; a bug found while writing tests is reported, not fixed, in this sub-batch; unused shared components are listed for deletion, not deleted.
