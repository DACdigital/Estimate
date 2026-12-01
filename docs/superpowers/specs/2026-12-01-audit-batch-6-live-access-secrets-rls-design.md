# Audit batch 6 — live access checks, stored secrets, join-request RLS, lock order

Date: 2026-12-01. Base: `main` @ `827aac3` (batch 5 merged and pushed, 2272 tests, coverage 98.18%, threshold 97).

## Why

Batch 5's final review left one Important finding and a short backlog. The finding: a user's organization role is read **once, when a LiveView mounts**, and every permission check afterwards uses that copy. A demoted or removed admin keeps full admin power in any tab they leave open (invite people, approve join requests, remove members, change the AI key and SMTP settings). Recon for this batch showed the problem is wider than `require_admin`: `require_owner`, the project-page gates (`can_edit_project`, `can_delete_project`, `can_manage_collaborators`), the estimator's `can_edit`, and every `@is_admin` flag are all mount-time copies, and a password change does not close the user's open LiveViews.

The product owner approved (2026-12-01, "yes to all your picks"): fix the role snapshot with an authoritative live check plus a best-effort push; add a way to remove a stored AI key / SMTP password; then the backlog list below.

## Goals

1. No LiveView event or live navigation is processed with an organization role or project role that differs from the database.
2. A role change, removal, or password change reaches open tabs promptly (best effort) — not only at the user's next click.
3. An admin can remove a stored AI key and a stored SMTP password.
4. `join_requests` gets a row-level-security policy; no organization-scoped table is left on the "no RLS" allowlist without need.
5. The two known lock-order inversions are removed.
6. Small leftovers: backup codes work when the TOTP secret cannot be decrypted; readiness answers 503 when the database is unreachable; SMTP connections verify the server certificate; the backup-code input gets focus; a viewer cannot open the new-estimation dialog.

## Non-goals

- Mail features (password reset by mail, e-mail confirmation, OAuth account linking) stay parked.
- `anubis_mcp` upgrade (see "Dropped from the approved list").
- Access-change audit log.
- Changing who may do what, with one exception decided by the owner: pending join requests become visible to admins only (6C). Otherwise no permission is widened or narrowed for a user whose role is current.
- Actor-checked context functions (passing the acting user into every `Organizations.*` call). The live check sits in one web-layer place instead; see Approaches.

## Anti-goals

- A check that depends on PubSub delivery for correctness.
- A per-call-site change to the ~80 `require_admin` uses (one missed site = one hole).
- Any new way for a requester to read other people's join requests.
- A noticeable slowdown of estimator cell edits.

## Constraints

- Production runs migrations as the plain database owner (not a superuser); connections then `SET ROLE estimate_app`. `Repo.without_rls/1` asserts the login role owns every RLS table. Never `FORCE ROW LEVEL SECURITY`.
- Tests run as the table owner without RLS unless a test calls `setup_rls/1,2` or the request-shape idiom (`Repo.assume_app_role()` + `Repo.put_org_id/1` + `Repo.put_user_id/1`). Anything RLS-dependent needs tests in that shape **and** a probe in `priv/ci/prod_shape_check.exs`.
- Lock order (existing rule): membership rows before project-collaborator rows, every lock query `ORDER BY id`. This batch extends it (6C).
- Project rules in `AGENTS.md` (HEEx class lists, `{}` interpolation, no inline scripts, unique DOM ids, never nest modules, no `String.to_atom/1` on input). Flash kinds only `:info` / `:error`.
- `mix precommit`, `mix lint`, `mix test --cover` (threshold 97, never lowered), `bash priv/ci/prod_shape_check.sh` green at the end. Test first for every behaviour change; a test that still passes with the fix reverted is not accepted.
- `EstimateWeb.SafeEvents` turns a malformed event into a logged no-op: tests assert the effect of an event, not the absence of a crash.

## Approaches

**Role snapshot (goal 1).**

