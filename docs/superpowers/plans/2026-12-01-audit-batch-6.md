# Audit Batch 6 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** No LiveView action runs on a stale role; stored secrets can be removed; `join_requests` gets RLS; two lock-order inversions and five small leftovers are fixed.

**Architecture:** One lifecycle-hook module (`EstimateWeb.LiveAccess`), attached in `OrgAuth.on_mount`, compares the live organization/project role with the copy taken at mount before every event and live navigation; contexts broadcast a per-user "access changed" message that triggers the same comparison. Join requests get an admins-of-the-organization-only policy, with requester-side statements run through `Repo.without_rls/1`.

**Tech Stack:** Elixir 1.20 / OTP 29, Phoenix 1.8.17, LiveView 1.1.34, Ecto 3.14, Postgres 17 (RLS), Swoosh 1.30 + gen_smtp 1.3.

**Spec:** `docs/superpowers/specs/2026-12-01-audit-batch-6-live-access-secrets-rls-design.md` — read it first; it is the authority.

## Global Constraints

- Test first: every behaviour change has a test that FAILS before the change (report the RED output) and passes after. A test that passes with the fix reverted is not accepted.
- No permission is widened or narrowed for a user whose role is current — one exception (owner's decision): pending join requests are visible to admins only (Task 7).
- Flash kinds only `:info` / `:error`. Exact strings: `"Your access has changed — the page was reloaded."` (`:info`), `"Not authorized"` (`:error`), `"API key removed"` (`:info`), `"SMTP password removed"` (`:info`), `"The mail server's certificate could not be verified"`.
- PubSub topic for access changes: `"user_access:" <> user_id`; message `{:access_changed, user_id}`.
- Lock order: join-request rows → membership rows → project-collaborator rows; project row → its estimation rows; every multi-row lock `ORDER BY id`.
- RLS-dependent behaviour is tested in the request shape (`Repo.assume_app_role()` + `Repo.put_org_id/1` + `Repo.put_user_id/1`, or `setup_rls/1,2` from `test/support/data_case.ex`) — plain tests run as table owner and prove nothing about a policy.
- Migrations only via `mix ecto.gen.migration <name>`; must run as a plain database owner (no superuser-only statements); never `FORCE ROW LEVEL SECURITY`.
- `EstimateWeb.SafeEvents` makes a malformed event a no-op: assert the EFFECT of an event (database row, flash, element), never "did not crash".
- `AGENTS.md` rules: HEEx class lists, `{}` interpolation, no inline `<script>`, unique DOM ids on new controls, never nest modules in one file, no `String.to_atom/1` on input, `start_supervised!/1`, no `Process.sleep/1` in tests.
- Library behaviour (LiveView hooks, gen_smtp/ssl options) is read from `deps/` or official docs, not from memory.
- After the last commit of each task: `mix precommit` green, `mix lint` clean, `mix test --cover` total reported (threshold 97, never lowered). Tasks 7 and 8 also run `bash priv/ci/prod_shape_check.sh`.
- One commit per task unless the task says otherwise; one git command per shell call; last line of every commit message: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`. If commit signing fails (1Password locked): do NOT bypass it — `git add -A`, `git write-tree`, report the tree id and the intended message.
- Existing tests are changed only where they pin behaviour this plan changes; list every changed assertion (old → new) in the report.

## Review Focus

1. Demoted admin, Members page already open → "approve request" click changes nothing in the database; page reloads without admin controls. (Task 1)
2. Removed member, any page already open → next click ends at the existing "not a member" redirect; nothing of the organization is rendered afterwards. (Task 1)
3. Unchanged user → 50 consecutive estimator events are handled by the same LiveView process (no reload). (Task 2)
4. Non-member can still create a join request and sees "pending" on the join page with RLS active; registration-with-join-request still works. (Task 7)
5. SMTP password removed while mail invitations are used → the invite flow shows its existing not-configured behaviour, no crash. (Task 4)

---

### Task 1: `LiveAccess` — live organization role before every event and navigation

**Files:**
- Create: `lib/estimate_web/live_access.ex`, `test/estimate_web/live_access_test.exs`
- Modify: `lib/estimate_web/org_auth.ex` (attach after `current_membership` is assigned), `lib/estimate/organizations.ex` (live read), `lib/estimate_web/live/settings_live/members/roster.ex` (snapshot after ownership transfer)

**Interfaces:**
- Produces: `Organizations.live_access(user_id, org_id, project_id \\ nil) :: {org_role :: String.t() | nil, project_role :: String.t() | nil}` — ONE query (membership LEFT JOIN project collaborator when `project_id` is given; `nil` org role when not a member). `memberships` / `project_collaborators` have no RLS: no org context needed.
- Produces: `EstimateWeb.LiveAccess.attach(socket) :: socket` (called from `OrgAuth`); `EstimateWeb.LiveAccess.track_project(socket, project_id) :: socket` (Task 2 uses it; in this task it only has to exist and refresh the snapshot); `EstimateWeb.LiveAccess.refresh(socket) :: socket` (re-reads and stores the snapshot — for `roster.ex` after `transfer_ownership`).
- Hooks attached with `Phoenix.LiveView.attach_hook/4`: `:handle_event`, `:handle_params`. (`:handle_info` comes in Task 3.)

- [ ] **Step 1: Failing tests** in `test/estimate_web/live_access_test.exs` (ConnCase, real routes, real events; helpers `register_and_log_in_org_owner/1`, `membership_fixture/3`, `log_in_user/2`):
  - "demoted admin: approve_request is dropped and the page reloads": admin B mounts `/org/:org_id/settings/members`; a pending join request exists; `Organizations.update_membership_role(b_membership, "member")`; `render_click(view, "approve_request", %{"id" => request.id})` → request still `"pending"` in the DB, no membership for the requester, `assert_redirect(view, ~p"/org/#{org}/settings/members")` (live navigation to the same path) with flash info `"Your access has changed — the page was reloaded."`; a fresh `live/2` of the page has no approve button (`refute has_element?(view, "[phx-click=approve_request]")`).
  - "removed member: next event ends at the not-a-member redirect": member mounts the customers page; `Organizations.delete_membership(membership)`; any real event of that page → `assert_redirect`; following it lands where `OrgAuth` sends non-members today (assert the same path/flash the existing non-member test asserts — find it with `grep -rn "ensure_org_member" test`).
  - "promoted member: page reloads and shows admin controls".
  - "demoted admin: live patch (handle_params) is refused the same way" — use a page with a `patch` link (customers `:new` / `:edit` live actions).
  - "unchanged user: events are handled, no redirect" — 10 events on one page, `refute_redirected`.
  - "ownership transfer: the former owner's page keeps working without a reload loop" (the acting tab changes its own role).
  - `Organizations.live_access/3`: member → `{"member", nil}`; non-member → `{nil, nil}`; with a project and a collaborator row → `{"member", "editor"}`; issues exactly one query (Repo telemetry, pattern in `test/estimate/organizations/delete_membership_lock_test.exs`).
- [ ] **Step 2:** Run them — expect FAIL (approve succeeds today).
- [ ] **Step 3:** Implement `Organizations.live_access/3` and `LiveAccess` per the spec section A1: snapshot `{org_role, project_role}` taken at attach; on mismatch `{:halt, socket |> put_flash(:info, "Your access has changed — the page was reloaded.") |> push_navigate(to: current_path)}`; the `:handle_params` hook stores the current path + query string and skips the query on the first call after mount. Verify in `deps/phoenix_live_view/lib/phoenix_live_view/lifecycle.ex` what each hook stage may return.
- [ ] **Step 4:** List every `handle_event` defined in a LiveComponent (`grep -rn "live_component" lib`) with what it can change; a mutating one gets an explicit `LiveAccess` check. Put the list in the report.
- [ ] **Step 5:** Tests green; full suite green (fix tests that relied on stale-role behaviour — list each).
- [ ] **Step 6: Commit** — `fix(auth): every LiveView event and navigation is checked against the live organization role`

### Task 2: project role tracking, viewer and the new-estimation dialog, estimator cost

**Files:**
- Modify: `lib/estimate_web/live/project_live/show.ex` (mount ~176-190, `apply_action(:new_estimation)` ~289), `lib/estimate_web/live/project_live/show/estimation_modal.ex` (`open_estimation_modal` ~43), `lib/estimate_web/live/estimator_live/index.ex` (mount ~179-190)
- Test: `test/estimate_web/live_access_project_test.exs` (new), `test/estimate_web/live/project_live/show_test.exs`

**Interfaces:**
- Consumes: `LiveAccess.track_project/2`, `Organizations.live_access/3` (Task 1).

- [ ] **Step 1: Failing tests:**
  - "editor demoted to viewer: estimator edit is dropped": editor mounts the estimator; `Portfolio` changes their collaborator role to `"viewer"`; a real cell-edit event → the stored value is unchanged, redirect to the same estimator path with the reload flash.
  - "collaborator removed from the project: next event on the project page ends at the page's existing no-access redirect".
  - "collaborator added as owner while the page is open: reload shows the delete control".
  - Review Focus 3: 50 consecutive estimator events by an unchanged editor — `view.pid` alive and identical, `refute_redirected`.
  - Viewer opens `/org/:org/projects/:id/estimations/new` → patched to the estimations tab, flash error `"Not authorized"`, `refute has_element?(view, "#new-estimation-modal")` (use the modal's real id); viewer's forged `open_estimation_modal` event → same flash, modal absent. Editor: modal opens (existing test stays).
- [ ] **Step 2:** Run — expect FAIL.
- [ ] **Step 3:** Call `LiveAccess.track_project(socket, project.id)` in both mounts next to the existing `Portfolio.get_collaborator/2` read; gate `apply_action(:new_estimation)` and `open_estimation_modal` on `can_edit_project`.
- [ ] **Step 4: Cost.** Run `mix test test/bench/estimator_grid_bench_test.exs --include bench` on the base commit of this task and after; put both outputs in the report. Count queries for one cell-edit event before/after with Repo telemetry and assert in a test that the check adds exactly one query.
- [ ] **Step 5:** Tests green, full suite green.
- [ ] **Step 6: Commit** — `fix(auth): project and estimator pages check the live project role; viewers cannot open the new-estimation dialog`

### Task 3: push "access changed" to open tabs; password change closes LiveViews

**Files:**
- Modify: `lib/estimate_web/live_access.ex`, `lib/estimate/organizations.ex` (`update_membership_role`, membership removal, `leave_organization`, ownership transfer), `lib/estimate/portfolio.ex` (collaborator add / role change / removal, owner reassignment during member removal), `lib/estimate/accounts.ex` (`update_password_and_delete_tokens` ~322-336 and the reset path sharing it)
- Test: `test/estimate/access_broadcast_test.exs` (new), `test/estimate_web/live_access_test.exs`, `test/estimate/accounts_identity_test.exs` or the file that already covers password change

**Interfaces:**
- Produces: `Estimate.AccessEvents.topic(user_id) :: String.t()` (`"user_access:" <> user_id`), `Estimate.AccessEvents.broadcast(user_id) :: :ok` (message `{:access_changed, user_id}` on `Estimate.PubSub`), `Estimate.AccessEvents.subscribe(user_id) :: :ok`. New file `lib/estimate/access_events.ex`.
- `LiveAccess.attach/1` subscribes when `connected?(socket)` and adds a `:handle_info` hook: on `{:access_changed, _}` run the Task 1 comparison (`{:halt, …}` with redirect on mismatch, `{:halt, socket}` when equal); every other message `{:cont, socket}`.

- [ ] **Step 1: Failing tests:**
  - Context: after each of — role change, `delete_membership/2`, `leave_organization/2`, `transfer_ownership/3` (BOTH users), `Portfolio` add / update / remove collaborator, member removal with project reassignments (every user whose collaborator row changed) — the subscribed test process receives `{:access_changed, ^user_id}`; a failed operation (e.g. `{:error, :target_is_owner}`) broadcasts nothing (`refute_receive`).
  - LiveView: removed member's open estimator tab redirects WITHOUT any client event (`Organizations.delete_membership/2`, then `assert_redirect(view, …)`); an `{:access_changed, id}` for an unchanged user does not redirect; an unrelated `handle_info` message still reaches the LiveView (estimator PubSub edit from another user still updates the grid — use the existing sync test pattern).
  - Password: `EstimateWeb.Endpoint.subscribe("users_sessions:" <> Base.url_encode64(token))` for two session tokens of the user; `Accounts.update_password_and_delete_tokens/…` (real function and arity) → `assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}` for each; another user's session receives nothing; same for the reset path.
- [ ] **Step 2:** Run — expect FAIL.
- [ ] **Step 3:** Implement. Broadcasts happen only after the transaction committed successfully.
- [ ] **Step 4:** Tests green, full suite green.
- [ ] **Step 5: Commit** — `fix(auth): role, membership and collaborator changes reach open tabs; a password change closes the user's LiveViews`

