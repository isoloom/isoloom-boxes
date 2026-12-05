# runners/gate.sh, for the Windows runner (runners/windows-hyperv.ps1): runs before every job
# it takes, and fails one that isn't isoloom-boxes' release, unpublished or try workflow on
# main, started by its schedule or by hand.
$allowed = @(
  "isoloom/isoloom-boxes/.github/workflows/release.yml@refs/heads/main",
  "isoloom/isoloom-boxes/.github/workflows/unpublished.yml@refs/heads/main",
  "isoloom/isoloom-boxes/.github/workflows/try.yml@refs/heads/main"
)
$ref = "$env:GITHUB_WORKFLOW_REF"
$eventName = "$env:GITHUB_EVENT_NAME"
if (($allowed -notcontains $ref) -or (@("schedule", "workflow_dispatch") -notcontains $eventName)) {
  Write-Output "::error::this runner only takes isoloom-boxes' release, unpublished and try workflows on main (got '$ref', event '$eventName')"
  exit 1
}
Write-Output "gate: $ref ($eventName)"