- A. Make `require_admin` re-read the membership. Small, but leaves `require_owner`, the project gates, the estimator gate and every read path stale, and `require_admin(socket, fun)` cannot refresh the socket it was given.
- B. Pass the actor into every context function and check there. Strongest in principle; touches ~60 function heads and every caller and test, and still leaves the UI flags stale.
- **C (chosen). One lifecycle hook, attached in `OrgAuth.on_mount`, that runs before every `handle_event` and `handle_params` of every organization-scoped LiveView.** It reads the live membership (and, on project pages, the live project-collaborator role) and compares it with the copy taken at mount. Equal → continue. Different → the event is dropped and the LiveView is re-entered at its current URL, so mount runs again with fresh data (and `OrgAuth` redirects a removed member exactly as it does on a normal page load). One place, covers every gate and every flag, cannot be forgotten on a new page. Cost: one indexed query per event (two values in one query on project pages).

**Reaching open tabs (goal 2).** The hook in C only acts when the user does something. A removed member who just watches the estimator would keep receiving other people's live edits. So: contexts broadcast "access may have changed for user U" after a successful change; the same hook module listens and runs the same comparison immediately. Correctness never depends on it (C is the guarantee); without node clustering it reaches only sockets on the same node.

**Join requests (goal 4).**

- A. Policy `user_id = current_user_id() OR (org admin)`. Needs a new "user-only" database context for people who are not members yet, in three flows, inside the delicate `:rls_ctx` machinery.
- **B (chosen). Policy = "admins of the current organization only" (read and write). The three requester-side operations (create my request, find my pending request, resolve my pending requests when I accept an invite) run in `Repo.without_rls/1` with the user id fixed in the query** — the same pattern bearer-key verification already uses for `mcp_api_keys`. Organization-side functions run under `Repo.ensure_org_context/1`, so the database itself enforces both the organization and the live admin role.

  Owner's decision (2026-12-01, "make join requests admin-only"): until now every member saw the pending-requests list on Settings → Members (names, e-mails; only Approve/Reject were admin-only). From this batch the list, its tab and its count badge are shown to admins only. This is the one deliberate narrowing of a permission in this batch.

## Design

### 6A — live access

**A1. `EstimateWeb.LiveAccess`** (new module; attached from `OrgAuth.on_mount(:ensure_org_member, …)` after the membership is assigned).

- Snapshot at mount: `{membership.role, project_role}` where `project_role` is `nil` until a page registers a project.
- `LiveAccess.track_project(socket, project_id)` — called by `ProjectLive.Show` and `EstimatorLive.Index` in mount, right where they read the collaborator today; records the project id and that collaborator's role in the snapshot. Any other LiveView that reads `Portfolio.get_collaborator/2` at mount and keeps a flag from it does the same (the implementer lists them).
- Hooks (`Phoenix.LiveView.attach_hook/4`): `:handle_event`, `:handle_params`, `:handle_info` (only for its own message, everything else `{:cont, socket}`).
- Live read: one query returning the membership role and, when a project is tracked, the collaborator role (`Organizations.live_access(user_id, org_id, project_id \\ nil)` → `{org_role | nil, project_role | nil}`; `memberships` and `project_collaborators` have no RLS, so no org context is needed). The exact function name and home are the implementer's; the contract is one round trip.
- Mismatch (role changed either way, membership gone, collaborator row added/removed/changed): `{:halt, socket |> put_flash(:info, "Your access has changed — the page was reloaded.") |> push_navigate(to: current_path)}`. The current path (with query string) is kept by the `:handle_params` hook. The dropped event is **not** applied. On re-mount `OrgAuth` and each page's own mount checks decide what the user sees (a removed member gets the existing "not a member" redirect; a demoted admin on an admin-only settings page gets its existing "Not authorized" redirect).
- Promotion is a mismatch too: the page reloads and shows the new controls.
- The `:handle_params` hook also runs on the first render and right after a connected mount, when the snapshot is fresh; that call need not query again.
- LiveComponents: LiveView-level hooks do not run for events sent to a stateful component (`phx-target={@myself}`). The only one is `SearchComponent` (read-only; results are filtered by the database policy with the live role). The implementer verifies this against the installed LiveView (`deps/phoenix_live_view`) and lists every `handle_event` in a LiveComponent with what it can change; a component that mutates gets the same check explicitly.
- `roster.ex` re-assigns `current_membership` after an ownership transfer: it must refresh the snapshot too (or simply `push_navigate` to itself).
- Existing gates (`require_admin`, `require_owner`, `Show.Authz`, `EstimatorLive.Authz`) stay as they are — they are now always evaluated against a role that was verified microseconds earlier.

