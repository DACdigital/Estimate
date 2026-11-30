# Audit Batch 4D — MCP Tool Dedup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the repeated scaffolding in the 29 MCP tools (read reply plumbing, edit gates, param→attrs conversion) without changing a single response.

**Architecture:** Three small shared modules under `lib/estimate_web/mcp/`: a new `Read` (reply plumbing for read tools, sibling of the existing `Write`), an extended `Authz` (`edit_gate/2`, cheap project check), and a new `Params` (tool params → context attrs). Tools shrink to schema + one call.

**Tech Stack:** Elixir 1.20 / Phoenix 1.8 / Ecto 3.13 / anubis_mcp; ExUnit.

**Spec:** `docs/superpowers/specs/2026-09-18-audit-batch-4-clean-code-design.md`, section 4D (as amended 2026-11-30).

## Global Constraints

- Behaviour-preserving: no tool is added, removed or renamed; no tool schema changes; every success body and every error text stays byte-identical.
- Existing tests under `test/estimate_web/mcp/**` and `test/estimate_web/mcp_server_integration_test.exs` must pass **unmodified** (baseline: 109 tests). New tests are additions only.
- Entity-specific not-found texts stay verbatim: `"customer not found"`, `"estimation not found"`, `"project not found"`, `"template not found"`.
- No DB schema, migration, RLS policy or router change.
- No new dependency. Never nest modules in one file. No `String.to_atom/1` on input.
- Each task ends with `mix precommit` green (baseline full suite: 903 passed).
- Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **Malformed id** (`"not-a-uuid"`) on a get tool → the entity-specific not-found text, not a crash. Test in Task 1 (`read_test.exs`).
2. **Project hidden by RLS** (org member who is not a collaborator) on a project-kind gate → `{:error, :not_found}`, same as today with `get_project!`. Test in Task 2 (app-role test).
3. **Whole-number float** (`100.0`) → stored and echoed as `"100"`, never `"100.0"`; fractional (`7.5`) untouched. Test in Task 3 (`Params.num/1`).
4. **Currency key present but blank** (`currency: ""` or `nil`) clears the currency (`%{key => nil}`); key absent changes nothing (`%{}`); unknown code → `"unknown currency code: XYZ"`. Test in Task 3.
5. **Explicit nil in an update** (`description: nil`) must reach the context as `"description" => nil` (clears the field), not be dropped. Test in Task 3 (`Params.attrs/2`).

---

## File Structure

| File | Change |
|---|---|
| `lib/estimate_web/mcp/read.ex` | new — `fetch/3`, `list/2` |
| `lib/estimate_web/mcp/params.ex` | new — `attrs/2`, `currency_change/3`, `num/1` |
| `lib/estimate_web/mcp/authz.ex` | `edit_gate/2`, `:project` kind, `ensure_project/2` without preloads |
| `lib/estimate/portfolio.ex` | `project_in_org?/2` |
| `lib/estimate_web/mcp/tools/*.ex` | 13 read tools → `Read`; 10 write tools → `edit_gate`; 8 write tools → `Params` |
| `test/estimate_web/mcp/read_test.exs` | new |
| `test/estimate_web/mcp/params_test.exs` | new |
| `test/estimate_web/mcp/authz_test.exs` | additions |
| `test/estimate/portfolio/project_in_org_test.exs` | new |

---

### Task 1: `EstimateWeb.MCP.Read` + adoption by the 13 read tools

**Files:**
- Create: `lib/estimate_web/mcp/read.ex`, `test/estimate_web/mcp/read_test.exs`
- Modify: `lib/estimate_web/mcp/tools/{get_customer,get_estimation,get_project,get_template,list_estimations,list_project_members,list_currencies,list_customers,list_organization_members,list_projects,list_role_templates,list_templates,search}.ex`

**Interfaces:**
- Consumes: `EstimateWeb.MCP.Scope.fetch/2`, `Scope.with_scope/2`, `Anubis.Server.Response`.
- Produces:
  - `Read.fetch(frame, not_found_label, fun) :: {:reply, Response.t(), frame}` — `fun` is `(claims -> map | {:error, :not_found})`. A map → `Response.json`; `{:error, :not_found}`, `Ecto.NoResultsError` or `Ecto.Query.CastError` → `Response.error(Response.tool(), not_found_label)`.
  - `Read.list(frame, fun) :: {:reply, Response.t(), frame}` — `fun` is `(claims -> map)`; no rescue (same as today).

- [ ] **Step 1: Write the failing tests** — `test/estimate_web/mcp/read_test.exs`

