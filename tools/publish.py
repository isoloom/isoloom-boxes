#!/usr/bin/env python3
"""Publish boxes to a static Vagrant box registry: Cloudflare R2 (any S3 API), or a folder.

Layout of the registry, the same as HCP Vagrant's API answers, so Vagrant reads it with
`config.vm.box_url = "<base-url>/<org>/<name>/metadata.json"`:

    <org>/<name>/<version>/<provider>-<arch>.box
    <org>/<name>/metadata.json     name, description, versions[].providers[]
    index.json                     every box: its metadata URL, versions and builds
    isoloom/images.yml             Isoloom's image table for the published boxes

    tools/publish.py upload  BOX FILE --version V --provider P --arch A --out F
                             --store S --base-url U
    tools/publish.py release FRAGMENT... --store S --base-url U
    tools/publish.py retire  BOX VERSION --store S --base-url U [--delete-files]
    tools/publish.py prune   BOX VERSION --store S --base-url U [--delete]
    tools/publish.py index   --store S --base-url U
    tools/publish.py access  --store S --base-url U       the credentials and URL, before a build
    tools/publish.py images  --base-url U              Isoloom's image table (YAML)
    tools/publish.py verify  --base-url U [BOX...]

upload puts one box file in the store (never over an existing one) and checks it is served at
its public URL with the right size, then writes a fragment (JSON) describing it. release merges
fragments into each box's metadata.json, only those whose file the public URL serves, and
rewrites index.json. A release only ever adds: existing versions stay until `retire` removes one.
prune lists (and with --delete, deletes) the box files of a published version that its
metadata.json doesn't list, which a release that failed after its upload leaves behind.

--store is s3://<bucket> (the aws CLI, pointed at R2 by AWS_ENDPOINT_URL and the usual
AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY) or a folder (a path or file:// URL).
--base-url is where the store is served: https://<custom domain>, or file:///<folder>.
"""

from __future__ import annotations

import argparse
import datetime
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
import urllib.parse
import urllib.request
from pathlib import Path

import manifest as mf

BOX_CACHE = "public, max-age=31536000, immutable"
JSON_CACHE = "public, max-age=300"
VERSION = re.compile(r"^\d+\.\d+\.\d+$")
UA = {"User-Agent": "isoloom-boxes-publish/1"}


class PublishError(Exception):
    pass


def read_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def file_url_path(url: str) -> Path:
    return Path(urllib.parse.unquote(urllib.parse.urlparse(url).path))


def atomic_write(dest: Path, data: bytes) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    part.write_bytes(data)
    part.replace(dest)


# --- stores ---------------------------------------------------------------------------------


class FolderStore:
    """A registry in a folder (a NAS share, a test's temporary folder)."""

    def __init__(self, root: str):
        self.root = file_url_path(root) if root.startswith("file://") else Path(root)

    def _path(self, key: str) -> Path:
        return self.root.joinpath(*key.split("/"))

    def size(self, key: str) -> int | None:
        p = self._path(key)
        return p.stat().st_size if p.is_file() else None

    def get(self, key: str) -> bytes | None:
        p = self._path(key)
        return p.read_bytes() if p.is_file() else None

    def put_file(self, key: str, path: Path, content_type: str, cache: str) -> None:
        dest = self._path(key)
        dest.parent.mkdir(parents=True, exist_ok=True)
        part = dest.with_name(dest.name + ".part")
        shutil.copyfile(path, part)
        part.replace(dest)

    def put_bytes(self, key: str, data: bytes, content_type: str, cache: str) -> None:
        atomic_write(self._path(key), data)

    def delete(self, key: str) -> None:
        self._path(key).unlink(missing_ok=True)

    def check_access(self) -> None:
        if self.root.exists() and not self.root.is_dir():
            raise PublishError(f"{self.root} isn't a folder")

    def keys(self, prefix: str) -> list[str]:
        base = self._path(prefix.rstrip("/"))
        return sorted(p.relative_to(self.root).as_posix() for p in base.rglob("*") if p.is_file())


