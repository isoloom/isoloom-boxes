# Exact plugin versions: every build uses the same, and CI caches them keyed on this file, so
# a build downloads nothing from GitHub. Moving one: change its version here, then ./check.sh.
packer {
  required_version = ">= 1.11.0"
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = "= 1.1.8"
    }
    virtualbox = {
      source  = "github.com/hashicorp/virtualbox"
      version = "= 1.1.6"
    }
    vmware = {
      source  = "github.com/hashicorp/vmware"
      version = "= 2.1.7"
    }
    hyperv = {
      source  = "github.com/hashicorp/hyperv"
      version = "= 1.1.5"
    }
    parallels = {
      source  = "github.com/parallels/parallels"
      version = "= 1.2.8"
    }
    utm = {
      source  = "github.com/naveenrajm7/utm"
      version = "= 4.0.0"
    }
    vagrant = {
      source  = "github.com/hashicorp/vagrant"
      version = "= 1.1.7"
    }
  }
}
