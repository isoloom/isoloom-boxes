# isoloom-boxes

Vagrant boxes built from official, signature-checked operating system media, and published as a
static Vagrant box registry on Cloudflare R2 (or any folder). No box comes from another box
maker: each is installed from its distribution's own ISO, checked against the distribution's
signed checksums, by the Packer templates in this repository.

| Box | Built from | Architectures | Public |
| --- | --- | --- | --- |
| `isoloom/debian-11` | Debian 11 netinst ISO (past its LTS, for labs built on it) | amd64, arm64 | yes |
| `isoloom/debian-12` | Debian 12 netinst ISO | amd64, arm64 | yes |
| `isoloom/debian-13` | Debian 13 netinst ISO | amd64, arm64 | yes |
| `isoloom/alpine-3.19`, `isoloom/alpine-3.24`, `isoloom/alpine-3.25` | Alpine virt ISO | amd64, arm64 | yes |
| `isoloom/kali` | Kali netinst ISO, `kali-linux-headless` | amd64, arm64 | yes |
| `isoloom/fedora-45` | Fedora Server netinst ISO, kickstart | amd64, arm64 | yes |
| `isoloom/rocky-9`, `isoloom/rocky-10` | Rocky Linux boot ISO, kickstart | amd64, arm64 | no: the RESF's trademark terms |
| `isoloom/arch` | Arch Linux ISO, pacstrap (rolling) | amd64 | no: Arch's trademark terms |
| `isoloom/ubuntu-24.04` | Ubuntu Server live ISO | amd64, arm64 | no: Canonical's terms |
| `isoloom/windows-server-2019`, `-2022`, `-2025` | Microsoft's evaluation ISOs, Standard with the desktop | amd64 | no: evaluation licence |
| `isoloom/windows-server-2022-core`, `-2025-core` | Microsoft's evaluation ISOs, Standard without it (Server Core) | amd64 | no: evaluation licence |
| `isoloom/windows-11` | Microsoft's evaluation ISO, Enterprise 25H2 | amd64 | no: evaluation licence |

"Public: no" boxes can be built for yourself but are never published by this repository's
workflow: [docs/licensing.md](docs/licensing.md) says why, box by box. Isoloom uses
[gusztavvargadr's Windows boxes](https://packer.gusztavvargadr.me/) meanwhile; these templates
(their catalogue follows his, whose code is in the public domain) are kept building so that
Isoloom can switch to them if his boxes go away.

Each box is built for every hypervisor that can run it, one box name carrying them all:

| Vagrant provider | Packer builder | amd64 | arm64 |
| --- | --- | --- | --- |
| `libvirt` (also read by `vagrant-qemu`) | QEMU | yes | yes |
| `virtualbox` | VirtualBox | yes | no |
| `vmware_desktop` | VMware Workstation / Fusion | yes | yes (Linux) |
| `hyperv` | Hyper-V | yes | no |
| `utm` | UTM (Apple Silicon) | no | yes (Linux) |
| `parallels` | Parallels Desktop | no | yes (Linux) |

Every Linux box has the `vagrant` user (password `vagrant`, Vagrant's insecure keys, which Vagrant
replaces at the first `vagrant up`, passwordless sudo) and the hypervisor's guest tools. Every
Windows box answers WinRM over HTTP as `vagrant`/`vagrant`.

## Use a box

Point Vagrant at the box's `metadata.json` in the registry. Vagrant then picks the newest version
with a build for your provider and your computer's architecture, and checks its SHA-256:

```ruby
Vagrant.configure("2") do |config|
  config.vm.box     = "isoloom/debian-13"
  config.vm.box_url = "https://<registry>/isoloom/debian-13/metadata.json"
end
```

Pin a version with `config.vm.box_version = "202612.4.0"`. `vagrant box outdated` and
`vagrant box update` work as with any box server. `https://<registry>/index.json` lists every box,
its versions and builds.

Or add it by hand:

```sh
vagrant box add isoloom/debian-13 https://<registry>/isoloom/debian-13/metadata.json
```

### With Isoloom

The registry publishes an Isoloom image table, `https://<registry>/isoloom/images.yml`, mapping each
OS Isoloom knows (`debian@13`, `kali`, `alpine@3.24`, ...) to its box here:

```sh
curl -fsSLo images.yml https://<registry>/isoloom/images.yml
isoloom generate --target vagrant --images images.yml
```

or put its `os:` under `images:` in `~/.isoloom/defaults.yml` to use it for every project. On UTM,
Isoloom keeps its own UTM boxes: its image table has no UTM entry yet.

## Versions

A release's version is `<YYYYMM>.<day>.<n>`: `202612.4.0` is the first release built on
4 December 2026, `202612.4.1` a second one that day. Vagrant compares versions numerically, so a
later release is always newer. The scheduled release runs on the 1st of each month, so each box
picks up its distribution's updates (and its newest point release, once pinned) monthly.

A release only adds: a published version's files never change (`publish.py` refuses to overwrite
one), and old versions stay listed until someone retires them:

