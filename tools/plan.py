#!/usr/bin/env python3
"""What a release builds, and its version.

    tools/plan.py list [filters]                      the builds, one a line
    tools/plan.py matrix [filters]                    the builds as a GitHub Actions matrix (JSON)
    tools/plan.py version --base-url U [--boxes ..]   the release's version

Filters, each a comma-separated list (empty: all): --boxes, --providers, --arches, --runners.
With no --boxes, the boxes the manifest marks `public: false` (their media's terms don't allow
redistribution: docs/licensing.md) are left out unless --private.

A release's version is <YYYYMM>.<day>.<n> (202612.4.0): the build date, then the first n no
chosen box has published yet, so a second release the same day is 202612.4.1. Vagrant orders
versions numerically, so a later release is always newer.
"""

from __future__ import annotations

import argparse
import datetime
import json
import sys

import manifest as mf
import publish


def csv(s: str | None) -> list[str] | None:
    items = [x.strip() for x in (s or "").split(",") if x.strip()]
    return items or None


def selected(m: dict, a) -> list[mf.Build]:
    return mf.builds(
        m,
        boxes=csv(a.boxes),
        providers=csv(a.providers),
        arches=csv(a.arches),
        runners=csv(a.runners),
        private=a.private,
    )


def matrix(m: dict, builds: list[mf.Build]) -> dict:
    return {
        "include": [
            {
                "box": b.box,
                "provider": b.provider,
                "arch": b.arch,
                "runner": b.runner,
                "runs_on": m["runners"][b.runner]["runs_on"],
                "source": mf.SOURCE[b.provider],
                "public": m["boxes"][b.box]["public"],
            }
            for b in builds
        ]
    }


def next_version(published: list[set[str]], today: datetime.date) -> str:
    """`<YYYYMM>.<day>.<n>`, n the first that none of the boxes' published versions has."""
    stem = f"{today.year}{today.month:02d}.{today.day}"
    n = 0
    while any(f"{stem}.{n}" in versions for versions in published):
        n += 1
    return f"{stem}.{n}"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sp = ap.add_subparsers(dest="cmd", required=True)
    for name in ("list", "matrix", "version"):
        p = sp.add_parser(name)
        for f in ("boxes", "providers", "arches", "runners"):
            p.add_argument(f"--{f}", default="")
        p.add_argument(
            "--private",
            action="store_true",
            help="with no --boxes, include the boxes that may not be redistributed",
        )
        if name == "version":
            p.add_argument("--base-url", required=True)
            p.add_argument("--date", help="YYYY-MM-DD (default: today, UTC)")
    a = ap.parse_args(argv)
    m = mf.load()
    builds = selected(m, a)
    if a.cmd == "list":
        for b in builds:
            print(f"{b.box:22} {b.provider:15} {b.arch:6} {b.runner}")
    elif a.cmd == "matrix":
        print(json.dumps(matrix(m, builds)))
    else:
        today = (
            datetime.date.fromisoformat(a.date)
            if a.date
            else datetime.datetime.now(datetime.timezone.utc).date()
        )
        published = []
        for box in sorted({b.box for b in builds} or m["boxes"]):
            meta = publish.fetch_json(
                publish.public_url(a.base_url, f"{mf.full_name(m, box)}/metadata.json")
            )
            published.append({v["version"] for v in (meta or {}).get("versions", [])})
        print(next_version(published, today))
    return 0


if __name__ == "__main__":
    sys.exit(main())
