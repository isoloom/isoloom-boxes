# One source per hypervisor. Each takes the box's ISO (checked against its pinned checksum),
# types the installer's boot command, and waits for SSH (Linux) or WinRM (Windows).

source "qemu" "vm" {
  iso_urls         = var.iso_urls
  iso_checksum     = var.iso_checksum
  output_directory = "${local.work}/qemu"
  vm_name          = "${var.box}.qcow2"
  format           = "qcow2"
  disk_size        = "${local.disk}M"
  disk_compression = true
  memory           = local.memory
  cpus             = var.cpus
  headless         = var.headless
  accelerator      = var.qemu_accelerator

  qemu_binary  = local.arm ? "qemu-system-aarch64" : "qemu-system-x86_64"
  machine_type = local.arm ? "virt" : "pc"
  # The host's CPU (emulated: every feature QEMU has), never QEMU's baseline qemu64: Rocky 9
  # needs x86-64-v2 and Rocky 10 x86-64-v3, whose kernels don't boot without them.
  cpu_model         = var.qemu_accelerator == "tcg" ? "max" : "host"
  efi_boot          = local.arm
  efi_firmware_code = local.arm ? var.efi_firmware_code : null
  efi_firmware_vars = local.arm ? var.efi_firmware_vars : null
  cdrom_interface   = local.arm ? "virtio-scsi" : null
  qemuargs          = local.arm ? local.qemu_arm_args : null
  # Windows has no virtio drivers on Microsoft's media: IDE, and e1000e (Server 2022 and newer
  # dropped the e1000's driver); the box's Vagrantfile sets the same for vagrant-libvirt.
  disk_interface = local.windows ? "ide" : "virtio"
  net_device     = local.windows ? "e1000e" : "virtio-net"

  http_content     = local.http_content
  cd_content       = local.cd_content
  cd_label         = "cidata"
  boot_wait        = local.boot_wait
  boot_command     = local.boot_command
  communicator     = local.communicator
  ssh_username     = "vagrant"
  ssh_password     = "vagrant"
  ssh_timeout      = "2h"
  winrm_username   = "vagrant"
  winrm_password   = "vagrant"
  winrm_use_ntlm   = true
  winrm_timeout    = "90m"
  shutdown_command = local.shutdown_command
  shutdown_timeout = "30m"
}

source "virtualbox-iso" "vm" {
  iso_urls                  = var.iso_urls
  iso_checksum              = var.iso_checksum
  output_directory          = "${local.work}/virtualbox"
  vm_name                   = var.box
  guest_os_type             = local.guest.virtualbox
  disk_size                 = local.disk
  hard_drive_interface      = "sata"
  hard_drive_discard        = true
  memory                    = local.memory
  cpus                      = var.cpus
  headless                  = var.headless
  firmware                  = local.efi ? "efi" : "bios"
  gfx_controller            = "vboxsvga"
  gfx_vram_size             = 33
  guest_additions_mode      = local.windows ? "attach" : (var.family == "alpine" ? "disable" : "upload")
  guest_additions_path      = "/tmp/VBoxGuestAdditions.iso"
  guest_additions_interface = "sata"
  # Every CD on the SATA (AHCI) controller too: Arch's kernel locks up resetting the IDE one.
  iso_interface   = "sata"
  sata_port_count = 4
  # The host's I/O cache on the SATA controller: without it, on a hosted runner's slow nested
  # disk, Windows' storahci timed out and reset the controller (event 129) and never got its
  # disk back, a black screen at "Getting ready" for good.
  vboxmanage = [
    ["modifyvm", "{{ .Name }}", "--audio-enabled", "off"],
    ["modifyvm", "{{ .Name }}", "--nat-localhostreachable1", "on"],
    ["storagectl", "{{ .Name }}", "--name", "SATA Controller", "--hostiocache", "on"],
  ]

  http_content     = local.http_content
  cd_content       = local.cd_content
  cd_label         = "cidata"
  boot_wait        = local.boot_wait
  boot_command     = local.boot_command
  communicator     = local.communicator
  ssh_username     = "vagrant"
  ssh_password     = "vagrant"
  ssh_timeout      = "2h"
  winrm_username   = "vagrant"
  winrm_password   = "vagrant"
  winrm_use_ntlm   = true
  winrm_timeout    = "90m"
  shutdown_command = local.shutdown_command
  shutdown_timeout = "30m"
}

