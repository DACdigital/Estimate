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

**A4. Password change closes open LiveViews.** `Accounts.update_password_and_delete_tokens` (and the reset path that shares it) broadcasts `"disconnect"` on the `live_socket_id` of every session token it deletes (session tokens are stored raw; `live_socket_id` is `"users_sessions:" <> Base.url_encode64(token)`), exactly as logout does for one token. The session the password is changed from is **included** (a stolen cookie shares that session's id). Final behaviour (as built): every other session is disconnected immediately; the acting tab leaves with a full-page redirect (not a live navigation) to the login page and keeps "Password updated — please sign in again" (the flash travels in the flash cookie, no socket needed), and its own session is disconnected right after the LiveView has exited. The first design accepted a possibly generic login message; a real-browser pass showed a live navigation loses the flash (the disconnect closes the socket the next LiveView would join over), hence the full redirect.

**Performance check.** Run `test/bench/estimator_grid_bench_test.exs` before and after A1 and report both numbers. Accepted cost: one extra indexed query per event.

### 6B — secrets, 2FA, health, SMTP

**B1. Remove a stored secret.** `Organizations.clear_ai_key/1` and `Organizations.clear_smtp_password/1` set ciphertext and nonce to `nil` and the key version to `1`. Settings → AI and Settings → Email each get a "Remove key" / "Remove password" control, shown only while a secret is stored, admin-only (`require_admin`), behind the existing confirm dialog component, with flash "API key removed" / "SMTP password removed". After removal the page shows the not-configured state (no "Connected" badge, no balance lookup, no "Send Test" button). The `""` branches in `encrypt_api_key/1` / `encrypt_smtp_password/1` are unreachable through `cast` (empty string becomes `nil`): prove it with a test, then delete them.

**B2. Backup code without a readable TOTP secret.** In `verify_totp`: when the secret cannot be decrypted (or is missing), the submitted code is still tried as a backup code. A wrong code still counts against the attempt limit; the lock-out and messages are unchanged. A TOTP code can of course not be verified in that state. The same rule applies where account settings ask for a code to turn 2FA off (`account_settings.ex`, the gate around line 379): one shared function decides "valid TOTP code, or else valid backup code", used by both places.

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

## As built

**Task 1 — live organization role.** `EstimateWeb.LiveAccess` is attached from `OrgAuth` and compares the live organization role (`Organizations.live_access/3`, one query) with the copy taken at mount before every LiveView event and live navigation; on a difference the event is dropped and the page reloads with "Your access has changed — the page was reloaded.". A removed member ends at the usual not-a-member redirect. The ownership transfer stores the acting tab's snapshot from the very membership its page flags come from. One existing test changed: a removed member clicking "leave" is now reloaded out of the page instead of seeing "Could not leave organization". 2285 tests, coverage 98.17%.

**Task 2 — project role, viewers, estimator cost.** Project and estimator pages track the collaborator role they already read for their permission flags (`LiveAccess.track_project/3`, no second query). A viewer can no longer open the new-estimation dialog, by URL or by a forged event (flash "Not authorized"). The estimator handled 50 consecutive events by an unchanged editor in the same LiveView process; the benchmark stayed within noise (24 → 26 ms per cell edit). 2296 tests, coverage 98.18%.

**Task 3 — pushing changes, password change.** Role, membership and collaborator changes are broadcast after commit (`"user_access:<user_id>"`, `{:access_changed, user_id}`) and run the same comparison in open tabs. The search box (a LiveComponent, outside the hooks) checks the live role itself and asks its LiveView to reload on a mismatch. Changing or resetting a password closes every open LiveView of the user; the acting tab leaves with a full-page redirect and is disconnected only after its LiveView has gone, so it still shows "Password updated — please sign in again" (a first version used a live navigation and lost the message in a real browser; see the final review paragraph). 2325 tests, coverage 98.17%.

**Task 4 — removing stored secrets.** An admin can remove the stored AI key and the SMTP password ("API key removed", "SMTP password removed"). The secrets are read from the database at the moment of use, the mailer refuses to connect without a password, and pages that were open at the time of removal behave as "not configured" (invite by mail shows its existing mail-error message, AI enhance shows "AI not configured"). 2343 tests, coverage 98.18%.

**Task 5 — two-factor and readiness.** A backup code works when the stored TOTP secret cannot be decrypted (and only a valid unused backup code is accepted then). `/readyz` answers 503 on an error result, a checkout timeout or a dropped connection. The switch between authenticator and backup code on the login page is client-side only, with an absolute (idempotent) command per button and focus on the right input. 2352 tests, coverage 98.19%.

**Task 6 — SMTP certificate verification.** Organization SMTP verifies the relay's certificate chain and host name against the system trust store, on STARTTLS and on implicit TLS (port 465); a rejected certificate is a delivery error ("The mail server's certificate could not be verified"). Port 465 uses implicit TLS and every other port STARTTLS; the relay is contacted by its configured host (no MX lookup). Proven with real handshakes against local servers (self-signed refused; a certificate from an injected test CA accepted). 2368 tests, coverage 98.20%.

**Task 7 — join-request RLS.** `join_requests` has row-level security with one admins-of-the-organization policy; admin-side functions run in the organization context, requester-side functions in `Repo.without_rls/1` with the user id and organization id fixed in the statement. The Members page does not show or load the tab for non-admins. `JoinRequestLive.New` asks for its own request only. `join_requests` left the exempt list of `priv/ci/prod_shape_check.exs`; the check gained probes in the request shape (29 checks pass; removing the policy, or the admin-side wrappers, makes it fail). A demoted admin's approve answers "not pending" and writes nothing. 2390 tests, coverage 98.20%.

**Task 8 — lock order, documentation.** The rule is now: join-request rows → membership rows → project-collaborator rows; project row → its estimation rows; every multi-row lock `ORDER BY id`. Invite acceptance locks the user's pending join requests (in `Repo.without_rls/1`, both ids fixed in the statement) before it inserts the membership; `restore_estimation/1` locks the project row before the estimation row. The audit of `Estimations` and `Portfolio` found no other transaction that locks or updates an estimation row and later locks the project row. A restore whose project was deleted meanwhile answers `{:error, :not_found}` (the estimation is gone with the project); the separate `:project_not_found` answer of the restore is gone. The order tests run through Repo query telemetry; the invite one runs in the request shape and checks that the lock statement actually returned the pending row. README and this section written. 2396 tests, coverage 98.22%.

**Final review and browser pass.** A whole-branch review and a pass in a real browser on a booted release build led to four fixes (W1–W4). W1: after an ownership transfer the access snapshot is taken from the very membership the page's flags are assigned from (`LiveAccess.track_membership/2`); the two-read `refresh/1` is gone. W2: the tab that changes the password leaves with a full redirect and keeps its confirmation message (see A4). W3: turning 2FA off re-reads the user (a code or backup code used elsewhere after the page was mounted is refused) and shares the login's attempt limit (5 submissions per 15 minutes, a success resets; "Too many attempts. Please try again later."). W4: no balance lookup when the freshly read AI key is gone; the 2FA-deadline test now enables enforcement through `update_security_settings/2` and fails when the branch is broken; the broadcast test header says what it checks. Browser pass results: the 2FA switch on the login page, the pushed reload of a demoted admin, the reload after a lost push (per-event check), the removed member, and the password change were exercised; only the password change failed (fixed by W2, to be re-checked in a browser).

Known limits: a removed member who only watches an open estimator keeps receiving other people's live edits if the push is lost, which happens when pods are not clustered (`DNS_CLUSTER_QUERY` unset); nothing they send is accepted (the per-event check). Open item: a throttled re-check on estimator sync messages.

### Deviations from the design

- The role check is one lifecycle hook for every organization-scoped LiveView, not a re-read inside `require_admin`: owner checks, project gates, the estimator's edit flag and every admin flag were mount-time copies too. Cost: one indexed query per LiveView event.
- Project-collaborator role staleness (estimator edit rights, project page gates) is covered by the same hook.
- Pushing changes to open tabs is included (best effort); the per-event check is the guarantee.
- Changing a password also closes the user's open LiveViews (a finding of this batch, not in the approved list). The acting tab is closed after its reply, not before it.
- Join requests are visible and writable by admins only (owner's decision), replacing the first design where members could still read the list; the Members page hides and does not query the tab for non-admins.
- The search box gets its own live check, because LiveComponent events bypass LiveView hooks.
- On admin-only pages, a demoted admin's forged "remove" event is dropped by the live check (reload and flash) instead of answering "Not authorized"; the secret stays stored either way.
- Removing a secret must revoke it everywhere: every use re-reads the secret from the database instead of the mount-time organization struct.
- The 2FA login page keeps no server-side mode; the switch is client-side only.
- Organization SMTP relays are contacted by their configured host (`no_mx_lookups`): a submission relay is addressed by host name, MX records are for inbound mail. An organization that entered a bare mail domain instead of its relay host stops sending.
- There is no per-organization switch to skip certificate verification; a relay with a self-signed or mismatched certificate cannot send until it is fixed.
- The fix for "backup codes refused when the TOTP secret cannot be decrypted" also covers "turn 2FA off" in account settings.
- Project deletion and membership inserts (invite acceptance, approval) do not broadcast; the per-event check covers both. A passive viewer of a deleted project sees a stale page until the next click, with no data newer than the deletion.
- The lock step in invite acceptance runs outside RLS (ids fixed in the statement), because the accepting user is not a member yet and under the admins-only policy a plain lock would lock nothing.

### Found along the way

- [F1] Before this batch no organization SMTP relay could complete a TLS handshake on this runtime: OTP verifies peers by default and gen_smtp hands over no trust store, so every connection failed closed. Confirmed with a real handshake against a public relay (old options failed on ports 587 and 465, new options succeed, a wrong host name is refused). Organization invitations and test e-mails by mail were failing wherever production runs on this OTP.
- [F2] On port 465 the old options (`ssl: true` together with a mandatory STARTTLS) could never work; port 465 now uses implicit TLS with STARTTLS switched off.
- [F3] gen_smtp drops the TLS error on STARTTLS; certificate rejection is therefore reported by the verification callback.
- [N1] On the customers index page, a forged `validate` event with no customer open raises (`CRM.change_customer(nil, _)`); it only affects the forger's own LiveView.
- [N2] The disable-2FA form in account settings has no attempt limit (only the login path is rate limited). Fixed in the final wave (W3).
- [N3] `Repo.without_rls/1` inside an open transaction hides the real error when its statement fails in the database (the cleanup `SET ROLE` raises on the aborted transaction). Reachable in `register_user_and_request_join/2` only if the organization is deleted between page load and submit; it crashed before as well.
- [N4] The accounts test "approve of an already-member does not reset their existing 2FA deadline" cannot fail: it enables 2FA through a changeset that does not cast the flag. Fixed in the final wave (W4).
- The first `handle_params` after mount skips the live query by design; a role change between the organization hook's read and that call is caught by the next event.
- `lv:clear-flash` (LiveView-internal event) is not covered by the event hook; harmless.
- Project-page tests send `validate` events that may not exist on that page (same class as [N1]).
- Project creation does not broadcast; the creator's own tabs are unaffected.
- The AI settings page decides to fetch the key balance from its struct and reads the key afterwards; a removal in between would send an empty bearer token (no secret is used). A nil guard is missing. Fixed in the final wave (W4).
- The `WHERE version` guard in the lazy re-encryption is only reachable in a true read-then-write race (no deterministic test).
- The Members, Email and AI pages' own "configured" display flags come from the mount-time struct (display only; every use re-reads).
- The forged-event test of the 2FA page asserts LiveView's "unhandled event" log text.
- The SMTP rejection drain runs only on the error branch, and `:smtp_cacerts` with an unexpected value raises (test-only seam). The error flash is "Email failed: " plus a lowercase description, while the certificate message is capitalised.
- A promoted member's join-request list is empty until the page reloads (the push reloads it).
- The `capture_sql` test helper is duplicated in about ten test files.
- The shared test database now carries the join-requests migration; checkouts without the new code fail their app-role join-request tests until they have it.

### Not done

- `anubis_mcp` 1.14 upgrade: held deliberately. 1.13+ answers 404 for an unknown session, so every connected client must re-initialize after a deploy; that needs a reconnect check with real claude.ai and Claude Code clients against a deployed instance.
- The follow-ups listed under "Found along the way" that the final wave did not fix: the error masking in `without_rls` inside a transaction [N3] and a throttled re-check on estimator sync messages (see "Known limits"). The disable-2FA rate limit [N2], the vacuous 2FA-deadline test [N4] and the AI balance nil guard were done in the final wave.
- Mail features stay parked.
