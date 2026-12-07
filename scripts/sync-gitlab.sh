#!/usr/bin/env bash
# Sync GitHub `main` to GitLab `master` — only green commits, only fast-forward.
#
# GitHub is the single merge gate (branch protection on `main` requires the
# `test` check). GitLab `master` builds the production image and holds the
# manual deploy trigger, but runs no tests. So nothing may reach GitLab
# `master` unless GitHub CI passed on that exact commit, and the history must
# stay identical on both sides (fast-forward, never force).
#
# Usage:
#   scripts/sync-gitlab.sh            # sync the current tip of GitHub main
#   scripts/sync-gitlab.sh <sha>      # sync an older commit of main
#   scripts/sync-gitlab.sh --dry-run  # check everything, push nothing
#
# Remotes are found by URL; override with GITHUB_REMOTE / GITLAB_REMOTE.
# GITHUB_TOKEN is optional (raises the API rate limit; the repo is public).
set -euo pipefail

GH_REPO="DACdigital/Estimate"
DRY_RUN=0
SHA_ARG=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) SHA_ARG="$arg" ;;
  esac
done

die() { echo "sync-gitlab: $*" >&2; exit 1; }
for bin in git curl jq; do command -v "$bin" >/dev/null || die "$bin is required"; done

find_remote() { git remote -v | awk -v pat="$1" '$2 ~ pat && $3 == "(push)" {print $1; exit}'; }
GITHUB_REMOTE="${GITHUB_REMOTE:-$(find_remote 'github[.]com[:/]DACdigital/Estimate')}"
GITLAB_REMOTE="${GITLAB_REMOTE:-$(find_remote 'gitlab[.]dac[.]digital[:/]dacdigital/tools/estimate')}"
[ -n "$GITHUB_REMOTE" ] || die "no remote for github.com/$GH_REPO (set GITHUB_REMOTE)"
[ -n "$GITLAB_REMOTE" ] || die "no remote for gitlab.dac.digital:dacdigital/tools/estimate (set GITLAB_REMOTE)"

git fetch --quiet "$GITHUB_REMOTE" main
git fetch --quiet "$GITLAB_REMOTE" master
GH_MAIN="$(git rev-parse "$GITHUB_REMOTE/main")"
GL_MASTER="$(git rev-parse "$GITLAB_REMOTE/master")"
SHA="$(git rev-parse --verify "${SHA_ARG:-$GH_MAIN}^{commit}")"

# 1. The commit must already be on GitHub main (reviewed, merged through the gate).
git merge-base --is-ancestor "$SHA" "$GH_MAIN" \
  || die "$SHA is not on $GITHUB_REMOTE/main; merge it on GitHub first"

# 2. Fast-forward only: GitLab master must be an ancestor of the commit.
if [ "$SHA" = "$GL_MASTER" ]; then echo "GitLab master is already at ${SHA:0:7}"; exit 0; fi
git merge-base --is-ancestor "$GL_MASTER" "$SHA" \
  || die "GitLab master (${GL_MASTER:0:7}) is not an ancestor of ${SHA:0:7}: histories diverged. Do not force-push; find out who committed to GitLab directly."

# 3. GitHub CI must be green on this exact commit.
auth=()
[ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
runs="$(curl -fsSL "${auth[@]}" -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/$GH_REPO/commits/$SHA/check-runs?per_page=100")" \
  || die "could not read GitHub check runs for $SHA"

pending="$(jq -r '[.check_runs[] | select(.status != "completed") | .name] | unique | join(", ")' <<<"$runs")"
bad="$(jq -r '[.check_runs[] | select(.status == "completed" and (.conclusion | IN("success","skipped","neutral") | not)) | "\(.name)=\(.conclusion)"] | unique | join(", ")' <<<"$runs")"
tests_ok="$(jq -r '[.check_runs[] | select((.name == "test" or (.name | endswith("/ test"))) and .conclusion == "success")] | length' <<<"$runs")"

[ -z "$pending" ] || die "GitHub CI still running on ${SHA:0:7}: $pending. Wait and re-run."
[ -z "$bad" ]     || die "GitHub CI is not green on ${SHA:0:7}: $bad"
[ "$tests_ok" -gt 0 ] || die "no successful 'test' check on ${SHA:0:7}; GitHub CI did not run for it"

echo "OK: ${SHA:0:7} is on GitHub main, GitHub CI is green, fast-forward from ${GL_MASTER:0:7}"
git log --oneline "$GL_MASTER..$SHA"
if [ "$DRY_RUN" = 1 ]; then echo "(dry run, nothing pushed)"; exit 0; fi

# Plain push, never --force: GitLab rejects anything that is not a fast-forward.
git push "$GITLAB_REMOTE" "$SHA:refs/heads/master"
