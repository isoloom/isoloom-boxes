packer {
  required_version = ">= 1.11.0"
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = "~> 1.1"
    }
    virtualbox = {
      source  = "github.com/hashicorp/virtualbox"
      version = "~> 1.1"
    }
    vmware = {
      source  = "github.com/hashicorp/vmware"
      version = "~> 2.1"
    }
    hyperv = {
      source  = "github.com/hashicorp/hyperv"
      version = "~> 1.1"
    }
    parallels = {
      source  = "github.com/parallels/parallels"
      version = "~> 1.2"
    }
    utm = {
      source  = "github.com/naveenrajm7/utm"
      version = "~> 4.0"
    }
    vagrant = {
      source  = "github.com/hashicorp/vagrant"
      version = "~> 1.1"
    }
  }
}