```elixir
defmodule EstimateWeb.MCP.ReadTest do
  use Estimate.DataCase, async: true

  import Estimate.AccountsFixtures
  import Estimate.MCPFixtures
  import Estimate.MCPTestHelpers

  alias EstimateWeb.MCP.Read

  setup do
    %{user: user, organization: org} = user_with_organization_fixture()
    %{frame: mcp_frame(user, org), user: user, org: org}
  end

  describe "fetch/3" do
    test "a map is rendered as the JSON body; fun receives the claims", %{frame: frame, user: user, org: org} do
      assert {:reply, resp, ^frame} =
               Read.fetch(frame, "thing not found", fn claims ->
                 %{user_id: claims.user_id, org_id: claims.org_id}
               end)

      refute resp.isError
      assert json_content(resp) == %{"user_id" => user.id, "org_id" => org.id}
    end

    test "{:error, :not_found} renders the label", %{frame: frame} do
      assert {:reply, resp, ^frame} = Read.fetch(frame, "thing not found", fn _ -> {:error, :not_found} end)
      assert resp.isError
      assert json_error(resp) == "thing not found"
    end

    test "Ecto.NoResultsError renders the label", %{frame: frame} do
      {:reply, resp, _} =
        Read.fetch(frame, "thing not found", fn %{org_id: org_id} ->
          Estimate.CRM.get_customer!(Ecto.UUID.generate(), org_id)
        end)

      assert json_error(resp) == "thing not found"
    end

    test "a malformed id (CastError) renders the label", %{frame: frame} do
      {:reply, resp, _} =
        Read.fetch(frame, "thing not found", fn %{org_id: org_id} ->
          Estimate.CRM.get_customer!("not-a-uuid", org_id)
        end)

      assert json_error(resp) == "thing not found"
    end
  end

  describe "list/2" do
    test "renders the map and sets the RLS context before calling fun", %{frame: frame, org: org} do
      assert {:reply, resp, ^frame} =
               Read.list(frame, fn claims -> %{items: [], org: claims.org_id, ctx: Estimate.Repo.get_org_id()} end)

      refute resp.isError
      assert json_content(resp) == %{"items" => [], "org" => org.id, "ctx" => org.id}
    end
  end
end
```

If `Estimate.Repo.get_org_id/0` does not exist under that name, use the Repo's actual reader for the org id that `Repo.put_org_id/1` stores (see `lib/estimate/repo.ex`); if there is none, drop the `ctx` key from that test.
`resp.isError` is the field Anubis's `Response` struct uses; confirm against an existing tool test (`test/estimate_web/mcp/tools/customers_test.exs`) and use the same assertion style it uses.

- [ ] **Step 2: Run** `mix test test/estimate_web/mcp/read_test.exs` — expect failure: `EstimateWeb.MCP.Read` undefined.

- [ ] **Step 3: Implement `lib/estimate_web/mcp/read.ex`** with the two functions above and a `@moduledoc` mirroring `Write`'s (one paragraph: shared reply plumbing for read tools; `fun` returns the ready JSON-native map).

- [ ] **Step 4: Run** the new test — expect PASS.

- [ ] **Step 5: Adopt in the six lookup tools (`Read.fetch/3`)** — serialization moves inside `fun`; private helpers (`load_project/2`) stay.

| Tool | label | body returned by `fun` |
|---|---|---|
| `get_customer` | `"customer not found"` | `Serializers.customer(customer)` |
| `get_estimation` | `"estimation not found"` | `Serializers.estimation_tree(estimation)` |
| `get_project` | `"project not found"` | the existing `project |> Serializers.project() |> Map.put(...)` chain |
| `get_template` | `"template not found"` | `Serializers.template_tree(template)` |
| `list_estimations` | `"project not found"` | `%{estimations: Enum.map(estimations, &Serializers.estimation_summary/1)}` |
| `list_project_members` | `"project not found"` | the existing `with` (its `{:error, :not_found}` passes through); success → `%{project_id: project_id, members: members}` with the existing sort |

Target shape:

```elixir
def execute(%{id: id}, frame) do
  Read.fetch(frame, "customer not found", fn %{org_id: org_id} ->
    id |> Estimate.CRM.get_customer!(org_id) |> Serializers.customer()
  end)
end
```

- [ ] **Step 6: Adopt in the seven list tools (`Read.list/2`)** — `list_currencies`, `list_customers`, `list_organization_members`, `list_projects`, `list_role_templates`, `list_templates`, `search`. The context call, the in-memory filter/sort/`Enum.take`, the serializer map and the wrapping key (`%{customers: ...}` etc.) all move inside `fun`, in the same order as today. Private filter helpers stay.

