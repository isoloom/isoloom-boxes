# The hypervisor's guest tools, for the builder this box is made with (PACKER_BUILDER_TYPE, set
# by Packer): VirtualBox's Guest Additions from the ISO Packer attaches, VMware Tools from the
# ISO Packer uploads. Hyper-V's integration services are built into Windows; the libvirt box
# runs on IDE and e1000, which Windows drives itself.
$ErrorActionPreference = "Stop"

switch ($env:PACKER_BUILDER_TYPE) {
  "virtualbox-iso" {
    $drive = Get-Volume | Where-Object { $_.DriveType -eq "CD-ROM" -and $_.DriveLetter } |
      Where-Object { Test-Path "$($_.DriveLetter):\VBoxWindowsAdditions.exe" } | Select-Object -First 1
    if (-not $drive) { throw "the Guest Additions CD isn't attached" }
    $d = "$($drive.DriveLetter):"
    Get-ChildItem "$d\cert\vbox*.cer" | ForEach-Object { & "$d\cert\VBoxCertUtil.exe" add-trusted-publisher $_.FullName --root $_.FullName }
    Start-Process -Wait -FilePath "$d\VBoxWindowsAdditions.exe" -ArgumentList "/S"
  }
  "vmware-iso" {
    $iso = "C:\Windows\Temp\vmware-tools.iso"
    $image = Mount-DiskImage -ImagePath $iso -PassThru
    $d = ($image | Get-Volume).DriveLetter
    Start-Process -Wait -FilePath "${d}:\setup64.exe" -ArgumentList '/s /v "/qn REBOOT=R"'
    Dismount-DiskImage -ImagePath $iso | Out-Null
    Remove-Item $iso
  }
  default {
    Write-Output "no guest tools to install on $($env:PACKER_BUILDER_TYPE)"
  }
}
