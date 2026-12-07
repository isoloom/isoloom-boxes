#!/bin/bash
# On a self-hosted runner, before tools/try.sh: Vagrant is there (runners/ installs it), and the
# provider's plugin, installed for the runner's account at a pinned version if it isn't.
#
#   .github/scripts/vagrant-plugin.sh <provider as tools/try.sh takes it>
set -euo pipefail

provider=${1:?usage: vagrant-plugin.sh <provider>}
command -v vagrant >/dev/null || { echo "::error::Vagrant isn't installed on this runner (runners/)"; exit 1; }

case "$provider" in
  qemu) plugin=vagrant-qemu version=0.8.0 ;;
  libvirt) plugin=vagrant-libvirt version=0.12.2 ;;
  utm) plugin=vagrant_utm version=0.2.1 ;;
  parallels) plugin=vagrant-parallels version=2.4.10 ;;
  # VMware also needs the Vagrant VMware Utility, a system service (runners/).
  vmware_desktop) plugin=vagrant-vmware-desktop version=3.0.5 ;;
  virtualbox | hyperv) plugin="" ;; # built into Vagrant
  *) echo "::error::no Vagrant plugin known for $provider"; exit 1 ;;
esac

if [ -n "$plugin" ] && ! vagrant plugin list | grep -q "^$plugin ($version"; then
  vagrant plugin install "$plugin" --plugin-version "$version"
fi
vagrant --version
vagrant plugin list
