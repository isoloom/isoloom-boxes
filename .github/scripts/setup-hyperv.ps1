# Sets up Hyper-V on a GitHub-hosted Windows Server runner, for .github/scripts/setup-runner.sh:
# Windows Server has no "Default Switch", so the VMs get an internal switch, NAT to the outside,
# and a DHCP server on it (the installers configure their network with DHCP). The runner is
# thrown away after the job, so its firewall is simply off on that switch: Packer's HTTP server
# and the DHCP server answer the VMs there.
#
#   powershell -File .github/scripts/setup-hyperv.ps1 -Switch isoloom
param([string]$Switch = "isoloom")
$ErrorActionPreference = "Stop"

$prefix = "192.168.240"
$interface = "vEthernet ($Switch)"

Start-Service vmms
if (-not (Get-VMSwitch -Name $Switch -ErrorAction SilentlyContinue)) {
  New-VMSwitch -Name $Switch -SwitchType Internal | Out-Null
}
if (-not (Get-NetIPAddress -InterfaceAlias $interface -IPAddress "$prefix.1" -ErrorAction SilentlyContinue)) {
  New-NetIPAddress -InterfaceAlias $interface -IPAddress "$prefix.1" -PrefixLength 24 | Out-Null
}
if (-not (Get-NetNat -Name $Switch -ErrorAction SilentlyContinue)) {
  New-NetNat -Name $Switch -InternalIPInterfaceAddressPrefix "$prefix.0/24" | Out-Null
}

Install-WindowsFeature DHCP -IncludeManagementTools | Out-Null
Start-Service DHCPServer
if (-not (Get-DhcpServerv4Scope -ScopeId "$prefix.0" -ErrorAction SilentlyContinue)) {
  Add-DhcpServerv4Scope -Name $Switch -StartRange "$prefix.100" -EndRange "$prefix.200" -SubnetMask 255.255.255.0
}
Set-DhcpServerv4OptionValue -ScopeId "$prefix.0" -Router "$prefix.1" -DnsServer 1.1.1.1, 8.8.8.8 -Force
Set-DhcpServerv4Binding -InterfaceAlias $interface -BindingState $true | Out-Null
Restart-Service DHCPServer

Set-NetFirewallProfile -All -DisabledInterfaceAliases $interface

Get-VMSwitch -Name $Switch | Format-Table -AutoSize Name, SwitchType
Get-NetIPAddress -InterfaceAlias $interface -AddressFamily IPv4 | Format-Table -AutoSize InterfaceAlias, IPAddress, PrefixLength
