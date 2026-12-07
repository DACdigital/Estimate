# Takeover status, 2026-12-07

Snapshot taken when maintenance of EstiMate was handed over. Baseline: `main` (GitHub)
= `master` (GitLab) = `29ce3e3`, 2026-12-02.

## Tests

| Check | Command | Result |
|---|---|---|
| Full suite | `mix test --cover` | **2,488 passed, 0 failed**, 2 excluded, 61.5 s (4 cores) |
| Benchmarks (excluded by default, `:bench`) | `mix test --only bench` | 2 passed |
| Format | `mix format --check-formatted` | pass |
| Compile | `mix compile --warnings-as-errors` | pass |
| Unused lock entries | `mix deps.unlock --check-unused` | pass |
| Lint | `mix lint` | credo, sobelow, hex.audit pass; **deps.audit failed** on `yaml_elixir 2.12.2` (EEF-CVE-2026-140436, published 2026-12-04, dev/test-only via `mix_audit`). Fixed in the handover PR by bumping to 2.13.0. |
| Prod-shape DB / RLS check | `MIX_ENV=prod bash priv/ci/prod_shape_check.sh` | pass |

No failing tests, so there is no list of failures to carry over.

## Coverage

- **98.24 % line coverage** (Total), 209 modules measured, 145 at 100 %.
- Measured with Elixir's built-in `mix test --cover` (Erlang `:cover`, line based).
  `mix.exs` → `test_coverage` sets `summary: [threshold: 97]` and ignores test-support
  modules, `Inspect.*` impls and pure-macro modules (`EstimateWeb`, `Estimate.Schema`,
  `EstimateWeb.Gettext`). Below 97 % the task exits non-zero, so CI fails.
- Modules under 90 %:

| Coverage | Module |
|---|---|
| 0.00 % | `EstimateWeb.OAuthAuthorizeHTML` (template module, rendered via controller tests; likely a counting artefact) |
| 50.00 % | `EstimateWeb.ErrorHTML` |
| 75.00 % | `EstimateWeb.ProjectLive.Show.Dashboard` |
| 81.82 % | `EstimateWeb.ProjectLive.Show.DangerZone` |
| 83.33 % | `EstimateWeb.SettingsLive.Members.JoinRequests` |
| 83.33 % | `EstimateWeb.SettingsLive.Members.TwoFactor` |
| 84.62 % | `EstimateWeb.EstimatorLive.Sync` |
| 84.62 % | `EstimateWeb.MCP.Tools.UpdateEstimationRole` |
| 87.50 % | `EstimateWeb.EstimatorLive.Export` |
| 87.50 % | `EstimateWeb.TemplatesLive.Show.Template` |
| 87.76 % | `EstimateWeb.ProjectLive.Show.Estimations` |
| 88.46 % | `EstimateWeb.UserLive.ResetPassword` |

## CI and merge gates

| | GitHub (`main`) | GitLab (`master`) |
|---|---|---|
| Runs tests | yes: `ci.yml` on PRs and (via `docker.yml`) on every push | no: Docker build only, plus a manual deploy trigger |
| Last runs | green up to 2026-12-02 | green up to 2026-12-02 |
| Coverage gate | yes, 97 % (`mix test --cover`) | n/a |
| **Merge blocked on red CI** | **yes since 2026-12-07**: branch protection on `main` requires the `test` check (before: none, changes were pushed straight to `main`) | no: "pipelines must succeed" is off; `master` push/merge is Maintainers-only. Covered by the sync rule: only green GitHub commits, fast-forward only (`scripts/sync-gitlab.sh`, DAC-4) |

Conclusion: the 90 % coverage target is already met with margin (98.24 %, gate at 97 %),
but nothing **enforces** CI before code reaches `main`. A red CI run only stops the
Docker image from being pushed, not the merge. Update 2026-12-07: `main` is now protected (item 1 below), so a red
`test` check blocks the merge.

## Plan: keep ≥ 90 % and make CI block merges

1. **Protect GitHub `main`** (needs owner sign-off, it changes the current
   push-to-main workflow): require a pull request and the `test` status check (the
   job in `ci.yml`), block force-push and deletion. Optionally require the
   branch to be up to date.
   Done 2026-12-07 (required check: `test`).
2. **GitLab `master`**: turn on "Pipelines must succeed". GitLab CI does not run tests
   today, so either add a test job mirroring `ci.yml` (needs a Postgres 17 service on
   port 5499) or keep GitHub as the single gate and only sync green commits to GitLab.
   Recommendation: keep GitHub as the gate, document "sync only after GitHub CI is
   green", and revisit if GitLab becomes the place where MRs are reviewed.
   Done in DAC-4: GitHub is the gate; README → "GitHub → GitLab sync" states the rule and
   `scripts/sync-gitlab.sh` enforces it (commit on GitHub `main`, green check runs,
   fast-forward, plain push). A GitLab test job + "Pipelines must succeed" stays optional.
3. **Coverage gate**: leave at 97 % (well above the 90 % goal). Do not lower it. Raise
   modules in the table above opportunistically when touching them.
4. **Dependency advisories**: `mix lint` already fails on new advisories. Add a weekly
   scheduled run of `ci.yml` (`schedule:` trigger) so advisories surface without waiting
   for the next push. Done in DAC-5: Mondays 05:17 UTC, plus manual runs.

## Branches

All 11 non-default branches are fully merged (0 commits ahead of the default branch):

| Repo | Branch | Last commit | Behind |
|---|---|---|---|
| GitHub | `ci/github-actions` | 2026-08-26 | 252 |
| GitHub | `feat/docker-compose-self-host` | 2026-09-26 | 141 |
| GitHub | `feat/helm-chart-publish` | 2026-09-28 | 137 |
| GitHub | `fix/grant-estimate-app-set-option` | 2026-09-30 | 135 |
| GitLab | `test/phase0-foundation` | 2026-07-08 | 433 |
| GitLab | `refactor/phase1-foundation` | 2026-07-08 | 428 |
| GitLab | `test/auth-characterization` | 2026-07-08 | 425 |
| GitLab | `refactor/auth-forms` | 2026-07-13 | 410 |
| GitLab | `refactor/auth-chrome` | 2026-07-13 | 405 |
| GitLab | `refactor/auth-finalize` | 2026-07-13 | 399 |
| GitLab | `refactor/auth-decompose` | 2026-07-14 | 396 |

Proposal: delete all 11 (nothing is lost, every commit is on the default branch) and
turn on "automatically delete head branches" on GitHub. Not done without approval.

## Found while setting up

- `mix setup` failed when re-run, or when run after `mix test`, once the `estimate_app`
  role existed (`permission denied to create database` / `for schema public`).
  `Repo.init/2` skipped `SET ROLE` for `ecto.*` tasks but not for the `setup` alias.
  Fixed in the handover PR.
- In dev, every page load logs `Could not create schema migrations table`
  (`Phoenix.Ecto.CheckRepoStatus` runs under `estimate_app`). Harmless, but noisy.
- README numbers are stale (288 tests / 51 migrations / six supervisor children; now
  2,488 / 64 / nine). Updated in the handover PR.