```sh
tools/publish.py retire debian-13 202612.4.0 --store s3://<bucket> --base-url https://<registry> [--delete-files]
```

or from GitHub Actions, with the repository's R2 credentials: Actions, retire, Run workflow
(box, version, and whether to delete its files too). A retired version's files stay served to
anyone with their URL unless they are deleted.

A release that fails after uploading a box file, before writing its metadata, leaves that file in
the bucket, listed nowhere. `prune` lists such files in a version still listed, and deletes them
with `--delete` (Actions, prune, Run workflow):

```sh
tools/publish.py prune fedora-45 202612.6.0 --store s3://<bucket> --base-url https://<registry> [--delete]
```

Each version's description names the upstream release it was built from (`13.8.0`).

## How a box is made

```
manifest.json         every box: its ISO's URLs, checksum, and how the checksum is verified
keys/                 the distributions' signing keys (fingerprints pinned in the manifest), and
                      Oracle's and HashiCorp's apt keys (fingerprints pinned in .github/scripts/setup-runner.sh)
packer/               one Packer configuration for every box and hypervisor
  sources.pkr.hcl       a source per hypervisor
  build.pkr.hcl         the linux and windows builds: provisioners, then the box
  http/                 installer answers: Debian/Kali preseed, Ubuntu autoinstall, Alpine
  windows/              Windows Setup's answers and first-logon script
  scripts/              provisioning: the vagrant user, guest tools, clean-up
  vagrantfiles/         the Vagrantfile inside each box
tools/media.py        verify and pin the media
tools/build.py        build one box file with Packer
tools/publish.py      upload, release (metadata.json, index.json), retire, prune, verify
tools/plan.py         the build matrix and the release's version
tools/try.sh          boot a published box from the registry and check it
```

1. **Media.** `tools/media.py verify` downloads each distribution's checksum file and its
   signature (Debian's `SHA512SUMS.sign`, Ubuntu's and Kali's `SHA256SUMS.gpg`; Alpine signs the
   ISO itself), checks the signature with `gpgv` against the key in `keys/` whose fingerprint the
   manifest pins, and checks the manifest's checksum is the signed one. Microsoft signs nothing
   for its evaluation ISOs: their SHA-256 was pinned once by downloading them. Packer then refuses
   any ISO whose checksum isn't the manifest's.
2. **Build.** `tools/build.py <box> --provider <p> --arch <a>` runs Packer for one box file:
   `output/<box>/<provider>-<arch>.box`.