class S3Store:
    """A registry in an S3 bucket (Cloudflare R2), through the aws CLI."""

    def __init__(self, url: str):
        self.bucket = urllib.parse.urlparse(url).netloc
        if not self.bucket:
            raise PublishError(f"{url}: s3://<bucket>")
        if not shutil.which("aws"):
            raise PublishError("the aws CLI is needed for an s3:// store")
        self.env = dict(os.environ)
        # R2 takes no default CRC checksums on some operations: ask only where they are needed.
        self.env.setdefault("AWS_REQUEST_CHECKSUM_CALCULATION", "when_required")
        self.env.setdefault("AWS_RESPONSE_CHECKSUM_VALIDATION", "when_required")
        self.env.setdefault("AWS_DEFAULT_REGION", "auto")

    def _aws(
        self, *args: str, check: bool = True, capture: bool = True
    ) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["aws", *args], env=self.env, check=check, capture_output=capture, text=True
        )

    def size(self, key: str) -> int | None:
        r = self._aws("s3api", "head-object", "--bucket", self.bucket, "--key", key, check=False)
        if r.returncode != 0:
            if "404" in r.stderr or "Not Found" in r.stderr:
                return None
            raise PublishError(f"head-object {key}: {r.stderr.strip()}{self._why()}")
        return int(json.loads(r.stdout)["ContentLength"])

    def _why(self) -> str:
        """A HEAD error has no body, so only its status (400, 403): a listing's error says
        what is wrong (a malformed access key, a bucket the token can't read)."""
        try:
            self.check_access()
        except PublishError as e:
            return f"\n  {e}"
        return ""

    def check_access(self) -> None:
        """Refuse credentials that can't list the bucket, with R2's own reason."""
        r = self._aws(
            "s3api", "list-objects-v2", "--bucket", self.bucket, "--max-keys", "1", check=False
        )
        if r.returncode:
            raise PublishError(f"listing s3://{self.bucket}: {r.stderr.strip()}")

    def get(self, key: str) -> bytes | None:
        if self.size(key) is None:
            return None
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "obj"
            self._aws("s3", "cp", "--no-progress", f"s3://{self.bucket}/{key}", str(out))
            return out.read_bytes()

    def put_file(self, key: str, path: Path, content_type: str, cache: str) -> None:
        self._aws(
            "s3",
            "cp",
            "--no-progress",
            "--content-type",
            content_type,
            "--cache-control",
            cache,
            str(path),
            f"s3://{self.bucket}/{key}",
            capture=False,
        )

    def put_bytes(self, key: str, data: bytes, content_type: str, cache: str) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "obj"
            p.write_bytes(data)
            self.put_file(key, p, content_type, cache)

    def delete(self, key: str) -> None:
        self._aws("s3", "rm", f"s3://{self.bucket}/{key}")

    def keys(self, prefix: str) -> list[str]:
        r = self._aws(
            "s3api",
            "list-objects-v2",
            "--bucket",
            self.bucket,
            "--prefix",
            prefix,
            "--query",
            "Contents[].Key",
            "--output",
            "json",
        )
        return sorted(json.loads(r.stdout or "null") or [])


def store_for(url: str):
    return S3Store(url) if url.startswith("s3://") else FolderStore(url)


# --- public URLs ----------------------------------------------------------------------------


def public_url(base_url: str, key: str) -> str:
    return base_url.rstrip("/") + "/" + key


def served_size(url: str, tries: int = 6) -> int | None:
    """The size the public URL serves, or None when it serves nothing (404)."""
    if url.startswith("file://"):
        p = file_url_path(url)
        return p.stat().st_size if p.is_file() else None
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers=UA, method="HEAD")
            with urllib.request.urlopen(req, timeout=60) as r:
                return int(r.headers.get("Content-Length") or -1)
        except urllib.error.HTTPError as e:
            if e.code == 404 and i >= 2:
                return None
        except (urllib.error.URLError, TimeoutError):
            pass
        time.sleep(5 * (i + 1))
    return None


def fetch_json(url: str):
    if url.startswith("file://"):
        p = file_url_path(url)
        return read_json(p) if p.is_file() else None
    sep = "&" if "?" in url else "?"
    try:
        req = urllib.request.Request(f"{url}{sep}t={int(time.time())}", headers=UA)
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        if e.code in (403, 404):
            return None
        raise


# --- metadata -------------------------------------------------------------------------------


def version_key(v: str) -> tuple:
    return tuple(int(x) for x in v.split("."))


