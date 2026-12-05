#!/bin/bash
# Boots a published box the way its users do, from the registry's metadata.json, and checks it:
# SSH with Vagrant's key swapped for a fresh one, passwordless sudo, DHCP on eth0, host keys and
# (under systemd) a machine ID of its own, the provider's guest tools, and a synced folder.
# Then destroys it.
#
#   tools/try.sh BOX_URL PROVIDER [ARCH]
#   tools/try.sh https://boxes.isoloom.org/isoloom/debian-13/metadata.json virtualbox
#
# PROVIDER: libvirt (vagrant-libvirt), qemu (vagrant-qemu, for a libvirt box on a Mac) or
# virtualbox. ARCH (default amd64) picks the build: a box isn't always built for the host's.
# Needs Vagrant, the provider and its plugin. The box is added to Vagrant (vagrant box remove
# to drop it).
set -euo pipefail

url=${1:?usage: try.sh BOX_URL PROVIDER [ARCH]}
provider=${2:?usage: try.sh BOX_URL PROVIDER [ARCH]}
arch=${3:-amd64}
name=$(sed -E 's|.*/([^/]+/[^/]+)/metadata\.json$|\1|' <<<"$url")

dir=$(mktemp -d)
cleanup() {
  (cd "$dir" && vagrant destroy -f >/dev/null 2>&1) || true
  rm -rf "$dir"
}
trap cleanup EXIT
echo "synced from the host" >"$dir/marker"

# The guest tools each provider's build runs (any one of these services: Oracle's Guest
# Additions or a distribution's package), and how the folder is synced: VirtualBox's shared
# folders need its Guest Additions, the others copy it with rsync.
case "$provider" in
  libvirt | qemu) tools="qemu-guest-agent" sync=rsync ;;
  virtualbox) tools="vboxadd-service vboxservice virtualbox-guest-utils virtualbox-guest-additions" sync=virtualbox ;;
  *) echo "try.sh: no check for provider $provider" >&2; exit 1 ;;
esac

cat >"$dir/Vagrantfile" <<EOF
Vagrant.configure("2") do |config|
  config.vm.box = "$name"
  config.vm.box_url = "$url"
  config.vm.box_architecture = "$arch"
  config.vm.boot_timeout = 900
  config.vm.synced_folder ".", "/vagrant", type: "$sync"
  config.vm.provider "libvirt" do |lv|
    lv.memory = 2048
    lv.channel type: "unix", target_name: "org.qemu.guest_agent.0", target_type: "virtio"
  end
  config.vm.provider "qemu" do |qe|
    qe.arch = "$([ "$arch" = arm64 ] && echo aarch64 || echo x86_64)"
    qe.memory = "2G"
    qe.ssh_port = "50033"
  end
  config.vm.provider "virtualbox" do |vb|
    vb.memory = 2048
  end
end
EOF

cd "$dir"
vagrant up --provider="$provider"

# Inside the guest: each check prints its result, and the script fails at the first that
# doesn't hold.
vagrant ssh -c "bash -s" <<EOF
set -euo pipefail
check() { if eval "\$2" >/dev/null 2>&1; then echo "ok    \$1"; else echo "FAIL  \$1"; exit 1; fi; }
# A service runs, under systemd or OpenRC (Alpine).
running() {
  for s in "\$@"; do
    if command -v systemctl >/dev/null; then systemctl is-active --quiet "\$s" && return 0
    else sudo -n rc-service "\$s" status >/dev/null 2>&1 && return 0; fi
  done
  return 1
}
. /etc/os-release
echo "      \$PRETTY_NAME, kernel \$(uname -r), \$(uname -m)"
check "passwordless sudo" "sudo -n true"
check "eth0 has an address from DHCP" "ip -4 -o addr show dev eth0 | grep -q inet"
check "a resolver answers" "getent hosts deb.debian.org || getent hosts dl-cdn.alpinelinux.org || getent hosts fedoraproject.org"
check "Vagrant's insecure key was replaced" "! grep -q 'vagrant insecure public key' ~/.ssh/authorized_keys"
check "SSH host keys made on this VM" "test -s /etc/ssh/ssh_host_ed25519_key"
# systemd makes a machine ID at first boot (the box ships an empty one); OpenRC has none.
check "a machine ID of its own" "! command -v systemctl || test -s /etc/machine-id"
check "guest tools running (one of: $tools)" "running $tools"
check "the synced folder ($sync)" "grep -qx 'synced from the host' /vagrant/marker"
EOF
echo "$name ($provider/$arch): every check passed"
