# Run once as SYSTEM by SetupComplete.cmd, when Windows setup is done and before the first logon
# (autounattend.xml): the box's account settings and WinRM over HTTP with basic authentication, as
# Vagrant's Windows boxes answer. WinRM opens last, so Packer connects only once the rest is done;
# nothing before it may stop it from opening (a network still being identified, or none), since
# Packer would then wait for hours. Its log is C:\Windows\Temp\setup.log.
#
# A build's screenshots show only the screen, so files on the Public Desktop say, by their names,
# how far it got: setup-1-started.txt, setup-2-winrm.txt, then setup-3-done.txt with what Packer
# will find beside it, short because a desktop icon's name is cut after about 12 characters:
# L-, W-, N-, I-, B-, U-, TB-, TN- (at the end). setup-failed.log (this log) if it fails.
# cleanup.ps1 removes them all.
$ErrorActionPreference = "Stop"
# The screen stays on first, so the screenshots see the desktop.
powercfg /change monitor-timeout-ac 0
Start-Transcript -Path C:\Windows\Temp\setup.log -Append | Out-Null
$desktop = "C:\Users\Public\Desktop"
function Clear-Mark {
  Get-ChildItem "$desktop\*" -Include setup-*, L-*.txt, W-*.txt, N-*.txt, I-*.txt, B-*.txt, U-*.txt, T?-*.txt -Name -ErrorAction SilentlyContinue |
    ForEach-Object { Remove-Item (Join-Path $desktop $_) }
}
function Write-Mark([string]$Name, [string[]]$Detail = @()) {
  Clear-Mark
  Set-Content (Join-Path $desktop "setup-$Name.txt") (Get-Date -Format o)
  foreach ($d in $Detail) {
    $file = ($d -replace "[^A-Za-z0-9.,-]", "_") + ".txt"
    Set-Content (Join-Path $desktop $file) ""
  }
}
Write-Mark "1-started"
trap {
  Write-Warning "setup.ps1 failed: $_"
  Write-Warning $_.ScriptStackTrace
  Stop-Transcript | Out-Null
  Clear-Mark
  Copy-Item C:\Windows\Temp\setup.log (Join-Path $desktop setup-failed.log)
  exit 1
}

# The vagrant account, made by the answer file's oobeSystem pass: waited for, in case it isn't there
# yet.
$deadline = (Get-Date).AddMinutes(10)
while (-not (Get-LocalUser -Name vagrant -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 10
}

# The vagrant password never expires; no complexity rule stops "vagrant" being set again.
Set-LocalUser -Name vagrant -PasswordNeverExpires $true
secedit /export /cfg C:\Windows\Temp\sec.cfg | Out-Null
(Get-Content C:\Windows\Temp\sec.cfg) -replace 'PasswordComplexity = 1', 'PasswordComplexity = 0' | Set-Content C:\Windows\Temp\sec.cfg
secedit /configure /db C:\Windows\security\local.sdb /cfg C:\Windows\Temp\sec.cfg /areas SECURITYPOLICY | Out-Null
Remove-Item C:\Windows\Temp\sec.cfg

# Local administrators keep their full token over the network (WinRM as vagrant is elevated).
New-ItemProperty -Path HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System -Name LocalAccountTokenFilterPolicy -Value 1 -PropertyType DWord -Force | Out-Null

# No hibernation file, no sleep, no screen lock.
powercfg /hibernate off
powercfg /change standby-timeout-ac 0

# No prompt asking whether to be found on a new network.
New-Item -Path HKLM:\SYSTEM\CurrentControlSet\Control\Network\NewNetworkWindowOff -Force | Out-Null

# Every network private, as Vagrant's users expect of a box. Windows may still be identifying
# the network at first logon (its profile can't be changed then): wait for it a while, and go on
# without it; WinRM doesn't depend on it.
$deadline = (Get-Date).AddMinutes(5)
do {
  $profiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike "Identifying*" })
  if ($profiles) { break }
  Start-Sleep -Seconds 10
} while ((Get-Date) -lt $deadline)
try {
  $profiles | Set-NetConnectionProfile -NetworkCategory Private
} catch {
  Write-Warning "the network's profile stays as it is: $_"
}

Write-Mark "2-winrm"

# WinRM over HTTP, on whatever profile the network has, its port open on all of them.
Enable-PSRemoting -SkipNetworkProfileCheck -Force | Out-Null
Set-Item WSMan:\localhost\MaxTimeoutms 1800000 -Force
Set-Item WSMan:\localhost\Service\AllowUnencrypted $true -Force
Set-Item WSMan:\localhost\Service\Auth\Basic $true -Force
Set-Item WSMan:\localhost\Shell\MaxMemoryPerShellMB 2048 -Force
Set-Service -Name WinRM -StartupType Automatic
New-NetFirewallRule -DisplayName "WinRM HTTP" -Direction Inbound -Protocol TCP -LocalPort 5985 -Action Allow -Profile Any | Out-Null
Restart-Service WinRM

# What Packer will find, for a build that can't connect: whether 5985 listens (L-), the WinRM
# service (W-), the networks' categories (N-), the IPv4 addresses (I-), the service's Basic and
# AllowUnencrypted settings read back (B-, U-), and whether vagrant/vagrant logs on to WinRM here
# with Basic and with Negotiate (TB-, TN-: ok, or the HTTP status refusing it).
$listening = [bool](Get-NetTCPConnection -LocalPort 5985 -State Listen -ErrorAction SilentlyContinue)
$categories = (Get-NetConnectionProfile -ErrorAction SilentlyContinue).NetworkCategory -join ","
$addresses = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object IPAddress -ne "127.0.0.1").IPAddress -join ","
$basic = (Get-Item WSMan:\localhost\Service\Auth\Basic).Value
$unencrypted = (Get-Item WSMan:\localhost\Service\AllowUnencrypted).Value
$password = New-Object System.Security.SecureString
"vagrant".ToCharArray() | ForEach-Object { $password.AppendChar($_) }
$credential = New-Object System.Management.Automation.PSCredential("vagrant", $password)
$client = (Get-Item WSMan:\localhost\Client\AllowUnencrypted).Value
Set-Item WSMan:\localhost\Client\AllowUnencrypted $true -Force
$logon = foreach ($auth in "Basic", "Negotiate") {
  try {
    Test-WSMan -ComputerName localhost -Authentication $auth -Credential $credential -ErrorAction Stop | Out-Null
    "T$($auth[0])-ok"
  } catch {
    "T$($auth[0])-" + ([regex]::Match("$_", "\b[45]\d\d\b|Access is denied|0x\w+").Value)
  }
}
Set-Item WSMan:\localhost\Client\AllowUnencrypted $client -Force
Write-Mark "3-done" (@("L-$listening", "W-$((Get-Service WinRM).Status)", "N-$categories", "I-$addresses",
    "B-$basic", "U-$unencrypted") + $logon)
Stop-Transcript | Out-Null
