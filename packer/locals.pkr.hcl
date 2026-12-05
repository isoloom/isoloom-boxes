locals {
  windows = var.family == "windows"
  arm     = var.arch == "arm64"
  # amd64 boots BIOS on every hypervisor (one boot command per installer, no firmware to ship
  # in the box); arm64 has UEFI only.
  efi = local.arm

  memory = var.memory > 0 ? var.memory : (local.windows ? 4096 : 2048)
  disk   = var.disk_size > 0 ? var.disk_size : (local.windows ? 81920 : (var.family == "kali" ? 61440 : 40960))
  work   = "${var.output_dir}/work/${var.box}-${var.arch}"
  boxes  = "${var.output_dir}/${var.box}"

  http = "http://{{ .HTTPIP }}:{{ .HTTPPort }}"

  # The installers' answers, served over Packer's HTTP server (Linux) or on a CD (Windows).
  vagrant_keys = trimspace(file("${path.root}/files/vagrant.pub"))
  http_content = {
    debian = { "/preseed.cfg" = templatefile("${path.root}/http/preseed.cfg.pkrtpl", { kali = false }) }
    kali   = { "/preseed.cfg" = templatefile("${path.root}/http/preseed.cfg.pkrtpl", { kali = true }) }
    ubuntu = {
      "/user-data" = templatefile("${path.root}/http/user-data.pkrtpl", { keys = split("\n", local.vagrant_keys) })
      "/meta-data" = ""
    }
    alpine = {
      "/alpine.sh" = templatefile("${path.root}/http/alpine.sh.pkrtpl", { keys = local.vagrant_keys })
    }
    windows = {}
  }[var.family]

  cd_content = local.windows ? {
    "autounattend.xml" = templatefile("${path.root}/windows/autounattend.xml.pkrtpl", {
      image       = var.windows_image
      windows_11  = var.windows_guest == "11"
    })
    "setup.ps1" = file("${path.root}/windows/setup.ps1")
  } : {}

  # Debian's installer (Debian and Kali): the kernel and initrd on the ISO, booted with the
  # preseed's URL. On BIOS, isolinux's boot: prompt (Esc leaves its menu); on UEFI, GRUB's
  # command line.
  di_kernel = local.arm ? "/install.a64/vmlinuz" : "/install.amd/vmlinuz"
  di_initrd = local.arm ? "/install.a64/initrd.gz" : "/install.amd/initrd.gz"
  # net.ifnames=0 (also after ---, which the installed system keeps): the first NIC is eth0 on
  # every hypervisor, whatever bus it sits on (vagrant-qemu's arm64 NIC isn't PCI, Packer's is).
  di_args = "auto=true priority=critical url=${local.http}/preseed.cfg hostname=vagrant domain=vagrantup.com net.ifnames=0 biosdevname=0 --- net.ifnames=0 biosdevname=0"
  boot_command = {
    debian  = local.efi ? local.di_grub : local.di_isolinux
    kali    = local.efi ? local.di_grub : local.di_isolinux
    ubuntu  = ["<wait5>c<wait2>", "linux /casper/vmlinuz autoinstall 'ds=nocloud;s=${local.http}/' ---<enter><wait2>", "initrd /casper/initrd<enter><wait2>", "boot<enter>"]
    alpine  = ["<wait45>root<enter><wait5>", "ifconfig eth0 up && udhcpc -i eth0 && wget -qO /tmp/alpine.sh ${local.http}/alpine.sh && sh /tmp/alpine.sh<enter>"]
    windows = ["<spacebar><wait><spacebar><wait><spacebar>"]
  }[var.family]
  di_isolinux = ["<wait5><esc><wait2>", "${local.di_kernel} initrd=${local.di_initrd} ${local.di_args}<enter>"]
  di_grub     = ["<wait5>c<wait2>", "linux ${local.di_kernel} ${local.di_args}<enter><wait2>", "initrd ${local.di_initrd}<enter><wait2>", "boot<enter>"]
  boot_wait   = local.windows ? "2s" : "5s"

  # Linux: SSH as vagrant (the installers set the password `vagrant`, the provisioners install
  # Vagrant's insecure keys). Windows: WinRM over HTTP, set up by setup.ps1.
  communicator     = local.windows ? "winrm" : "ssh"
  shutdown_command = local.windows ? "shutdown /s /t 5 /f /d p:4:1 /c \"Packer shutdown\"" : "sudo poweroff"

  guest = {
    virtualbox = local.windows ? lookup({ "server-2019" = "Windows2019_64", "server-2022" = "Windows2022_64", "server-2025" = "Windows2025_64", "11" = "Windows11_64" }, var.windows_guest, "Windows10_64") : lookup({ debian = "Debian_64", kali = "Debian_64", ubuntu = "Ubuntu_64" }, var.family, "Linux26_64")
    vmware     = local.windows ? lookup({ "server-2019" = "windows2019srv-64", "server-2022" = "windows2019srvnext-64", "server-2025" = "windows2022srvnext-64", "11" = "windows11-64" }, var.windows_guest, "windows9-64") : (local.arm ? "arm-other6xlinux-64" : "other6xlinux-64")
    parallels  = lookup({ debian = "debian", kali = "debian", ubuntu = "ubuntu", windows = "win-2019" }, var.family, "linux")
  }

  # QEMU on arm64 has no default display or keyboard: give it both (Packer types the boot
  # command over VNC), and the CD on virtio-scsi (naming -device here replaces Packer's own
  # device list, so the CD's devices are named too; the disk is a virtio -drive, the network
  # device Packer adds back).
  qemu_arm_args = [
    ["-device", "virtio-scsi-pci,id=scsi0"],
    ["-device", "scsi-cd,bus=scsi0.0,drive=cdrom0"],
    ["-device", "virtio-gpu-pci"],
    ["-device", "qemu-xhci"],
    ["-device", "usb-kbd"],
    ["-device", "usb-tablet"],
  ]

  vagrantfile = "${path.root}/vagrantfiles/${local.windows ? "windows" : "linux"}.rb"
}
