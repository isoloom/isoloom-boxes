# Sets up (or, with -Uninstall, removes) the windows-hyperv runner of manifest.json on this
# x86-64 Windows 10/11 Pro or Enterprise host: the hyperv amd64 builds.
#
#   runners\windows-hyperv.ps1              install and register (an elevated PowerShell)
#   runners\windows-hyperv.ps1 -Uninstall
#
# Installs with winget: Git (its bash runs the workflows' steps), Python 3, Vagrant (the try
# workflow), and the Windows ADK's Deployment Tools (oscdimg makes the answer CD). Enables
# Hyper-V if it isn't (a reboot, then run this again). Builds use Hyper-V's "Default Switch" (NAT and DHCP, on Windows 10/11
# only; elsewhere make a switch and set HYPERV_SWITCH for the runner: docs/runners.md).
#
# Isolation:
#   - the runner runs as a service under its own standard local account, isoloom-runner, in
#     Hyper-V Administrators (VMs, without being an administrator); its password is random,
#     known only to the service manager;
#   - that account is denied entry to your profile folder;
#   - a gate (runners\gate.ps1) runs before every job and fails it, before any of its steps
#     run, unless the job comes from isoloom-boxes' release, unpublished or try workflow on
#     main, started by the schedule or by hand. Only administrators can change it;
#   - it is registered on the repository only (not the organization), with the labels the
#     manifest's windows-hyperv runner asks for;
#   - the firewall lets in only TCP 8100-8199 (Packer's HTTP server: packer/sources.pkr.hcl),
#     and only from the Default Switch.
#
# The registration token is fetched with your gh login and never printed. The runner is
# GitHub's actions/runner release, checked against its published SHA-256.
param([switch]$Uninstall)
$ErrorActionPreference = "Stop"

$Repo = "isoloom/isoloom-boxes"
$Account = "isoloom-runner"
$Name = "isoloom-windows-hyperv"
$Labels = "isoloom-boxes,hyperv" # with the defaults: self-hosted, Windows, X64
$RunnerVersion = "2.338.2"
$RunnerSha256 = "a1f17aa987fc8158bc7521d284912267a0d01b7c2c4684b33c86783b5e8221cc"
$Dir = "C:\isoloom-runner"
$Gate = "$env:ProgramFiles\isoloom\runner-gate.ps1"
$FirewallRule = "isoloom-boxes: Packer HTTP from Hyper-V VMs"

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw "run it from an elevated PowerShell (Run as administrator)"
}
$OwnerProfile = $env:USERPROFILE

if ($Uninstall) {
  if (Test-Path "$Dir\config.cmd") {
    $env:ACTIONS_RUNNER_INPUT_TOKEN = gh api -X POST "repos/$Repo/actions/runners/remove-token" --jq .token
    Push-Location $Dir; & .\config.cmd remove; Pop-Location
    Remove-Item Env:\ACTIONS_RUNNER_INPUT_TOKEN
  }
  Remove-NetFirewallRule -DisplayName $FirewallRule -ErrorAction SilentlyContinue
  icacls $OwnerProfile /remove:d $Account | Out-Null
  if (Get-LocalUser $Account -ErrorAction SilentlyContinue) { Remove-LocalUser $Account }
  Remove-Item -Recurse -Force $Dir, (Split-Path $Gate) -ErrorAction SilentlyContinue
  "removed"
  return
}

# 0. Hyper-V.
$hv = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All
if ($hv.State -ne "Enabled") {
  Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All -NoRestart | Out-Null
  "Hyper-V is enabled: restart Windows, then run this again."
  return
}

# 1. The build tools, machine-wide.
winget install --exact --id Git.Git --scope machine --silent --accept-package-agreements --accept-source-agreements
winget install --exact --id Python.Python.3.13 --scope machine --silent --accept-package-agreements --accept-source-agreements --override "/quiet InstallAllUsers=1 PrependPath=1"
winget install --exact --id Hashicorp.Vagrant --scope machine --silent --accept-package-agreements --accept-source-agreements
winget install --exact --id Microsoft.WindowsADK --silent --accept-package-agreements --accept-source-agreements --override "/quiet /features OptionId.DeploymentTools"
$python = Get-ChildItem "$env:ProgramFiles\Python3*\python.exe" | Sort-Object FullName | Select-Object -Last 1
if (-not $python) { throw "Python wasn't installed under $env:ProgramFiles" }
# The workflows call python3, which a Windows install doesn't have.
Copy-Item $python.FullName (Join-Path $python.DirectoryName "python3.exe") -Force
$oscdimg = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg"
$path = [Environment]::GetEnvironmentVariable("Path", "Machine").Split(";")
foreach ($p in @("$env:ProgramFiles\Git\bin", $oscdimg)) {
  if ($path -notcontains $p) { $path += $p }
}
[Environment]::SetEnvironmentVariable("Path", ($path -join ";"), "Machine")

