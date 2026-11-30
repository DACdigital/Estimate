# Audit Batch 5A — Dependency Upgrades Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** No dependency with a known advisory, everything current within existing constraints, with the outbound HTTP and mail-building code pinned by tests before it is upgraded.

**Architecture:** First add a Req test seam and characterization tests for the two HTTP clients and the invite e-mail on the *current* versions; then add `mix_audit`, upgrade within constraints, and close any advisory that remains by raising only that constraint.

**Tech Stack:** Elixir 1.20 / Phoenix 1.8 / Req (`Req.Test`) / Swoosh / mix_audit.

**Spec:** `docs/superpowers/specs/2026-11-30-audit-batch-5-deps-gates-coverage-design.md`, section 5A.

## Global Constraints

- No behaviour change in application code. The only `lib/` edits allowed: the Req seam of Task 1, and adaptations an upgrade forces (each reported with the reason).
- No constraint in `mix.exs` is raised unless an advisory requires it (Task 3). Out of scope even if "Update not possible": `phoenix_live_view` 1.2, `anubis_mcp` 2.x, `argon2_elixir` 5, `dotenvy` 1.x, `phoenix_live_dashboard` 0.9, `dns_cluster` 0.3.
- A dependency whose upgrade breaks behaviour and has **no** advisory is pinned back to its previous locked version and reported; do not rewrite app code to accommodate it.
- Tests never touch the network. A test must fail if the behaviour it names is removed.
- Existing tests stay unmodified unless an upgrade changes a *test-only* API; each such edit is reported.
- Each task ends with `mix precommit` green (baseline: 922 passed). Known unrelated flake: `test/estimate_web/live/user_live/account_security_test.exs:54` — rerun once, report, do not touch.
- No DB migration. Never nest modules in one file.
- Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **Release build and boot** on the upgraded lock (bandit/phoenix/postgrex/ecto_sql) — no test exercises `MIX_ENV=prod`. Controller verification after Task 2: `docker build`, boot against a scratch DB, `/healthz`, `/readyz`, login page, 0 error log lines.
2. **Outbound HTTP after `req` 0.5 → 0.7** — pinned by Task 1's tests (status handling, JSON decoding, headers, transport errors).
3. **Mail building after `swoosh` 1.21 → 1.30** — pinned by Task 1's `InviteEmail` tests.
4. **A real network call sneaking into the test suite** once the seam exists — Task 1 makes any unstubbed request fail loudly.
5. **Asset pipeline after `tailwind`/`esbuild` installer bumps** — `mix assets.build` in Task 2.

---

### Task 1: Req seam + characterization tests (on current versions)

**Files:**
- Create: `lib/estimate/http.ex`, `test/estimate/exchange_rates/frankfurter_test.exs`, `test/estimate/ai/open_router_test.exs`, `test/estimate/emails/invite_email_test.exs`
- Modify: `lib/estimate/exchange_rates/frankfurter.ex`, `lib/estimate/ai/open_router.ex`, `config/test.exs`

**Interfaces:**
- Produces: `Estimate.HTTP.req_options() :: keyword` = `Application.get_env(:estimate, :req_options, [])`. Every `Req.get/2` / `Req.post/2` in `lib/` passes its existing options `++ Estimate.HTTP.req_options()`. Production value is `[]` (unset) — behaviour unchanged.
- `config/test.exs`: `config :estimate, :req_options, plug: {Req.Test, Estimate.HTTP}, retry: false`.

- [ ] **Step 1: Write the failing tests.**

`test/estimate/exchange_rates/frankfurter_test.exs` (`use ExUnit.Case, async: true`):

```elixir
alias Estimate.ExchangeRates.Frankfurter

test "200 with rates → decimals keyed by code; request carries base and symbols" do
  Req.Test.stub(Estimate.HTTP, fn conn ->
    assert conn.host == "api.frankfurter.dev"
    assert conn.request_path == "/v1/latest"
    assert conn.query_string == "base=PLN&symbols=EUR,USD"
    Req.Test.json(conn, %{"rates" => %{"EUR" => 0.2345, "USD" => 0.25}})
  end)

  assert Frankfurter.fetch_rates("PLN", ["EUR", "USD"]) ==
           {:ok, %{"EUR" => Decimal.new("0.2345"), "USD" => Decimal.new("0.25")}}
end

test "non-200 → error text with status and body" do
  Req.Test.stub(Estimate.HTTP, fn conn ->
    conn |> Plug.Conn.put_status(422) |> Req.Test.json(%{"message" => "bad base"})
  end)

  assert Frankfurter.fetch_rates("XXX", ["EUR"]) ==
           {:error, ~s(Frankfurter 422: %{"message" => "bad base"})}
end

test "transport failure → {:error, text}" do
  Req.Test.stub(Estimate.HTTP, &Req.Test.transport_error(&1, :timeout))
  assert {:error, reason} = Frankfurter.fetch_rates("PLN", ["EUR"])
  assert reason =~ "timeout"
end

test "no targets → empty map without any request" do
  Req.Test.stub(Estimate.HTTP, fn _ -> flunk("no request expected") end)
  assert Frankfurter.fetch_rates("PLN", []) == {:ok, %{}}
end
```