### Task 4: remove a stored AI key / SMTP password

**Files:**
- Modify: `lib/estimate/organizations.ex`, `lib/estimate/accounts/organization.ex` (`encrypt_api_key/1` ~131-150, `encrypt_smtp_password/1` ~110-129), `lib/estimate_web/live/settings_live/ai.ex`, `lib/estimate_web/live/settings_live/email.ex`
- Test: `test/estimate/organizations_settings_test.exs`, `test/estimate_web/live/settings_live/ai_test.exs`, `test/estimate_web/live/settings_live/email_test.exs`, `test/estimate_web/live/settings_live/members_panels_test.exs`

**Interfaces:**
- Produces: `Organizations.clear_ai_key(%Organization{}) :: {:ok, %Organization{}} | {:error, Ecto.Changeset.t()}` — sets `encrypted_openrouter_api_key: nil, openrouter_api_key_nonce: nil, openrouter_key_version: 1`; `Organizations.clear_smtp_password(%Organization{})` — same for `encrypted_smtp_password`, `smtp_password_nonce`, `smtp_key_version`.
- Events: `"confirm_remove_ai_key"` / `"remove_ai_key"` on the AI page, `"confirm_remove_smtp_password"` / `"remove_smtp_password"` on the Email page — all four behind `require_admin`. DOM ids: `#remove-ai-key`, `#remove-smtp-password` (buttons, rendered only while a secret is stored), confirm dialog via the existing `confirm_modal` component.