# 2. The account: standard, in Hyper-V Administrators, with a random password.
$bytes = New-Object byte[] 24
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
# Base64 of random bytes, with a symbol and a digit for Windows' complexity rule.
$password = New-Object Security.SecureString
foreach ($c in ([Convert]::ToBase64String($bytes) + "!7a").ToCharArray()) { $password.AppendChar($c) }
if (Get-LocalUser $Account -ErrorAction SilentlyContinue) {
  Set-LocalUser $Account -Password $password
} else {
  New-LocalUser $Account -Password $password -FullName "isoloom runner" -PasswordNeverExpires -UserMayNotChangePassword | Out-Null
}
$hvAdmins = (New-Object Security.Principal.SecurityIdentifier("S-1-5-32-578")).Translate([Security.Principal.NTAccount]).Value.Split("\")[-1]
if (-not (Get-LocalGroupMember $hvAdmins -Member $Account -ErrorAction SilentlyContinue)) {
  Add-LocalGroupMember $hvAdmins -Member $Account
}

# 3. It can't enter your profile folder.
icacls $OwnerProfile /deny "${Account}:(OI)(CI)(RX)" | Out-Null

# 4. The gate, writable by administrators only.
New-Item -ItemType Directory -Force (Split-Path $Gate) | Out-Null
Copy-Item (Join-Path $PSScriptRoot "gate.ps1") $Gate -Force

# 5. The firewall: Packer's HTTP ports, from the Default Switch only.
$switchIf = Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias "vEthernet (Default Switch)" -ErrorAction SilentlyContinue
if (-not $switchIf) { Write-Warning "no Default Switch: make a switch, set HYPERV_SWITCH (docs/runners.md) and open TCP 8100-8199 from it" }
Remove-NetFirewallRule -DisplayName $FirewallRule -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName $FirewallRule -Direction Inbound -Protocol TCP -LocalPort 8100-8199 `
  -InterfaceAlias "vEthernet (Default Switch)" -Action Allow -Profile Any | Out-Null

# 6. The runner, checked against its SHA-256.
if (-not (Test-Path "$Dir\run.cmd")) {
  New-Item -ItemType Directory -Force $Dir | Out-Null
  $zip = Join-Path $env:TEMP "actions-runner-win-x64-$RunnerVersion.zip"
  Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/actions/runner/releases/download/v$RunnerVersion/actions-runner-win-x64-$RunnerVersion.zip" -OutFile $zip
  if ((Get-FileHash -Algorithm SHA256 $zip).Hash -ne $RunnerSha256) { throw "the runner's SHA-256 doesn't match" }
  Expand-Archive $zip -DestinationPath $Dir -Force
  Remove-Item $zip
}
Set-Content -Path "$Dir\.env" -Value "ACTIONS_RUNNER_HOOK_JOB_STARTED=$Gate"
icacls $Dir /grant "${Account}:(OI)(CI)M" | Out-Null

# 7. Registration, on the repository only, as a service under the account.
if (-not (Test-Path "$Dir\.runner")) {
  $env:ACTIONS_RUNNER_INPUT_TOKEN = gh api -X POST "repos/$Repo/actions/runners/registration-token" --jq .token
  $plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($password))
  Push-Location $Dir
  & .\config.cmd --unattended --url "https://github.com/$Repo" --name $Name --labels $Labels `
    --work _work --replace --runasservice --windowslogonaccount ".\$Account" --windowslogonpassword $plain
  Pop-Location
  Remove-Item Env:\ACTIONS_RUNNER_INPUT_TOKEN
  $plain = $null
}

""
"Registered as $Name, running as a service under $Account."
"Left to do: add windows-hyperv to the repository's BOX_RUNNERS variable."