- [ ] **Step 7: Clean up aliases** — remove `alias`es of `Response` / `Scope` that a tool no longer uses (`--warnings-as-errors` will name them).

- [ ] **Step 8: Run** `mix test test/estimate_web/mcp test/estimate_web/mcp_server_integration_test.exs` — expect 109 + the new tests, 0 failures, and `git diff --stat -- test/` shows only `read_test.exs`.

- [ ] **Step 9:** `mix precommit`, then commit:

```bash
git add lib/estimate_web/mcp/read.ex lib/estimate_web/mcp/tools test/estimate_web/mcp/read_test.exs
git commit -m "refactor(mcp): Read.fetch/3 + Read.list/2 own the read-tool reply plumbing (13 tools)"
```

---

### Task 2: `Authz.edit_gate/2`, `:project` kind, preload-free project check

**Files:**
- Modify: `lib/estimate/portfolio.ex`, `lib/estimate_web/mcp/authz.ex`, `lib/estimate_web/mcp/tools/{add_epic,add_estimation_role,add_task,set_task_effort,update_epic,update_estimation,update_estimation_role,update_task,update_project,create_estimation}.ex`
- Create: `test/estimate/portfolio/project_in_org_test.exs`
- Test: `test/estimate_web/mcp/authz_test.exs` (additions)

**Interfaces:**
- Produces:
  - `Estimate.Portfolio.project_in_org?(project_id, org_id) :: boolean` — `Repo.exists?` inside `Repo.ensure_org_context/1`, with **the same `where` as `get_project!/2`** (`p.id == ^id and p.organization_id == ^org_id`, no `deleted_at` filter, no preloads). Raises `Ecto.Query.CastError` on a malformed id, like `get_project!/2`.
  - `Authz.project_id_for(:project, id, org_id) :: {:ok, id} | {:error, :not_found}` — new `do_resolve(:project, …)` clause returning `id` when `project_in_org?`, else `nil`.
  - `Authz.ensure_project(project_id, org_id)` — becomes `project_id_for(:project, project_id, org_id)`; same return values as today.
  - `Authz.edit_gate(kind, id) :: (claims -> :ok | {:error, :not_found | :unauthorized})`, `kind in [:project, :estimation, :epic, :role, :task]`:

    ```elixir
    def edit_gate(kind, id) do
      fn claims ->
        with {:ok, pid} <- project_id_for(kind, id, claims.org_id) do
          require_can_edit_project(pid, claims)
        end
      end
    end
    ```
  - `Authz.manage_gate/1` unchanged.

- [ ] **Step 1: Write the failing tests**

`test/estimate/portfolio/project_in_org_test.exs` (`use Estimate.DataCase`), using the fixtures the neighbouring `test/estimate/portfolio/owner_lock_rls_test.exs` uses:

```elixir
test "true for a project of the org; false for another org; false for an unknown id" do
  assert Portfolio.project_in_org?(project.id, org.id)
  refute Portfolio.project_in_org?(project.id, other_org.id)
  refute Portfolio.project_in_org?(Ecto.UUID.generate(), org.id)
end

test "a malformed id raises Ecto.Query.CastError (callers rescue it)" do
  assert_raise Ecto.Query.CastError, fn -> Portfolio.project_in_org?("not-a-uuid", org.id) end
end

test "under the app role, RLS hides the project from a member who is not a collaborator" do
  # same setup idiom as owner_lock_rls_test.exs: Repo.assume_app_role() + Repo.put_org_id/put_user_id
  # member (org role "member", no collaborator row) → refute project_in_org?
  # after Portfolio.add_collaborator(project.id, member.id, "viewer") (run as owner context) → assert project_in_org?
end
```

Write the third test's body in full following `owner_lock_rls_test.exs`; it must fail if the function skipped `Repo.ensure_org_context/1`-style scoping (i.e. it must observe `false` for the non-collaborator).

Additions to `test/estimate_web/mcp/authz_test.exs` (reuse its existing setup and fixtures; build estimation / epic / task / role the way its `project_id_for` test at "resolves estimation/epic/task/role to project" does):

