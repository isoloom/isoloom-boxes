#!/bin/bash
# Checks that a self-hosted runner has what one provider's build needs, before Packer starts:
# a runner set up by hand fails here in seconds, with what is missing, not an hour into a build.
# runners/ sets up each kind of runner with all of it.
#
#   .github/scripts/runner-check.sh <provider> <arch>
set -uo pipefail

provider=${1:?usage: runner-check.sh <provider> <arch>}
arch=${2:?usage: runner-check.sh <provider> <arch>}
missing=()

need() { # need <command> <what it is, where it comes from>
  command -v "$1" >/dev/null 2>&1 || missing+=("$1: $2")
}

need python3 "Python 3.11 or newer, as python3"
# A CD with the installer's answers (Windows, Packer's cd_content): one of these makes it.
if ! command -v xorriso >/dev/null && ! command -v mkisofs >/dev/null &&
  ! command -v hdiutil >/dev/null && ! command -v oscdimg >/dev/null; then
  missing+=("xorriso: makes the answer CD (or mkisofs, hdiutil, oscdimg)")
fi

case "$provider" in
  libvirt)
    if [ "$arch" = arm64 ]; then
      need qemu-system-aarch64 "QEMU (brew install qemu)"
    else
      need qemu-system-x86_64 "QEMU"
    fi
    need qemu-img "QEMU's qemu-img"
    ;;
  virtualbox)
    need VBoxManage "Oracle VirtualBox"
    ;;
  vmware_desktop)
    need vmrun "VMware Workstation (Linux, Windows) or VMware Fusion (macOS), with vmrun on PATH"
    ;;
  parallels)
    need prlctl "Parallels Desktop Pro or Business (prlctl)"
    ;;
  utm)
    need utmctl "UTM 4.6 or newer, with utmctl on PATH (/Applications/UTM.app/Contents/MacOS)"
    # UTM is driven through Apple events: only from a logged-in desktop session.
    if [ "$(uname -s)" = Darwin ] && ! launchctl print "gui/$(id -u)" >/dev/null 2>&1; then
      missing+=("a desktop session: log the runner's account in (UTM is driven through Apple events)")
    fi
    ;;
  hyperv)
    need powershell.exe "Windows PowerShell"
    if command -v powershell.exe >/dev/null; then
      powershell.exe -NoProfile -Command \
        'if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) { exit 1 }; Get-VMHost | Out-Null' \
        >/dev/null 2>&1 ||
        missing+=("Hyper-V: its PowerShell module, and this account in Hyper-V Administrators")
    fi
    ;;
  *)
    missing+=("provider $provider: no check for it")
    ;;
esac

if [ ${#missing[@]} -gt 0 ]; then
  echo "::error::this runner can't build $provider/$arch: ${missing[*]}"
  printf '  missing %s\n' "${missing[@]}" >&2
  exit 1
fi
echo "runner-check: $provider/$arch ready on $(uname -s)/$(uname -m)"