- [ ] **Step 1: Failing tests:**
  - Context: after `clear_ai_key/1` — `get_decrypted_api_key/1 == nil`, the three columns as above, model and system prompt untouched; same for SMTP (host/port/username/from untouched, `smtp_configured?/1 == false`).
  - Prove the `""` branch is unreachable: `update_ai_settings(org, %{"openrouter_api_key" => ""})` keeps the stored key (already true); then delete the branch — the same test still passes and coverage of the function stays 100%.
  - AI page (admin): `#remove-ai-key` present only when a key is stored; confirm → flash info `"API key removed"`, DB cleared, button gone, no "Connected" badge, no balance lookup (`Req.Test` stub must NOT be called — an unstubbed call fails loudly).
  - Email page (admin): same with `"SMTP password removed"`; "Send Test" button gone.
  - Non-admin member: forged `"remove_ai_key"` / `"remove_smtp_password"` → flash `"Not authorized"`, secret still stored.
  - Review Focus 5: after removing the SMTP password, sending an invitation by e-mail from the Members page shows what it shows today for an organization without SMTP (assert the same element/flash the existing "not configured" test asserts).
- [ ] **Step 2:** Run — expect FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Tests green, full suite green.
- [ ] **Step 5: Commit** — `feat(settings): an admin can remove the stored AI key and SMTP password`

