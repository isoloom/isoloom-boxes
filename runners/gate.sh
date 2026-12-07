#!/bin/bash
# Runs before every job an isoloom-boxes self-hosted runner takes (the runner's
# ACTIONS_RUNNER_HOOK_JOB_STARTED): a job it refuses fails before any of its steps run.
# Installed owned by root, so the runner's account can't change it.
#
# Only the build and boot workflows, from main, started by their schedule or by hand. A pull
# request runs at refs/pull/... and never gets this runner, from a fork or not.
allowed=(
  "isoloom/isoloom-boxes/.github/workflows/release.yml@refs/heads/main"
  "isoloom/isoloom-boxes/.github/workflows/unpublished.yml@refs/heads/main"
  "isoloom/isoloom-boxes/.github/workflows/try.yml@refs/heads/main"
)
ref=${GITHUB_WORKFLOW_REF:-}
event=${GITHUB_EVENT_NAME:-}
ok=false
for a in "${allowed[@]}"; do [ "$ref" = "$a" ] && ok=true; done
case "$event" in schedule | workflow_dispatch) ;; *) ok=false ;; esac
if [ "$ok" != true ]; then
  echo "::error::this runner only takes isoloom-boxes' release, unpublished and try workflows on main (got '$ref', event '$event')"
  exit 1
fi
echo "gate: $ref ($event)"