`test/estimate/ai/open_router_test.exs` (`use ExUnit.Case, async: false` — the model cache is a named ETS table; each test starts by deleting it if present: `if :ets.info(:openrouter_models) != :undefined, do: :ets.delete(:openrouter_models)`):

```elixir
alias Estimate.AI.OpenRouter

test "list_models/0 maps, sorts by name and caches (second call makes no request)" do
  # stub GET openrouter.ai/api/v1/models → %{"data" => [
  #   %{"id" => "z/zeta", "name" => "Zeta", "context_length" => 8, "pricing" => %{"prompt" => "1", "completion" => "2"}},
  #   %{"id" => "a/alpha", "name" => "Alpha", "context_length" => 4, "pricing" => %{}}]}
  # assert {:ok, [%{id: "a/alpha", name: "Alpha", context_length: 4, pricing_prompt: nil, pricing_completion: nil},
  #               %{id: "z/zeta", name: "Zeta", context_length: 8, pricing_prompt: "1", pricing_completion: "2"}]}
  # then re-stub with flunk/1 and assert the same result again
end

test "list_models/0 non-200 → {:error, \"OpenRouter 500: …\"} and nothing cached"
test "search_models/1 matches id or name case-insensitively and returns at most 20"
test "get_key_info/1 sends the bearer token and maps usage/limit/limit_remaining/is_free_tier"
#   assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer sk-test"]
test "get_key_info/1 non-200 → {:error, \"OpenRouter 401: …\"}"
test "enhance_description/5 posts model + system + user messages and returns the trimmed content"
#   decode the JSON body from the conn; assert body["model"] == "m1";
#   assert Enum.map(body["messages"], & &1["role"]) == ["system", "user"];
#   assert the user content == "Item: Login\n\nDescription:\nold text";
#   reply %{"choices" => [%{"message" => %{"content" => "  better  "}}]} → {:ok, "better"}
test "enhance_description/5 with a nil system prompt uses the default prompt (system content starts with \"You are a software estimation assistant\")"
test "enhance_description/5 non-200 → {:error, \"OpenRouter returned 402: …\"}; transport failure → {:error, \"Request failed: …\"}"
```

Write every test body in full, with exact-equality assertions as sketched.

`test/estimate/emails/invite_email_test.exs` (`use ExUnit.Case, async: true`; plain structs/maps for org and invite — `%{name: "Acme <Co>", smtp_from_name: nil, smtp_from_email: "no-reply@acme.test"}`, `%{email: "new@x.test", token: "tok123", role: "member", expires_at: ~U[2026-12-24 10:00:00Z]}`):

```elixir
test "invite_email/3: recipient, sender falls back to the org name, subject, link and expiry in both bodies" do
  email = InviteEmail.invite_email(org, invite, "Ann <script>")
  assert email.to == [{"", "new@x.test"}]
  assert email.from == {"Acme <Co>", "no-reply@acme.test"}
  assert email.subject == "You've been invited to join Acme <Co>"
  url = EstimateWeb.Endpoint.url() <> "/invites/tok123"
  assert email.text_body =~ url
  assert email.html_body =~ ~s(href="#{url}")
  assert email.text_body =~ "December 24, 2026"
  # HTML body is escaped, text body is not
  assert email.html_body =~ "Acme &lt;Co&gt;"
  assert email.html_body =~ "Ann &lt;script&gt;"
  refute email.html_body =~ "<script>"
  assert email.text_body =~ "Ann <script>"
end

test "invite_email/3 uses smtp_from_name when set"
test "test_email/2: recipient, subject \"Test email from <org>\", escaped org name in HTML"
```

- [ ] **Step 2: Run** the three files — expect failures: no stub is consulted (real request attempted / `Req.Test` ownership error) for the HTTP tests. The `InviteEmail` tests may already pass (pure characterization) — record which.

- [ ] **Step 3: Implement the seam** — `lib/estimate/http.ex` (`@moduledoc`: one paragraph — single place to inject Req options; tests route every request to `Req.Test`), append `++ Estimate.HTTP.req_options()` to the option list of the four `Req` calls, add the `config/test.exs` line.