### Task 5: backup codes without a readable TOTP secret; focus; readiness 503

**Files:**
- Modify: `lib/estimate/accounts/totp.ex`, `lib/estimate_web/controllers/user_session_controller.ex` (`verify_totp` ~54-84), `lib/estimate_web/live/user_live/account_settings.ex` (2FA-off gate ~379), `lib/estimate_web/live/user_live/totp_verification.ex`, `lib/estimate_web/controllers/health_controller.ex`
- Test: `test/estimate/accounts/totp_test.exs`, `test/estimate_web/controllers/user_session_controller_test.exs`, `test/estimate_web/live/user_live/account_settings_test.exs`, `test/estimate_web/live/user_live/totp_verification_test.exs`, `test/estimate_web/controllers/health_controller_test.exs`

**Interfaces:**
- Produces: `Totp.verify_code_or_backup(%User{}, code) :: {:ok, %User{}} | :error` (2-arity: decrypts internally; secret unreadable or missing → backup code only). The 3-arity version is removed if nothing else calls it.
- Readiness seam: `Application.get_env(:estimate, :readiness_check)` — a 0-arity function returning `:ok | :error`; default runs `SELECT 1` with the existing 2 s timeout and maps `{:error, _}` and any raised exception to `:error`.

- [ ] **Step 1: Failing tests:**
  - User with 2FA whose stored secret is corrupted (overwrite `encrypted_totp_secret` with random bytes): POST `/users/two-factor/verify` with a valid backup code → logged in, that code consumed (second use fails); with a wrong code → `"Invalid verification code"` and the attempt counter still locks out after the existing limit (5).
  - Same user in account settings: turning 2FA off with a valid backup code succeeds (today: refused).
  - Healthy secret: TOTP code and backup code both still work (existing tests unchanged).
  - `/readyz`: seam returning `:error` → 503 `%{"status" => "error", "checks" => %{"database" => "error"}}`; default check with a function that raises `DBConnection.ConnectionError` → `:error` (unit test of the default mapper); normal → 200 as today.
  - Focus (structure only — the behaviour is checked in a browser by the controller): the toggle control carries a `JS` command that focuses `#totp_form_backup input[name=code]` when switching to backup entry and `#totp_form input[name=code]` when switching back; both forms and both submit buttons still exist in every mode; exactly one panel hidden per mode (keep the existing [B38] tests green).
