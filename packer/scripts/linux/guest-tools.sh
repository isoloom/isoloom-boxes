#!/bin/sh
# The hypervisor's guest tools, for the builder this box is made with (PACKER_BUILDER_TYPE, set
# by Packer). From the distribution's packages where it has them, else from the ISO the
# hypervisor ships (VirtualBox, Parallels), which Packer uploads to /tmp.
set -eu

apt_install() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get install -y -qq --no-install-recommends "$@"
}

# The VirtualBox modules a box needs (shared folders): an installer's exit status doesn't say
# whether it built them.
require_vbox_modules() {
  for module in vboxguest vboxsf; do
    modinfo -k "$(uname -r)" "$module" >/dev/null 2>&1 || {
      echo "no $module module for $(uname -r):" >&2
      cat /var/log/vboxadd-setup.log >&2 2>/dev/null || true
      exit 1
    }
  done
}

case "$FAMILY:$PACKER_BUILDER_TYPE" in
  alpine:qemu|alpine:utm-iso)
    apk add --no-cache qemu-guest-agent
    rc-update add qemu-guest-agent default
    ;;
  alpine:vmware-iso)
    apk add --no-cache open-vm-tools open-vm-tools-guestinfo open-vm-tools-deploypkg
    rc-update add open-vm-tools default
    ;;
  alpine:virtualbox-iso)
    apk add --no-cache virtualbox-guest-additions
    rc-update add virtualbox-guest-additions default || true
    ;;
  alpine:hyperv-iso)
    apk add --no-cache hvtools
    rc-update add hv_kvp_daemon default
    rc-update add hv_vss_daemon default
    ;;
  alpine:parallels-iso)
    echo "Parallels Tools have no Alpine build: none installed"
    ;;

  *:qemu)
    apt_install qemu-guest-agent
    ;;
  *:utm-iso)
    apt_install qemu-guest-agent spice-vdagent
    ;;
  *:vmware-iso)
    apt_install open-vm-tools
    ;;
  *:hyperv-iso)
    if [ "$FAMILY" = ubuntu ]; then
      apt_install linux-cloud-tools-virtual linux-tools-virtual
    else
      apt_install hyperv-daemons
    fi
    ;;
  kali:virtualbox-iso)
    # Kali's installer already put in its own Guest Additions packages (kept up to date with
    # Kali), on the kernel's own modules: Oracle's installer would only replace them.
    apt_install virtualbox-guest-utils
    rm -f /tmp/VBoxGuestAdditions.iso
    require_vbox_modules
    ;;
  *:virtualbox-iso)
    apt_install build-essential dkms bzip2 "linux-headers-$(uname -r)"
    mkdir -p /mnt/vbox
    mount -o loop,ro /tmp/VBoxGuestAdditions.iso /mnt/vbox
    # The installer exits 2 when it can't load the modules before a reboot: they load then.
    sh /mnt/vbox/VBoxLinuxAdditions.run --nox11 || [ $? -eq 2 ]
    umount /mnt/vbox
    rm -f /tmp/VBoxGuestAdditions.iso
    # Its graphics module (vboxvideo) may not build against a distribution's kernel (Debian
    # 13's, with VirtualBox 7.1 and 7.2): no box needs it, the kernel has its own driver.
    require_vbox_modules
    ;;
  *:parallels-iso)
    apt_install build-essential dkms "linux-headers-$(uname -r)"
    mkdir -p /mnt/prl
    mount -o loop,ro /tmp/prl-tools.iso /mnt/prl
    /mnt/prl/install --install-unattended-with-deps
    umount /mnt/prl
    rm -f /tmp/prl-tools.iso
    ;;
  *)
    echo "no guest tools for $FAMILY on $PACKER_BUILDER_TYPE" >&2
    exit 1
    ;;
esac