- [ ] **Step 4: Run** the three files — expect PASS. Then `mix test` — any existing test that now fails was making a real request; stub it in that test (report each).

- [ ] **Step 5: Prove the tests bite** — temporarily change `Frankfurter`'s `status: 200` match to `status: 201` and confirm the first Frankfurter test fails; revert. Record in the report.

- [ ] **Step 6:** `mix precommit`, commit:

```bash
git add lib/estimate/http.ex lib/estimate/exchange_rates/frankfurter.ex lib/estimate/ai/open_router.ex config/test.exs test/estimate/exchange_rates test/estimate/ai test/estimate/emails
git commit -m "test: pin HTTP clients and invite e-mail before the dependency upgrade (Req.Test seam)"
```

---

### Task 2: `mix_audit` + upgrade within constraints

**Files:**
- Modify: `mix.exs` (one new dep), `mix.lock`
- Possibly: files an upgrade forces (reported one by one)

**Interfaces:**
- Consumes: Task 1's tests (they must stay green, unmodified, across the upgrade).
- Produces: `mix deps.audit` available; a lock with every package at the newest version its current constraint allows.

- [ ] **Step 1:** Add `{:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false}` to `deps/0`; `mix deps.get`. Run `mix deps.audit` and `mix hex.outdated`; paste both outputs into the report under "Before".

- [ ] **Step 2:** `mix deps.update --all`. Run `mix hex.outdated` again; paste under "After". Every row must be `Up-to-date` or `Update not possible`.