def merge(
    meta: dict | None, name: str, description: str, fragments: list[dict], replace: bool = False
) -> dict:
    """`meta` (a box's metadata.json, or None) with the fragments' builds added. A build that is
    already there with another checksum is refused unless `replace`: a version's file never
    changes under someone who downloaded it. Versions are never dropped here."""
    meta = json.loads(json.dumps(meta)) if meta else {"name": name, "versions": []}
    if meta.get("name") != name:
        raise PublishError(f"metadata.json names {meta.get('name')!r}, not {name!r}")
    meta["description"] = description
    for fr in fragments:
        if fr["box"] != name:
            raise PublishError(f"fragment for {fr['box']} merged into {name}")
        version = next((v for v in meta["versions"] if v["version"] == fr["version"]), None)
        if version is None:
            version = {"version": fr["version"], "status": "active", "providers": []}
            meta["versions"].append(version)
        if fr.get("version_description"):
            version["description"] = fr["version_description"]
        entry = {
            "name": fr["provider"],
            "architecture": fr["arch"],
            "default_architecture": False,
            "url": fr["url"],
            "checksum_type": fr["checksum_type"],
            "checksum": fr["checksum"],
        }
        same = [
            p
            for p in version["providers"]
            if p["name"] == fr["provider"] and p["architecture"] == fr["arch"]
        ]
        if same and same[0]["checksum"] != fr["checksum"] and not replace:
            raise PublishError(
                f"{name} {fr['version']} already has a {fr['provider']}/{fr['arch']} build"
                " with another checksum: publish a new version"
                " (or --replace, which breaks anyone who downloaded it)"
            )
        version["providers"] = [p for p in version["providers"] if p not in same] + [entry]
    for version in meta["versions"]:
        version["providers"].sort(key=lambda p: (p["name"], p["architecture"]))
        for prov in {p["name"] for p in version["providers"]}:
            builds = [p for p in version["providers"] if p["name"] == prov]
            default = next((p for p in builds if p["architecture"] == "amd64"), builds[0])
            for p in builds:
                p["default_architecture"] = p is default
    meta["versions"].sort(key=lambda v: version_key(v["version"]), reverse=True)
    return meta


def index_entry(meta: dict, metadata_url: str) -> dict:
    return {
        "box": meta["name"],
        "description": meta.get("description", ""),
        "metadata": metadata_url,
        "versions": [v["version"] for v in meta["versions"]],
        "providers": sorted(
            {f"{p['name']}/{p['architecture']}" for v in meta["versions"] for p in v["providers"]}
        ),
    }


def write_index(store, base_url: str, m: dict) -> list[dict]:
    """index.json, and isoloom/images.yml: Isoloom's image table for the published boxes."""
    org = m["org"]
    idx = []
    for key in store.keys(f"{org}/"):
        if re.fullmatch(rf"{re.escape(org)}/[^/]+/metadata\.json", key):
            meta = json.loads(store.get(key))
            idx.append(index_entry(meta, public_url(base_url, key)))
    idx.sort(key=lambda e: e["box"])
    store.put_bytes("index.json", json_bytes(idx), "application/json", JSON_CACHE)
    published = {e["box"]: {p.split("/")[0] for p in e["providers"]} for e in idx}
    store.put_bytes(
        "isoloom/images.yml",
        isoloom_images(m, base_url, published).encode(),
        "application/yaml",
        JSON_CACHE,
    )
    return idx


def isoloom_images(m: dict, base_url: str, published: dict[str, set[str]] | None = None) -> str:
    """Isoloom's image table (`isoloom generate --images images.yml`) pointing each OS Isoloom
    knows at its box here. `published`: box name to its providers (None: every box, every
    provider the manifest builds). Isoloom's table has no UTM key yet: on UTM, Isoloom still boots
    its built-in UTM boxes (or overrides.vagrant.machines.<m>.boxes.utm)."""
    lines = [
        "# Isoloom's image table for the isoloom-boxes registry, written by tools/publish.py.",
        "#   isoloom generate --target vagrant --images images.yml",
        "# or under `images:` in ~/.isoloom/defaults.yml. Each box carries every provider's build;",
        "# Vagrant picks the build for the provider and the computer's architecture.",
        "os:",
    ]
    for short, b in m["boxes"].items():
        name = mf.full_name(m, short)
        if not b.get("isoloom_os") or (published is not None and name not in published):
            continue
        lines.append(f"  {b['isoloom_os']}:")
        lines.append(f"    vagrant: {name}")
        lines.append(f"    box_url: {public_url(base_url, name + '/metadata.json')}")
    return "\n".join(lines) + "\n"


def json_bytes(obj) -> bytes:
    return (json.dumps(obj, indent=1, ensure_ascii=False) + "\n").encode()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(8 << 20):
            h.update(chunk)
    return h.hexdigest()


# --- commands -------------------------------------------------------------------------------


