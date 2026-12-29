#!/bin/bash
# Sets up a GitHub-hosted runner for one Vagrant provider, to build its boxes or, with
# --vagrant, to boot them:
#   libvirt     (Ubuntu) QEMU with KVM (and arm64's UEFI firmware); with --vagrant, libvirt and
#               the vagrant-libvirt plugin
#   virtualbox  (Ubuntu) Oracle's VirtualBox (KVM unloaded: the two can't share the CPU)
#   hyperv      (Windows Server) Hyper-V on a switch of its own (setup-hyperv.ps1), oscdimg for
#               the answer CD, python3
# --vagrant also installs Vagrant itself. On Ubuntu, packages come from Ubuntu, Oracle's and
# HashiCorp's apt repositories, whose signing keys are kept in keys/ and checked against their
# fingerprints; on Windows, from Chocolatey, which the runner image comes with.
#
#   .github/scripts/setup-runner.sh libvirt|virtualbox|hyperv [--vagrant]
set -euo pipefail
cd "$(dirname "$0")/../.."

VIRTUALBOX=virtualbox-7.2
VAGRANT=2.4.9-1
VAGRANT_LIBVIRT=0.12.2

provider=${1:?usage: setup-runner.sh libvirt|virtualbox|hyperv [--vagrant]}
vagrant=${2:-}

if [ "$provider" = hyperv ]; then
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .github/scripts/setup-hyperv.ps1 -Switch isoloom
  echo "HYPERV_SWITCH=isoloom" >>"$GITHUB_ENV"
  choco install --no-progress -y windows-adk-oscdimg
  printf '%s\n' 'C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg' >>"$GITHUB_PATH"
  # The workflows call python3, which Windows' Python doesn't have.
  if ! command -v python3 >/dev/null; then
    python=$(command -v python)
    cp "$python" "$(dirname "$python")/python3.exe"
  fi
  if [ "$vagrant" = --vagrant ]; then
    # Vagrant's installer asks for a restart (3010, which Chocolatey reports as 194); Vagrant
    # runs without one, and the runner is gone after the job.
    rc=0
    choco install --no-progress -y vagrant --version "${VAGRANT%-*}" || rc=$?
    case $rc in 0 | 194 | 3010) ;; *) exit "$rc" ;; esac
    # Vagrant 2.4's installer puts it under Program Files; earlier ones under C:\HashiCorp.
    for bin in "/c/Program Files/Vagrant/bin" /c/HashiCorp/Vagrant/bin; do
      if [ -x "$bin/vagrant.exe" ] || [ -x "$bin/vagrant" ]; then cygpath -w "$bin" >>"$GITHUB_PATH"; found=$bin; break; fi
    done
    [ -n "${found:-}" ] || { echo "Vagrant installed, but in neither of its known folders" >&2; exit 1; }
  fi
  exit 0
fi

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
