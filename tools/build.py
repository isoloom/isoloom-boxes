#!/usr/bin/env python3
"""Build one box file with Packer, from the manifest's pinned media.

    tools/build.py --provider P --arch A [--output DIR] [--version V] BOX [-- packer args...]

Writes <output>/<box>/<provider>-<arch>.box (default output: ./output) and prints its path.
The ISO's checksum comes from manifest.json, so Packer refuses media that isn't what upstream
signed. QEMU's accelerator and arm64 UEFI firmware are found on the host (override with
QEMU_ACCELERATOR, EFI_FIRMWARE_CODE, EFI_FIRMWARE_VARS); Hyper-V's virtual switch is "Default
Switch" (override with HYPERV_SWITCH).
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

import manifest as mf

PACKER_DIR = mf.ROOT / "packer"

# The provider name in the Vagrant post-processor's output ({{ .Provider }}), by Vagrant provider.
PP_PROVIDER = {"vmware_desktop": "vmware"}

FIRMWARE = {
    "Darwin": [
        (
            "/opt/homebrew/share/qemu/edk2-aarch64-code.fd",
            "/opt/homebrew/share/qemu/edk2-arm-vars.fd",
        ),
        ("/usr/local/share/qemu/edk2-aarch64-code.fd", "/usr/local/share/qemu/edk2-arm-vars.fd"),
    ],
    "Linux": [
        ("/usr/share/AAVMF/AAVMF_CODE.fd", "/usr/share/AAVMF/AAVMF_VARS.fd"),
        ("/usr/share/qemu-efi-aarch64/QEMU_EFI.fd", "/usr/share/AAVMF/AAVMF_VARS.fd"),
        (
            "/usr/share/edk2/aarch64/QEMU_EFI-pflash.raw",
            "/usr/share/edk2/aarch64/vars-template-pflash.raw",
        ),
    ],
}


def accelerator(arch: str) -> str:
    if os.environ.get("QEMU_ACCELERATOR"):
        return os.environ["QEMU_ACCELERATOR"]
    host = platform.machine().lower()
    native = (arch == "amd64" and host in ("x86_64", "amd64")) or (
        arch == "arm64" and host in ("arm64", "aarch64")
    )
    if not native:
        return "tcg"
    if platform.system() == "Darwin":
        return "hvf"
    return "kvm" if Path("/dev/kvm").exists() else "tcg"


def firmware() -> tuple[str, str]:
    code, vars_ = os.environ.get("EFI_FIRMWARE_CODE"), os.environ.get("EFI_FIRMWARE_VARS")
    if code and vars_:
        return code, vars_
    for c, v in FIRMWARE.get(platform.system(), []):
        if Path(c).exists() and Path(v).exists():
            return c, v
    return "", ""


def var_file(m: dict, name: str, provider: str, arch: str, output: Path) -> dict:
    b = mf.box(m, name)
    media = b["media"][arch]
    v = {
        "box": name,
        "family": b["family"],
        "arch": arch,
        "iso_urls": media["urls"],
        "iso_checksum": media["checksum"],
        "output_dir": str(output),
    }
    if b["family"] in mf.ANACONDA:
        up = b["upstream"]
        v["os_version"] = up.get("release") or up["major"]
        v["iso_label"] = media["label"]
        v["bios_bootloader"] = b.get("bios_bootloader", "grub")
    if b["family"] == "windows":
        v["windows_image"] = b["windows"].get("image", "")
        v["windows_guest"] = b["windows"]["guest"]
    if provider == "hyperv" and os.environ.get("HYPERV_SWITCH"):
        v["hyperv_switch"] = os.environ["HYPERV_SWITCH"]
    if provider == "libvirt":
        v["qemu_accelerator"] = accelerator(arch)
        if arch == "arm64":
            code, vars_ = firmware()
            if not code:
                raise SystemExit(
                    "no arm64 UEFI firmware found for QEMU:"
                    " set EFI_FIRMWARE_CODE and EFI_FIRMWARE_VARS"
                )
            v["efi_firmware_code"], v["efi_firmware_vars"] = code, vars_
    return v


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument("box")
    ap.add_argument("--provider", required=True, choices=mf.PROVIDERS)
    ap.add_argument("--arch", required=True, choices=mf.ARCHES)
    ap.add_argument("--output", type=Path, default=mf.ROOT / "output")
    ap.add_argument(
        "--dry-run",
        action="store_true",
        help="print the var file and the packer command, run nothing",
    )
    ap.add_argument(
        "packer_args", nargs="*", help="after --: more arguments for packer build (-on-error=abort)"
    )
    a = ap.parse_args(argv)

    m = mf.load()
    b = mf.box(m, a.box)
    if a.arch not in b["media"] or a.provider not in b.get("providers", mf.PROVIDERS):
        raise SystemExit(f"{a.box} has no {a.provider}/{a.arch} build in manifest.json")
    output = a.output.resolve()
    variables = var_file(m, a.box, a.provider, a.arch, output)
    build = "windows" if b["family"] == "windows" else "linux"
    only = f"{build}.{mf.SOURCE[a.provider]}"
    work = output / "work"
    work.mkdir(parents=True, exist_ok=True)
    stem = f"{a.box}-{a.provider}-{a.arch}"
    vars_path = work / f"{stem}.pkrvars.json"
    vars_path.write_text(json.dumps(variables, indent=1))
    cmd = [
        "packer",
        "build",
        "-force",
        f"-only={only}",
        f"-var-file={vars_path}",
        *a.packer_args,
        ".",
    ]
    if a.dry_run:
        print(json.dumps(variables, indent=1))
        print(" ".join(cmd))
        return 0
    if not shutil.which("packer"):
        raise SystemExit("packer isn't installed (https://developer.hashicorp.com/packer/install)")
    # Installs only the pinned plugins not already there (CI restores them from its cache).
    subprocess.run(["packer", "init", "."], cwd=PACKER_DIR, check=True)
    subprocess.run(
        cmd,
        cwd=PACKER_DIR,
        check=True,
        env={
            **os.environ,
            "PACKER_LOG_PATH": str(work / f"{stem}.log"),
            "PACKER_LOG": os.environ.get("PACKER_LOG", "1"),
        },
    )

    boxes = output / a.box
    made = boxes / f"{PP_PROVIDER.get(a.provider, a.provider)}-{a.arch}.box"
    final = boxes / f"{a.provider}-{a.arch}.box"
    if made != final and made.exists():
        made.replace(final)
    if not final.exists():
        found = sorted(p.name for p in boxes.glob("*.box"))
        raise SystemExit(f"packer made no {final} (found: {found})")
    shutil.rmtree(work / f"{a.box}-{a.arch}", ignore_errors=True)
    print(final)
    return 0


if __name__ == "__main__":
    sys.exit(main())
