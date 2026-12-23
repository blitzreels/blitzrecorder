#!/usr/bin/env bash
# Stops a release whose commit has not passed CI.
#
#   Scripts/require-green-ci.sh wait <commit> <tag>   Waits for CI on the commit, starting it if it never ran.
#   Scripts/require-green-ci.sh check <commit>        Fails only if CI already failed on the commit.
#
# After CI is fixed or rerun, "Re-run failed jobs" on the release run checks again and publishes the same build.
set -euo pipefail

usage() {
  sed -n '2,8s/^# \{0,1\}//p' "$0" >&2
  exit 2
}

MODE="${1:-}"
COMMIT="${2:-}"
TAG="${3:-}"
[[ "$MODE" == wait || "$MODE" == check ]] || usage
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || usage
[[ "$MODE" == check || -n "$TAG" ]] || usage

REPO="${GITHUB_REPOSITORY:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
WORKFLOW="ci.yml"
MAC_JOB="Swift Tests And Unsigned Builds"
POLL_SECONDS="${CI_POLL_SECONDS:-30}"
APPEAR_SECONDS="${CI_APPEAR_SECONDS:-90}"
TIMEOUT_SECONDS="${CI_TIMEOUT_SECONDS:-7200}"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if ! grep -qF "name: $MAC_JOB" "$repo_root/.github/workflows/$WORKFLOW"; then
  echo "$WORKFLOW no longer has a job named \"$MAC_JOB\". Update MAC_JOB in $0." >&2
  exit 2
fi

# Prints "<state> <url>" for the commit. States: passed, running, failed, missing, unknown (GitHub did not answer).
# A run that skipped the Mac tests (Windows and Linux only, or a transfer recheck) says nothing about the Mac app.
ci_state() {
  local runs id status conclusion url mac_job state=missing link=-
  if ! runs="$(gh api "repos/$REPO/actions/workflows/$WORKFLOW/runs?head_sha=$COMMIT&per_page=50" \
    --jq '.workflow_runs[] | select(.event == "push" or .event == "workflow_dispatch")
          | [.id, .status, (.conclusion // "none"), .html_url] | @tsv')"; then
    echo "unknown -"
    return
  fi
  while IFS=$'\t' read -r id status conclusion url; do
    [[ -n "$id" ]] || continue
    if ! mac_job="$(gh api "repos/$REPO/actions/runs/$id/jobs?filter=latest&per_page=100" \
      --jq ".jobs[] | select(.name == \"$MAC_JOB\") | (.conclusion // .status)")"; then
      echo "unknown $url"
      return
    fi
    [[ "$mac_job" != skipped ]] || continue
    if [[ "$status" != completed ]]; then
      state=running
      link="$url"
    elif [[ -n "$mac_job" && "$conclusion" == success ]]; then
      echo "passed $url"
      return
    elif [[ -n "$mac_job" && "$state" == missing ]]; then
      state=failed
      link="$url"
    fi
  done <<<"$runs"
  echo "$state $link"
}

fail_red() {
  echo "CI did not pass on ${COMMIT:0:7}: $1" >&2
  echo "Fix it on main and release that commit. If it was a one-off, rerun the failed CI jobs, then this job." >&2
  exit 1
}

if [[ "$MODE" == check ]]; then
  read -r state url <<<"$(ci_state)"
  [[ "$state" != failed ]] || fail_red "$url"
  echo "CI on ${COMMIT:0:7}: $state"
  exit 0
fi

started=0
SECONDS=0
while ((SECONDS < TIMEOUT_SECONDS)); do
  read -r state url <<<"$(ci_state)"
  case "$state" in
    passed)
      echo "CI passed on ${COMMIT:0:7}: $url"
      exit 0
      ;;
    failed)
      fail_red "$url"
      ;;
    missing)
      if ((started == 0 && SECONDS >= APPEAR_SECONDS)); then
        echo "CI never ran on ${COMMIT:0:7}. Starting it for $TAG."
        gh workflow run "$WORKFLOW" --repo "$REPO" --ref "$TAG"
        started=1
      fi
      ;;
  esac
  echo "Waiting for CI on ${COMMIT:0:7}: $state"
  sleep "$POLL_SECONDS"
done
echo "CI did not finish on ${COMMIT:0:7} within $((TIMEOUT_SECONDS / 60)) minutes. Rerun this job once it has." >&2
exit 1
