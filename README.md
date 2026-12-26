<div align="center">

# EstiMate

**Collaborative software-project estimation, the multiplayer way.**

Spreadsheet-grade estimation grids · MoSCoW scoping · role-based pricing · AI-assisted breakdowns —
with tenant isolation enforced by PostgreSQL itself.

![Elixir](https://img.shields.io/badge/Elixir-1.15%2B-4B275F?logo=elixir&logoColor=white)
![Phoenix](https://img.shields.io/badge/Phoenix-1.8-FD4F00?logo=phoenixframework&logoColor=white)
![LiveView](https://img.shields.io/badge/LiveView-1.1-FD4F00)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-17%20%2B%20RLS-4169E1?logo=postgresql&logoColor=white)
![Tailwind](https://img.shields.io/badge/Tailwind_CSS-v4-38BDF8?logo=tailwindcss&logoColor=white)
![Tests](https://img.shields.io/badge/tests-288%20passing-2EA44F)

[Quickstart](#-quickstart) · [Architecture](#-architecture) · [Multi-tenancy & RLS](#-multi-tenancy-rls-all-the-way-down) · [Estimation math](#-the-estimation-math) · [JSON import](#-json-import-and-the-agent-prompt) · [Deployment](#-deployment) · [Engineering practice](#-testing-and-engineering-practice)

</div>

---

Every agency has lived this meeting: a spreadsheet named `estimate_FINAL_v7_client_edits.xlsx`, three people editing stale copies, a PM asking *"does this include QA?"*, and nobody able to say what the all-in day rate actually is.

**EstiMate** replaces that spreadsheet with a real-time, multi-user estimation workspace. Break work into epics and tasks, price them per role with explicit PM/QA/risk buffers, tag every line with a MoSCoW priority, and watch totals recalculate live for everyone in the room — no refresh button, no merge conflicts, no `_v7`.

It is also, quietly, a reference implementation of things Phoenix people argue about:

- **Row-Level Security as the tenancy backstop** — the app connects to Postgres as a non-superuser role, and `WHERE org_id = ?` mistakes are caught by the database, not code review.
- **Real-time collaboration** with plain `Phoenix.PubSub` — no JS framework, one small `app.js`.
- **God-LiveView decomposition done with characterization tests** — the whole refactor journal ships in [`docs/superpowers/`](docs/superpowers/), including the five real bugs the tests flushed out.

## ✨ Feature tour

| | |
|---|---|
| 🧮 **Estimation grid** | Spreadsheet-like table: epics → tasks as rows, one column per role. Click any cell to edit (`Enter` saves, `Esc` cancels, blur autosaves), drag-and-drop reordering of epics, tasks, and roles, per-epic subtotals and a sticky grand-total footer. The grid card always fits the window and scrolls inside it. |
| 📝 **Task notes** | Each task's note runs as one quiet line under it, across the whole grid. Click anywhere in a row to read its note in full; pin a note to keep it open (one small client-side hook, no server round trip). The **Off · Lens · All open** switch picks how notes show. Mode, selection and pins live in your browser tab only — not remembered on reload, not shared with others. Edit a note in the task dialog (click the task name). |
| 🏠 **Dashboard** | One **Recent work** list with hours, base cost and the current version; **Updated** orders by the last time someone worked inside an estimation (hours, tasks, epics, roles — recorded at most once a minute), **New** by creation. Admins also get a **Needs attention** list; **New estimation** offers the projects you can edit. |
| 👥 **Multiplayer by default** | Every change — a cell edit, a renamed epic, a reordered role — broadcasts over PubSub and appears instantly for everyone viewing that estimation. |
| 🎯 **MoSCoW scoping** | Every task is `must` / `should` / `could` / `wont`. Filter the grid by priority (persisted per-estimation in `localStorage`) to answer *"what does the MVP cost?"* in one click. |
| 💰 **Honest pricing** | Per-role hourly rates plus independent **PM / QA / risk-buffer percentages**. Toggle between base rates and *all-in* rates; the cost breakdown panel shows exactly where every euro of overhead goes. |
| 🌍 **Multi-currency** | Per-organization currency table with symbol placement and live FX rates from [Frankfurter](https://frankfurter.dev). Switch the main currency and every rate is recomputed. |
| 🤖 **AI assist** | Bring your own [OpenRouter](https://openrouter.ai) key: one-click description enhancement in task/epic modals, plus a searchable live model picker. Keys are AES-256-GCM encrypted at rest. |
| 📥 **JSON import + agent prompt** | Import whole estimation structures from JSON — or click **"Copy agent prompt"**, paste it into your favorite LLM together with meeting notes, and import the JSON it produces. Workshop transcript → priced estimation in minutes. |
| 📋 **Templates** | Save any estimation as a reusable template, or build templates from JSON. New estimations start from blank, a copy, a template, or an import. |
| 🗑️ **Trash, not regret** | Estimations soft-delete into a per-org trash with restore and permanent-delete. Restoring auto-reinstates "current" status when a project has none. |
| 🏢 **True multi-tenancy** | Organizations with `owner` / `admin` / `member` roles, project-level `owner` / `editor` / `viewer` collaborators, invite links, 8-character invite codes (ambiguity-free alphabet), and join-request approval flows. |
| 🔐 **Security that means it** | Argon2 passwords, Google OAuth, TOTP 2FA with QR setup and hashed backup codes, **org-enforced 2FA with grace-period deadlines**, encrypted SMTP credentials, and PostgreSQL RLS underneath it all. |
| 🔎 **Cross-entity search** | Press `/` anywhere: customers, projects, and estimations ranked by `tsvector` weights with trigram-similarity typo tolerance. |
| 🎨 **Two hand-tuned themes** | Phoenix-inspired light and Elixir-inspired dark (oklch, daisyUI), with a system/light/dark toggle applied pre-paint — no flash of wrong theme. |

## 🚀 Quickstart

Prerequisites: **Elixir 1.15+** (the Docker image builds on 1.20 / OTP 29), **Node.js** (only for `npm install` — the bundler itself is esbuild), **Docker** for Postgres.

```bash
git clone git@gitlab.dac.digital:dacdigital/tools/estimate.git && cd estimate

docker compose up -d            # PostgreSQL 17 on 127.0.0.1:5499 (loopback only)
npm install --prefix assets     # sortablejs — the one npm dependency
mix setup                       # deps, DB create + 64 migrations, assets
mix phx.server
```

Open [localhost:4000](http://localhost:4000), register, and you're in. Running without Docker, exact versions and troubleshooting: [`docs/local-setup.md`](docs/local-setup.md). Sign-up emails land in the dev mailbox at [localhost:4000/dev/mailbox](http://localhost:4000/dev/mailbox); LiveDashboard lives at [localhost:4000/dev/dashboard](http://localhost:4000/dev/dashboard).

Google sign-in is optional — drop credentials in a git-ignored `.env` (loaded by [Dotenvy](https://hexdocs.pm/dotenvy) in dev/test only):

```bash
GOOGLE_CLIENT_ID=...
GOOGLE_CLIENT_SECRET=...
```

### Your first estimation, in five minutes

1. **Register** — create your organization (or join one with an invite code). New orgs come pre-seeded with 4 currencies (USD/EUR/GBP/PLN) and 8 role templates — BA, UX, Mobile, Backend, Frontend, DevOps, AI, Architect — each with rates and default overhead buffers.
2. **Add a customer** (`Customers → New`) — a short unique key, country, default currency.
3. **Create a project** for that customer — it inherits the currency and copies your org's role templates into project roles.
4. **New estimation** — start blank, from a template, or paste JSON. The grid opens with your roles as columns.
5. **Estimate** — click cells, add epics/tasks, tag MoSCoW priorities, watch the cost breakdown update live. Open the same URL in a second browser to see the multiplayer part.
6. **Invite the team** — `Settings → Members` issues email invites or shareable codes; project collaborators get `owner`/`editor`/`viewer` rights per project.

## 🏗 Architecture

Boring on purpose: one Phoenix app, one Postgres, no queue, no cache server, no SPA. The supervision tree is nine children (`Telemetry`, `Repo`, `DNSCluster`, `PubSub`, a `Task.Supervisor` for async search indexing, `RateLimit`, the MCP OAuth `Janitor`, `Endpoint`, `MCPServer`). Maintainer map: [`docs/architecture.md`](docs/architecture.md).

```mermaid
flowchart LR
    B["Browser<br/>(LiveView socket)"] <-->|WebSocket| LV["Phoenix LiveView<br/>thin routers + handler modules"]
    LV --> CTX["Domain contexts<br/>Accounts · Portfolio · EstimationEngine<br/>CRM · Templates · Search · Organizations"]
    CTX <--> PS(("Phoenix.PubSub<br/>estimation:{id}"))
    PS <--> LV
    CTX --> REPO["Estimate.Repo<br/>SET ROLE estimate_app<br/>set_config(app.current_org_id)"]
    REPO --> PG[("PostgreSQL 17<br/>Row-Level Security")]
    CTX -.-> OR["OpenRouter<br/>(AI enhance)"]
    CTX -.-> FX["Frankfurter<br/>(FX rates)"]
    CTX -.-> SMTP["Per-org SMTP<br/>(invites, encrypted creds)"]
```

**The web layer is deliberately thin.** After a documented decomposition campaign (see [engineering practice](#-testing-and-engineering-practice)), big LiveViews are *event routers*: each `handle_event` clause is a one-line delegation to a per-feature handler module (`ProjectLive.Show.{Details, Collaborators, Estimations, …}`) wired up with a shared `use EstimateWeb, :live_handlers` macro. Authorization gates live in dedicated modules (`Show.Authz`, `AuthHelpers.require_admin/2`) instead of being sprinkled through event handlers.

**The domain layer owns the rules.** Contexts expose intent-revealing functions (`set_current_estimation/1`, `soft_delete_estimation/1`, `register_user_and_accept_invite/2`) and side effects like PubSub broadcasts and search reindexing happen *inside* the context, so every caller gets them for free.

### Domain map

| Context | Responsibility |
|---|---|
| `Accounts` | Users, organizations, memberships, invites, join requests, session tokens, TOTP 2FA, org defaults seeding |
| `Portfolio` | Projects, per-project collaborator roles, project roles (rates/overheads) synced to estimations |
| `EstimationEngine` | Estimations, epics, tasks, per-role estimates, pure-`Decimal` calculator, deep-copy, soft delete, JSON import |
| `CRM` | Customers with cascade-aware deletion impact reporting |
| `Templates` | Reusable estimation blueprints (from scratch, JSON, or an existing estimation) |
| `Search` | Cross-entity `tsvector` + trigram index, maintained by DB trigger, reindexed async |
| `Organizations` | Org settings: currencies + FX, AI (OpenRouter), SMTP, 2FA enforcement |
| `ExchangeRates` | Behaviour with a pluggable provider (default: Frankfurter over `Req`) |
| `Encryption` | AES-256-GCM at-rest encryption for org secrets, versioned key ring (v1 derived from `SECRET_KEY_BASE`, v2 `ENCRYPTION_KEY`) |

## 🗃 Data model

Everything is UUID-keyed (`Estimate.Schema`), timestamps are `:utc_datetime`, and every tenant-owned row carries or derives an `organization_id` — kept in sync on `projects` and `estimations` by database triggers, because RLS needs it fast.

```mermaid
erDiagram
    ORGANIZATION ||--o{ MEMBERSHIP : "owner/admin/member"
    USER ||--o{ MEMBERSHIP : ""
    ORGANIZATION ||--o{ INVITE : "email or 8-char code"
    ORGANIZATION ||--o{ CURRENCY : "USD/EUR/GBP/PLN + FX"
    ORGANIZATION ||--o{ ROLE_TEMPLATE : "8 defaults"
    ORGANIZATION ||--o{ CUSTOMER : ""
    CUSTOMER ||--o{ PROJECT : "cascade delete"
    PROJECT ||--o{ PROJECT_COLLABORATOR : "owner/editor/viewer"
    USER ||--o{ PROJECT_COLLABORATOR : ""
    PROJECT ||--o{ PROJECT_ROLE : "copied from templates"
    PROJECT ||--o{ ESTIMATION : "one is_current, soft-deletable"
    ESTIMATION ||--o{ ESTIMATION_ROLE : "rate + PM/QA/risk %"
    ESTIMATION ||--o{ EPIC : "position-ordered"
    EPIC ||--o{ TASK : "MoSCoW priority"
    TASK ||--o{ TASK_ESTIMATE : "hours (decimal)"
    ESTIMATION_ROLE ||--o{ TASK_ESTIMATE : ""
```

Details worth knowing:

- **One "current" estimation per project**, enforced by a partial unique index (`WHERE is_current AND deleted_at IS NULL`) — not by hope.
- **`TaskEstimate` is unique per `(task, role)`** and stores a single decimal `hours`; rates and overheads live on the role, so repricing never touches estimates.
- **Role knowledge exists at three levels** — org `RoleTemplate` → project `ProjectRole` → `EstimationRole` — so an org-wide rate change never silently rewrites a sent quote, while `ProjectRole` edits *do* sync forward to linked estimation roles in one `Ecto.Multi`.
- **Soft delete** is a `deleted_at` column plus a real trash UI, with restore and hard delete.

## 🛡 Multi-tenancy: RLS all the way down

Most SaaS codebases enforce tenancy by remembering to add `where: organization_id == ^org_id` to every query. EstiMate does that too — and then assumes somebody will eventually forget, so **PostgreSQL enforces it independently**.

```mermaid
sequenceDiagram
    participant LV as LiveView mount
    participant OA as OrgAuth hook
    participant R as Estimate.Repo
    participant PG as PostgreSQL

    LV->>OA: on_mount :ensure_org_member
    OA->>OA: verify membership (or redirect)
    OA->>R: put_org_id / put_user_id (process dict)
    LV->>R: context fn → Repo.ensure_org_context
    R->>PG: SET ROLE estimate_app
    R->>PG: SELECT set_config('app.current_org_id', …)
    R->>PG: query
    PG-->>R: rows the policies allow — nothing else
```

The moving parts:

- **A dedicated non-superuser DB role.** Every pooled connection runs `SET ROLE estimate_app` in `after_connect` ([`repo.ex`](lib/estimate/repo.ex)). Superusers bypass RLS; `estimate_app` (`NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE`, only ever reached via `SET ROLE`) cannot.
- **Session-scoped tenancy context.** `Repo.ensure_org_context/1` checks out a connection, pins `app.current_org_id` / `app.current_user_id` via `set_config`, and runs the operation on that connection.
- **Policies that walk the ownership chain.** Direct org tables use simple equality; child tables (`task_estimates` → `tasks` → `epics` → `estimations`) prove lineage with `EXISTS`. And it's not just org-level — projects get **row-level authorization**:

  ```sql
  CREATE POLICY project_access ON projects FOR ALL
    USING (
      organization_id = current_org_id()
      AND (
        is_org_admin()
        OR EXISTS (SELECT 1 FROM project_collaborators pc
                   WHERE pc.project_id = id AND pc.user_id = current_user_id())
      )
    )
    WITH CHECK (organization_id = current_org_id());
  ```

  A plain member who isn't a collaborator doesn't get a `403` — the row simply *does not exist* for them.
- **Join requests are admin-only.** `join_requests` has one policy (`organization_id = current_org_id() AND is_org_admin()`, read and write), so a plain member cannot read or change a request, and the Members page neither shows nor loads the tab for them. The requester is not a member yet, so the requester-side functions (`create_join_request/2`, `get_pending_join_request/2`, the request created at registration, the pending request resolved by invite acceptance) run in `Repo.without_rls/1` with the user id and organization id fixed in the statement. `join_requests` is no longer on the RLS-exempt list in `priv/ci/prod_shape_check.exs`; only `memberships` and `invites` are.
- **Collaborator writes need a manager.** `project_collaborators` is readable by every connection (`USING (true)`: the `projects`/`estimations` policies and `LiveAccess` read it, and a filtering read policy here is what once caused infinite policy recursion), but `INSERT`/`UPDATE`/`DELETE` require `can_manage_project_collaborators(project_id)`: the project is in the current organization and the current user is an org owner/admin or an owner of that project. Two narrow extras: the creator of a brand-new project (no collaborators yet) may add themselves as owner, but only in the transaction that inserted the project (`projects.created_xact`, stamped by a trigger and impossible to rewrite, must equal `pg_current_xact_id()`; a project left without collaborators later can only get an owner from an org owner/admin), and anyone may delete their own row (leaving the organization). The check is a `SECURITY DEFINER` function owned by the table owner, so it reads past RLS and cannot recurse. The context functions (`Portfolio.add_collaborator/3`, `update_collaborator_role/2`, `remove_collaborator/1`) call the same function **inside** their transaction, after locking the acting user's membership (`FOR SHARE`) and the project's owner rows: an owner demoted or an admin downgraded after their page loaded gets `:unauthorized` instead of one last change.
- **Documented escape hatches.** `memberships` and `invites` deliberately skip RLS (auth flows are inherently cross-org: "list my organizations", "accept this invite token"), and `Repo.without_rls/1` exists for system-level operations (search reindexing, activity timestamps, MCP/OAuth token bookkeeping) that must see across every org. It does `RESET ROLE` back to the `DATABASE_URL` login role — which owns every table, and Postgres exempts table owners from RLS — and **asserts** that this bypass actually holds (the role has the owner's privileges on every RLS-enabled table and none of them `FORCE ROW LEVEL SECURITY`), raising if the database is mis-provisioned. No superuser and no extra role required. Every exception is a conscious, greppable decision.
- **Defense in depth, not instead of depth.** App-level scoping remains everywhere; `Repo.prepare_query/3` can inject org filters as a second belt. RLS is the backstop that turns "we missed a filter" from a data breach into a blank page.
- **Migrations stay privileged.** DDL runs as the login user — the Repo drops its `after_connect` hook during `ecto.*` tasks and when `SKIP_RLS_ROLE=true` (which is how the release entrypoint migrates).

## 🧮 The estimation math

All money math is [`Decimal`](https://hexdocs.pm/decimal) — floats never touch a price. The calculator ([`calculator.ex`](lib/estimate/estimation_engine/calculator.ex)) is a pure module, unit-tested in isolation:

```
task cost            = Σ over roles ( hours × role.hourly_rate )
role all-in rate     = hourly_rate × (1 + (pm% + qa% + risk%) / 100)
epic total (all-in)  = Σ per-role base cost × (1 + that role's overheads)
weighted avg overhead = total overhead / total base cost × 100
```

Each role carries **three independent buffers** — PM coordination, QA, and risk — instead of one fudge factor. The cost-breakdown panel shows base cost and each buffer as separate lines, so the client conversation changes from *"why is this 30% more?"* to *"here is what QA costs on this project."* A toggle switches every displayed rate between base and all-in.

## 📡 Real-time collaboration

No CRDTs, no operational transforms — estimation grids are coarse-grained enough that a well-shaped broadcast does the job:

- Every estimation has a PubSub topic (`"estimation:" <> id`); the grid LiveView subscribes on connect.
- Context modules broadcast **14 domain events** (`:estimate_updated`, `:epic_created`, `:tasks_reordered`, `:role_deleted`, …) *after* successful writes — from the context, so any future caller (an API, a job) broadcasts for free.
- The editor's own cell and rate edits apply **optimistically in memory** — no round-trip re-render; peers patch the affected rows in memory for estimate/task/epic updates, creates, deletes and reorders, and reload only on role and estimation changes.
- Logout broadcasts a disconnect to the user's `live_socket_id`, so a stolen tab dies with the session.

### Performance notes

- **Estimator grid is a LiveView stream, diffed per row.** Rows (`epic-<id>`, `task-<id>`, `epic-<id>-subtotal`) are built by `EstimatorLive.Rows` with their totals precomputed; footer/breakdown numbers live in one `EstimatorLive.Totals` struct, computed in one pass over the grid. A cell edit re-inserts two rows. Creates, deletes, reorders, priority changes and the priority filter go through `Grid.patch/4`: it compares the rows before and after and sends only deletes, inserts at their index, in-place updates and moves (rows outside the longest run that kept its order). Only role, currency, all-in-rate and estimation changes re-send the whole grid. `EstimatorLive.Sync` is the event→update matrix; `EstimatorLive.Structure` holds the in-memory edits. Scale bench (`estimator_grid_scale_bench_test.exs`, 1,000 tasks × 8 roles): remote cell edit 2,916 → 320 kred (49 → 5 ms server); task create/delete 3.8 MB → 7 KB / 1 KB per change and ~11,000 → ~440 kred (~300 → ~8 ms); priority filter off+on 6.6 MB → 0.97 MB (the rows it shows again).
- **Writers don't hear their own broadcasts.** `EstimationEngine.broadcast/2` uses `broadcast_from`; the originating LiveView applies its change locally.
- **RLS context is 3 statements per call**, and nested `Repo.with_org_context/2` calls in the same context are free.
- Bench harnesses (excluded from `mix test`): `mix test --include bench test/bench/<name>_bench_test.exs`.

## 📥 JSON import and the agent prompt

Estimation *structure* is portable JSON — deliberately hours-free, because scope comes from workshops but pricing is yours:

```json
{
  "estimation": "Mobile Banking MVP",
  "description": "Scoped during the March discovery workshop",
  "currency": "EUR",
  "epics": [
    {
      "name": "Onboarding & KYC",
      "description": "Account creation flow with identity verification",
      "tasks": [
        { "name": "Phone + email registration", "priority": "must" },
        { "name": "Document scanning integration", "priority": "must" },
        { "name": "Biometric login", "priority": "should" }
      ]
    },
    {
      "name": "Payments",
      "tasks": [
        { "name": "SEPA transfers", "priority": "must" },
        { "name": "Scheduled payments", "priority": "could" }
      ]
    }
  ]
}
```

Rules, enforced by [`json_import.ex`](lib/estimate/estimation_engine/json_import.ex): `epics` is a non-empty array; every epic and task needs a `name` (≤ 255 chars); `priority` is optional and defaults to `"must"`; documents are capped at 1 MB. Roles and hours are attached in-app after import.

**The killer workflow** is the built-in *agent prompt*: the import panel's **"Copy agent prompt"** button produces a complete LLM instruction — schema, MoSCoW mapping rules, formatting constraints. Paste it into Claude/ChatGPT/Gemini along with raw meeting notes or a transcript, paste the JSON back (or upload the file), and the panel live-validates: *"4 epics, 23 tasks will be imported."* The same importer feeds both new estimations and reusable templates.

Exports go the other way richer: the grid's **Copy JSON** emits roles, per-task effort maps, hours and cost totals per epic and grand totals — a machine-readable quote for downstream tooling.

## 🤖 AI assist

- **Bring your own key** — each organization configures its own [OpenRouter](https://openrouter.ai) API key (AES-256-GCM encrypted at rest, masked in the UI, balance/usage shown via `assign_async`).
- **Any model** — a search-as-you-type picker over OpenRouter's live catalog (ETS-cached for an hour); defaults to `openai/gpt-4o-mini`. Custom system prompt per org.
- **Enhance in place** — task and epic modals grow a ✨ button when AI is configured. The call runs under LiveView's `start_async`/`handle_async` (the UI never blocks — a spinner does), and the result is written back into the textarea through a `push_event`, form-change semantics intact.

## 🔐 Security posture

| Layer | What's implemented |
|---|---|
| Passwords | Argon2 (`argon2_elixir` 4.x) with a dummy-verify on unknown emails to equalize timing; 8–72 byte length rule |
| 2FA | TOTP (`nimble_totp`) with QR enrollment (`eqrcode`), 10 single-use backup codes stored SHA-256-hashed (a backup code still works when the stored TOTP secret cannot be decrypted), **max 5 verify attempts per login**, and **org-wide enforcement** with per-member grace deadlines that lock non-compliant members out of the org until they enroll |
| OAuth | Google via `Assent` (verified-email required); OAuth users get password-less accounts and can set a password later; TOTP still applies |
| Sessions | 60-day DB-backed tokens, session renewal + CSRF token reset on login, signed 60-day remember-me cookie (`SameSite=Lax`), LiveView socket kill on logout |
| Live access | `EstimateWeb.LiveAccess` compares the user's live organization role (and, on project and estimator pages, the project role) with the copy taken at mount before every LiveView event and every live navigation (one indexed query). On a difference the event is dropped and the page reloads with "Your access has changed — the page was reloaded."; a removed member ends at the usual not-a-member redirect. Role, membership and collaborator changes are also pushed to the user's open tabs (`"user_access:<user_id>"`, best effort). Changing or resetting a password closes the user's open LiveViews; the tab that changed the password is closed after its reply. |
| Secrets at rest | Org OpenRouter keys, SMTP passwords, and TOTP secrets encrypted with AES-256-GCM (12-byte nonce, 16-byte tag), versioned key ring (v1 PBKDF2-derived from `SECRET_KEY_BASE`, v2 `ENCRYPTION_KEY`); readers lazily re-encrypt to the newest key. An admin can remove the stored AI key and the SMTP password (Settings → AI / Email); every use reads the secret from the database at that moment, so a removal also stops pages that were already open, and the mailer refuses to connect without a password |
| Tenancy | PostgreSQL RLS under a non-superuser role — see [above](#-multi-tenancy-rls-all-the-way-down) |
| Web | `force_ssl` + HSTS behind `x-forwarded-proto` (health endpoints exempt), CSRF protection, secure browser headers, open-redirect guard on every `return_to` |
| Input hygiene | No `String.to_atom/1` on user input anywhere — client-supplied enums go through explicit whitelist maps; invite codes use an ambiguity-free alphabet; invites expire after 7 days |

> [!NOTE]
> The at-rest encryption key ring is versioned (see `Estimate.Encryption`). Without `ENCRYPTION_KEY` set, `SECRET_KEY_BASE` is still the only key (v1) — rotating it invalidates every stored org secret. Set `ENCRYPTION_KEY` to add a v2 key independent of `SECRET_KEY_BASE`; existing v1 secrets are re-encrypted to v2 lazily on read, or eagerly via `mix estimate.rotate_encryption`.

## ⚙️ Configuration

Runtime config follows the standard Phoenix split: compile-time in `config/*.exs`, everything environment-specific in [`config/runtime.exs`](config/runtime.exs). In dev/test, a git-ignored `.env` is loaded via Dotenvy; in prod only real environment variables count.

| Variable | Scope | Required | Notes |
|---|---|---|---|
| `DATABASE_URL` | prod | **yes** (raises) | `ecto://USER:PASS@HOST/DB` |
| `SECRET_KEY_BASE` | prod | **yes** (raises) | `mix phx.gen.secret` — also derives the v1 at-rest encryption key (see note above) |
| `PHX_HOST` | prod | **yes** (raises) | Public hostname for URL generation |
| `PHX_SERVER` | all | release | Presence starts the HTTP listener (`bin/server` sets it) |
| `PORT` | all | no | Default `4000` |
| `POOL_SIZE` | prod | no | Default `20` |
| `ECTO_IPV6` | prod | no | `true` → IPv6 DB socket |
| `DNS_CLUSTER_QUERY` | prod | no | Headless-service DNS for Erlang clustering. Needed with more than one pod, and **not sufficient alone** — see "Before adding a second replica" |
| `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` | all | no | Enables Google sign-in when both set |
| `DATABASE_ROLE_PASSWORD` | migrations | no | Password set on `estimate_app` at `CREATE ROLE` time (first migration only). `estimate_app` is only ever reached via `SET ROLE` on a connection already authenticated as the `DATABASE_URL` role, so nothing connects with it; optionally have a DBA run `ALTER ROLE estimate_app NOLOGIN` (needs `CREATEROLE` + `ADMIN OPTION` on PG16+, so it is not done by a migration). `bin/migrate` runs as the `DATABASE_URL` role — the **database owner**, no superuser needed — never as `estimate_app`; that's what `SKIP_RLS_ROLE=true` in `migrate_and_server` ensures. |
| `SKIP_RLS_ROLE` | ops | no | Skips `SET ROLE` on connect — used by the release migration wrapper |
| `TRUSTED_PROXY_HOPS` | prod | no | Default `1`. `x-forwarded-for` hops trusted by `EstimateWeb.ClientIP`; set `0` when not behind a proxy |
| `RATE_LIMIT_LOGIN_EMAIL` / `RATE_LIMIT_LOGIN_IP` / `RATE_LIMIT_TOTP_ATTEMPT` / `RATE_LIMIT_OAUTH_IP` | prod | no | Overrides for `Estimate.RateLimit` bucket limits; defaults `10` / `60` / `5` / `20` |
| `OAUTH_JANITOR_INTERVAL_MS` | prod | no | Sweep interval (ms) for `Estimate.MCP.OAuth.Janitor` (expired codes, dead tokens, and orphan dynamically-registered clients older than 24h); default `3600000` (1 hour) |
| `CSP_REPORT_ONLY` | prod | no | `true` → Content-Security-Policy is sent as `Content-Security-Policy-Report-Only` instead of enforced; default enforced |
| `ENCRYPTION_KEY` | prod | no | Base64 of 32 random bytes (`openssl rand -base64 32`); when set, new secrets use it and old ones are re-encrypted on read or via `mix estimate.rotate_encryption`. Once set, `ENCRYPTION_KEY` must never be removed or replaced without first rotating: rows encrypted with it become permanently undecryptable; keep the old `SECRET_KEY_BASE` until `Rotation.run/0` reports nothing left on v1. |

A dynamically-registered OAuth client row is removed once nothing references it (no code, no token) and it is older than 24h — in practice ~37 days after its last refresh (30-day refresh TTL + 7-day token grace) or 7 days after revocation. A connector that persists its `client_id` and returns later must re-run dynamic client registration.

Per-organization settings (SMTP relay, AI key/model/prompt, currencies, 2FA policy) live in the database, not the environment — this is a multi-tenant app; tenants configure themselves.

### MCP access: API keys, OAuth scopes and connected apps

The MCP server (`/mcp`) is reachable two ways, with different access levels:

- **API keys** (per-user, per-org, created under Settings → MCP) — full access to every enabled tool, read and write.
- **OAuth connectors** (e.g. claude.ai) — a client requests `mcp:read` and/or `mcp:write` at connect time; the consent screen shows exactly what's being granted, and if the client didn't ask for write, an opt-in checkbox on that screen can add it anyway. Either way, write tools also require the org's own MCP write toggle (Settings → MCP) — a connector holding `mcp:write` still can't write in an org that has writes disabled.

Project access can be managed over MCP as well: `list_organization_members` and `list_project_members` (read), and `add_project_member` / `update_project_member` / `remove_project_member` (write; org admins and project owners only). People are addressed by email and must already be members of the organization — MCP cannot invite anyone — and a project always keeps at least one owner.

Users see and revoke their connected apps under **Account → Connected apps**. A grant expires 90 days after consent regardless of use, and changing your password immediately revokes every one of your connectors' tokens.

## 🚢 Deployment

### Docker Compose (self-host demo)

Fastest way to your own EstiMate — Postgres + app in one command:

```bash
cd deploy/docker
cp .env.example .env
echo "SECRET_KEY_BASE=$(make -s secret)" >> .env
echo "POSTGRES_PASSWORD=$(openssl rand -hex 24)" >> .env

docker compose up -d
```

Open `http://localhost:4000`, register the first account, done. Full self-host guide with upgrades, backups and reverse-proxy snippets: [`deploy/docker/README.md`](deploy/docker/README.md).

### Docker

The [`Dockerfile`](Dockerfile) is a cache-friendly multi-stage build (Elixir 1.20.4 / OTP 29.1.1 → Debian bookworm-slim) that installs Node 22 solely for `npm ci --prefix assets`, compiles assets, and cuts an OTP release via `mix phx.gen.release`. The runtime image:

- runs as **`USER nobody`**,
- ships a **`HEALTHCHECK`** against `/healthz`,
- boots through `bin/migrate_and_server` — **migrations run automatically** (with `SKIP_RLS_ROLE=true`), then the server starts.

```bash
docker build -t estimate .
docker run -p 4000:4000 \
  -e DATABASE_URL=ecto://postgres:postgres@db/estimate_prod \
  -e SECRET_KEY_BASE=$(mix phx.gen.secret) \
  -e PHX_HOST=estimate.example.com \
  estimate
```

Manual migration control, if you'd rather not auto-migrate:

```bash
docker run --rm -e SKIP_RLS_ROLE=true -e DATABASE_URL=... -e SECRET_KEY_BASE=... -e PHX_HOST=... \
  estimate /app/bin/migrate
```

`mix lint` runs `credo --strict`, `sobelow`, `deps.audit` and `hex.audit`. The Docker Hub image `dacinfomotion/estimate` and the Helm chart published by GitHub Actions are published only after that run's CI job (lint, tests with the 97% coverage threshold, prod-shape database check) passed. The OAuth/MCP layer, authentication, encryption, authorization and search modules were at 100% line coverage when the gate was introduced (only the global 97% threshold is enforced; `Estimate.Search` is at 98%, and any uncovered line is a macro-injected module line or a defensive clause with a stated reason). The GitLab pipeline that builds and deploys production does not run these gates; it relies on receiving only commits that already passed them (see "GitHub → GitLab sync" below).

- If an advisory against a dependency is disclosed, `mix lint` (and therefore CI and image publishing) turns red on every branch until the dependency is upgraded. A temporary, reviewed exception is `mix deps.audit --ignore-advisory-ids <ID>` in the `lint` alias in `mix.exs`, with a comment stating the reason and the date.
- A failed test job blocks image publishing; "Re-run failed jobs" in GitHub re-runs the test job and then the publish job.

### GitHub → GitLab sync

GitHub `main` is the only merge gate: branch protection requires a pull request and the `test` check. GitLab `master` builds the production image and holds the manual deploy trigger, but runs no tests. The rule that connects them:

- GitLab `master` only ever receives commits that are **already on GitHub `main` with green CI** on that exact commit.
- Always **fast-forward**: the history on both sides is identical. Never commit to GitLab `master` directly, never force-push it.
- Sync with the script, which checks all of the above and pushes nothing if any check fails:

```bash
scripts/sync-gitlab.sh --dry-run   # show what would be synced
scripts/sync-gitlab.sh             # push the tip of GitHub main to GitLab master
scripts/sync-gitlab.sh <sha>       # or an older commit of main
```

It finds both remotes by URL (override with `GITHUB_REMOTE` / `GITLAB_REMOTE`) and reads check runs from the public GitHub API (`GITHUB_TOKEN` optional, for the rate limit). If it reports that the histories diverged, someone committed to GitLab directly: find out what and bring it in through a GitHub PR, do not force-push. Deploy (the manual `trigger_job` on GitLab) only after the sync.

### Rebuilding the search index

The index is a rebuildable cache. A release has no Mix, so on a running node use `bin/estimate rpc "Estimate.Search.reindex_all()"` (all organizations; `Estimate.Search.reindex_all(org_id)` for one). `mix search.reindex` is the dev/CI entry point and calls the same function. Run it once after deploying the `search_index_project_access` migration.

### Rotating the at-rest encryption key

1. Generate a new key: `openssl rand -base64 32`.
2. Set it as `ENCRYPTION_KEY` and deploy — the key ring now has v2, and every new/lazily-read secret uses it, but existing rows stay on v1 until rotated.
3. Eagerly re-encrypt everything still on v1: `bin/estimate eval 'Estimate.Encryption.Rotation.run() |> IO.inspect()'` (the `mix estimate.rotate_encryption` task is the dev/CI entry point only — it isn't available in a release).
4. Confirm the result shows zero `users_failed` / `organizations_failed`; if either is non-zero, the run still rotated everything it could and logged the reason for each failure (`rotate: could not re-encrypt ...`) — fix and re-run before proceeding.
5. Only once rotation reports nothing left on v1 is it safe to retire the old `SECRET_KEY_BASE`. Removing or replacing `ENCRYPTION_KEY` (or the old `SECRET_KEY_BASE`) before that permanently bricks whatever is still encrypted with it.

### Kubernetes

The app is built to scale out (stateless nodes, DB-backed sessions, WebSockets pinned per-connection, no sticky sessions needed), but **today it is deployed and verified as ONE replica** (production: one pod, confirmed 2026-12-01). Several things only work across pods once the pods form an Erlang cluster, and setting `DNS_CLUSTER_QUERY` alone does not form one. **Read [Before adding a second replica](#before-adding-a-second-replica) before raising `replicas` / `replicaCount` or adding an autoscaler.**

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: estimate
spec:
  replicas: 1   # more than one: see "Before adding a second replica" below
  selector: { matchLabels: { app: estimate } }
  template:
    metadata: { labels: { app: estimate } }
    spec:
      containers:
        - name: estimate
          image: registry.example.com/estimate:latest   # entrypoint auto-migrates
          ports: [{ containerPort: 4000 }]
          envFrom: [{ secretRef: { name: estimate-env } }]
          livenessProbe:
            httpGet: { path: /healthz, port: 4000 }
            initialDelaySeconds: 10
          readinessProbe:
            httpGet: { path: /readyz, port: 4000 }   # includes a DB round-trip
            periodSeconds: 10
```

Operational notes:

- **Clustering** — required as soon as there is more than one pod; see [Before adding a second replica](#before-adding-a-second-replica).
- **Pool sizing** — `POOL_SIZE ≈ total desired DB connections ÷ replicas`.
- **TLS** — `force_ssl` expects an `x-forwarded-proto`-setting ingress; `/health*` paths are exempt so plain-HTTP probes work.
- **Database TLS** — not enabled yet on the Repo (tracked in `runtime.exs`); terminate inside a trusted network or enable `ssl:` when your Postgres has certs.
- **`TRUSTED_PROXY_HOPS`** (default `1`) — how many `x-forwarded-for` hops `EstimateWeb.ClientIP` trusts for rate-limiting; set `0` if the app is ever exposed directly, without a reverse proxy in front of it.
- **Organization SMTP** — the relay's certificate and host name are verified against the system trust store (`:public_key.cacerts_get/0`); a relay that fails verification is a delivery error ("The mail server's certificate could not be verified"), and there is no per-organization switch to skip it. Port 465 uses implicit TLS, every other port uses STARTTLS (required). The relay is contacted by the configured host name itself — no MX lookup. Before this release organization SMTP could not complete a TLS handshake on this runtime (OTP's `verify_peer` default with no trust store handed over: every connection failed closed); this was reproduced with a real handshake against a public relay. A relay with a self-signed or mismatched certificate cannot send until it is fixed.
- **Lock order** — transactions that lock several rows take them in one order: join-request rows → membership rows → project-collaborator rows; project row → its estimation rows; every multi-row lock `ORDER BY id`. Invite acceptance locks the user's pending join requests before it inserts the membership (as `approve_join_request/2` does), and `restore_estimation/1` locks the project before the estimation (as `delete_project/1`'s cascade goes). Tests pin the statement order through Repo query telemetry.
- **Deploy: Recreate rollout for the join-requests migration** — after `JoinRequestsRls` has run, pods of the previous release can neither read nor write join requests (they do not run requester-side statements outside RLS). Stop the old pods before the new ones start (Kubernetes `strategy: Recreate`, or scale to zero): with a rolling rollout, users on the old pods would get errors on join-request pages until they are replaced. Pre-deploy check: `SELECT tableowner FROM pg_tables WHERE tablename = 'join_requests'` must be the application's login role (the owner of the other tables). After the migration `join_requests` is an RLS table, and `Repo.without_rls/1` asserts that the login role owns every RLS table.
- **Migrations run as the database owner, not a superuser** — the `DATABASE_URL` role must own the database (and therefore every table it creates). `Repo.without_rls/1` relies on that ownership to bypass RLS and asserts it at runtime, so pointing `DATABASE_URL` at a role that does *not* own the tables makes every `without_rls` call raise. Pre-deploy check: `psql "$DATABASE_URL" -tAc "select bool_and(pg_has_role(current_user, relowner, 'USAGE')) from pg_class where relrowsecurity"` must print `t`. Never `FORCE ROW LEVEL SECURITY` on app tables. If a migration fails, `migrate_and_server` exits non-zero (`set -e`) and the pod crash-loops instead of serving a half-migrated schema.
- **Integrity migration locks** — `TightenIntegrityConstraints` takes short `ACCESS EXCLUSIVE` locks per table while adding `NOT NULL`/FK constraints. Fine at current scale; at a much larger table size, split it into `ADD CONSTRAINT ... NOT VALID` followed by a separate `VALIDATE CONSTRAINT` to avoid a long-held lock during validation.
- **Rate limiting is per-node, in-memory ETS state** (`Estimate.RateLimit`): with more than one replica each pod enforces its own limits independently, and all counters reset on every deploy. The TOTP replay guard is DB-backed (`users.totp_last_used_at` + `NimbleTOTP` `:since`), so it is consistent across replicas and survives deploys; the in-memory rate limits remain per-node.
- **CSP is enforced**; flip `CSP_REPORT_ONLY=true` and restart if a page breaks; add hosts to the policy in `EstimateWeb.Plugs.ContentSecurityPolicy`.

### Before adding a second replica

The application currently runs as **one pod**. With one pod everything below works by itself. With two or more, the pods must form an Erlang cluster first — otherwise the features in the table silently stop working across pods. Nothing fails loudly: there is no error, things just do not arrive.

**What depends on the cluster** (all of it travels over `Phoenix.PubSub`, which only reaches other pods inside a cluster):

| Feature | Without a cluster, with several pods |
|---|---|
| Estimator live co-editing | Two people on different pods do not see each other's edits until they reload |
| "Access changed" push (role, membership or project-role change reloads the user's open tabs) | The tab on another pod is not reloaded. Every click and navigation is still checked against the database, so nobody can *act* on an old role — but a removed member who only *watches* an open estimator keeps seeing edits made through their pod until they click |
| Closing a user's open tabs on log-out and on password change | Tabs connected to another pod stay open until their next request (the session token is deleted, so they cannot reconnect or act) |

**What a cluster needs** — all four, `DNS_CLUSTER_QUERY` alone does nothing useful:

1. A **headless Service** (`clusterIP: None`) selecting the app pods, and `DNS_CLUSTER_QUERY` set to its DNS name (e.g. `estimate-headless.<namespace>.svc.cluster.local`).
2. **Long node names with the pod IP.** `dns_cluster` connects to `<basename>@<pod-ip>`; a release started with the defaults is named `estimate@<hostname>` with short names and will never be found. Set on the container:

   ```yaml
   - name: POD_IP
     valueFrom: { fieldRef: { fieldPath: status.podIP } }
   - name: RELEASE_DISTRIBUTION
     value: "name"
   - name: RELEASE_NODE
     value: "estimate@$(POD_IP)"
   ```

   (There is no `rel/env.sh.eex` in this repository; the release scripts read these variables from the environment.)
3. **The same cookie on every pod.** The cookie is generated when the image is built, so pods of the same image share it, but pods of two different images (during a rollout) do not. To make it stable, set `RELEASE_COOKIE` from a Secret.
4. **Network**: pods must reach each other on EPMD (4369) and the distribution port range; check NetworkPolicies.

Verify after the change — every pod must list the others:

```bash
kubectl exec deploy/estimate -- bin/estimate rpc "IO.inspect(Node.list())"
```

An empty list (`[]`) with more than one pod means the cluster did not form. When `DNS_CLUSTER_QUERY` is set but the node was not started with long names, `dns_cluster` logs a warning at boot that names the two `RELEASE_*` variables.

**Other things that change with more than one pod**

- **Rate limits are per pod** (`Estimate.RateLimit`, in-memory): login, 2FA attempts (shared by the login step and "turn 2FA off"), OAuth. With N pods an attacker gets up to N times the configured attempts. Lower the limits or move the limiter to a shared backend before scaling.
- **MCP sessions live in the pod that created them** (in-memory registry of `anubis_mcp`). With `anubis_mcp` 1.9.x a request that lands on another pod gets a fresh session; from 1.13 on it answers 404 instead — one more reason the upgrade is a deliberate step.
- **Database connections**: `POOL_SIZE` × pods must stay below the database's connection limit.
- **Deploys**: every pod runs migrations at start (serialised by Ecto's migration lock). Releases whose migration changes row-level security (see the deploy notes above) need the old pods stopped first — `strategy: Recreate` or scale to zero — with any number of replicas.
- **Periodic jobs** (`Estimate.MCP.OAuth.Janitor`) run on every pod.
- The OpenRouter model-list cache is per pod (harmless, public data).

If you add a feature that keeps state in memory (ETS, a GenServer, `:persistent_term`) or relies on `Phoenix.PubSub` or `Endpoint.broadcast`, add it to this section.

### Health endpoints

| Path | Purpose | Behavior |
|---|---|---|
| `GET /healthz`, `GET /health` | Liveness | Always `200 {"status":"ok"}` — no dependencies |
| `GET /readyz` | Readiness | `SELECT 1` with a 2 s timeout; `200` with `checks.database` or **`503`** when the DB is unreachable (an error result, a checkout timeout and a dropped connection all answer 503) |

## 🧪 Testing and engineering practice

```bash
mix test --cover  # 2,488 tests, ~60s, fails below 97% line coverage (98.24% on 2026-12-07)
mix precommit     # compile --warnings-as-errors + unused-dep check + format + full suite
```

`mix test` does not run JavaScript. The grid's cell editing, drag & drop, the priority filter, JSON import, clipboard and keyboard search are covered by a small Playwright suite in [`e2e/`](e2e/), which drives Chromium against the production build with row-level security in force ([how to run it](docs/local-setup.md#4-tests-and-checks-same-as-ci)).

This codebase went through a documented **web-layer quality overhaul**, and the entire paper trail ships in [`docs/superpowers/`](docs/superpowers/) — [`specs/`](docs/superpowers/specs/) hold the design decisions, [`plans/`](docs/superpowers/plans/) the step-by-step executable plans. Read them in filename (date) order and you get the whole story arc: charter → test safety net → cluster-by-cluster refactor.

The method, in one paragraph: **characterize first, then decompose.** Before touching any "god LiveView", a characterization suite pins its *current* behavior — every event, every authorization path, exact flash messages, exact redirects. Assertions must pass on first run; a red characterization test means you found a latent bug, and the rule is *stop and report, never bend the assertion*. Only then is the module decomposed — thin event-router LiveView, per-feature handler modules, dedicated authz module — with the suite standing guard.

It works. The test base grew from 6 domain test files to 26 files / 288 tests, `ProjectLive.Show` shrank from **1,568 lines and 40 event handlers** to a 428-line router plus 6 handler modules and 4 markup components — and characterization flushed out **five real bugs**, each fixed at the right layer:

1. **Non-atomic registration** — a failed invite/join left an orphaned user row; now a single `Ecto.Multi` across all three onboarding paths.
2. **Orphaned projects on member removal** — incomplete ownership-reassignment maps silently passed validation; fixed in the context so *no* caller can orphan.
3. **Atom-exhaustion vector** — `String.to_existing_atom` on client input replaced by an explicit whitelist map.
4. **Cross-org ID crash** — a foreign estimation ID raised `Ecto.NoResultsError` instead of failing gracefully; now a tenant-safe fetch helper.
5. **Admin/owner asymmetry** — org admins couldn't remove owner-role collaborators; the fix also activated a previously unreachable last-owner guard.

House rules that keep it this way: `mix precommit` before every push, one PR per feature cluster, verify-before-delete for dead code, no schema/migration changes during refactors, and [`AGENTS.md`](AGENTS.md) — the project's standing instructions for AI pair-programmers (this codebase is developed human-with-agent, and the guardrails are versioned).

## 📁 Project structure

```
lib/
├── estimate/                      # Domain layer (contexts)
│   ├── accounts/                  #   users, orgs, memberships, invites, TOTP
│   ├── ai/                        #   OpenRouter client (ETS-cached model list)
│   ├── crm/                       #   customers
│   ├── estimation_engine/         #   estimations, epics, tasks, calculator,
│   │                              #   copy, JSON import, soft delete
│   ├── exchange_rates/            #   Frankfurter provider (behaviour)
│   ├── portfolio/                 #   projects, collaborators, project roles
│   ├── search/                    #   tsvector + trigram search index
│   ├── templates/                 #   reusable estimation templates
│   ├── encryption.ex              #   AES-256-GCM for org secrets
│   ├── repo.ex                    #   RLS-aware Repo (SET ROLE, org context)
│   └── schema.ex                  #   UUID PK / utc_datetime base schema
├── estimate_web/
│   ├── components/                # core components, layouts, themes
│   ├── controllers/               # sessions, Google OAuth, health
│   └── live/                      # LiveViews: thin routers + handler modules
│       ├── estimator_live/        #   the estimation grid + cost breakdown
│       ├── project_live/          #   projects, tabs, collaborators
│       └── settings_live/         #   members, currencies, AI, email, trash
docs/superpowers/                  # design specs + executable refactor plans
docs/architecture.md, local-setup.md # maintainer map + local setup
priv/repo/migrations/              # 64 migrations: RLS policies, triggers,
                                   # tsvector, check constraints
test/                              # 2,488 tests incl. characterization suites
```

## 🧭 Design notes & trade-offs

Choices a reviewer would ask about, answered up front:

- **Broadcast-reload over CRDTs.** Concurrent cell edits last-write-win; structural changes reload the grid. For estimation workshops (a handful of concurrent editors) this is the right complexity budget.
- **Per-row grid updates, not CRDTs or a client-side model.** The estimator grid is a LiveView stream; every change sends only the rows it touches (see "Performance notes"). `@estimation` stays in server memory as the source of truth; a change the in-memory patch cannot apply (an unknown id, a reorder whose ids differ) falls back to reloading from the database.
- **AI responses are not streamed** — single request/response in a supervised Task. Descriptions are short; a spinner beats streaming plumbing.
- **FX rates refresh on demand**, stamped with `rates_fetched_at` — estimation is not a trading desk; deterministic quotes beat auto-drifting ones.
- **Import ≠ export format.** Imports carry structure only (scope travels between tools); exports carry full pricing (quotes leave the system). Asymmetry is intentional.
- **Custom `current_user`/`current_organization` assigns** rather than Phoenix 1.8's `Scope` struct — the migration to a unified `%Scope{}` is planned as its own cross-cutting change.
- **i18n is wired** (gettext) but only `en` ships today.

## 🗺 Roadmap

- [ ] **`%Scope{}` migration** — unify auth assigns into a scope struct + shared `on_mount` plumbing
- [x] **Focused security/concurrency pass** — RLS write policies on `project_collaborators` and in-transaction re-authorization of the acting user (see "Collaborator writes need a manager"); live invalidation of mount-cached roles: `LiveAccess`
- [ ] **Database TLS** in production
- [ ] **Phase 2: visual/UX polish** — the structural overhaul (Phase 1) is done; the design pass is next

## 🤝 Contributing

1. Read [`AGENTS.md`](AGENTS.md) (humans benefit too) and skim the relevant spec in [`docs/superpowers/specs/`](docs/superpowers/specs/).
2. Refactoring something load-bearing? **Characterize it first** — pin current behavior with exact assertions, then change it.
3. `mix precommit` must pass: zero warnings, formatted, 288+ green.
4. One PR per feature cluster; if you found a latent bug mid-refactor, fix it at the right layer (context, not template) and flip exactly the test that pinned it.

## 📄 License

MIT — see [`LICENSE`](LICENSE).

---

<div align="center">

Built with Phoenix LiveView and a healthy distrust of spreadsheets at [dac.digital](https://dac.digital)

*If this README made you want to `git clone` — that was the point.*

</div>