- [ ] **Step 2:** Run — expect FAIL.
- [ ] **Step 3:** Implement. Focus: LiveView `JS` commands only, no new JS file or hook, no container whose DOM id changes. If focusing reliably needs the mode switch itself to happen client-side, keep the server `use_backup` assign in step so the rendered `hidden` classes always match.
- [ ] **Step 4:** Tests green, full suite green.
- [ ] **Step 5: Commit** — `fix(auth): backup codes work when the TOTP secret cannot be read; readiness answers 503 on database failure; 2FA input focus`

### Task 6: SMTP certificate verification

**Files:**
- Modify: `lib/estimate/mailer.ex`
- Test: `test/estimate/mailer_tls_test.exs` (new), `test/estimate/mailer_delivery_test.exs`, `test/estimate/mailer_test.exs`

**Interfaces:**
- Produces: `Mailer.deliver_with_org_smtp/2` unchanged in arity/return; option list now carries certificate verification for STARTTLS and for implicit TLS (port 465). Trust store: `Application.get_env(:estimate, :smtp_cacerts)` when set (tests), otherwise the system store (`:public_key.cacerts_get/0`).
- `Mailer.describe_error/1` maps a certificate failure to `"The mail server's certificate could not be verified"`.

- [ ] **Step 1: Establish today's behaviour.** Read `deps/gen_smtp/src/gen_smtp_client.erl` (how `tls_options` and `sockopts` reach `ssl:connect/…`, what the defaults are) and `deps/swoosh/lib/swoosh/adapters/smtp.ex`; write the findings (does 1.3 verify by default? which option keys apply to STARTTLS vs. implicit TLS?) at the top of the report.
- [ ] **Step 2: Failing tests** in `mailer_tls_test.exs` (`async: false`; real adapter — set `:smtp_adapter` to `Swoosh.Adapters.SMTP` for these tests and restore on exit): start a local `gen_smtp_server` on a free port with a certificate generated in the test (`:public_key.pkix_test_data/1` or equivalent):
  - self-signed / unknown-CA certificate → `{:error, reason}` and `Mailer.describe_error(reason) == "The mail server's certificate could not be verified"` (RED today: delivery proceeds past the handshake);
  - certificate issued by the test CA for `localhost`, CA injected through `:smtp_cacerts` → the TLS handshake succeeds (delivery reaches the SMTP dialogue);
  - valid CA but wrong host name on the certificate → refused, same message.
  Cover both STARTTLS and implicit TLS if the local server supports both; say which were exercised.
  In `mailer_delivery_test.exs` (stub adapter): the config passed to the adapter contains the verification options for port 587 and for port 465.
