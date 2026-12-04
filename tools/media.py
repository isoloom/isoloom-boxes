#!/usr/bin/env python3
"""The upstream media every box is built from: verify the manifest's pins against upstream's
signatures, and pin newer releases.

    tools/media.py verify [BOX...] [--full]   check each pinned checksum against upstream
    tools/media.py pin [BOX...] [--hash]      move each box to upstream's newest release
    tools/media.py show BOX ARCH              print the media entry (JSON)

verify, per the entry's verify.method:
  signed-sums  download upstream's checksum file and its detached signature, check the signature
               with gpgv against the key in keys/ (its primary key's fingerprint must be the one
               the manifest pins), and check the ISO's line in it is the manifest's checksum.
  signed-iso   (Alpine) the signature is over the ISO itself: download the ISO, check the
               signature, then its checksum.
  pinned       (Windows evaluation ISOs) upstream publishes nothing to verify against: check the
               URL answers with the pinned size; --full downloads it and checks its SHA-256.

Packer then checks every ISO it downloads against the manifest's checksum, so a box is only ever
built from media that matched an upstream signature (or, for Windows, the SHA-256 pinned once).

gpgv (GnuPG) must be installed: apt-get install gpgv / brew install gnupg.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import manifest as mf  # noqa: E402

UA = {"User-Agent": "isoloom-boxes-media/1"}
CACHE = os.environ.get("ISO_CACHE", os.path.join(mf.ROOT, ".cache", "iso"))


class VerifyError(Exception):
    pass


# --- fetching -------------------------------------------------------------------------------

def _open(url: str, method: str = "GET", tries: int = 4):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers=UA, method=method)
            return urllib.request.urlopen(req, timeout=120)
        except urllib.error.HTTPError as e:
            if e.code in (403, 404, 410) or i == tries - 1:
                raise
        except (urllib.error.URLError, TimeoutError):
            if i == tries - 1:
                raise
        time.sleep(5 * (i + 1))
    raise AssertionError("unreachable")


def fetch(url: str) -> bytes:
    with _open(url) as r:
        return r.read()


def write(path: str, data: bytes) -> None:
    with open(path, "wb") as f:
        f.write(data)


def read_text(path: str) -> str:
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def fetch_text(url: str) -> str:
    return fetch(url).decode("utf-8", "replace")


def download_hash(url: str, algo: str, dest: str | None = None) -> tuple[str, int]:
    """Stream `url`, returning its digest and size; keep it at `dest` when given."""
    h = hashlib.new(algo)
    n = 0
    out = open(dest + ".part", "wb") if dest else None
    try:
        with _open(url) as r:
            while chunk := r.read(8 << 20):
                h.update(chunk)
                n += len(chunk)
                if out:
                    out.write(chunk)
    finally:
        if out:
            out.close()
    if dest:
        os.replace(dest + ".part", dest)
    return h.hexdigest(), n


def cached_iso(url: str, checksum: str | None) -> str:
    """The ISO at `url` in the local cache (ISO_CACHE), downloaded once and checked when the
    checksum is known."""
    os.makedirs(CACHE, exist_ok=True)
    path = os.path.join(CACHE, os.path.basename(url.split("?")[0]))
    if os.path.exists(path):
        if not checksum or file_hash(path, checksum.split(":")[0]) == checksum.split(":")[1]:
            return path
        os.remove(path)
    algo = checksum.split(":")[0] if checksum else "sha256"
    digest, _ = download_hash(url, algo, path)
    if checksum and digest != checksum.split(":")[1]:
        os.remove(path)
        raise VerifyError(f"{url}: {algo} {digest}, the manifest pins {checksum}")
    return path


def file_hash(path: str, algo: str) -> str:
    h = hashlib.new(algo)
    with open(path, "rb") as f:
        while chunk := f.read(8 << 20):
            h.update(chunk)
    return h.hexdigest()


# --- signatures -----------------------------------------------------------------------------

def gpgv(m: dict, key: str, signature: str, data: str) -> str:
    """Check `signature` (a file) over `data` (a file) with manifest key `key`; return the
    signing key's primary fingerprint, which must be the manifest's."""
    tool = shutil.which("gpgv") or shutil.which("gpgv2")
    gpg = shutil.which("gpg")
    if not tool or not gpg:
        raise VerifyError("gpgv and gpg are needed to check upstream signatures (apt-get install gpgv gpg / brew install gnupg)")
    k = m["keys"][key]
    with tempfile.TemporaryDirectory() as tmp:
        keyring = os.path.join(tmp, "keyring.gpg")
        subprocess.run([gpg, "--batch", "--homedir", tmp, "--dearmor", "--output", keyring,
                        os.path.join(mf.ROOT, k["file"])], check=True, capture_output=True)
        r = subprocess.run([tool, "--homedir", tmp, "--status-fd", "1", "--keyring", keyring, signature, data],
                           capture_output=True, text=True)
    valid = [line.split() for line in r.stdout.splitlines() if line.startswith("[GNUPG:] VALIDSIG ")]
    if r.returncode != 0 or not valid:
        raise VerifyError(f"bad signature {os.path.basename(signature)} with key {key}:\n{r.stderr.strip()}")
    primary = valid[0][-1].upper()
    if primary != k["fingerprint"]:
        raise VerifyError(f"signed by {primary}, the manifest pins {k['fingerprint']} for {key}")
    return primary


def sums_entry(text: str, file_name: str) -> str:
    """The digest of `file_name` in a SHA256SUMS/SHA512SUMS file (`<hex>  name` or `<hex> *name`)."""
    for line in text.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].lstrip("*") == file_name:
            return parts[0].lower()
    raise VerifyError(f"{file_name} isn't in the checksum file")


def algo_of(hex_digest: str) -> str:
    return {64: "sha256", 128: "sha512"}[len(hex_digest)]


# --- verify ---------------------------------------------------------------------------------

def verify(m: dict, name: str, arch: str, full: bool = False) -> str:
    md = mf.box(m, name)["media"][arch]
    v = md["verify"]
    url = md["urls"][0]
    file_name = os.path.basename(url)
    checksum = md.get("checksum")
    if v["method"] == "signed-sums":
        with tempfile.TemporaryDirectory() as tmp:
            sums, sig = os.path.join(tmp, "sums"), os.path.join(tmp, "sig")
            write(sums, fetch(v["sums"]))
            write(sig, fetch(v["signature"]))
            fpr = gpgv(m, v["key"], sig, sums)
            digest = sums_entry(read_text(sums), file_name)
        want = f"{algo_of(digest)}:{digest}"
        if checksum != want:
            raise VerifyError(f"{name}/{arch}: upstream's signed sums say {want}, the manifest pins {checksum}")
        if full:
            cached_iso(url, checksum)
        return f"{name}/{arch}: {file_name} matches upstream's signed checksums (key {fpr})"
    if v["method"] == "signed-iso":
        path = cached_iso(url, checksum)
        with tempfile.TemporaryDirectory() as tmp:
            sig = os.path.join(tmp, "sig")
            write(sig, fetch(v["signature"]))
            fpr = gpgv(m, v["key"], sig, path)
        return f"{name}/{arch}: {file_name} carries upstream's signature (key {fpr}) and the pinned checksum"
    # pinned
    if not checksum:
        raise VerifyError(f"{name}/{arch}: no checksum pinned yet (tools/media.py pin {name} --hash)")
    with _open(url, method="HEAD") as r:
        size = int(r.headers.get("Content-Length") or 0)
    if md.get("size") and size != md["size"]:
        raise VerifyError(f"{name}/{arch}: {url} is {size} bytes, the manifest pins {md['size']}")
    if full:
        cached_iso(url, checksum)
        return f"{name}/{arch}: {file_name} matches the pinned SHA-256"
    return f"{name}/{arch}: {file_name} answers with the pinned size (--full checks its SHA-256)"


# --- pin ------------------------------------------------------------------------------------

def _versions(listing: str, pattern: str) -> list[str]:
    found = set(re.findall(pattern, listing))
    return sorted(found, key=lambda s: [int(x) for x in re.findall(r"\d+", s)])


def _debian(major: str) -> tuple[str, dict]:
    base = "https://cdimage.debian.org/cdimage"
    current = _versions(fetch_text(f"{base}/release/"), rf'href="({major}\.\d+\.\d+)/"')
    archived = _versions(fetch_text(f"{base}/archive/"), rf'href="({major}\.\d+\.\d+)/"')
    release = (current or archived)[-1]
    roots = [f"{base}/release/{release}", f"{base}/archive/{release}"] if current else [f"{base}/archive/{release}"]
    media = {}
    for arch in ("amd64", "arm64"):
        iso = f"debian-{release}-{arch}-netinst.iso"
        media[arch] = {
            "urls": [f"{r}/{arch}/iso-cd/{iso}" for r in roots],
            "verify": {"method": "signed-sums", "sums": f"{roots[0]}/{arch}/iso-cd/SHA512SUMS",
                       "signature": f"{roots[0]}/{arch}/iso-cd/SHA512SUMS.sign", "key": "debian-cd"},
        }
    return release, media


def _ubuntu(series: str) -> tuple[str, dict]:
    points = _versions(fetch_text("https://releases.ubuntu.com/"), rf'href="({re.escape(series)}\.\d+)/"')
    release = points[-1] if points else series
    amd = f"https://releases.ubuntu.com/{release}"
    arm = f"https://cdimage.ubuntu.com/ubuntu/releases/{release}/release"
    return release, {
        "amd64": {"urls": [f"{amd}/ubuntu-{release}-live-server-amd64.iso",
                           f"https://old-releases.ubuntu.com/releases/{release}/ubuntu-{release}-live-server-amd64.iso"],
                  "verify": {"method": "signed-sums", "sums": f"{amd}/SHA256SUMS", "signature": f"{amd}/SHA256SUMS.gpg", "key": "ubuntu-cdimage"}},
        "arm64": {"urls": [f"{arm}/ubuntu-{release}-live-server-arm64.iso"],
                  "verify": {"method": "signed-sums", "sums": f"{arm}/SHA256SUMS", "signature": f"{arm}/SHA256SUMS.gpg", "key": "ubuntu-cdimage"}},
    }


def _alpine(branch: str) -> tuple[str, dict]:
    media, release = {}, None
    for arch, a in (("amd64", "x86_64"), ("arm64", "aarch64")):
        base = f"https://dl-cdn.alpinelinux.org/alpine/{branch}/releases/{a}"
        y = fetch_text(f"{base}/latest-releases.yaml")
        block = y.split("flavor: alpine-virt", 1)[1]
        iso = re.search(r"\n\s+iso: (\S+)", block).group(1)
        release = re.search(r"\n\s+version: (\S+)", block).group(1)
        media[arch] = {"urls": [f"{base}/{iso}"],
                       "verify": {"method": "signed-iso", "signature": f"{base}/{iso}.asc", "key": "alpine-ncopa"}}
    return release, media


def _kali() -> tuple[str, dict]:
    sums = fetch_text("https://cdimage.kali.org/current/SHA256SUMS")
    release = re.search(r"kali-linux-(\d{4}\.\d+)-installer-netinst-amd64\.iso", sums).group(1)
    base = f"https://cdimage.kali.org/kali-{release}"
    media = {}
    for arch in ("amd64", "arm64"):
        iso = f"kali-linux-{release}-installer-netinst-{arch}.iso"
        media[arch] = {"urls": [f"{base}/{iso}", f"https://old.kali.org/kali-images/kali-{release}/{iso}"],
                       "verify": {"method": "signed-sums", "sums": f"{base}/SHA256SUMS",
                                  "signature": f"{base}/SHA256SUMS.gpg", "key": "kali-archive"}}
    return release, media


def pin(m: dict, name: str, hash_pinned: bool = False) -> list[str]:
    """Move box `name` to upstream's newest release (checksums read from upstream's signed
    files, signatures checked), or, for pinned media, hash it with --hash."""
    b = mf.box(m, name)
    notes = []
    up = b.get("upstream")
    if up:
        release, media = {
            "debian": lambda: _debian(up["major"]),
            "ubuntu": lambda: _ubuntu(up["series"]),
            "alpine": lambda: _alpine(up["branch"]),
            "kali": _kali,
        }[up["kind"]]()
        for arch, md in media.items():
            if arch not in b["media"]:
                continue
            v = md["verify"]
            if v["method"] == "signed-sums":
                with tempfile.TemporaryDirectory() as tmp:
                    sums, sig = os.path.join(tmp, "sums"), os.path.join(tmp, "sig")
                    write(sums, fetch(v["sums"]))
                    write(sig, fetch(v["signature"]))
                    gpgv(m, v["key"], sig, sums)
                    digest = sums_entry(read_text(sums), os.path.basename(md["urls"][0]))
                md["checksum"] = f"{algo_of(digest)}:{digest}"
            else:  # signed-iso: the signature covers the ISO, so hash what was verified
                path = cached_iso(md["urls"][0], None)
                with tempfile.TemporaryDirectory() as tmp:
                    sig = os.path.join(tmp, "sig")
                    write(sig, fetch(v["signature"]))
                    gpgv(m, v["key"], sig, path)
                md["checksum"] = f"sha256:{file_hash(path, 'sha256')}"
            if b["media"][arch].get("checksum") != md["checksum"]:
                notes.append(f"{name}/{arch}: {b['release']} -> {release}")
            b["media"][arch] = {"urls": md["urls"], "checksum": md["checksum"], "verify": md["verify"]}
        b["release"] = release
    else:
        for arch, md in b["media"].items():
            if md["verify"]["method"] != "pinned":
                continue
            if not hash_pinned:
                notes.append(f"{name}/{arch}: pinned media, left as it is (--hash downloads and hashes it)")
                continue
            digest, size = download_hash(md["urls"][0], "sha256")
            if md.get("size") and size != md["size"]:
                raise VerifyError(f"{name}/{arch}: downloaded {size} bytes, the manifest says {md['size']}")
            md["checksum"], md["size"] = f"sha256:{digest}", size
            notes.append(f"{name}/{arch}: pinned sha256:{digest}")
    return notes


# --- command line ---------------------------------------------------------------------------

def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="cmd", required=True)
    v = sp.add_parser("verify")
    v.add_argument("boxes", nargs="*")
    v.add_argument("--arch", action="append")
    v.add_argument("--full", action="store_true", help="also download every ISO and check its checksum")
    p = sp.add_parser("pin")
    p.add_argument("boxes", nargs="*")
    p.add_argument("--hash", action="store_true", help="download pinned (Windows) media and pin its SHA-256")
    s = sp.add_parser("show")
    s.add_argument("box")
    s.add_argument("arch")
    a = ap.parse_args(argv)

    if a.cmd == "pin":
        # Pinning may start from entries that don't check yet (a checksum still to hash).
        with open(mf.MANIFEST, encoding="utf-8") as f:
            m = json.load(f)
        for name in a.boxes or list(m["boxes"]):
            for note in pin(m, name, a.hash):
                print(note)
        mf.save(m)
        return 0

    m = mf.load()
    if a.cmd == "show":
        print(json.dumps(mf.box(m, a.box)["media"][a.arch], indent=2))
        return 0
    failed = 0
    for name in a.boxes or list(m["boxes"]):
        for arch in mf.box(m, name)["media"]:
            if a.arch and arch not in a.arch:
                continue
            try:
                print("ok    " + verify(m, name, arch, a.full), flush=True)
            except (VerifyError, urllib.error.URLError, OSError) as e:
                failed += 1
                print(f"FAIL  {name}/{arch}: {e}", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
