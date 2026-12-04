"""The manifest (manifest.json at the repository's root): every box, the upstream media it is
built from (URLs, checksum, how the checksum is verified), and which provider and architecture
builds run on which runner. Standard library only, like every tool here.
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MANIFEST = os.path.join(ROOT, "manifest.json")

PROVIDERS = ("libvirt", "virtualbox", "vmware_desktop", "hyperv", "utm", "parallels")
ARCHES = ("amd64", "arm64")
FAMILIES = ("debian", "kali", "ubuntu", "alpine", "windows")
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


def load(path: str = MANIFEST) -> dict:
    with open(path, encoding="utf-8") as f:
        m = json.load(f)
    check(m)
    return m


def save(m: dict, path: str = MANIFEST) -> None:
    check(m)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(m, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(tmp, path)


def check(m: dict) -> None:
    """Refuse a manifest that would build something else than it says."""
    problems = []
    if not BOX_NAME.match(m.get("org", "")):
        problems.append("org: a lowercase name")
    keys = m.get("keys", {})
    for name, k in keys.items():
        if not re.fullmatch(r"[0-9A-F]{40}", k.get("fingerprint", "")):
            problems.append(f"keys.{name}.fingerprint: 40 uppercase hex digits")
        if not os.path.exists(os.path.join(ROOT, k.get("file", ""))):
            problems.append(f"keys.{name}.file: {k.get('file')} is missing")
    runners = m.get("runners", {})
    for pa, runner in m.get("builds", {}).items():
        provider, _, arch = pa.partition("/")
        if provider not in PROVIDERS or arch not in ARCHES:
            problems.append(f"builds.{pa}: <provider>/<arch>, one of {PROVIDERS} and {ARCHES}")
        if runner not in runners:
            problems.append(f"builds.{pa}: runner {runner!r} isn't in runners")
    for name, box in m.get("boxes", {}).items():
        where = f"boxes.{name}"
        if not BOX_NAME.match(name):
            problems.append(f"{where}: a lowercase box name")
        if box.get("family") not in FAMILIES:
            problems.append(f"{where}.family: one of {FAMILIES}")
        if not box.get("description"):
            problems.append(f"{where}.description: say what the box is")
        if not isinstance(box.get("public"), bool) or not box.get("licensing"):
            problems.append(f"{where}: public (true/false) and licensing (why its redistribution is allowed or not); see docs/licensing.md")
        if not box.get("release"):
            problems.append(f"{where}.release: the upstream release the media is")
        for p in box.get("providers", PROVIDERS):
            if p not in PROVIDERS:
                problems.append(f"{where}.providers: {p!r} isn't one of {PROVIDERS}")
        if box.get("family") == "windows" and not isinstance(box.get("windows", {}).get("image_index"), int):
            problems.append(f"{where}.windows.image_index: the install.wim image to install")
        media = box.get("media", {})
        if not media:
            problems.append(f"{where}.media: at least one architecture")
        for arch, md in media.items():
            mw = f"{where}.media.{arch}"
            if arch not in ARCHES:
                problems.append(f"{mw}: one of {ARCHES}")
            urls = md.get("urls", [])
            if not urls or not all(u.startswith("https://") for u in urls):
                problems.append(f"{mw}.urls: one or more https URLs")
            if not CHECKSUM.match(md.get("checksum") or ""):
                problems.append(f"{mw}.checksum: sha256:<hex> or sha512:<hex> (tools/media.py pin fills it)")
            v = md.get("verify", {})
            method = v.get("method")
            if method not in VERIFY_METHODS:
                problems.append(f"{mw}.verify.method: one of {VERIFY_METHODS}")
            if method in ("signed-sums", "signed-iso"):
                if v.get("key") not in keys:
                    problems.append(f"{mw}.verify.key: one of keys ({', '.join(keys)})")
                if not str(v.get("signature", "")).startswith("https://"):
                    problems.append(f"{mw}.verify.signature: an https URL")
            if method == "signed-sums" and not str(v.get("sums", "")).startswith("https://"):
                problems.append(f"{mw}.verify.sums: an https URL")
            if method == "pinned" and not v.get("why"):
                problems.append(f"{mw}.verify.why: say why upstream gives nothing to verify against")
    if problems:
        raise ManifestError("manifest.json:\n  " + "\n  ".join(problems))


def box(m: dict, name: str) -> dict:
    try:
        return m["boxes"][name]
    except KeyError:
        raise ManifestError(f"no box {name!r} in manifest.json (boxes: {', '.join(m['boxes'])})") from None


def builds(m: dict, boxes=None, providers=None, arches=None, runners=None, private=False) -> list[Build]:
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