def cmd_upload(a, m) -> int:
    b = mf.box(m, a.box)
    if not VERSION.match(a.version):
        raise PublishError(f"version {a.version!r}: <major>.<minor>.<patch>, digits only")
    if a.provider not in mf.PROVIDERS or a.arch not in b["media"]:
        raise PublishError(f"{a.box} has no {a.provider}/{a.arch} build")
    if not b["public"] and not a.private_store:
        raise PublishError(
            f"{a.box} may not be redistributed ({b['licensing']}): publish it only to a store"
            " nobody else can download from, and say so with --private-store"
        )
    store = store_for(a.store)
    name = mf.full_name(m, a.box)
    key = f"{name}/{a.version}/{a.provider}-{a.arch}.box"
    size = a.file.stat().st_size
    digest = sha256_file(a.file)
    existing = store.size(key)
    if existing is not None and not a.replace:
        raise PublishError(
            f"{key} is already in the store ({existing} bytes): publish a new version"
        )
    print(f"uploading {a.file} ({size / 2**30:.2f} GiB) to {key}", flush=True)
    store.put_file(key, a.file, "application/octet-stream", BOX_CACHE)
    url = public_url(a.base_url, key)
    served = served_size(url)
    if served != size:
        raise PublishError(
            f"{url} serves {served} bytes, not {size}: is the store served at {a.base_url}?"
        )
    media = b["media"][a.arch]
    today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    fragment = {
        "box": name,
        "version": a.version,
        "provider": a.provider,
        "arch": a.arch,
        "url": url,
        "size": size,
        "checksum_type": "sha256",
        "checksum": digest,
        "version_description": f"{b['description']} Built {today} from {b['release']}.",
        "media": {"url": media["urls"][0], "checksum": media["checksum"]},
    }
    a.out.write_text(json.dumps(fragment, indent=1))
    print(f"served at {url}; fragment {a.out}")
    return 0


def cmd_release(a, m) -> int:
    store = store_for(a.store)
    fragments = [read_json(p) for p in a.fragments]
    by_box: dict[str, list[dict]] = {}
    for fr in fragments:
        served = served_size(fr["url"])
        if served != fr["size"]:
            build = f"{fr['box']} {fr['provider']}/{fr['arch']}"
            print(f"skipped {build}: {fr['url']} serves {served}, not {fr['size']}")
            continue
        by_box.setdefault(fr["box"], []).append(fr)
    if not by_box:
        print("nothing to release")
        return 1 if fragments else 0
    for name, frs in sorted(by_box.items()):
        short = name.split("/", 1)[1]
        key = f"{name}/metadata.json"
        raw = store.get(key)
        meta = merge(
            json.loads(raw) if raw else None, name, mf.box(m, short)["description"], frs, a.replace
        )
        store.put_bytes(key, json_bytes(meta), "application/json", JSON_CACHE)
        served = fetch_json(public_url(a.base_url, key))
        have = {
            (v["version"], p["name"], p["architecture"])
            for v in (served or {}).get("versions", [])
            for p in v["providers"]
        }
        missing = [f for f in frs if (f["version"], f["provider"], f["arch"]) not in have]
        if missing:
            raise PublishError(
                f"{public_url(a.base_url, key)} doesn't list {len(missing)} new build(s) yet"
            )
        print(f"{name}: " + ", ".join(f"{f['version']} {f['provider']}/{f['arch']}" for f in frs))
    idx = write_index(store, a.base_url, m)
    print(f"index.json: {len(idx)} boxes")
    return 0


def cmd_retire(a, m) -> int:
    """Drops a version from its box's metadata.json and index.json. With --delete-files, also
    deletes its box files: for a version retired earlier, that is all it does."""
    store = store_for(a.store)
    name = mf.full_name(m, a.box)
    key = f"{name}/metadata.json"
    raw = store.get(key)
    if not raw:
        raise PublishError(f"{key} isn't in the store")
    meta = json.loads(raw)
    listed = any(v["version"] == a.version for v in meta["versions"])
    files = store.keys(f"{name}/{a.version}/") if a.delete_files else []
    if not listed and not files:
        raise PublishError(f"{name} has no version {a.version}, listed or stored")
    if listed:
        meta["versions"] = [v for v in meta["versions"] if v["version"] != a.version]
        store.put_bytes(key, json_bytes(meta), "application/json", JSON_CACHE)
        write_index(store, a.base_url, m)
        print(f"{name} {a.version} retired")
    for f in files:
        store.delete(f)
        print(f"deleted {f}")
    return 0


