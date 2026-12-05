#!/bin/bash
# Sets up (or, with --uninstall, removes) the mac-arm64 runner of manifest.json on this Apple
# Silicon Mac: every arm64 build (libvirt with QEMU, UTM, VMware Fusion, Parallels Desktop).
#
#   sudo runners/mac-arm64.sh            install and register
#   sudo runners/mac-arm64.sh --uninstall
#
# Installs with Homebrew (as you): QEMU, xorriso, Python, UTM, Vagrant and its VMware Utility.
# VMware Fusion and Parallels Desktop are yours to install and license: the runner builds those
# providers once they are there (.github/scripts/runner-check.sh says what is missing).
# docs/runners.md has the rest.
#
# Isolation:
#   - the runner runs as its own standard (non-admin) macOS account, isoloom-runner, never as you;
#   - that account is denied entry to your home folder (an ACL entry on it), so a job can't read
#     your code, keys or tokens;
#   - a gate (runners/gate.sh) runs before every job and fails it, before any of its steps run,
#     unless the job comes from isoloom-boxes' release, unpublished or try workflow on main,
#     started by the schedule or by hand. It is owned by root: the runner's account can't change
#     it;
#   - it is registered on the repository only (not the organization), with the label
#     isoloom-boxes that the manifest's mac-arm64 runner asks for.
#
# The registration token is fetched with your gh login and handed to the runner through its
# environment: it is never printed. The runner is GitHub's actions/runner release, checked
# against its published SHA-256.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)

REPO=isoloom/isoloom-boxes
ACCOUNT=isoloom-runner
NAME=isoloom-mac-arm64
LABELS=isoloom-boxes # with the defaults: self-hosted, macOS, ARM64
RUNNER_VERSION=2.338.2
RUNNER_SHA256=25a065af409ffa317ab4d5a3b614dd15fc9c40f2172bc1b35a1b1258e919a388
GATE=/usr/local/libexec/isoloom-runner-gate.sh
AGENT=org.isoloom.actions-runner

[ "$(id -u)" = 0 ] && [ -n "${SUDO_USER:-}" ] || { echo "run it with sudo, from your account" >&2; exit 1; }
OWNER=$SUDO_USER
OWNER_HOME=$(dscl . -read "/Users/$OWNER" NFSHomeDirectory | awk '{print $2}')
as_owner() { sudo -u "$OWNER" "$@"; }
as_runner() { sudo -u "$ACCOUNT" -H "$@"; }

if [ "${1:-}" = --uninstall ]; then
  home=$(dscl . -read "/Users/$ACCOUNT" NFSHomeDirectory 2>/dev/null | awk '{print $2}') || true
  if [ -n "$home" ] && [ -x "$home/actions-runner/config.sh" ]; then
    pkill -u "$ACCOUNT" -f Runner.Listener || true
    ACTIONS_RUNNER_INPUT_TOKEN=$(as_owner gh api -X POST "repos/$REPO/actions/runners/remove-token" --jq .token)
    export ACTIONS_RUNNER_INPUT_TOKEN
    (cd "$home/actions-runner" && as_runner --preserve-env=ACTIONS_RUNNER_INPUT_TOKEN ./config.sh remove)
  fi
  chmod -a "user:$ACCOUNT deny list,search,readattr,readextattr,readsecurity" "$OWNER_HOME" 2>/dev/null || true
  dscl . -read "/Users/$ACCOUNT" >/dev/null 2>&1 && sysadminctl -deleteUser "$ACCOUNT"
  rm -f "$GATE"
  echo "removed"
  exit 0
fi

# 1. The account: standard, not an admin. macOS asks you for its password.
if ! dscl . -read "/Users/$ACCOUNT" >/dev/null 2>&1; then
  echo "Creating the standard account $ACCOUNT; choose its password:"
  sysadminctl -addUser "$ACCOUNT" -fullName "isoloom runner" -password -
  createhomedir -c -u "$ACCOUNT" >/dev/null
fi
HOME_DIR=$(dscl . -read "/Users/$ACCOUNT" NFSHomeDirectory | awk '{print $2}')
DIR=$HOME_DIR/actions-runner

# 2. It can't enter your home folder (every local account is in the group staff, which can).
chmod +a "user:$ACCOUNT deny list,search,readattr,readextattr,readsecurity" "$OWNER_HOME"

# 3. The gate, owned by root.
mkdir -p "$(dirname "$GATE")"
install -o root -g wheel -m 755 "$HERE/gate.sh" "$GATE"

# 3b. The build tools, from Homebrew, installed as you (Homebrew refuses root). An app already
#     there, installed some other way, is kept: Homebrew would refuse to replace it.
as_owner brew install qemu xorriso python@3.13
# cask <cask> <what shows it is installed>
cask() { [ -e "$2" ] || as_owner brew install --cask "$1"; }
cask utm /Applications/UTM.app
# Vagrant, for the try workflow (its plugins are installed by the jobs, for the runner's account),
# and the VMware Utility vagrant-vmware-desktop talks to.
cask hashicorp/tap/hashicorp-vagrant /usr/local/bin/vagrant
cask vagrant-vmware-utility /opt/vagrant-vmware-desktop

# 4. The runner, checked against its SHA-256.
if [ ! -x "$DIR/run.sh" ]; then
  tmp=$(mktemp -d)
  tarball=actions-runner-osx-arm64-$RUNNER_VERSION.tar.gz
  curl -fsSL -o "$tmp/$tarball" \
    "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/$tarball"
  (cd "$tmp" && echo "$RUNNER_SHA256  $tarball" | shasum -a 256 -c -)
  # Unpacked as root (the runner's account can't enter root's temporary folder), then given to
  # that account.
  mkdir -p "$DIR"
  tar -xzf "$tmp/$tarball" -C "$DIR"
  chown -R "$ACCOUNT" "$DIR"
  rm -rf "$tmp"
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

# 6. Started in the account's desktop session (UTM is driven through Apple events, which need
#    one): a LaunchAgent, loaded when isoloom-runner logs in.
agents=$HOME_DIR/Library/LaunchAgents
as_runner mkdir -p "$agents" "$HOME_DIR/Library/Logs"
as_runner tee "$agents/$AGENT.plist" >/dev/null <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$AGENT</string>
  <key>ProgramArguments</key><array><string>$DIR/run.sh</string></array>
  <key>WorkingDirectory</key><string>$DIR</string>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/Applications/UTM.app/Contents/MacOS:/Applications/VMware Fusion.app/Contents/Library</string>
  </dict>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$HOME_DIR/Library/Logs/actions-runner.log</string>
  <key>StandardErrorPath</key><string>$HOME_DIR/Library/Logs/actions-runner.log</string>
</dict>
</plist>
EOF

echo
echo "Registered as $NAME. Left to do (docs/runners.md):"
echo "  - log in to the $ACCOUNT account (Fast User Switching, from the menu bar) and stay logged"
echo "    in: the runner starts with its session, and UTM needs one;"
echo "  - in that session, open UTM once, and allow the runner to control it when macOS asks;"
echo "  - for vmware_desktop and parallels: install and license VMware Fusion and Parallels"
echo "    Desktop (Pro or Business), and open each once in that session;"
echo "  - add mac-arm64 to the repository's BOX_RUNNERS variable."
