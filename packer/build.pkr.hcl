# Two builds over the same sources: `linux` and `windows` (they provision differently).
# tools/build.py runs one source of one of them: -only=linux.qemu.vm

locals {
  sources = [
    "source.qemu.vm",
    "source.virtualbox-iso.vm",
    "source.vmware-iso.vm",
    "source.hyperv-iso.vm",
    "source.parallels-iso.vm",
    "source.utm-iso.vm",
  ]
  sudo = "echo 'vagrant' | {{ .Vars }} sudo -S -E sh -eu '{{ .Path }}'"
}

build {
  name    = "linux"
  sources = local.sources

  provisioner "file" {
    source      = "${path.root}/files/vagrant.pub"
    destination = "/tmp/vagrant.pub"
  }

  provisioner "shell" {
    execute_command   = local.sudo
    expect_disconnect = true
    environment_vars  = ["FAMILY=${var.family}", "ARCH=${var.arch}"]
    scripts = [
      "${path.root}/scripts/linux/vagrant.sh",
      "${path.root}/scripts/linux/guest-tools.sh",
    ]
  }

  provisioner "shell" {
    execute_command  = local.sudo
    pause_before     = "10s"
    environment_vars = ["FAMILY=${var.family}", "ARCH=${var.arch}"]
    scripts          = ["${path.root}/scripts/linux/cleanup.sh"]
  }

  post-processor "vagrant" {
    except               = ["utm-iso.vm"]
    output               = "${local.boxes}/{{ .Provider }}-${var.arch}.box"
    architecture         = var.arch
    compression_level    = 6
    vagrantfile_template = local.vagrantfile
  }

  post-processor "utm-vagrant" {
    only                 = ["utm-iso.vm"]
    output               = "${local.boxes}/utm-${var.arch}.box"
    architecture         = var.arch
    compression_level    = 6
    vagrantfile_template = local.vagrantfile
  }
}

build {
  name    = "windows"
  sources = local.sources

  provisioner "powershell" {
    scripts = ["${path.root}/scripts/windows/guest-tools.ps1"]
  }

  provisioner "windows-restart" {
    restart_timeout = "30m"
  }

  provisioner "powershell" {
    scripts = ["${path.root}/scripts/windows/cleanup.ps1"]
  }

  post-processor "vagrant" {
    except               = ["utm-iso.vm"]
    output               = "${local.boxes}/{{ .Provider }}-${var.arch}.box"
    architecture         = var.arch
    compression_level    = 6
    vagrantfile_template = local.vagrantfile
  }
}
