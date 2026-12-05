"""The manifest (manifest.json at the repository's root): every box, the upstream media it is
built from (URLs, checksum, how the checksum is verified), and which provider and architecture
builds run on which runner. Standard library only, like every tool here.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "manifest.json"

PROVIDERS = ("libvirt", "virtualbox", "vmware_desktop", "hyperv", "utm", "parallels")
ARCHES = ("amd64", "arm64")
FAMILIES = ("debian", "kali", "ubuntu", "alpine", "fedora", "rocky", "arch", "windows")
# Installed by Anaconda, which finds its own files on the ISO by its volume label.
ANACONDA = ("fedora", "rocky")
# What boots an amd64 ISO on BIOS: GRUB, or (Rocky 9) isolinux.
BIOS_BOOTLOADERS = ("grub", "isolinux")
# Picks each hypervisor's guest OS type (packer/locals.pkr.hcl).
WINDOWS_GUESTS = ("server-2019", "server-2022", "server-2025", "11")
VERIFY_METHODS = ("signed-sums", "signed-iso", "pinned")
CHECKSUM = re.compile(r"^(sha256:[0-9a-f]{64}|sha512:[0-9a-f]{128})$")
BOX_NAME = re.compile(r"^[a-z0-9][a-z0-9._-]*$")

# The Packer source (builder) each Vagrant provider is built with.
SOURCE = {
    "libvirt": "qemu.vm",
    "virtualbox": "virtualbox-iso.vm",
    "vmware_desktop": "vmware-iso.vm",
    "hyperv": "hyperv-iso.vm",
    "utm": "utm-iso.vm",
    "parallels": "parallels-iso.vm",
}


class ManifestError(ValueError):
    pass


@dataclass(frozen=True)
class Build:
    """One box file to build: a box, for one provider and one architecture, on one runner."""

    box: str
    provider: str
    arch: str
    runner: str

    @property
    def file_name(self) -> str:
        return f"{self.provider}-{self.arch}.box"


def load(path: Path = MANIFEST) -> dict:
    m = json.loads(Path(path).read_text(encoding="utf-8"))
    check(m)
    return m


def save(m: dict, path: Path = MANIFEST) -> None:
    check(m)
    path = Path(path)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(m, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp.replace(path)


def check(m: dict) -> None:
    """Refuse a manifest that would build something else than it says."""
    problems = []
    if not BOX_NAME.match(m.get("org", "")):
        problems.append("org: a lowercase name")
    keys = m.get("keys", {})
    problems += _check_keys(keys)
    problems += _check_builds(m.get("builds", {}), m.get("runners", {}))
    for name, b in m.get("boxes", {}).items():
        problems += _check_box(f"boxes.{name}", name, b)
        for arch, md in b.get("media", {}).items():
            problems += _check_media(f"boxes.{name}.media.{arch}", arch, md, keys)
    if problems:
        raise ManifestError("manifest.json:\n  " + "\n  ".join(problems))


def _check_keys(keys: dict) -> list[str]:
    problems = []
    for name, k in keys.items():
        if not re.fullmatch(r"[0-9A-F]{40}", k.get("fingerprint", "")):
            problems.append(f"keys.{name}.fingerprint: 40 uppercase hex digits")
        if not k.get("file") or not (ROOT / k["file"]).is_file():
            problems.append(f"keys.{name}.file: {k.get('file')} is missing")
    return problems


def _check_builds(builds: dict, runners: dict) -> list[str]:
    problems = []
    for pa, runner in builds.items():
        provider, _, arch = pa.partition("/")
        if provider not in PROVIDERS or arch not in ARCHES:
            problems.append(f"builds.{pa}: <provider>/<arch>, one of {PROVIDERS} and {ARCHES}")
        if runner not in runners:
            problems.append(f"builds.{pa}: runner {runner!r} isn't in runners")
    return problems


def _check_box(where: str, name: str, b: dict) -> list[str]:
    problems = []
    if not BOX_NAME.match(name):
        problems.append(f"{where}: a lowercase box name")
    if b.get("family") not in FAMILIES:
        problems.append(f"{where}.family: one of {FAMILIES}")
    if not b.get("description"):
        problems.append(f"{where}.description: say what the box is")
    if not isinstance(b.get("public"), bool) or not b.get("licensing"):
        problems.append(
            f"{where}: public (true/false) and licensing (why its redistribution is allowed"
            " or not); see docs/licensing.md"
        )
    if not b.get("release"):
        problems.append(f"{where}.release: the upstream release the media is")
    problems += [
        f"{where}.providers: {p!r} isn't one of {PROVIDERS}"
        for p in b.get("providers", PROVIDERS)
        if p not in PROVIDERS
    ]
    if b.get("family") == "windows":
        w = b.get("windows", {})
        if w.get("guest") not in WINDOWS_GUESTS:
            problems.append(f"{where}.windows.guest: one of {WINDOWS_GUESTS}")
        if not isinstance(w.get("image", ""), str):
            problems.append(f"{where}.windows.image: the install.wim image's name")
    if b.get("family") in ANACONDA:
        problems += [
            f"{where}.media.{arch}.label: the ISO's volume label (tools/media.py pin reads it)"
            for arch, md in b.get("media", {}).items()
            if not md.get("label")
        ]
    if b.get("bios_bootloader", "grub") not in BIOS_BOOTLOADERS:
        problems.append(f"{where}.bios_bootloader: one of {BIOS_BOOTLOADERS}")
    if not b.get("media"):
        problems.append(f"{where}.media: at least one architecture")
    return problems


def _check_media(where: str, arch: str, md: dict, keys: dict) -> list[str]:
    problems = []
    if arch not in ARCHES:
        problems.append(f"{where}: one of {ARCHES}")
    urls = md.get("urls", [])
    if not urls or not all(u.startswith("https://") for u in urls):
        problems.append(f"{where}.urls: one or more https URLs")
    if not CHECKSUM.match(md.get("checksum") or ""):
        problems.append(
            f"{where}.checksum: sha256:<hex> or sha512:<hex> (tools/media.py pin fills it)"
        )
    v = md.get("verify", {})
    method = v.get("method")
    if method not in VERIFY_METHODS:
        problems.append(f"{where}.verify.method: one of {VERIFY_METHODS}")
    if method in ("signed-sums", "signed-iso") and v.get("key") not in keys:
        problems.append(f"{where}.verify.key: one of keys ({', '.join(keys)})")
    # signed-sums without a signature: the checksum file is signed inline (Fedora's).
    detached = method == "signed-iso" or (method == "signed-sums" and "signature" in v)
    if detached and not str(v.get("signature", "")).startswith("https://"):
        problems.append(f"{where}.verify.signature: an https URL (none: signed inline)")
    if method == "signed-sums" and not str(v.get("sums", "")).startswith("https://"):
        problems.append(f"{where}.verify.sums: an https URL")
    if method == "pinned" and not v.get("why"):
        problems.append(f"{where}.verify.why: say why upstream gives nothing to verify against")
    return problems


def box(m: dict, name: str) -> dict:
    try:
        return m["boxes"][name]
    except KeyError:
        raise ManifestError(
            f"no box {name!r} in manifest.json (boxes: {', '.join(m['boxes'])})"
        ) from None


def builds(
    m: dict,
    *,
    boxes: list[str] | None = None,
    providers: list[str] | None = None,
    arches: list[str] | None = None,
    runners: list[str] | None = None,
    private: bool = False,
) -> list[Build]:
    """Every build the manifest asks for, narrowed to the given boxes, providers, architectures
    and runners (None: all). Boxes that may not be redistributed (public: false) only when
    `private`, or when named in `boxes`."""
    out = []
    for name, b in m["boxes"].items():
        if boxes and name not in boxes:
            continue
        if not boxes and not private and not b["public"]:
            continue
        allowed = b.get("providers", PROVIDERS)
        for pa, runner in m["builds"].items():
            provider, _, arch = pa.partition("/")
            if provider not in allowed or arch not in b["media"]:
                continue
            if providers and provider not in providers:
                continue
            if arches and arch not in arches:
                continue
            if runners and runner not in runners:
                continue
            out.append(Build(name, provider, arch, runner))
    return out


def full_name(m: dict, name: str) -> str:
    """The box's name in Vagrant (`isoloom/debian-13`)."""
    return f"{m['org']}/{name}"