- [ ] **Step 3:** Run — expect FAIL.
- [ ] **Step 4:** Implement (`verify: :verify_peer`, trust store, server name indication, host-name check — exact keys per Step 1).
- [ ] **Step 5:** Tests green, full suite green; no test opens a connection outside `127.0.0.1`.
- [ ] **Step 6: Commit** — `fix(mail): SMTP connections verify the server certificate and host name`

### Task 7: row-level security for `join_requests`

**Files:**
- Create: migration via `mix ecto.gen.migration join_requests_rls`
- Modify: `lib/estimate_web/live/settings_live/members.ex` (mount ~156, badge ~71-76), `lib/estimate_web/live/settings_live/components/member_components.ex` (~304-330), `lib/estimate/organizations.ex` (join-request functions ~759-873, `invite_acceptance_multi/2` ~646-697), `lib/estimate/accounts.ex` (`register_user_and_request_join/2` ~96-107), `lib/estimate_web/live/join_request_live/new.ex` (~113), `priv/ci/prod_shape_check.exs` (allowlist ~177-193 + new probe), `priv/ci/prod_shape_check.sh` (comment listing the exempt tables)
- Test: `test/estimate/join_requests_rls_test.exs` (new), `test/estimate_web/live/join_request_live/new_test.exs`, `test/estimate_web/live/settings_live/members_panels_test.exs`

**Interfaces:**
- Migration `up`: `ALTER TABLE join_requests ENABLE ROW LEVEL SECURITY`; one policy `join_requests_admin` `FOR ALL USING (organization_id = current_org_id() AND is_org_admin()) WITH CHECK (organization_id = current_org_id() AND is_org_admin())`. `down`: drop the policy, `DISABLE ROW LEVEL SECURITY`.
- Produces: `Organizations.get_pending_join_request(user_id, org_id) :: %JoinRequest{} | nil` (`Repo.without_rls/1`, both ids in the `WHERE`).
- Settings → Members: join-requests tab, list and count badge rendered and loaded only when `@is_admin`; a plain member's mount issues no `join_requests` query.
- Admin side inside `Repo.ensure_org_context/1`: `list_pending_join_requests/1`, `get_join_request/2`, `approve_join_request/2`, `reject_join_request/2`.
- Requester side inside `Repo.without_rls/1`: `create_join_request/2`, the join-request insert of `register_user_and_request_join/2`, the `:resolve_join_requests` step (becomes `Multi.run`), `get_pending_join_request/2`.

