#!/bin/sh
# Make the image a box: nothing of this build's identity left (machine id, SSH host keys, DHCP
# leases, logs, shell history), package caches emptied, and the free space zeroed so the box
# compresses small.
set -eu

case "$FAMILY" in
  debian|kali|ubuntu)
    export DEBIAN_FRONTEND=noninteractive
    apt-get autoremove -y -qq --purge
    apt-get clean
    rm -rf /var/lib/apt/lists/*
    rm -f /etc/ssh/ssh_host_*
    if command -v cloud-init >/dev/null 2>&1; then cloud-init clean --logs || true; fi
    ;;
  fedora|rocky)
    dnf -y -q autoremove
    dnf clean all -q
    rm -f /etc/ssh/ssh_host_*
    cloud-init clean --logs || true
    ;;
  arch)
    yes | pacman -Scc --noprogressbar >/dev/null || true
    rm -f /etc/ssh/ssh_host_*
    cloud-init clean --logs || true
    ;;
  alpine)
    rm -rf /var/cache/apk/*
    rm -f /etc/ssh/ssh_host_*
    # OpenRC's dependency tree, rebuilt with every service the build added. The one saved at
    # the install's shutdown was dated ahead of the clock (the VM's clock read the host's
    # local time as UTC), so every boot took it as current: open-vm-tools, added since, never
    # started. The shutdown saves this one in its place.
    rm -f /var/cache/rc/deptree /var/cache/rc/depconfig
    rc-update -u
    ;;
esac

# A machine id made at first boot (systemd sees an empty file as "not set yet").
if [ -f /etc/machine-id ]; then
  : > /etc/machine-id
  rm -f /var/lib/dbus/machine-id
fi
rm -rf /var/lib/dhcp/* /var/lib/dhclient/* /var/lib/NetworkManager/*.lease 2>/dev/null || true
find /var/log -type f -exec truncate -s 0 {} + 2>/dev/null || true
rm -f /root/.bash_history /home/vagrant/.bash_history /root/.ash_history /home/vagrant/.ash_history
rm -rf /tmp/* /var/tmp/*

# Zero the free space (dd stops when the disk is full: that's the point).
dd if=/dev/zero of=/EMPTY bs=1M 2>/dev/null || true
rm -f /EMPTY
sync
