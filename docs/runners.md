# Runners: which machine builds which provider

`manifest.json` maps every `<provider>/<arch>` to a runner (`builds`), and every runner to the
labels a job asks for (`runners`). The workflows build on the runners named in the `BOX_RUNNERS`
variable, or by default on the two GitHub-hosted ones.

| Runner | Kind | Builds and boots |
| --- | --- | --- |
| `linux-kvm` | GitHub-hosted, `ubuntu-24.04` | `libvirt/amd64` (QEMU with KVM), `virtualbox/amd64` |
| `windows-hosted` | GitHub-hosted, `windows-2025` | `hyperv/amd64` |
| `mac-arm64` | self-hosted Apple Silicon Mac | `libvirt/arm64` (QEMU with Apple's hypervisor), `utm/arm64`, `vmware_desktop/arm64` (Fusion), `parallels/arm64` |
| `linux-vmware` | self-hosted x86-64 Linux | `vmware_desktop/amd64` (Workstation) |

No GitHub-hosted runner can build the self-hosted ones: GitHub's arm64 macOS runners have no
nested virtualization, and VMware, Parallels and UTM need a machine of their own. Other projects
doing the same (Chef's [bento](https://github.com/chef/bento) builds every one of these
providers in GitHub Actions) run them on self-hosted machines too.

## The GitHub-hosted runners

Each job sets its own up (`.github/scripts/setup-runner.sh`), nothing to do:

- `linux-kvm`: QEMU, or VirtualBox with KVM unloaded.
- `windows-hosted`: Windows Server has no "Default Switch", so `setup-hyperv.ps1` gives the
  VMs an internal switch, NAT to the outside and a DHCP server, and lets them reach Packer's HTTP
  server through the firewall. `oscdimg` (Chocolatey's `windows-adk-oscdimg`) makes the Windows
  answer CD.

## The self-hosted runners

Each is set up by one script in `runners/`, run once on the machine, from a checkout of this
repository, logged in to `gh` as someone who administers it. Every one of them:

- runs the runner under an account of its own, never yours, and keeps it out of your files;
- installs a gate (`runners/gate.sh`, `runners/gate.ps1`) that the runner runs before every job:
  it fails any job that isn't the `release`, `unpublished` or `try` workflow on `main`, started by
  its schedule or by hand. Pull requests, from forks or not, never run there;
- registers on this repository only, with the labels `manifest.json` gives the runner;
- downloads GitHub's runner and checks it against its published SHA-256;
- never prints the registration token.

Then add the runner's name to the repository's `BOX_RUNNERS` variable (Settings, Secrets and
variables, Actions, Variables), for example `linux-kvm,windows-hosted,mac-arm64`. Before each
build, `.github/scripts/runner-check.sh` says what is missing on the runner, in seconds.

The ISOs a self-hosted runner downloads stay in its tool cache (`_work/_tool/packer_cache`), so
each is downloaded once; delete old ones there when a box moves to a new release.

### `mac-arm64`: an Apple Silicon Mac

```bash
sudo runners/mac-arm64.sh
```

It creates the standard account `isoloom-runner`, denies it your home folder, and installs with
Homebrew QEMU, xorriso, Python, UTM, Vagrant and the Vagrant VMware Utility. Then:

1. Log in to `isoloom-runner` (Fast User Switching) and stay logged in: the runner starts with
   its session, and UTM is driven through Apple events, which need one. In that session, open UTM
   once and allow the runner to control it when macOS asks.
2. For `vmware_desktop`: install VMware Fusion (free; Broadcom's download needs an account) and
   open it once in that session.
3. For `parallels`: install Parallels Desktop Pro or Business (the editions with `prlctl`),
   license it, and open it once in that session.

`sudo runners/mac-arm64.sh --uninstall` removes the runner, its account and the gate.

### `linux-vmware`: x86-64 Linux with VMware Workstation

Install VMware Workstation first: it is free, but Broadcom's download needs an account, so no
script can fetch it. Download the Linux bundle, then
`sudo sh VMware-Workstation-Full-*.bundle --console --required --eulas-agreed`. Then:

```bash
sudo runners/linux-vmware.sh
```

It creates the system account `isoloom-runner`, installs Python, xorriso, Vagrant and the Vagrant
VMware Utility (HashiCorp's apt repository, its key checked), and runs the runner as a systemd
service with no view of `/home`.

### A self-hosted Windows runner, if the hosted one can't

`hyperv/amd64` builds on GitHub's Windows runner. To build it on a machine of your own instead (a
Windows 10/11 Pro or Enterprise PC, whose Hyper-V has a "Default Switch"), from an elevated
PowerShell:

```powershell
runners\windows-hyperv.ps1
```

then point `hyperv/amd64` at `windows-hyperv` in `manifest.json`.