- [ ] **Step 1: Failing tests** in `join_requests_rls_test.exs` (request shape for every assertion about visibility):
  - admin of A (`setup_rls(a.id, admin.id)`): `list_pending_join_requests(a.id)` returns the request; `reject_join_request/2` succeeds.
  - plain member of A: `list_pending_join_requests(a.id) == []`; raw `Repo.all(JoinRequest) == []`; a raw `Repo.update_all(from(j in JoinRequest, where: j.id == ^id), set: [status: "approved"])` returns `{0, _}`; a raw insert raises (`Postgrex.Error`, `:insufficient_privilege`).
  - Members page: admin sees the join-requests tab, list and badge (existing tests stay); plain member — tab, list and badge absent (`refute has_element?` on their real ids/selectors), and the mount issues no `join_requests` statement (Repo telemetry). Existing tests that assert a plain member sees the list are replaced — list each old → new.
  - admin of B: raw `Repo.all(JoinRequest)` is `[]`; `get_join_request(id, b.id) == nil`.
  - no context (`Repo.assume_app_role()` only): raw `Repo.all(JoinRequest) == []`.
  - non-member (app role, no org context): `create_join_request(user.id, a.id)` → `{:ok, _}`; `get_pending_join_request(user.id, a.id)` returns it; a second user's `get_pending_join_request` → `nil`.
  - `Accounts.register_user_and_request_join/2` in the app role → user and pending request exist (read back with `Repo.without_rls/1`).
  - invite acceptance by a user with a pending request, in the app role → the request row is `"approved"` afterwards (read back with `Repo.without_rls/1`) — this is the silent-0-rows case.
  - `approve_join_request/2` by a demoted admin (role changed to `"member"` after the struct was read) in the request shape → not approved (`{:error, :not_pending}` or the function's error for a row it cannot lock — report which), no membership created.
  - `JoinRequestLive.New`: a signed-in non-member with a pending request sees the pending state; the page issues no query selecting other users' join requests (Repo telemetry: no `join_requests` statement without the user id parameter).
- [ ] **Step 2:** Run — expect FAIL (no policy yet: member update succeeds, B sees rows).
- [ ] **Step 3:** Migration + context changes. Run `mix ecto.migrate` and `MIX_ENV=test mix ecto.migrate`.
- [ ] **Step 4:** `prod_shape_check.exs`: remove the `join_requests` allowlist entry; add the probe from the spec (admin A sees + can reject; member A sees none, update changes 0 rows; admin B sees none; no context sees none; requester-side create works). Run `bash priv/ci/prod_shape_check.sh` → passes; sabotage run (drop the policy or disable RLS on the table in the scratch DB) → exits non-zero; restore. Both outputs in the report.
- [ ] **Step 5:** Tests green, full suite green.
- [ ] **Step 6: Commit** — `fix(security): join requests are visible to organization admins only, enforced by row-level security`

### Task 8: lock order; documentation

**Files:**
- Modify: `lib/estimate/organizations.ex` (`invite_acceptance_multi/2`), `lib/estimate/estimation_engine/estimations.ex` (`restore_estimation/1` ~188-209 and every transaction found by the audit below), `README.md`, the spec (append "As built")
- Test: `test/estimate/organizations/accept_invite_lock_test.exs` (new), `test/estimate/estimation_engine/restore_lock_test.exs` (new)

**Interfaces:**
- Consumes: Task 7's `Multi.run` shape of `:resolve_join_requests`.

- [ ] **Step 1: Audit.** List every transaction in `lib/estimate/estimation_engine/estimations.ex` and `lib/estimate/portfolio.ex` that takes a lock on (or updates) an estimation row and later locks the project row, and every transaction that writes a membership and later touches join-request rows. Table in the report: function, current order, new order.
- [ ] **Step 2: Failing tests** (Repo query telemetry, pattern `test/estimate/organizations/delete_membership_lock_test.exs` and `approve_join_request_lock_test.exs`):
  - accept invite with a pending join request: inside the transaction the `"join_requests" … FOR UPDATE` statement (with `ORDER BY`) comes BEFORE `INSERT INTO "memberships"`; outcome unchanged (membership created, request approved, invite claimed).
  - `restore_estimation/1`: `"projects" … FOR UPDATE` comes BEFORE the `"estimations" … FOR UPDATE`; outcomes unchanged (restored, auto-current rule as today; project deleted meanwhile → `{:error, :not_found}` or the existing error — report which).
  - one test per further function found in Step 1.
- [ ] **Step 3:** Run — expect FAIL.
- [ ] **Step 4:** Implement; update the lock-order comments (`organizations.ex` ~362, ~483; `estimations.ex` ~300) to state the full rule from Global Constraints.
- [ ] **Step 5: Docs.** README security/operations sections: live access check, removing stored secrets, SMTP certificate verification, join-request RLS (and that `join_requests` left the exempt list), deploy note "Recreate rollout: pods of the previous release cannot use join requests after this migration". Spec: append "## As built" (what each task delivered, deviations, anything found and not fixed).
- [ ] **Step 6:** `mix precommit`, `mix lint`, `mix test --cover`, `bash priv/ci/prod_shape_check.sh` — all green; totals in the report.
- [ ] **Step 7: Commit** — two commits: `fix: one lock order — join requests before memberships, project before its estimations` and `docs: batch 6 as built`
