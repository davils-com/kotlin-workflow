#!/usr/bin/env bash
# Watches the legs of the check while they wait for a runner. A job that waits for a runner never
# times out on its own: a macOS leg the account has no runner for would hold the run, and every
# run of the branch after it, for a day. A leg that waits longer than KW_QUEUE_MINUTES cancels the
# run, and the error names its runner.
#
# A leg counts from the moment GitHub queued its job. A leg whose job does not exist yet is not
# waiting for a runner but for the jobs before the check, such as the wait for an earlier check of
# the commit, and is not counted. The watch ends as soon as every leg runs or ran, or after
# KW_BUDGET_MINUTES, which keeps it inside the timeout of its job.
#
# Environment:
#   GH_TOKEN            a token that may read and cancel the runs of the repository
#   KW_REPOSITORY, KW_RUN_ID, KW_RUN_ATTEMPT   the run to watch
#   KW_MATRIX           the legs of the check as JSON, [{name, runs-on, ...}]
#   KW_QUEUE_MINUTES    how long a leg may wait for its runner
#   KW_BUDGET_MINUTES   how long to watch at most
#   KW_POLL_SECONDS     the pause between two looks, default 30

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

repository="${KW_REPOSITORY:?KW_REPOSITORY is not set}"
run_id="${KW_RUN_ID:?KW_RUN_ID is not set}"
attempt="${KW_RUN_ATTEMPT:-1}"
queue_minutes="${KW_QUEUE_MINUTES:?KW_QUEUE_MINUTES is not set}"
budget_minutes="${KW_BUDGET_MINUTES:-120}"
poll="${KW_POLL_SECONDS:-30}"
legs="$(jq --compact-output '[.[].name]' <<<"${KW_MATRIX:?KW_MATRIX is not set}")"

deadline=$(($(date +%s) + budget_minutes * 60))

while true; do
  if ! jobs="$(gh api --paginate "repos/$repository/actions/runs/$run_id/attempts/$attempt/jobs?per_page=100" 2>/dev/null)"; then
    echo "::warning::The jobs of this run could not be read, so the wait of the check for its runners is not watched."
    exit 0
  fi

  # Per leg: running, waiting <seconds>, or absent. A job of a leg is named "Check (<leg>)", after
  # the names of the jobs that called the check workflow.
  report="$(jq --raw-output --slurp --argjson legs "$legs" '
    [.[].jobs[]] as $jobs
    | $legs[] as $leg
    | [$jobs[] | select(.name == "Check (\($leg))" or (.name | endswith(" / Check (\($leg))")))] as $found
    | if ($found | length) == 0 then "absent\t\($leg)\t0"
      elif any($found[]; .status == "queued" or .status == "waiting" or .status == "pending" or .status == "requested")
      then ($found | map(.created_at | fromdateiso8601) | min) as $since
        | "waiting\t\($leg)\t\((now - $since) | floor)"
      else "running\t\($leg)\t0" end' <<<"$jobs")"

  waiting=0
  absent=0
  while IFS=$'\t' read -r state leg seconds; do
    case "$state" in
      waiting)
        waiting=$((waiting + 1))
        if [ "$seconds" -gt $((queue_minutes * 60)) ]; then
          echo "::error::The check leg $leg waited $((seconds / 60)) minutes for a runner, longer than timeout.queue ($queue_minutes minutes). The account may have no free runner of this kind; the run is cancelled."
          if ! gh api --method POST "repos/$repository/actions/runs/$run_id/cancel" >/dev/null 2>&1; then
            echo "::warning::The run could not be cancelled: the token may lack actions: write. Cancel it by hand."
            exit 0
          fi
          exit 1
        fi
        ;;
      absent) absent=$((absent + 1)) ;;
    esac
  done <<<"$report"

  if [ "$waiting" -eq 0 ] && [ "$absent" -eq 0 ]; then
    echo "Every leg of the check has a runner."
    exit 0
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "::warning::Stopped watching the check after $budget_minutes minutes."
    exit 0
  fi
  sleep "$poll"
done
