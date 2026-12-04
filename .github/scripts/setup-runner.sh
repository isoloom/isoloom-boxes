#!/bin/bash
# Sets up a GitHub-hosted Ubuntu runner for one Vagrant provider, to build its boxes or, with
# --vagrant, to boot them:
#   libvirt     QEMU with KVM (and arm64's UEFI firmware); with --vagrant, libvirt and the
#               vagrant-libvirt plugin
#   virtualbox  Oracle's VirtualBox (KVM unloaded: the two can't share the CPU)
# --vagrant also installs Vagrant itself. Packages come from Ubuntu, Oracle's and HashiCorp's apt
# repositories, whose signing keys are kept in keys/ and checked against their fingerprints.
#
#   .github/scripts/setup-runner.sh libvirt|virtualbox [--vagrant]
set -euo pipefail
cd "$(dirname "$0")/../.."

VIRTUALBOX=virtualbox-7.2
VAGRANT=2.4.9-1
VAGRANT_LIBVIRT=0.12.2

provider=${1:?usage: setup-runner.sh libvirt|virtualbox [--vagrant]}
vagrant=${2:-}

# apt_repo <name> <key file> <fingerprint> <deb line without signed-by>
apt_repo() {
  local keyring="/usr/share/keyrings/$1.gpg"
  grep -qx "fpr:::::::::$3:" <<<"$(gpg --show-keys --with-colons "$2")" ||
    { echo "$2 isn't the key with fingerprint $3" >&2; exit 1; }
  sudo gpg --batch --yes --dearmor -o "$keyring" "$2"
  echo "deb [arch=amd64 signed-by=$keyring] $4" | sudo tee "/etc/apt/sources.list.d/$1.list" >/dev/null
}

packages=(xorriso)
case "$provider" in
  libvirt)
    packages+=(qemu-system-x86 qemu-system-arm qemu-utils qemu-efi-aarch64)
    [ "$vagrant" = --vagrant ] && packages+=(libvirt-daemon-system libvirt-dev dnsmasq-base ebtables)
    ;;
  virtualbox)
    sudo modprobe -r kvm_amd kvm_intel kvm || true
    apt_repo oracle-virtualbox keys/oracle-virtualbox.asc B9F8D658297AF3EFC18D5CDFA2F683C52980AECF \
      "https://download.virtualbox.org/virtualbox/debian $(lsb_release -cs) contrib"
    packages+=("$VIRTUALBOX")
    ;;
  *)
    echo "setup-runner.sh: no set-up for provider $provider" >&2
    exit 1
    ;;
esac
if [ "$vagrant" = --vagrant ]; then
  apt_repo hashicorp keys/hashicorp.asc D55C0D1AC78A8D8126CB631CFC9CA96ACA026560 \
    "https://apt.releases.hashicorp.com $(lsb_release -cs) main"
  packages+=("vagrant=$VAGRANT")
fi

sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends "${packages[@]}"

if [ "$provider" = libvirt ]; then
  # KVM for the runner's user, without a new login.
  echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' |
    sudo tee /etc/udev/rules.d/99-kvm.rules >/dev/null
  sudo udevadm control --reload-rules && sudo udevadm trigger --name-match=kvm
  if [ "$vagrant" = --vagrant ]; then
    sudo chmod o+rw /var/run/libvirt/libvirt-sock
    vagrant plugin install vagrant-libvirt --plugin-version "$VAGRANT_LIBVIRT"
  fi
else
  VBoxManage --version
fi
[ "$vagrant" = --vagrant ] && vagrant --version
exit 0
