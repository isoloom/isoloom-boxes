# Run once at the vagrant user's first logon (autounattend.xml): the box's account settings and
# WinRM over HTTP with basic authentication, as Vagrant's Windows boxes answer. WinRM opens last,
# so Packer connects only once the rest is done.
$ErrorActionPreference = "Stop"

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
powercfg /change monitor-timeout-ac 0
powercfg /change standby-timeout-ac 0

# Every network private, so the WinRM rule applies to it.
Get-NetConnectionProfile | Set-NetConnectionProfile -NetworkCategory Private
New-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Network\NewNetworkWindowOff" -Force -ErrorAction SilentlyContinue | Out-Null

winrm quickconfig -q -force
winrm set winrm/config '@{MaxTimeoutms="1800000"}'
winrm set winrm/config/service '@{AllowUnencrypted="true"}'
winrm set winrm/config/service/auth '@{Basic="true"}'
winrm set winrm/config/winrs '@{MaxMemoryPerShellMB="2048"}'
Set-Service -Name WinRM -StartupType Automatic
netsh advfirewall firewall add rule name="WinRM HTTP" dir=in action=allow protocol=TCP localport=5985 | Out-Null
Restart-Service WinRM
