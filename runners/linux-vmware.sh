#!/bin/bash
# Sets up (or, with --uninstall, removes) the linux-vmware runner of manifest.json on this
# x86-64 Linux host (Debian or Ubuntu): the vmware_desktop amd64 builds, with VMware Workstation.
#
#   sudo runners/linux-vmware.sh            install and register
#   sudo runners/linux-vmware.sh --uninstall
#
# VMware Workstation (free for every use since 17.6) is yours to install first: Broadcom's
# download needs a login (docs/runners.md). This script installs the rest: Python 3, xorriso and
# the aws CLI (the upload to the registry's bucket) from the distribution, Vagrant and its VMware
# Utility from HashiCorp's repository. Ubuntu 24.04 and later package no aws CLI (only a snap):
# there, install it yourself first.
#
# Isolation:
#   - the runner runs as its own system account, isoloom-runner: no sudo, no login shell, its
#     own home under /var/lib;
#   - a gate (runners/gate.sh) runs before every job and fails it, before any of its steps run,
#     unless the job comes from isoloom-boxes' release, unpublished or try workflow on main,
#     started by the schedule or by hand. It is owned by root: the runner's account can't change
#     it;
#   - it is registered on the repository only (not the organization), with the labels the
#     manifest's linux-vmware runner asks for;
#   - it runs as a systemd service with a private /tmp, /usr and /etc read-only, and no view of
#     /home. (Not NoNewPrivileges: VMware starts its VMs through a setuid helper.)
#
# The registration token is fetched with your gh login and handed to the runner through its
# environment: it is never printed. The runner is GitHub's actions/runner release, checked
# against its published SHA-256.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)

REPO=isoloom/isoloom-boxes
ACCOUNT=isoloom-runner
NAME=isoloom-linux-vmware
LABELS=isoloom-boxes,vmware # with the defaults: self-hosted, Linux, X64
RUNNER_VERSION=2.338.2
RUNNER_SHA256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40
GATE=/usr/local/libexec/isoloom-runner-gate.sh
HOME_DIR=/var/lib/$ACCOUNT
DIR=$HOME_DIR/actions-runner
SERVICE=isoloom-actions-runner

[ "$(id -u)" = 0 ] && [ -n "${SUDO_USER:-}" ] || { echo "run it with sudo, from your account" >&2; exit 1; }
OWNER=$SUDO_USER
as_owner() { sudo -u "$OWNER" "$@"; }
as_runner() { sudo -u "$ACCOUNT" -H "$@"; }

if [ "${1:-}" = --uninstall ]; then
  systemctl disable --now "$SERVICE" 2>/dev/null || true
  rm -f "/etc/systemd/system/$SERVICE.service"
  systemctl daemon-reload
  if [ -x "$DIR/config.sh" ]; then
    ACTIONS_RUNNER_INPUT_TOKEN=$(as_owner gh api -X POST "repos/$REPO/actions/runners/remove-token" --jq .token)
    export ACTIONS_RUNNER_INPUT_TOKEN
    (cd "$DIR" && as_runner --preserve-env=ACTIONS_RUNNER_INPUT_TOKEN ./config.sh remove)
  fi
  id "$ACCOUNT" >/dev/null 2>&1 && userdel -r "$ACCOUNT"
  rm -f "$GATE"
  echo "removed"
  exit 0
fi

command -v vmrun >/dev/null ||
  { echo "install VMware Workstation first (vmrun isn't on PATH): docs/runners.md" >&2; exit 1; }

# 1. The account: a system account, no sudo, no login shell.
id "$ACCOUNT" >/dev/null 2>&1 ||
  useradd --system --create-home --home-dir "$HOME_DIR" --shell /usr/sbin/nologin "$ACCOUNT"

# 2. The build tools, and Vagrant with its VMware Utility (the try workflow), from HashiCorp's
#    apt repository, its key checked against its fingerprint.
key=$HERE/../keys/hashicorp.asc
grep -qx "fpr:::::::::D55C0D1AC78A8D8126CB631CFC9CA96ACA026560:" <<<"$(gpg --show-keys --with-colons "$key")" ||
  { echo "$key isn't HashiCorp's key" >&2; exit 1; }
gpg --batch --yes --dearmor -o /usr/share/keyrings/hashicorp.gpg "$key"
echo "deb [arch=amd64 signed-by=/usr/share/keyrings/hashicorp.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" \
  >/etc/apt/sources.list.d/hashicorp.list
apt-get update -qq
aws=()
command -v aws >/dev/null || aws=(awscli)
if [ ${#aws[@]} -gt 0 ] && ! apt-cache show awscli >/dev/null 2>&1; then
  echo "this distribution packages no aws CLI: install it first (sudo snap install aws-cli --classic)" >&2
  exit 1
fi
apt-get install -y -qq --no-install-recommends python3 xorriso curl ca-certificates git rsync \
  "${aws[@]}" vagrant vagrant-vmware-utility

# 3. The gate, owned by root.
install -D -o root -g root -m 755 "$HERE/gate.sh" "$GATE"

# 4. The runner, checked against its SHA-256.
if [ ! -x "$DIR/run.sh" ]; then
  tmp=$(mktemp -d)
  tarball=actions-runner-linux-x64-$RUNNER_VERSION.tar.gz
  curl -fsSL -o "$tmp/$tarball" \
    "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/$tarball"
  (cd "$tmp" && echo "$RUNNER_SHA256  $tarball" | sha256sum -c -)
  # Unpacked as root (the runner's account can't enter root's temporary folder), then given to
  # that account.
  mkdir -p "$DIR"
  tar -xzf "$tmp/$tarball" -C "$DIR"
  chown -R "$ACCOUNT:" "$DIR"
  rm -rf "$tmp"
  "$DIR/bin/installdependencies.sh" >/dev/null
fi
echo "ACTIONS_RUNNER_HOOK_JOB_STARTED=$GATE" | as_runner tee "$DIR/.env" >/dev/null

# 5. Registration, on the repository only.
if [ ! -f "$DIR/.runner" ]; then
  ACTIONS_RUNNER_INPUT_TOKEN=$(as_owner gh api -X POST "repos/$REPO/actions/runners/registration-token" --jq .token)
  export ACTIONS_RUNNER_INPUT_TOKEN
  (cd "$DIR" && as_runner --preserve-env=ACTIONS_RUNNER_INPUT_TOKEN ./config.sh --unattended \
    --url "https://github.com/$REPO" --name "$NAME" --labels "$LABELS" --work _work --replace)
  unset ACTIONS_RUNNER_INPUT_TOKEN
fi

# 6. The service.
cat >"/etc/systemd/system/$SERVICE.service" <<EOF
[Unit]
Description=isoloom-boxes GitHub Actions runner
After=network-online.target vmware.service
Wants=network-online.target

[Service]
User=$ACCOUNT
WorkingDirectory=$DIR
ExecStart=$DIR/run.sh
Restart=always
KillMode=process
KillSignal=SIGTERM
TimeoutStopSec=5min
PrivateTmp=true
ProtectSystem=full
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now "$SERVICE"

echo
echo "Registered as $NAME and started ($SERVICE.service)."
echo "Left to do: add linux-vmware to the repository's BOX_RUNNERS variable."