```elixir
describe "edit_gate/2" do
  test "org admin passes for every kind" do
    for {kind, id} <- [project: project.id, estimation: est.id, epic: epic.id, role: role.id, task: task.id] do
      assert Authz.edit_gate(kind, id).(owner_claims) == :ok
    end
  end

  test "viewer collaborator is :unauthorized, editor collaborator passes" do
    assert Authz.edit_gate(:estimation, est.id).(viewer_claims) == {:error, :unauthorized}
    assert Authz.edit_gate(:project, project.id).(viewer_claims) == {:error, :unauthorized}
    assert Authz.edit_gate(:task, task.id).(editor_claims) == :ok
  end

  test "an id from another org, an unknown id and a malformed id are :not_found" do
    for id <- [foreign_project.id, Ecto.UUID.generate(), "not-a-uuid"] do
      assert Authz.edit_gate(:project, id).(owner_claims) == {:error, :not_found}
    end

    assert Authz.edit_gate(:epic, "not-a-uuid").(owner_claims) == {:error, :not_found}
  end
end

test "project_id_for(:project, …) and ensure_project/2 agree" do
  assert Authz.project_id_for(:project, project.id, org.id) == {:ok, project.id}
  assert Authz.ensure_project(project.id, org.id) == {:ok, project.id}
  assert Authz.ensure_project(project.id, other_org.id) == {:error, :not_found}
end
```

Claims maps have the shape `%{user_id:, org_id:, role:, scopes:}`; the file already builds them for the `require_can_edit_project` tests — reuse that.

- [ ] **Step 2: Run** both test files — expect failures: `project_in_org?/2` and `edit_gate/2` undefined.

- [ ] **Step 3: Implement** `Portfolio.project_in_org?/2`, the `do_resolve(:project, …)` clause, `edit_gate/2` (with `@doc`), and re-point `ensure_project/2`. Keep `ensure_project/2`'s existing `@doc`-level contract; its own `rescue` becomes redundant (`project_id_for/3` already rescues) — remove it.

- [ ] **Step 4: Run** both test files — expect PASS.

- [ ] **Step 5: Adopt `edit_gate/2`** — delete each tool's local `gate = fn claims -> … end` and pass the gate inline:

| Tool | gate |
|---|---|
| `add_epic`, `add_estimation_role` | `Authz.edit_gate(:estimation, params.estimation_id)` |
| `add_task` | `Authz.edit_gate(:epic, params.epic_id)` |
| `set_task_effort` | `Authz.edit_gate(:task, params.task_id)` |
| `update_epic` | `Authz.edit_gate(:epic, params.id)` |
| `update_estimation` | `Authz.edit_gate(:estimation, params.id)` |
| `update_estimation_role` | `Authz.edit_gate(:role, params.id)` |
| `update_task` | `Authz.edit_gate(:task, params.id)` |
| `update_project` | `Authz.edit_gate(:project, params.id)` |
| `create_estimation` | `Authz.edit_gate(:project, params.project_id)` |

- [ ] **Step 6: Run** `mix test test/estimate_web/mcp test/estimate_web/mcp_server_integration_test.exs test/estimate/portfolio` — 0 failures; `git diff --stat -- test/` shows only `authz_test.exs` (additions) and the new `project_in_org_test.exs`.

- [ ] **Step 7:** `mix precommit`, then commit:

```bash
git add lib/estimate/portfolio.ex lib/estimate_web/mcp/authz.ex lib/estimate_web/mcp/tools test/estimate/portfolio/project_in_org_test.exs test/estimate_web/mcp/authz_test.exs
git commit -m "refactor(mcp): Authz.edit_gate/2 for the 10 edit tools; project check without preloads"
```

---

### Task 3: `EstimateWeb.MCP.Params` + adoption

**Files:**
- Create: `lib/estimate_web/mcp/params.ex`, `test/estimate_web/mcp/params_test.exs`
- Modify: `lib/estimate_web/mcp/tools/{update_epic,update_task,update_customer,update_project,update_estimation,add_estimation_role,update_estimation_role,create_estimation,add_task,set_task_effort}.ex`

**Interfaces:**
- Consumes: `EstimateWeb.MCP.Write.resolve_currency/2` (unchanged, stays in `Write`).
- Produces (`EstimateWeb.MCP.Params`, moduledoc: "Tool params → context attrs"):
  - `attrs(params, keys) :: %{String.t() => term}` = `params |> Map.take(keys) |> Map.new(fn {k, v} -> {to_string(k), v} end)`. Keys present with `nil` are kept.
  - `currency_change(params, org_id, attr_key) :: {:ok, %{}} | {:ok, %{attr_key => currency_id | nil}} | {:error, String.t()}` — `:currency` key absent → `{:ok, %{}}`; present → `Write.resolve_currency(code, org_id)` wrapped as `{:ok, %{attr_key => id}}`; its error passes through.
  - `num(n) :: number` — `trunc(n)` when `n == trunc(n)`, else `n`. Carries the one explanatory comment (floats print a `.0`, `:decimal` keeps that scale, so `100.0` would round-trip as `"100.0"`).

