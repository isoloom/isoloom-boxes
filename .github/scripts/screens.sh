#!/bin/bash
# Takes a screenshot of every VM the build runs, every few minutes, into a directory: what an
# installer shows when it stops waiting for input is otherwise invisible on a headless runner.
# QEMU's screen over its VNC server (Packer's, on 127.0.0.1:5900-6000), VirtualBox's with
# VBoxManage. Runs until killed.
#
#   .github/scripts/screens.sh <directory> [interval seconds]
set -uo pipefail

dir=${1:?usage: screens.sh <directory> [interval seconds]}
interval=${2:-300}
mkdir -p "$dir"

venv="$RUNNER_TEMP/screens-venv"
if command -v qemu-system-x86_64 >/dev/null && [ ! -x "$venv/bin/vncdo" ]; then
  python3 -m venv "$venv" && "$venv/bin/pip" install --quiet vncdotool==1.2.0
fi

while true; do
  sleep "$interval"
  now=$(date -u +%H%M)
  if [ -x "$venv/bin/vncdo" ]; then
    for port in $(ss -Hltn 'sport >= :5900 and sport <= :6000' | awk '{print $4}' | sed 's/.*://' | sort -u); do
      timeout 30 "$venv/bin/vncdo" -s "127.0.0.1::$port" capture "$dir/$now-vnc$port.png" || true
    done
  fi
  if command -v VBoxManage >/dev/null; then
    VBoxManage list runningvms | sed 's/^"\(.*\)" {.*}$/\1/' | while read -r vm; do
      timeout 30 VBoxManage controlvm "$vm" screenshotpng "$dir/$now-${vm//[^A-Za-z0-9.-]/_}.png" || true
    done
  fi
done
