# Licensing: what this repository and its registry may hand out

Two things are published here, under different rules:

1. **This repository** (Packer templates, scripts, tools, docs): our own work, under the
   [Apache License 2.0](../LICENSE). The few third-party files are listed in [NOTICE](../NOTICE).
   No operating system and no ISO is in the repository.
2. **The boxes in the registry**: each is a copy of someone else's operating system, installed
   from their media and slightly changed (the `vagrant` user, SSH or WinRM settings, the
   hypervisor's guest tools). Publishing a box is redistributing that operating system, so it
   is allowed only where its terms allow it.

This page is our reading of those terms, written so the decision behind each box can be checked.
It isn't legal advice: the owner confirms it before the registry is public, and again when a box
is added.

## The rule in the manifest

Every box in [manifest.json](../manifest.json) says `public: true` or `public: false`, and
`licensing`: why. The tools enforce it:

- `tools/plan.py` leaves `public: false` boxes out of every build list unless asked by name or with
  `--private`.
- The release workflow refuses to build them at all: on a public repository both the bucket and
  the workflow's artifacts hand files out.
- `tools/publish.py upload` refuses to put one in a store unless told `--private-store` (a store
  nobody else can download from: a NAS share, a bucket with no public access).

## Each box

| Box | Public | Why |
| --- | --- | --- |
| `debian-11`, `debian-12`, `debian-13` | yes | Debian is free software; the box holds only packages from Debian's `main`, `contrib` and `non-free-firmware` archives, each redistributable under its licence. Debian's trademark policy allows naming a box after it. |
| `alpine-3.19`, `alpine-3.24`, `alpine-3.25` | yes | Free software, packages from Alpine's `main` and `community` repositories only. |
| `kali` | yes | Free software built on Debian; Kali publishes its own Vagrant box. Ours is unofficial and the description says what it is. OffSec's trademark guidelines ask that the name be used as written ("Kali Linux"), not modified. |
| `fedora-45` | yes | Free software. Fedora's trademark guidelines allow virtual images of unmodified Fedora under its name, with only the minor changes needed to run on the hypervisor, and nothing from outside Fedora pre-installed: the box holds only packages from Fedora's repositories (its VirtualBox guest tools are Fedora's `virtualbox-guest-additions`, not Oracle's installer). Its description says the Fedora Project doesn't provide or endorse it, and carries the attribution "Fedora is a trademark of Red Hat, Inc.". |
| `rocky-9`, `rocky-10` | **no** | Free software, but the RESF's trademark guidelines need its written permission before the Rocky Linux name is used in a product's name, and the VirtualBox build carries Oracle's Guest Additions, which aren't a Rocky package. Ways to make it public: ask the RESF, or name the box without the mark. |
| `arch` | **no** | Free software, but Arch's trademark policy lets a configured image use the name only as a "Remix", labelled as not Arch Linux as distributed, and a name beginning with "Arch" needs permission. Ways to make it public: name and label it as a Remix, or ask Arch. |
| `ubuntu-24.04` | **no** | Canonical's IP rights policy: you may redistribute Ubuntu only unmodified; a modified Ubuntu, virtual machine images included, may carry the Ubuntu name only with Canonical's approval, else the trademarks must be removed and the binaries rebuilt. This box is modified. Ways to make it public: ask Canonical, or use an image Canonical publishes itself. |
| `windows-server-2019`, `-2022`, `-2025`, `-2022-core`, `-2025-core`, `windows-11` | **no** | Microsoft's evaluation licence is for installing and testing the software, not for publishing it for others to download. Build these for yourself (`tools/build.py`) and keep them in a private store. Community boxes that publish Windows evaluation images exist, but that is their risk, not a permission. |

## What every box carries besides the OS

- **Vagrant's insecure public keys** (`packer/files/vagrant.pub`), from
  [hashicorp/vagrant](https://github.com/hashicorp/vagrant/tree/main/keys), MIT-licensed, which
  publishes them for exactly this use. Vagrant replaces them at the first `vagrant up`.
- **Guest tools**, by hypervisor:
  - QEMU, UTM: `qemu-guest-agent` (GPL), `spice-vdagent` (GPL), from the distribution.
  - VMware: `open-vm-tools` (LGPL/GPL) from the distribution on Linux. On Windows, VMware Tools
    from the hypervisor's own ISO, under VMware's licence (Windows boxes are private anyway).
  - VirtualBox: the Guest Additions from VirtualBox's ISO, GPL v3 (Alpine: its own package).
  - Hyper-V: `hyperv-daemons` / `linux-cloud-tools` (GPL) from the distribution; built into Windows.
  - Parallels: Parallels Tools, proprietary, from Parallels Desktop's ISO. Parallels' product
    terms allow distributing and installing them to make Parallels virtual machines work better,
    which is what a box does; [bento](https://github.com/chef/bento) publishes Parallels boxes
    with them. Building them needs a Parallels Desktop edition with `prlctl` (Pro or Business),
    whose own licence the runner's owner checks for this use.
- **cloud-init** (Apache 2.0 / GPL v3, from the distribution) on Debian.

## Source code

Most of each box is GPL software in binary form. Redistributing it brings the GPL's obligation to
make the corresponding source available. Each version's description in `metadata.json` names
the exact upstream release it was built from, and the sources of that release stay on upstream's
archives (Debian's at `deb.debian.org` and `snapshot.debian.org`, Alpine's `aports` at each
release's tag, Kali's at `http.kali.org`). Whether pointing there is enough, or the registry must
keep the sources next to the boxes, is the owner's call; keeping them would mean mirroring each
release's source packages to the bucket.

## The tools that build the boxes

Packer and Vagrant are under the Business Source License 1.1: using them to build boxes and to
run them is allowed. The registry serves static files and contains none of their code.

## Adding a box

A new box gets `public` and `licensing` in the manifest (the manifest refuses one without them):
read its distribution's licence and trademark policy first, and record what they allow. When in
doubt, `public: false`.