- [ ] **Step 3:** `mix compile --warnings-as-errors`. For each new warning or error: fix it if it is a mechanical API rename with identical behaviour; otherwise apply the pin-back rule (`mix deps.update` cannot downgrade — restore that package's entry in `mix.lock` from `git show HEAD:mix.lock`, then `mix deps.get`). Report every case.

- [ ] **Step 4:** `mix test`. Same rule for failures. Task 1's three test files must pass unmodified.

- [ ] **Step 5:** `mix assets.build` — exits 0. (`config :tailwind` / `config :esbuild` binary versions in `config/config.exs` stay as they are.)

- [ ] **Step 6:** `mix deps.audit` and `mix hex.audit`; paste under "After". List every vulnerability still reported (package, advisory id, patched version) under "Remaining advisories" — or state "none".

- [ ] **Step 7:** `mix precommit`, commit:

```bash
git add mix.exs mix.lock
git commit -m "chore(deps): mix_audit; upgrade everything within current constraints"
```
(add any forced `lib/`/`test/` adaptations to the same commit and name them in the body.)

---

### Task 3: Drop `number`, move to `decimal` 3 / `ecto` 3.14 (closes GHSA-rhv4-8758-jx7v)

*Rewritten 2026-11-30 after Task 2: one advisory remains — `decimal` 2.4.1, "Unbounded exponent in Decimal.new enables unauthenticated DoS", patched in 3.0.0. `decimal` 3 is blocked by the direct dependency `number` 1.0.5 (`decimal ~> 1.5 or ~> 2.0`), which is used in exactly four places, all `Number.Currency.number_to_currency/2`, in two copies of the same function: `EstimateWeb.Format.format_cost/2` and `EstimateWeb.EstimatorLive.Helpers.format_cost/2`.*

**Files:**
- Modify: `lib/estimate_web/format.ex`, `lib/estimate_web/live/estimator_live/helpers.ex`, `mix.exs`, `mix.lock`, `test/estimate_web/format_test.exs`, plus what `decimal` 3 / `ecto` 3.14 force (reported one by one)
- Create: `test/estimate/decimal_exponent_test.exs`

**Interfaces:**
- `EstimateWeb.Format.format_cost(decimal, currency) :: String.t()` — unchanged signature and output; no longer calls `Number`.
- `EstimateWeb.EstimatorLive.Helpers.format_cost/2` becomes `defdelegate format_cost(decimal, currency), to: EstimateWeb.Format`.

- [ ] **Step 1: Characterize currency formatting on the current lock (still `number`).** Add to `test/estimate_web/format_test.exs` a table-driven test asserting **exact** strings for both `Format.format_cost/2` and `EstimatorLive.Helpers.format_cost/2` (same table, both functions). Inputs (as `Decimal.new/1` of the string) × currencies (`nil`; `%{symbol: "€", symbol_position: "prefix"}`; `%{symbol: "zł", symbol_position: "suffix"}`):
  `"1500"`, `"0.5"`, `"1234567.891"`, `"999.995"`, `"0.005"`, `"0.004"`, `"-1500"`, `"-0.5"`, `"1E+3"`, `"12"`, `"1000000"`, `"0"` (→ `"-"`), `"0.00"` (→ `"-"`).
  The expected strings are whatever the current implementation returns — run it, write the observed values into the table as literals, and list the table in the report. Anchor values that must hold (if one does not, stop and report): `1500`/nil → `"$1,500.00"`; `1500`/zł suffix → `"1,500.00zł"`; `1234567.891`/€ → `"€1,234,567.89"`.
  Commit: `test: pin exact currency formatting before replacing the number package`.

- [ ] **Step 2: Replace `number`.** Implement the formatting inside `EstimateWeb.Format` with `Decimal` only (round to 2 places with the rounding the table shows, `,` thousands delimiter, `.` separator, sign placement as the table shows). Turn `EstimatorLive.Helpers.format_cost/2` into the `defdelegate`. Remove `{:number, "~> 1.0"}` from `mix.exs` and unlock it (`mix deps.unlock number`; `mix deps.unlock --check-unused` must pass). The Step 1 table passes **unmodified**. `mix precommit` green.
  Commit: `refactor: currency formatting on Decimal only; drop the number package`.

- [ ] **Step 3: Upgrade.** `mix deps.update decimal ecto ecto_sql postgrex phoenix_ecto` (no `mix.exs` constraint is raised; `decimal` is transitive). Expect `decimal` 3.x and `ecto`/`ecto_sql` 3.14.x. If the resolver refuses, report BLOCKED with its full message. Read the `decimal` 3.0 and `ecto`/`ecto_sql` 3.14 changelog sections (`deps/decimal/CHANGELOG.md`, `deps/ecto/CHANGELOG.md`, `deps/ecto_sql/CHANGELOG.md`); list every breaking change or deprecation and whether this codebase uses the affected API (grep). Then `mix compile --warnings-as-errors` and `mix test`; for each failure decide: mechanical rename with identical behaviour → fix; behaviour change → write/point to the failing test, adapt, report. Every pre-existing test stays unmodified unless it asserted a `decimal` 2 quirk that 3 changes — report each.

- [ ] **Step 4: Regression test for the advisory** — `test/estimate/decimal_exponent_test.exs`. **Safety: never call arithmetic, rounding, `to_integer`, `to_string(:normal)` or formatting on a huge-exponent Decimal under `decimal` 2 — that is the DoS (it can allocate gigabytes). The test only inspects parse/cast results.**

```elixir
# every entry point that turns client text into a Decimal must refuse an absurd exponent
@huge "1e1000000000"

test "Decimal.parse/1 refuses an absurd exponent" do
  # the exact refusal shape is decimal 3's (see its changelog): assert it is NOT {%Decimal{}, ""}
  refute match?({%Decimal{}, _}, Decimal.parse(@huge))
end

test "Format.parse_decimal/1 falls back to 0" do
  assert Decimal.equal?(EstimateWeb.Format.parse_decimal(@huge), 0)
end

test "Format.parse_decimal/2 falls back to the default" do
  assert EstimateWeb.Format.parse_decimal(@huge, :fallback) == :fallback
end

test "an Ecto :decimal cast rejects it" do
  # use the schema + changeset function behind task hours (EstimationEngine task estimate, field :hours)
  # assert the changeset is invalid with an error on :hours
end
```

  If `decimal` 3 handles the input differently from "refuses to parse" (for example it parses but caps or raises), keep the intent — no entry point yields a usable huge-exponent Decimal — adjust the assertions to the documented 3.0 behaviour, and say so in the report. Demonstrate RED safely: `git stash`-free — check out the previous `mix.lock` into a scratch copy is NOT needed; instead state in the report what `Decimal.parse("1e1000000000")` returned on 2.4.1 (run `mix run -e 'IO.inspect(Decimal.parse("1e1000000000"))'` **before** Step 3 and paste the output).

- [ ] **Step 5:** `mix deps.audit` → "No vulnerabilities found."; `mix hex.outdated` (paste); `mix precommit` green.
  Commit: `fix(deps): decimal 3 + ecto 3.14 (GHSA-rhv4-8758-jx7v); refuse absurd exponents at every entry point`.

If an advisory cannot be closed without an out-of-scope major rewrite: stop and report BLOCKED with the details; do not add an ignore entry.

---

### Controller verification (after the last task, before merge)

- [ ] `docker build -t estimate:batch5a .` succeeds.
- [ ] Boot against a scratch database in the dev Postgres container with the recorded recipe (`DATABASE_URL`, `SECRET_KEY_BASE`, `PHX_HOST=localhost`, `PHX_SERVER=true`); `/healthz` and `/readyz` return 200; `/users/log-in` renders; container log has 0 `[error]` lines. Remove the container, the scratch DB and the image afterwards.

## Unresolved questions

None.
