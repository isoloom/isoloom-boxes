locals {
  windows = var.family == "windows"
  arm     = var.arch == "arm64"
  # amd64 boots BIOS on every hypervisor (one boot command per installer, no firmware to ship
  # in the box); arm64 has UEFI only.
  efi = local.arm

  anaconda = contains(["fedora", "rocky"], var.family)
  memory   = var.memory > 0 ? var.memory : (local.windows ? 4096 : (local.anaconda ? 3072 : 2048))
  disk     = var.disk_size > 0 ? var.disk_size : (local.windows ? 81920 : (var.family == "kali" ? 61440 : 40960))
  work     = "${var.output_dir}/work/${var.box}-${var.arch}"
  boxes    = "${var.output_dir}/${var.box}"

  http = "http://{{ .HTTPIP }}:{{ .HTTPPort }}"

  # The installers' answers, served over Packer's HTTP server (Linux) or on a CD (Windows). The
  # Hyper-V build's also install Hyper-V's daemons: Packer finds the VM's address through them.
  vagrant_keys = trimspace(file("${path.root}/files/vagrant.pub"))
  answers = { for hyperv in [false, true] : (hyperv ? "hyperv" : "plain") => {
    debian = { "/preseed.cfg" = templatefile("${path.root}/http/preseed.cfg.pkrtpl", { kali = false, hyperv = hyperv }) }
    kali   = { "/preseed.cfg" = templatefile("${path.root}/http/preseed.cfg.pkrtpl", { kali = true, hyperv = hyperv }) }
    ubuntu = {
      "/user-data" = templatefile("${path.root}/http/user-data.pkrtpl", { keys = split("\n", local.vagrant_keys), hyperv = hyperv })
      "/meta-data" = ""
    }
    alpine = {
      "/alpine.sh" = templatefile("${path.root}/http/alpine.sh.pkrtpl", { keys = local.vagrant_keys, hyperv = hyperv })
    }
    fedora  = { "/ks.cfg" = templatefile("${path.root}/http/ks.cfg.pkrtpl", merge(local.kickstart.fedora, { hyperv = hyperv })) }
    rocky   = { "/ks.cfg" = templatefile("${path.root}/http/ks.cfg.pkrtpl", merge(local.kickstart.rocky, { hyperv = hyperv })) }
    arch    = { "/arch.sh" = templatefile("${path.root}/http/arch.sh.pkrtpl", { hyperv = hyperv }) }
    windows = {}
  }[var.family] }
  http_content        = local.answers.plain
  http_content_hyperv = local.answers.hyperv

  # The mirrors Anaconda installs from: the release's own repositories, then its updates.
  rpm_arch = local.arm ? "aarch64" : "x86_64"
  kickstart = {
    fedora = {
      mirrorlist = "https://mirrors.fedoraproject.org/mirrorlist?repo=fedora-${var.os_version}&arch=${local.rpm_arch}"
      repos      = { updates = "https://mirrors.fedoraproject.org/mirrorlist?repo=updates-released-f${var.os_version}&arch=${local.rpm_arch}" }
    }
    rocky = {
      mirrorlist = "https://mirrors.rockylinux.org/mirrorlist?arch=${local.rpm_arch}&repo=BaseOS-${var.os_version}"
      repos      = { AppStream = "https://mirrors.rockylinux.org/mirrorlist?arch=${local.rpm_arch}&repo=AppStream-${var.os_version}" }
    }
  }

  cd_content = local.windows ? {
    "autounattend.xml" = templatefile("${path.root}/windows/autounattend.xml.pkrtpl", {
      image      = var.windows_image
      windows_11 = var.windows_guest == "11"
    })
    "setup.ps1"         = file("${path.root}/windows/setup.ps1")
    "SetupComplete.cmd" = file("${path.root}/windows/SetupComplete.cmd")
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
    alpine  = [local.alpine_login, "ifconfig eth0 up && udhcpc -i eth0 && wget -qO /tmp/alpine.sh ${local.http}/alpine.sh && sh /tmp/alpine.sh<enter>"]
    fedora  = local.anaconda_grub
    rocky   = local.efi || var.bios_bootloader == "grub" ? local.anaconda_grub : local.anaconda_isolinux
    arch    = ["<enter><wait90>", "curl -fsSo /tmp/arch.sh ${local.http}/arch.sh && bash /tmp/arch.sh<enter>"]
    windows = ["<spacebar><wait><spacebar><wait><spacebar>"]
  }[var.family]
  # Alpine's root login. On arm64 on tty2 first: the console's screen also has a getty on tty0
  # (the kernel's console), where root needs a password, and "root" was typed into that one.
  alpine_login = var.arch == "arm64" ? "<wait60><leftAltOn><f2><leftAltOff><wait3>root<enter><wait5>" : "<wait45>root<enter><wait5>"
  di_isolinux  = ["<wait5><esc><wait2>", "${local.di_kernel} initrd=${local.di_initrd} ${local.di_args}<enter>"]
  di_grub      = ["<wait5>c<wait2>", "linux ${local.di_kernel} ${local.di_args}<enter><wait2>", "initrd ${local.di_initrd}<enter><wait2>", "boot<enter>"]
  # Anaconda's kernel and initrd on the ISO, booted with the kickstart's URL. On GRUB (BIOS and
  # UEFI), its command line; on isolinux (Rocky 9's BIOS), its boot: prompt, whose `linux` entry
  # already names the ISO's label.
  anaconda_args     = "inst.text inst.ks=${local.http}/ks.cfg net.ifnames=0 biosdevname=0"
  anaconda_grub     = ["<wait5>c<wait2>", "linux /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=${var.iso_label} ${local.anaconda_args}<enter><wait2>", "initrd /images/pxeboot/initrd.img<enter><wait2>", "boot<enter>"]
  anaconda_isolinux = ["<wait5><esc><wait2>", "linux ${local.anaconda_args}<enter>"]
  boot_wait         = local.windows ? "2s" : "5s"

  # Linux: SSH as vagrant (the installers set the password `vagrant`, the provisioners install
  # Vagrant's insecure keys). Windows: WinRM over HTTP, set up by setup.ps1, logged on to with
  # NTLM (Negotiate, as Vagrant's own WinRM does): Basic got only 401s.
  communicator     = local.windows ? "winrm" : "ssh"
  shutdown_command = local.windows ? "shutdown /s /t 5 /f /d p:4:1 /c \"Packer shutdown\"" : "sudo poweroff"

  guest = {
    virtualbox = local.windows ? lookup({ "server-2019" = "Windows2019_64", "server-2022" = "Windows2022_64", "server-2025" = "Windows2025_64", "11" = "Windows11_64" }, var.windows_guest, "Windows10_64") : lookup({ debian = "Debian_64", kali = "Debian_64", ubuntu = "Ubuntu_64", fedora = "Fedora_64", rocky = "RedHat_64", arch = "ArchLinux_64" }, var.family, "Linux26_64")
    vmware     = local.windows ? lookup({ "server-2019" = "windows2019srv-64", "server-2022" = "windows2019srvnext-64", "server-2025" = "windows2022srvnext-64", "11" = "windows11-64" }, var.windows_guest, "windows9-64") : (local.arm ? "arm-other6xlinux-64" : "other6xlinux-64")
    parallels  = lookup({ debian = "debian", kali = "debian", ubuntu = "ubuntu", fedora = "fedora-core", rocky = "rhel", windows = "win-2019" }, var.family, "linux")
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