**A2. Viewer and the new-estimation dialog.** `/projects/:id/estimations/new` and the `open_estimation_modal` event: a user without `can_edit_project` gets the error flash "Not authorized" and lands on the estimations tab (`push_patch`), dialog closed.

**A3. Push.** Topic per user (`"user_access:" <> user_id`). Broadcast after a successful commit from: `update_membership_role`, membership removal (`delete_membership`, `leave_organization`), ownership transfer (both users), and `Portfolio` collaborator add / role change / removal (including the reassignments done while removing a member). `LiveAccess` subscribes when the socket is connected and, on the message, runs the same comparison as A1 (so a spurious message is harmless).

**A4. Password change closes open LiveViews.** `Accounts.update_password_and_delete_tokens` (and the reset path that shares it) broadcasts `"disconnect"` on the `live_socket_id` of every session token it deletes (session tokens are stored raw; `live_socket_id` is `"users_sessions:" <> Base.url_encode64(token)`), exactly as logout does for one token. The session the password is changed from is **included** (a stolen cookie shares that session's id). Consequence accepted: the tab that changed the password may land on the login page through the disconnect rather than through its own redirect, i.e. possibly with the generic "log in" message instead of "Password updated — please sign in again".

**Performance check.** Run `test/bench/estimator_grid_bench_test.exs` before and after A1 and report both numbers. Accepted cost: one extra indexed query per event.

### 6B — secrets, 2FA, health, SMTP

**B1. Remove a stored secret.** `Organizations.clear_ai_key/1` and `Organizations.clear_smtp_password/1` set ciphertext and nonce to `nil` and the key version to `1`. Settings → AI and Settings → Email each get a "Remove key" / "Remove password" control, shown only while a secret is stored, admin-only (`require_admin`), behind the existing confirm dialog component, with flash "API key removed" / "SMTP password removed". After removal the page shows the not-configured state (no "Connected" badge, no balance lookup, no "Send Test" button). The `""` branches in `encrypt_api_key/1` / `encrypt_smtp_password/1` are unreachable through `cast` (empty string becomes `nil`): prove it with a test, then delete them.

**B2. Backup code without a readable TOTP secret [B40].** In `verify_totp`: when the secret cannot be decrypted (or is missing), the submitted code is still tried as a backup code. A wrong code still counts against the attempt limit; the lock-out and messages are unchanged. A TOTP code can of course not be verified in that state. The same rule applies where account settings ask for a code to turn 2FA off (`account_settings.ex`, the gate around line 379): one shared function decides "valid TOTP code, or else valid backup code", used by both places.

**B3. Focus.** After switching to backup-code entry the backup input has focus; after switching back, the 6-digit input. Constraint from batch 5 [B38]: both forms stay rendered at all times, no container changes identity, no new JS file or hook (LiveView `JS` commands only). Cannot be seen by `LiveViewTest` → checked in a real browser by the controller.

**B4. Readiness.** `GET /readyz` answers 503 `{status: "error", checks: {database: "error"}}` when the query returns an error **or raises** (`DBConnection.ConnectionError`, checkout timeout). A small seam makes the failure testable.

**B5. SMTP certificate verification.** `Mailer.deliver_with_org_smtp/2` verifies the relay's certificate against the system trust store and its host name, for both STARTTLS (587 etc.) and implicit TLS (465). A failed verification is a delivery error with a plain message ("The mail server's certificate could not be verified") through `Mailer.describe_error/1`. The implementer first establishes what `gen_smtp` 1.3 / OTP 29 do today (read `deps/gen_smtp/src/gen_smtp_client.erl` and the Swoosh SMTP adapter; do not rely on memory), then proves the new behaviour with a real TLS handshake in a test: a local `gen_smtp_server` with a self-signed certificate is refused; the same server with a certificate from a test CA that the test injects as trusted is accepted. The trust store is injectable for that test only.
Risk accepted by the controller: an organization whose relay presents a self-signed or mismatched certificate can no longer send until it fixes the relay. There is no per-organization "skip verification" switch (non-goal).

### 6C — database

**C1. `join_requests` RLS.** New migration (generated with `mix ecto.gen.migration`): `ENABLE ROW LEVEL SECURITY` and one policy `FOR ALL` with `USING` and `WITH CHECK` both `organization_id = current_org_id() AND is_org_admin()`. Reversible.

- Settings → Members: the join-requests tab, list and count badge are rendered and loaded for admins only (`members.ex` mount ~156 and badge ~71-76, `components/member_components.ex` ~304-330); a plain member's page issues no join-request query.
- Admin side — `list_pending_join_requests/1`, `get_join_request/2`, `approve_join_request/2`, `reject_join_request/2` — run inside `Repo.ensure_org_context/1`.
- Requester side — `create_join_request/2`, the insert in `Accounts.register_user_and_request_join/2`, the `resolve_join_requests` step of invite acceptance, and a new `get_pending_join_request(user_id, org_id)` — run in `Repo.without_rls/1`, each with the user id and organization id fixed in the statement. `Ecto.Multi.insert` / `Multi.update_all` steps cannot be wrapped as they are; they become `Multi.run` steps. An unwrapped `resolve_join_requests` would update 0 rows under RLS **without an error** — its test must read the row back in the request shape.
- `JoinRequestLive.New` stops loading every pending request of the organization (with users preloaded) to find its own; it calls `get_pending_join_request/2`.
- `priv/ci/prod_shape_check.exs`: remove `join_requests` from the allowlist; add a probe in the request shape — an admin of org A sees A's pending request and can reject it; a plain member of A sees none and an `UPDATE` by them changes 0 rows; an admin of org B sees none; no context sees none; the requester-side functions still work for a non-member.
- Deploy note: pods of the previous release cannot read or write join requests once the migration has run (they have no context wrappers) → same answer as batch 5: Recreate rollout.

**C2. Lock order.** The rule becomes: **join-request rows → membership rows → project-collaborator rows; project row → its estimation rows; every multi-row lock `ORDER BY id`.**

- Invite acceptance locks the user's pending join requests for that organization (`FOR UPDATE`, `ORDER BY id`) **before** inserting the membership (today: membership first, join requests after — the inverse of `approve_join_request/2`).
- `restore_estimation/1` locks the project row first, then the estimation (today: estimation, then project — the inverse of `delete_project/1`, whose cascade goes project → estimations). The implementer audits every transaction in `Estimate.EstimationEngine.Estimations` and `Estimate.Portfolio` that holds an estimation row lock (including a plain `UPDATE`) and then locks the project row, and applies the rule to each; the list goes in the report.
- Tests: statement order through Repo query telemetry (pattern: `test/estimate/organizations/delete_membership_lock_test.exs`; the sandbox has one connection, so real contention cannot be exercised).

### Docs

README (security section: live access check, secret removal, SMTP verification, join-request RLS; deploy note), this spec's "as built" section, the lock-order comment where the rule is stated.

## Review focus

Things most likely to go wrong for a real user, each needs a test:

1. A demoted admin's already-open Members page: clicking "approve request" changes nothing in the database and the page reloads without admin controls.
2. A removed member's open page: any click leads to the "not a member" redirect, no data from the organization is rendered after it.
3. An unchanged user never sees a reload: 50 consecutive events on the estimator keep the same LiveView process.
4. A requester who is not a member can still create a join request and see "pending" on the join page **under RLS** (request shape), and registration-with-join-request still works.
5. Removing the SMTP password while invitations by mail are in use: the invite flow shows its existing "mail not configured" behaviour, no crash.

## Dropped from the approved list

- **`anubis_mcp` 1.14** — the reason it is held (1.13+ answers 404 for an unknown session; every connected client must re-initialize after a deploy) can only be cleared by a reconnect check with real claude.ai and Claude Code clients against a deployed instance. No advisory forces the upgrade. Stays a deliberate, separately verified step.

## Left to the builder

Function and file names not fixed above, the shape of the readiness seam, the exact `ssl` options (from the installed `gen_smtp` / OTP documentation), how `LiveAccess` stores its snapshot (private assign vs. process state), and the order of tasks inside each sub-batch.
