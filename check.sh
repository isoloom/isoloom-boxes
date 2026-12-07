#!/bin/sh
# The repository's check, before a push and in CI: unit tests, the manifest, and (with Packer
# installed) the templates' formatting and validity for a box of each kind on each hypervisor.
# Quick: nothing is downloaded but Packer's plugins.
set -eu
cd "$(dirname "$0")"

python3 -W error::ResourceWarning -m unittest discover -s tests
python3 -c 'import sys; sys.path.insert(0, "tools"); import manifest; manifest.load()'
python3 tools/plan.py list >/dev/null

if ! command -v packer >/dev/null 2>&1; then
  echo "check.sh: packer isn't installed, the templates weren't checked" >&2
  exit 0
fi
packer fmt -check -recursive packer
(cd packer && packer init . >/dev/null)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for combo in \
  "debian-13 libvirt amd64" "debian-13 libvirt arm64" "debian-12 virtualbox amd64" \
  "kali vmware_desktop arm64" "ubuntu-24.04 utm arm64" "ubuntu-24.04 hyperv amd64" \
  "alpine-3.25 parallels arm64" "windows-11 libvirt amd64" "windows-server-2019 vmware_desktop amd64" \
  "windows-server-2022 hyperv amd64" "fedora-45 libvirt amd64" "fedora-45 utm arm64" \
  "rocky-9 virtualbox amd64" "rocky-10 vmware_desktop arm64" "arch hyperv amd64"; do
  # shellcheck disable=SC2086 # three words on purpose
  set -- $combo
  EFI_FIRMWARE_CODE=/dev/null EFI_FIRMWARE_VARS=/dev/null \
    python3 tools/build.py "$1" --provider "$2" --arch "$3" --output "$tmp" --dry-run >/dev/null
  (cd packer && packer validate -var-file="$tmp/work/$1-$2-$3.pkrvars.json" . >/dev/null) ||
    { echo "check.sh: packer validate fails for $combo" >&2; exit 1; }
done
echo "check.sh: ok"