def cmd_prune(a, m) -> int:
    """The box files of a version metadata.json lists that it doesn't reference: left by a
    release that uploaded them and failed before its metadata. Listed, or with --delete,
    deleted. A retired version is retire --delete-files' to delete, not this."""
    store = store_for(a.store)
    name = mf.full_name(m, a.box)
    raw = store.get(f"{name}/metadata.json")
    if not raw:
        raise PublishError(f"{name}/metadata.json isn't in the store")
    version = next((v for v in json.loads(raw)["versions"] if v["version"] == a.version), None)
    if version is None:
        raise PublishError(
            f"{name} doesn't list {a.version}: retire --delete-files deletes its files"
        )
    listed = {p["url"] for p in version["providers"]}
    stray = [
        k for k in store.keys(f"{name}/{a.version}/") if public_url(a.base_url, k) not in listed
    ]
    for k in stray:
        if a.delete:
            store.delete(k)
        print(f"{'deleted' if a.delete else 'not listed'} {k}")
    if not stray:
        print(f"{name} {a.version}: every file is listed")
    return 0


def cmd_access(a, m) -> int:
    """Before a release builds anything: the store takes these credentials, and the base URL
    answers (any HTTP status: an empty registry serves 404)."""
    store_for(a.store).check_access()
    if not a.base_url.startswith("file://"):
        req = urllib.request.Request(a.base_url.rstrip("/") + "/", headers=UA, method="HEAD")
        try:
            urllib.request.urlopen(req, timeout=30).close()
        except urllib.error.HTTPError:
            pass
        except (urllib.error.URLError, TimeoutError) as e:
            raise PublishError(f"{a.base_url} doesn't answer: {e}") from e
    print(f"{a.store} takes these credentials; {a.base_url} answers")
    return 0


def cmd_index(a, m) -> int:
    idx = write_index(store_for(a.store), a.base_url, m)
    print(f"index.json: {len(idx)} boxes")
    return 0


def cmd_images(a, m) -> int:
    sys.stdout.write(isoloom_images(m, a.base_url))
    return 0


def cmd_verify(a, m) -> int:
    """Every build every published metadata.json lists is served, with a plausible size."""
    names = [mf.full_name(m, b) for b in (a.boxes or m["boxes"])]
    bad = 0
    for name in names:
        meta = fetch_json(public_url(a.base_url, f"{name}/metadata.json"))
        if meta is None:
            print(f"--    {name}: not published")
            continue
        for v in meta["versions"]:
            for p in v["providers"]:
                size = served_size(p["url"])
                ok = bool(size and size > 0)
                bad += not ok
                build = f"{name} {v['version']} {p['name']}/{p['architecture']}"
                print(f"{'ok' if ok else 'FAIL':5} {build} {p['url']}")
    return 1 if bad else 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sp = ap.add_subparsers(dest="cmd", required=True)

    def target(p, store=True):
        if store:
            p.add_argument("--store", required=True, help="s3://<bucket>, or a folder")
        p.add_argument(
            "--base-url",
            required=True,
            help="where the store is served (https://<domain>, file:///<folder>)",
        )

    u = sp.add_parser("upload")
    u.add_argument("box")
    u.add_argument("file", type=Path)
    u.add_argument("--version", required=True)
    u.add_argument("--provider", required=True)
    u.add_argument("--arch", required=True)
    u.add_argument("--out", type=Path, required=True, help="where to write the fragment")
    u.add_argument("--replace", action="store_true", help="overwrite a box file already published")
    u.add_argument(
        "--private-store",
        action="store_true",
        help="the store isn't public: allows boxes whose terms forbid redistribution"
        " (manifest: public false)",
    )
    target(u)
    r = sp.add_parser("release")
    r.add_argument("fragments", nargs="+", type=Path)
    r.add_argument("--replace", action="store_true")
    target(r)
    t = sp.add_parser("retire")
    t.add_argument("box")
    t.add_argument("version")
    t.add_argument("--delete-files", action="store_true")
    target(t)
    pr = sp.add_parser("prune")
    pr.add_argument("box")
    pr.add_argument("version")
    pr.add_argument("--delete", action="store_true")
    target(pr)
    target(sp.add_parser("index"))
    target(sp.add_parser("access", help="check the store's credentials and the base URL"))
    target(sp.add_parser("images", help="print Isoloom's image table for every box"), store=False)
    v = sp.add_parser("verify")
    v.add_argument("boxes", nargs="*")
    target(v, store=False)
    a = ap.parse_args(argv)
    m = mf.load()
    try:
        return {
            "upload": cmd_upload,
            "release": cmd_release,
            "retire": cmd_retire,
            "prune": cmd_prune,
            "index": cmd_index,
            "access": cmd_access,
            "images": cmd_images,
            "verify": cmd_verify,
        }[a.cmd](a, m)
    except PublishError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