3. **Publish.** `tools/publish.py upload` puts the file at
   `<org>/<box>/<version>/<provider>-<arch>.box`, checks it is served at its public URL with the
   right size, and writes a small fragment. `tools/publish.py release` merges the fragments into
   `<org>/<box>/metadata.json` (the same shape as HCP Vagrant's API) and rewrites `index.json`
   and `isoloom/images.yml`. Metadata only ever names files already served.

### Build one yourself

Install [Packer](https://developer.hashicorp.com/packer/install), GnuPG (for `media.py`), and
the hypervisor. Then:

```sh
python3 tools/media.py verify debian-13
python3 tools/build.py debian-13 --provider libvirt --arch arm64
```

QEMU builds use KVM on Linux and Apple's hypervisor on a Mac; arm64 needs QEMU's UEFI firmware
(found where Homebrew and Debian put it, or set `EFI_FIRMWARE_CODE`/`EFI_FIRMWARE_VARS`).
UTM builds need a logged-in desktop session that lets the terminal control UTM (System Settings,
Privacy & Security, Automation). Hyper-V builds need `oscdimg` (Windows ADK) or `xorriso` for the
answers' CD.

To keep boxes in a folder instead of a bucket (a NAS share, say), publish to it:

```sh
python3 tools/publish.py upload debian-13 output/debian-13/libvirt-arm64.box --version 202612.4.0 \
  --provider libvirt --arch arm64 --store /path/to/registry --base-url file:///path/to/registry --out frag.json
python3 tools/publish.py release frag.json --store /path/to/registry --base-url file:///path/to/registry
```

A box marked `public: false` needs `--private-store` there, to say nobody else downloads from it.

## Add a box

1. Add it to `manifest.json`: `family` (how it installs: `debian`, `kali`, `ubuntu`, `alpine` or
   `windows`), `description`, `public` and `licensing` (read [docs/licensing.md](docs/licensing.md)
   first), `isoloom_os` when Isoloom knows the OS, `upstream` (where `media.py pin` finds newer
   releases), and `media` per architecture with `verify` naming the signed checksum file, its
   signature and the key. A new signing key goes in `keys/` with its fingerprint in `keys`.
2. `python3 tools/media.py pin <box>` fills in the release and the checksums from the signed
   files; `python3 tools/media.py verify <box>` checks them.
3. A new installer family needs its answers in `packer/http/`, its boot command in
   `packer/locals.pkr.hcl`, and its packages in `packer/scripts/linux/`.
4. `./lint.sh && ./check.sh`, then build it on each hypervisor you can.

Moving a box to its distribution's newest point release is `python3 tools/media.py pin <box>`
(Windows: `pin <box> --hash`), reviewed and merged like any change.

## Releasing from GitHub Actions

`.github/workflows/release.yml` builds and publishes, on the 1st of each month or by hand
(Actions, release, Run workflow: choose boxes, providers, architectures, runners). Builds that
fail leave the others to be released; the registry only lists files it serves.

Set up once (Cloudflare dashboard, then the repository's settings):

1. An R2 bucket, with a **custom domain** for public access (Settings, Public access). That domain
   is the registry's base URL.
2. An R2 API token with **Object Read & Write** on that bucket only.
3. Repository secrets: `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_ENDPOINT`
   (`https://<account id>.r2.cloudflarestorage.com`). Variables: `R2_BUCKET`,
   `BOXES_BASE_URL` (`https://<custom domain>`).
4. Optional self-hosted runners for what GitHub's runners can't build, each set up by one script
   in `runners/` and named in the `BOX_RUNNERS` variable (`linux-kvm,windows-hosted,mac-arm64`):
   - `mac-arm64`: an Apple Silicon Mac with QEMU, VMware Fusion and Parallels Desktop, for the
     arm64 builds (UTM's are built by hand: they need a logged-in desktop session);
   - `linux-vmware`: Linux with VMware Workstation, for `vmware_desktop` amd64.

   Without them, GitHub's runners build `libvirt` and `virtualbox` (Linux) and `hyperv`
   (Windows), for amd64. [docs/runners.md](docs/runners.md) has each runner and its set-up.

## Checks

`./lint.sh` runs the static checks, each tool pinned and run through
[uv](https://docs.astral.sh/uv/): ruff (Python lint and format, configured in `pyproject.toml`),
shellcheck, actionlint, zizmor (the workflows' security: pinned actions, no credentials left
in checkouts, no `${{ }}` expanded into scripts), and PSScriptAnalyzer over the PowerShell
scripts (with `pwsh` installed; CI's runner has it). `./check.sh` runs the unit tests, loads the
manifest, and runs `packer fmt` and `packer validate` over a box of each kind on each hypervisor.
The pre-push hook (`git config core.hooksPath .githooks`) runs both.

`tools/try.sh <metadata URL> <provider> [arch]` boots a published box the way its users do and
checks it: SSH with Vagrant's key replaced, passwordless sudo, DHCP on `eth0`, host keys made on
the VM, the guest tools running, and a synced folder (VirtualBox's shared folders, rsync
elsewhere). `.github/workflows/try.yml` runs it after every release, and by hand, each build on
the runner that builds it.

`.github/workflows/check.yml` runs the same two on every push and pull request, and re-verifies
every pinned ISO against its upstream signature, weekly too, so a moved URL or a rotated key
shows up before a release. Every workflow starts with no token permissions and grants each job
only `contents: read`; actions are pinned to commit SHAs, which Dependabot updates monthly.
Packer's plugins are pinned to exact versions in `packer/plugins.pkr.hcl`; the check workflow
caches them on `main` and the release workflow only reads that cache, so a build downloads none
from GitHub (whose API rate-limits a runner).

`.github/workflows/unpublished.yml` builds every box that isn't published, on the same runners,
on the 15th of each month and by hand, then deletes it: never uploaded, as an
artifact of a public repository can be downloaded by anyone. A box that stops building shows up
there, not on the day it is needed.

## Licence

This repository is under the [Apache License 2.0](LICENSE) ([NOTICE](NOTICE)). The boxes are not:
each is its operating system, under its own licence and trademark policy ([docs/licensing.md](docs/licensing.md)).
