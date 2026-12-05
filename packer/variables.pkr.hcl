# The box and its media come from manifest.json: tools/build.py writes them into a var file, so
# run builds through it rather than by hand.

variable "box" {
  type        = string
  description = "The box's short name in manifest.json (debian-13)."
}

variable "family" {
  type        = string
  description = "How the OS installs: debian, kali, ubuntu, alpine, fedora, rocky, arch or windows."
  validation {
    condition     = contains(["debian", "kali", "ubuntu", "alpine", "fedora", "rocky", "arch", "windows"], var.family)
    error_message = "The family is one of debian, kali, ubuntu, alpine, fedora, rocky, arch, windows."
  }
}

variable "os_version" {
  type        = string
  default     = ""
  description = "Fedora's release (45) or Rocky's major version (10): the mirrors Anaconda installs from."
}

variable "iso_label" {
  type        = string
  default     = ""
  description = "The ISO's volume label, by which Anaconda (Fedora, Rocky) finds its own files."
}

variable "bios_bootloader" {
  type        = string
  default     = "grub"
  description = "What boots the amd64 ISO on BIOS: grub, or isolinux (Rocky 9)."
}

variable "arch" {
  type = string
  validation {
    condition     = contains(["amd64", "arm64"], var.arch)
    error_message = "The architecture is amd64 or arm64."
  }
}

variable "iso_urls" {
  type        = list(string)
  description = "The ISO's URLs, tried in order (a release's folder, then its archive)."
}

variable "iso_checksum" {
  type        = string
  description = "sha256:<hex> or sha512:<hex>, pinned in manifest.json after checking upstream's signature."
}

variable "windows_image" {
  type        = string
  default     = ""
  description = "The name of the install.wim image Windows Setup installs (\"Windows Server 2025 SERVERSTANDARDCORE\"); empty: the ISO's only image."
}

variable "windows_guest" {
  type        = string
  default     = ""
  description = "server-2019, server-2022, server-2025 or 11: picks each hypervisor's guest OS type."
}

variable "output_dir" {
  type    = string
  default = "output"
}

variable "cpus" {
  type    = number
  default = 2
}

variable "memory" {
  type        = number
  default     = 0
  description = "MB during the build; 0: 2048 for Linux, 4096 for Windows."
}

variable "disk_size" {
  type        = number
  default     = 0
  description = "MB; 0: 40 GB for Linux, 60 GB for Kali, 80 GB for Windows (thin-provisioned)."
}

variable "headless" {
  type    = bool
  default = true
}

variable "qemu_accelerator" {
  type        = string
  default     = "kvm"
  description = "kvm on Linux, hvf on macOS, tcg to emulate (slow)."
}

variable "efi_firmware_code" {
  type        = string
  default     = ""
  description = "QEMU's UEFI code for arm64 (/usr/share/AAVMF/AAVMF_CODE.fd, /opt/homebrew/share/qemu/edk2-aarch64-code.fd)."
}

variable "efi_firmware_vars" {
  type        = string
  default     = ""
  description = "QEMU's UEFI variables template for arm64 (/usr/share/AAVMF/AAVMF_VARS.fd, /opt/homebrew/share/qemu/edk2-arm-vars.fd)."
}

variable "hyperv_switch" {
  type    = string
  default = "Default Switch"
}
