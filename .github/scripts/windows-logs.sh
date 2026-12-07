#!/bin/bash
# Windows Setup's own logs, read off the disk of a VirtualBox VM whose build failed: what Windows
# was doing when it stopped (Panther's setupact.log and setuperr.log, UnattendGC's, the driver
# installs in setupapi.dev.log, the System event log), which no screenshot shows. The VM is killed
# first (VBoxManage's poweroff has hung for hours on a stuck Windows), then its disk is attached
# read-only with qemu-nbd and its Windows partition mounted read-only. Linux runners only; never
# fails the job.
#
#   .github/scripts/windows-logs.sh <VM directory> <log directory>
set -uo pipefail

vmdir=${1:?usage: windows-logs.sh <VM directory> <log directory>}
out=${2:?usage: windows-logs.sh <VM directory> <log directory>}
disk=$(find "$vmdir" -maxdepth 3 \( -name '*.vdi' -o -name '*.vmdk' \) 2>/dev/null | head -1)
if [ -z "$disk" ]; then
  echo "windows-logs: no VirtualBox disk in $vmdir"
  exit 0
fi
mkdir -p "$out"

sudo pkill -9 -f VBoxHeadless || true
sleep 5

if ! command -v qemu-nbd >/dev/null || ! command -v ntfs-3g >/dev/null; then
  sudo apt-get install -y -qq qemu-utils ntfs-3g >/dev/null || exit 0
fi
sudo modprobe nbd max_part=8 || exit 0
mnt=$(mktemp -d)
cleanup() {
  sudo umount "$mnt" 2>/dev/null
  sudo qemu-nbd -d /dev/nbd0 >/dev/null 2>&1
}
trap cleanup EXIT
sudo qemu-nbd --read-only --format="${disk##*.}" -c /dev/nbd0 "$disk" || exit 0
sleep 3
sudo partprobe /dev/nbd0 2>/dev/null || true

# The Windows partition: the one with a Windows directory.
for part in /dev/nbd0p*; do
  sudo mount -t ntfs3 -o ro "$part" "$mnt" 2>/dev/null ||
    sudo ntfs-3g -o ro "$part" "$mnt" 2>/dev/null || continue
  [ -d "$mnt/Windows" ] && break
  sudo umount "$mnt"
done
if [ ! -d "$mnt/Windows" ]; then
  echo "windows-logs: no Windows partition on $disk"
  exit 0
fi

copy() { # <path under the partition> <name in the log directory>
  sudo find "$mnt/$1" -maxdepth 0 -type f -exec cp {} "$out/$2" \; 2>/dev/null || true
}
copy Windows/Panther/setupact.log panther-setupact.log
copy Windows/Panther/setuperr.log panther-setuperr.log
copy Windows/Panther/UnattendGC/setupact.log unattendgc-setupact.log
copy Windows/Panther/UnattendGC/setuperr.log unattendgc-setuperr.log
copy Windows/System32/Sysprep/Panther/setupact.log sysprep-setupact.log
copy Windows/System32/winevt/Logs/System.evtx System.evtx
copy Windows/System32/winevt/Logs/Application.evtx Application.evtx
# The driver installs, the last of them only: the log grows large. (The redirects write to
# the runner's own directory: no sudo needed there.)
# shellcheck disable=SC2024
sudo tail -c 2000000 "$mnt/Windows/INF/setupapi.dev.log" >"$out/setupapi.dev.log" 2>/dev/null || true
# shellcheck disable=SC2024
sudo ls -la "$mnt/Windows/Setup/Scripts" >"$out/setup-scripts.txt" 2>&1 || true
sudo chown -R "$(id -u):$(id -g)" "$out"
ls -l "$out"
