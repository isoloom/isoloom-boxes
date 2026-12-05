#!/bin/sh
# What every Vagrant Linux box has: the vagrant user with Vagrant's insecure keys (Vagrant
# replaces them with a key of its own at the first `vagrant up`) and passwordless sudo, SSH that
# doesn't wait on reverse DNS, and host keys made at first boot, so no two VMs share them.
set -eu

install -d -m 0700 -o vagrant -g vagrant /home/vagrant/.ssh
install -m 0600 -o vagrant -g vagrant /tmp/vagrant.pub /home/vagrant/.ssh/authorized_keys
rm -f /tmp/vagrant.pub

echo 'vagrant ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/vagrant
chmod 0440 /etc/sudoers.d/vagrant
# sudo over Vagrant's SSH has no terminal.
sed -i 's/^\(Defaults.*requiretty\)/# \1/' /etc/sudoers || true

conf=/etc/ssh/sshd_config
if [ -d /etc/ssh/sshd_config.d ]; then
  conf=/etc/ssh/sshd_config.d/10-vagrant.conf
  : > "$conf"
fi
echo 'UseDNS no' >> "$conf"
echo 'GSSAPIAuthentication no' >> "$conf"

case "$FAMILY" in
  debian|kali|ubuntu)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends openssh-server sudo curl rsync ca-certificates
    # Host keys: removed at clean-up, made at first boot before sshd (whose own start checks
    # its configuration, keys included, so a drop-in on ssh.service would run too late).
    cat > /etc/systemd/system/ssh-host-keys.service <<'EOF'
[Unit]
Description=Make the SSH host keys this VM doesn't have yet
ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key
Before=ssh.service ssh.socket

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A

[Install]
WantedBy=multi-user.target ssh.service
EOF
    systemctl enable ssh-host-keys.service ssh
    # DHCP on eth0 (net.ifnames=0 names the first NIC so on every hypervisor), not on the name
    # the build's NIC had.
    if [ -f /etc/network/interfaces ] && [ "$FAMILY" != ubuntu ]; then
      cat > /etc/network/interfaces <<'EOF'
source /etc/network/interfaces.d/*

auto lo
iface lo inet loopback

allow-hotplug eth0
iface eth0 inet dhcp
EOF
    fi
    if [ "$FAMILY" != kali ]; then
      # cloud-init: Isoloom's QEMU and libvirt targets give a VM its addresses through it
      # (NoCloud); no other source is tried, so a boot without one doesn't wait.
      apt-get install -y -qq cloud-init || true
      mkdir -p /etc/cloud/cloud.cfg.d
      echo 'datasource_list: [ NoCloud, ConfigDrive, None ]' > /etc/cloud/cloud.cfg.d/90-isoloom-boxes.cfg
    fi
    ;;
  fedora|rocky|arch)
    # sshd makes missing host keys at its start (sshd-keygen, sshdgenkeys). cloud-init as on
    # Debian: Isoloom's QEMU and libvirt targets give a VM its addresses through it.
    if [ "$FAMILY" = arch ]; then
      pacman -S --noconfirm --needed --noprogressbar openssh sudo curl rsync cloud-init
    else
      dnf -y -q install openssh-server sudo curl rsync cloud-init
    fi
    mkdir -p /etc/cloud/cloud.cfg.d
    echo 'datasource_list: [ NoCloud, ConfigDrive, None ]' > /etc/cloud/cloud.cfg.d/90-isoloom-boxes.cfg
    systemctl enable sshd
    ;;
  alpine)
    # OpenRC's sshd makes missing host keys itself.
    rc-update add sshd default
    ;;
esac