- [ ] **Step 1: Write the failing tests** — `test/estimate_web/mcp/params_test.exs` (`use Estimate.DataCase, async: true`; currency fixture as in `test/estimate_web/mcp/tools/write_customers_test.exs`):

```elixir
describe "attrs/2" do
  test "takes only the listed keys and stringifies them" do
    assert Params.attrs(%{id: "x", name: "N", description: "D", other: 1}, [:name, :description]) ==
             %{"name" => "N", "description" => "D"}
  end

  test "keeps an explicit nil, omits an absent key" do
    assert Params.attrs(%{name: "N", description: nil}, [:name, :description, :priority]) ==
             %{"name" => "N", "description" => nil}
  end
end

describe "currency_change/3" do
  test "absent key changes nothing" do
    assert Params.currency_change(%{name: "N"}, org.id, "currency_id") == {:ok, %{}}
  end

  test "blank or nil clears the currency under the given attr key" do
    assert Params.currency_change(%{currency: ""}, org.id, "currency_id") == {:ok, %{"currency_id" => nil}}
    assert Params.currency_change(%{currency: nil}, org.id, "default_currency_id") == {:ok, %{"default_currency_id" => nil}}
  end

  test "a known code resolves to its id; an unknown code is an error text" do
    assert Params.currency_change(%{currency: currency.code}, org.id, "currency_id") == {:ok, %{"currency_id" => currency.id}}
    assert Params.currency_change(%{currency: "XYZ"}, org.id, "currency_id") == {:error, "unknown currency code: XYZ"}
  end
end

describe "num/1" do
  test "whole floats become integers; fractions and integers are untouched" do
    assert Params.num(100.0) === 100
    assert Params.num(7.5) === 7.5
    assert Params.num(8) === 8
    assert to_string(Params.num(100.0)) == "100"
  end
end
```

- [ ] **Step 2: Run** — expect failure: `EstimateWeb.MCP.Params` undefined.

- [ ] **Step 3: Implement `lib/estimate_web/mcp/params.ex`.**

- [ ] **Step 4: Run** the new test — expect PASS.

- [ ] **Step 5: Adopt `Params.attrs/2`** in `update_epic` (`[:name, :description]`), `update_task` (`[:name, :description, :priority]`), `update_customer` (`[:key, :name, :country, :website_url, :description]`), `update_project` (`[:name, :key, :short_description, :detailed_description, :repository_url, :status]`), `update_estimation` (`[:name, :description]`). `update_estimation_role` keeps its own `attrs/1` (it filters nil numerics) but see Step 7.

- [ ] **Step 6: Adopt `Params.currency_change/3`** — delete the private `currency_change/2` from `update_customer` (attr key `"default_currency_id"`), `update_estimation` and `update_project` (attr key `"currency_id"`). Each tool's `change_attrs/2` keeps its shape:

```elixir
defp change_attrs(params, org_id) do
  with {:ok, currency} <- Params.currency_change(params, org_id, "currency_id") do
    {:ok, Map.merge(Params.attrs(params, [:name, :description]), currency)}
  end
end
```

- [ ] **Step 7: Adopt `Params.num/1`** — delete the five private `num/1` copies and their comment blocks:
  - returns-a-string sites (`add_estimation_role`, `update_estimation_role`, `create_estimation`): `to_string(Params.num(n))`.
  - returns-a-number sites (`add_task`, `set_task_effort`): `Params.num(n)`.

- [ ] **Step 8: Run** `mix test test/estimate_web/mcp test/estimate_web/mcp_server_integration_test.exs` — 0 failures; `git diff --stat -- test/` shows only `params_test.exs`.

- [ ] **Step 9:** `mix precommit`, then commit:

```bash
git add lib/estimate_web/mcp/params.ex lib/estimate_web/mcp/tools test/estimate_web/mcp/params_test.exs
git commit -m "refactor(mcp): Params.attrs/2, currency_change/3, num/1 replace per-tool copies"
```

---

## Unresolved questions

None blocking. Rulings taken in the spec amendment (say if you disagree): param helpers live in a new `Params` module instead of `Serializers`; `edit_gate` also covers `:project` (10 tools, not 8); `currency_change` and `num` dedup added to scope.
