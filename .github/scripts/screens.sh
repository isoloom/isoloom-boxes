#!/bin/bash
# Takes a screenshot of every VM the build runs, every few minutes, into a directory: what an
# installer shows when it stops waiting for input is otherwise invisible on a headless runner.
# QEMU's screen over its VNC server (Packer's, on 127.0.0.1:5900-6000), VirtualBox's with
# VBoxManage, Parallels' with prlctl, Hyper-V's with hyperv-screens.ps1 (VMware's and UTM's need
# more than the host).
# Runs until killed.
#
#   .github/scripts/screens.sh <directory> [interval seconds]
set -uo pipefail

dir=${1:?usage: screens.sh <directory> [interval seconds]}
interval=${2:-300}
mkdir -p "$dir"
# macOS has no timeout(1) unless coreutils is installed: then without one.
command -v timeout >/dev/null || timeout() { shift; "$@"; }

# The ports QEMU listens on for VNC: ss on Linux, lsof elsewhere.
vnc_ports() {
  if command -v ss >/dev/null; then
    ss -Hltn 'sport >= :5900 and sport <= :6000' | awk '{print $4}' | sed 's/.*://' | sort -u
  else
    lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null | awk '{print $9}' | sed 's/.*://' |
      awk '$1 >= 5900 && $1 <= 6000' | sort -u
  fi
}

venv="$RUNNER_TEMP/screens-venv"
if { command -v qemu-system-x86_64 || command -v qemu-system-aarch64; } >/dev/null &&
  [ ! -x "$venv/bin/vncdo" ]; then
  python3 -m venv "$venv" && "$venv/bin/pip" install --quiet vncdotool==1.2.0
fi

while true; do
  sleep "$interval"
  now=$(date -u +%H%M)
  if [ -x "$venv/bin/vncdo" ]; then
    for port in $(vnc_ports); do
      timeout 30 "$venv/bin/vncdo" -s "127.0.0.1::$port" capture "$dir/$now-vnc$port.png" || true
    done
  fi
  if command -v VBoxManage >/dev/null; then
    VBoxManage list runningvms | sed 's/^"\(.*\)" {.*}$/\1/' | while read -r vm; do
      timeout 30 VBoxManage controlvm "$vm" screenshotpng "$dir/$now-${vm//[^A-Za-z0-9.-]/_}.png" || true
    done
  fi
  if command -v powershell.exe >/dev/null && powershell.exe -NoProfile -Command "exit [int]!(Get-Command Get-VM -ErrorAction SilentlyContinue)" 2>/dev/null; then
    timeout 60 powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(dirname "$0")/hyperv-screens.ps1" \
      -Directory "$dir" -Stamp "$now" || true
  fi
  if command -v prlctl >/dev/null; then
    prlctl list --output name --no-header 2>/dev/null | while read -r vm; do
      [ -n "$vm" ] && prlctl capture "$vm" --file "$dir/$now-${vm//[^A-Za-z0-9.-]/_}.png" >/dev/null 2>&1 || true
    done
  fi
done