source "vmware-iso" "vm" {
  iso_urls             = var.iso_urls
  iso_checksum         = var.iso_checksum
  output_directory     = "${local.work}/vmware"
  vm_name              = var.box
  guest_os_type        = local.guest.vmware
  version              = local.arm ? 20 : 19
  firmware             = local.efi ? "efi" : "bios"
  disk_size            = local.disk
  disk_adapter_type    = local.arm ? "nvme" : (local.windows ? "lsisas1068" : "pvscsi")
  disk_type_id         = 0
  network_adapter_type = local.arm ? "e1000e" : (local.windows ? "e1000e" : "vmxnet3")
  cdrom_adapter_type   = local.arm ? "sata" : "ide"
  usb                  = true
  memory               = local.memory
  cpus                 = var.cpus
  headless             = var.headless
  tools_mode           = local.windows ? "upload" : null
  tools_upload_flavor  = local.windows ? "windows" : null
  tools_upload_path    = local.windows ? "C:/Windows/Temp/vmware-tools.iso" : null
  vmx_data = local.arm ? {
    "usb_xhci.present" = "TRUE"
  } : {}
  vmx_remove_ethernet_interfaces = true

  http_content     = local.http_content
  cd_content       = local.cd_content
  cd_label         = "cidata"
  boot_wait        = local.boot_wait
  boot_command     = local.boot_command
  communicator     = local.communicator
  ssh_username     = "vagrant"
  ssh_password     = "vagrant"
  ssh_timeout      = "2h"
  winrm_username   = "vagrant"
  winrm_password   = "vagrant"
  winrm_use_ntlm   = true
  winrm_timeout    = "90m"
  shutdown_command = local.shutdown_command
  shutdown_timeout = "30m"
}

source "hyperv-iso" "vm" {
  iso_urls              = var.iso_urls
  iso_checksum          = var.iso_checksum
  output_directory      = "${local.work}/hyperv"
  vm_name               = var.box
  generation            = 1
  disk_size             = local.disk
  memory                = local.memory
  cpus                  = var.cpus
  headless              = var.headless
  switch_name           = var.hyperv_switch
  enable_dynamic_memory = false
  guest_additions_mode  = "disable"
  # The ports Packer's HTTP server may take: the runner's firewall lets the VMs reach these
  # (runners/windows-hyperv.ps1).
  http_port_min = 8100
  http_port_max = 8199

  http_content     = local.http_content_hyperv
  cd_content       = local.cd_content
  cd_label         = "cidata"
  boot_wait        = local.boot_wait
  boot_command     = local.boot_command
  communicator     = local.communicator
  ssh_username     = "vagrant"
  ssh_password     = "vagrant"
  ssh_timeout      = "2h"
  winrm_username   = "vagrant"
  winrm_password   = "vagrant"
  winrm_use_ntlm   = true
  winrm_timeout    = "90m"
  shutdown_command = local.shutdown_command
  shutdown_timeout = "30m"
}

source "parallels-iso" "vm" {
  iso_urls                   = var.iso_urls
  iso_checksum               = var.iso_checksum
  output_directory           = "${local.work}/parallels"
  vm_name                    = var.box
  guest_os_type              = local.guest.parallels
  disk_size                  = local.disk
  memory                     = local.memory
  cpus                       = var.cpus
  parallels_tools_flavor     = local.windows ? "win" : (local.arm ? "lin-arm" : "lin")
  parallels_tools_mode       = local.windows ? "attach" : (var.family == "alpine" ? "disable" : "upload")
  parallels_tools_guest_path = "/tmp/prl-tools.iso"
  prlctl_version_file        = ".prlctl_version"

  http_content     = local.http_content
  cd_content       = local.cd_content
  cd_label         = "cidata"
  boot_wait        = local.boot_wait
  boot_command     = local.boot_command
  communicator     = local.communicator
  ssh_username     = "vagrant"
  ssh_password     = "vagrant"
  ssh_timeout      = "2h"
  winrm_username   = "vagrant"
  winrm_password   = "vagrant"
  winrm_use_ntlm   = true
  winrm_timeout    = "90m"
  shutdown_command = local.shutdown_command
  shutdown_timeout = "30m"
}

# UTM (Apple Silicon): QEMU with Apple's hypervisor, driven through UTM's AppleScript, so the
# build needs a desktop session that lets the runner control UTM (runners/mac-arm64.sh). The
# boot command is typed over the plugin's VNC server; the plugin's pauses for a person (add a
# display, confirm the boot, before export) are off, so it builds unattended.
source "utm-iso" "vm" {
  iso_urls              = var.iso_urls
  iso_checksum          = var.iso_checksum
  output_directory      = "${local.work}/utm"
  vm_name               = var.box
  vm_arch               = local.arm ? "aarch64" : "x86_64"
  vm_backend            = "qemu"
  hypervisor            = local.arm
  uefi_boot             = local.efi
  disk_size             = local.disk
  hard_drive_interface  = "virtio"
  display_hardware_type = local.arm ? "virtio-gpu-pci" : "virtio-vga"
  display_nopause       = true
  boot_nopause          = true
  export_nopause        = true
  memory                = local.memory
  cpus                  = var.cpus

  http_content     = local.http_content
  cd_content       = local.cd_content
  cd_label         = "cidata"
  boot_wait        = local.boot_wait
  boot_command     = local.boot_command
  communicator     = local.communicator
  ssh_username     = "vagrant"
  ssh_password     = "vagrant"
  ssh_timeout      = "2h"
  winrm_username   = "vagrant"
  winrm_password   = "vagrant"
  winrm_use_ntlm   = true
  winrm_timeout    = "90m"
  shutdown_command = local.shutdown_command
  shutdown_timeout = "30m"
}
