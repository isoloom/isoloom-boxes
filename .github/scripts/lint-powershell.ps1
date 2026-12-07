# PSScriptAnalyzer, at a pinned version, over every PowerShell script in the repository: fails
# on any warning or error. Run by lint.sh.
#
#   pwsh -File .github/scripts/lint-powershell.ps1 -Version 1.24.0
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = "Stop"

if (-not (Get-Module -ListAvailable PSScriptAnalyzer | Where-Object { "$($_.Version)" -eq $Version })) {
  # PSResourceGet where PowerShell has it (7.4 and newer), else PowerShellGet.
  if (Get-Command Install-PSResource -ErrorAction SilentlyContinue) {
    Install-PSResource PSScriptAnalyzer -Version $Version -Scope CurrentUser -Repository PSGallery -TrustRepository -Quiet
  } else {
    Install-Module PSScriptAnalyzer -RequiredVersion $Version -Scope CurrentUser -Force -Repository PSGallery
  }
}
Import-Module PSScriptAnalyzer -RequiredVersion $Version

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$found = Get-ChildItem -Recurse -File -Include *.ps1 (Join-Path $root .github), (Join-Path $root packer), (Join-Path $root runners) |
  ForEach-Object { Invoke-ScriptAnalyzer -Path $_.FullName -Severity Warning, Error }
if ($found) {
  $found | Format-Table -AutoSize RuleName, ScriptName, Line, Message | Out-String -Width 200 | Write-Output
  exit 1
}
Write-Output "PSScriptAnalyzer ${Version}: no findings"
