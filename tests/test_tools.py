"""Unit tests for tools/: python3 -m unittest discover -s tests"""

import copy
import datetime
import hashlib
import io
import re
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock
from xml.dom import minidom

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import manifest as mf
import media
import plan
import publish

BOX = "isoloom/debian-13"


def fragment(
    version="202612.4.0", provider="libvirt", arch="amd64", checksum="a" * 64, box=BOX
) -> dict:
    return {
        "box": box,
        "version": version,
        "provider": provider,
        "arch": arch,
        "url": f"https://boxes.example/{box}/{version}/{provider}-{arch}.box",
        "size": 1,
        "checksum_type": "sha256",
        "checksum": checksum,
    }


class Manifest(unittest.TestCase):
    def setUp(self):
        self.m = mf.load()

    def test_the_manifest_checks(self):
        self.assertEqual(self.m["org"], "isoloom")
        self.assertIn("debian-13", self.m["boxes"])

    def test_every_box_has_a_build_and_windows_none_on_arm(self):
        builds = mf.builds(self.m, private=True)
        for name in self.m["boxes"]:
            self.assertTrue([b for b in builds if b.box == name], name)
        family = {b.box: self.m["boxes"][b.box]["family"] for b in builds}
        self.assertFalse([b for b in builds if family[b.box] == "windows" and b.arch == "arm64"])
        self.assertFalse([b for b in builds if b.provider == "utm" and b.arch == "amd64"])

    def test_boxes_that_may_not_be_redistributed_are_left_out_unless_asked(self):
        public = {b.box for b in mf.builds(self.m)}
        self.assertNotIn("windows-11", public)
        self.assertNotIn("ubuntu-24.04", public)
        self.assertIn("debian-13", public)
        named = {b.box for b in mf.builds(self.m, boxes=["windows-11"])}
        self.assertEqual(named, {"windows-11"})
        for name, b in self.m["boxes"].items():
            if b["family"] in ("windows", "ubuntu"):
                self.assertFalse(b["public"], name)

    def assert_refused(self, change, pattern: str):
        bad = copy.deepcopy(self.m)
        change(bad["boxes"])
        with self.assertRaisesRegex(mf.ManifestError, pattern):
            mf.check(bad)

    def test_anaconda_media_names_its_label(self):
        m = copy.deepcopy(self.m)
        del m["boxes"]["fedora-45"]["media"]["amd64"]["label"]
        with self.assertRaisesRegex(mf.ManifestError, "fedora-45.media.amd64.label"):
            mf.check(m)

    def test_a_missing_checksum_is_refused(self):
        def change(boxes):
            boxes["debian-13"]["media"]["amd64"]["checksum"] = None

        self.assert_refused(change, r"debian-13\.media\.amd64\.checksum")

    def test_a_signed_media_names_a_known_key(self):
        def change(boxes):
            boxes["kali"]["media"]["arm64"]["verify"]["key"] = "nobody"

        self.assert_refused(change, r"kali\.media\.arm64\.verify\.key")

    def test_an_http_url_is_refused(self):
        def change(boxes):
            boxes["alpine-3.25"]["media"]["amd64"]["urls"] = ["http://dl-cdn.alpinelinux.org/x.iso"]

        self.assert_refused(change, "urls")

    def test_the_matrix_names_runners_and_packer_sources(self):
        x = plan.matrix(self.m, mf.builds(self.m, boxes=["debian-13"], runners=["linux-kvm"]))
        self.assertEqual(
            {(i["provider"], i["arch"]) for i in x["include"]},
            {("libvirt", "amd64"), ("virtualbox", "amd64")},
        )
        self.assertEqual({i["runs_on"] for i in x["include"]}, {"ubuntu-24.04"})
        self.assertIn("qemu.vm", {i["source"] for i in x["include"]})


class Versions(unittest.TestCase):
    def test_a_release_takes_the_first_free_number_of_its_day(self):
        day = datetime.date(2026, 12, 4)
        self.assertEqual(plan.next_version([set(), set()], day), "202612.4.0")
        self.assertEqual(plan.next_version([{"202612.4.0"}, set()], day), "202612.4.1")
        self.assertEqual(plan.next_version([{"202612.4.0"}, {"202612.4.1"}], day), "202612.4.2")

    def test_versions_order_numerically(self):
        vs = ["202612.4.0", "202701.2.0", "202612.31.0", "202612.4.10"]
        self.assertEqual(max(vs, key=publish.version_key), "202701.2.0")
        self.assertLess(publish.version_key("202612.4.2"), publish.version_key("202612.4.10"))


class Trials(unittest.TestCase):
    def test_a_hosted_runner_boots_the_newest_amd64_libvirt_and_virtualbox_builds(self):
        old = publish.merge(None, BOX, "D", [fragment(version="202611.1.0")])
        meta = publish.merge(
            old,
            BOX,
            "D",
            [
                fragment(),
                fragment(provider="virtualbox"),
                fragment(arch="arm64", checksum="b" * 64),
            ],
        )
        x = plan.trials({BOX: meta, "isoloom/kali": None}, "https://boxes.example")
        self.assertEqual(
            [(i["version"], i["provider"], i["arch"]) for i in x["include"]],
            [("202612.4.0", "libvirt", "amd64"), ("202612.4.0", "virtualbox", "amd64")],
        )
        self.assertEqual(
            x["include"][0]["url"], "https://boxes.example/isoloom/debian-13/metadata.json"
        )

    def test_a_provider_a_later_release_skipped_boots_its_own_newest_build(self):
        old = publish.merge(
            None,
            BOX,
            "D",
            [fragment(version="202611.1.0"), fragment(provider="virtualbox", version="202611.1.0")],
        )
        meta = publish.merge(old, BOX, "D", [fragment()])
        x = plan.trials({BOX: meta}, "https://boxes.example")
        self.assertEqual(
            [(i["version"], i["provider"]) for i in x["include"]],
            [("202612.4.0", "libvirt"), ("202611.1.0", "virtualbox")],
        )

    def test_a_mac_runner_boots_the_arm64_builds_libvirt_under_vagrant_qemu(self):
        meta = publish.merge(
            None,
            BOX,
            "D",
            [
                fragment(),
                fragment(arch="arm64", checksum="b" * 64),
                fragment(provider="vmware_desktop", arch="arm64", checksum="c" * 64),
            ],
        )
        x = plan.trials({BOX: meta}, "https://boxes.example", runners=["mac-arm64"])
        self.assertEqual(
            [(i["provider"], i["arch"], i["try_provider"]) for i in x["include"]],
            [("libvirt", "arm64", "qemu"), ("vmware_desktop", "arm64", "vmware_desktop")],
        )
        self.assertFalse(x["include"][0]["hosted"])


class Merge(unittest.TestCase):
    def test_a_first_release_makes_the_metadata(self):
        meta = publish.merge(
            None, BOX, "Debian", [fragment(), fragment(arch="arm64", checksum="b" * 64)]
        )
        self.assertEqual(meta["name"], BOX)
        self.assertEqual(meta["description"], "Debian")
        (v,) = meta["versions"]
        self.assertEqual(v["version"], "202612.4.0")
        self.assertEqual(v["status"], "active")
        self.assertEqual(
            [(p["name"], p["architecture"], p["default_architecture"]) for p in v["providers"]],
            [("libvirt", "amd64", True), ("libvirt", "arm64", False)],
        )
        self.assertEqual(
            set(v["providers"][0]),
            {"name", "architecture", "default_architecture", "url", "checksum_type", "checksum"},
        )

    def test_new_versions_and_providers_add_and_old_versions_stay(self):
        old = publish.merge(None, BOX, "Debian", [fragment(version="202611.1.0")])
        new = publish.merge(
            old, BOX, "Debian", [fragment(), fragment(provider="utm", arch="arm64")]
        )
        self.assertEqual([v["version"] for v in new["versions"]], ["202612.4.0", "202611.1.0"])
        again = publish.merge(new, BOX, "Debian", [fragment(provider="virtualbox")])
        self.assertEqual(
            {p["name"] for p in again["versions"][0]["providers"]}, {"libvirt", "utm", "virtualbox"}
        )
        self.assertEqual(old["versions"][0]["version"], "202611.1.0", "the input isn't changed")

    def test_an_arm_only_provider_defaults_to_arm(self):
        meta = publish.merge(None, BOX, "D", [fragment(provider="utm", arch="arm64")])
        self.assertTrue(meta["versions"][0]["providers"][0]["default_architecture"])

    def test_a_published_build_never_changes_under_its_version(self):
        meta = publish.merge(None, BOX, "D", [fragment()])
        self.assertEqual(publish.merge(meta, BOX, "D", [fragment()]), meta)
        with self.assertRaisesRegex(publish.PublishError, "another checksum"):
            publish.merge(meta, BOX, "D", [fragment(checksum="c" * 64)])
        replaced = publish.merge(meta, BOX, "D", [fragment(checksum="c" * 64)], replace=True)
        self.assertEqual(replaced["versions"][0]["providers"][0]["checksum"], "c" * 64)

    def test_a_fragment_for_another_box_is_refused(self):
        with self.assertRaises(publish.PublishError):
            publish.merge(None, BOX, "D", [fragment(box="isoloom/kali")])


class FolderRegistry(unittest.TestCase):
    """upload, release, index, retire and verify against a folder served as file://."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.root = self.tmp / "registry"
        self.base = self.root.as_uri()
        self.box = self.tmp / "libvirt-amd64.box"
        self.box.write_bytes(b"not really a box")
        self.box_dir = self.root / "isoloom" / "debian-13"

    def run_tool(self, *args) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = publish.main([str(a) for a in args])
        return code, out.getvalue(), err.getvalue()

    def target(self) -> list:
        return ["--store", self.root, "--base-url", self.base]

    def upload_args(self, box, version, provider="libvirt", arch="amd64") -> list:
        frag = self.tmp / f"{box}-{version}-{provider}-{arch}.json"
        return [
            "upload", box, self.box, "--version", version, "--provider", provider,
            "--arch", arch, "--out", frag, *self.target(),
        ]  # fmt: skip

    def upload(self, version, provider="libvirt", arch="amd64") -> Path:
        args = self.upload_args("debian-13", version, provider, arch)
        code, out, err = self.run_tool(*args)
        self.assertEqual(code, 0, out + err)
        return args[args.index("--out") + 1]

    def release(self, *fragments) -> tuple[int, str, str]:
        return self.run_tool("release", *fragments, *self.target())

    def versions(self) -> list[str]:
        meta = publish.read_json(self.box_dir / "metadata.json")
        return [v["version"] for v in meta["versions"]]

    def test_a_release_vagrant_can_read(self):
        code, out, err = self.release(
            self.upload("202612.4.0"), self.upload("202612.4.0", "libvirt", "arm64")
        )
        self.assertEqual(code, 0, out + err)
        meta = publish.read_json(self.box_dir / "metadata.json")
        p_amd, _ = meta["versions"][0]["providers"]
        self.assertEqual(p_amd["url"], f"{self.base}/{BOX}/202612.4.0/libvirt-amd64.box")
        self.assertEqual(p_amd["checksum"], publish.sha256_file(self.box))
        self.assertTrue((self.box_dir / "202612.4.0" / "libvirt-arm64.box").is_file())
        self.assertEqual(
            publish.read_json(self.root / "index.json"),
            [
                {
                    "box": BOX,
                    "description": mf.load()["boxes"]["debian-13"]["description"],
                    "metadata": f"{self.base}/{BOX}/metadata.json",
                    "versions": ["202612.4.0"],
                    "providers": ["libvirt/amd64", "libvirt/arm64"],
                }
            ],
        )
        self.assertEqual(self.run_tool("verify", "debian-13", "--base-url", self.base)[0], 0)

    def test_an_uploaded_file_is_never_overwritten(self):
        self.upload("202612.4.0")
        code, _, err = self.run_tool(*self.upload_args("debian-13", "202612.4.0"))
        self.assertEqual(code, 1)
        self.assertIn("already in the store", err)

    def test_a_box_that_may_not_be_redistributed_goes_only_to_a_private_store(self):
        args = self.upload_args("windows-11", "202612.4.0")
        code, _, err = self.run_tool(*args)
        self.assertEqual(code, 1)
        self.assertIn("may not be redistributed", err)
        self.assertEqual(self.run_tool(*args, "--private-store")[0], 0)

    def test_a_release_keeps_old_versions_until_one_is_retired(self):
        self.release(self.upload("202611.1.0"))
        self.release(self.upload("202612.4.0"))
        self.assertEqual(self.versions(), ["202612.4.0", "202611.1.0"])
        code, out, err = self.run_tool(
            "retire", "debian-13", "202611.1.0", "--delete-files", *self.target()
        )
        self.assertEqual(code, 0, out + err)
        self.assertEqual(self.versions(), ["202612.4.0"])
        self.assertFalse((self.box_dir / "202611.1.0" / "libvirt-amd64.box").exists())

    def test_the_files_of_a_version_retired_earlier_can_be_deleted_later(self):
        self.release(self.upload("202611.1.0"))
        self.release(self.upload("202612.4.0"))
        retire = ("retire", "debian-13", "202611.1.0", *self.target())
        self.assertEqual(self.run_tool(*retire)[0], 0)
        self.assertTrue((self.box_dir / "202611.1.0" / "libvirt-amd64.box").exists())
        code, out, err = self.run_tool(*retire, "--delete-files")
        self.assertEqual(code, 0, out + err)
        self.assertEqual(self.versions(), ["202612.4.0"])
        self.assertFalse((self.box_dir / "202611.1.0" / "libvirt-amd64.box").exists())
        self.assertEqual(self.run_tool(*retire, "--delete-files")[0], 1)

    def test_prune_deletes_only_the_files_a_listed_version_doesnt_list(self):
        self.release(self.upload("202612.4.0"))
        self.upload("202612.4.0", "virtualbox")  # uploaded, never released
        prune = ("prune", "debian-13", "202612.4.0", *self.target())
        code, out, err = self.run_tool(*prune)
        self.assertEqual(code, 0, out + err)
        self.assertIn(f"not listed {BOX}/202612.4.0/virtualbox-amd64.box", out)
        self.assertTrue((self.box_dir / "202612.4.0" / "virtualbox-amd64.box").exists())
        self.assertEqual(self.run_tool(*prune, "--delete")[0], 0)
        self.assertFalse((self.box_dir / "202612.4.0" / "virtualbox-amd64.box").exists())
        self.assertTrue((self.box_dir / "202612.4.0" / "libvirt-amd64.box").exists())

    def test_prune_leaves_a_retired_versions_files_to_retire(self):
        self.release(self.upload("202611.1.0"))
        self.release(self.upload("202612.4.0"))
        self.run_tool("retire", "debian-13", "202611.1.0", *self.target())
        code, _, err = self.run_tool("prune", "debian-13", "202611.1.0", "--delete", *self.target())
        self.assertEqual(code, 1)
        self.assertIn("retire --delete-files", err)
        self.assertTrue((self.box_dir / "202611.1.0" / "libvirt-amd64.box").exists())

    def test_a_fragment_whose_file_isnt_served_is_left_out(self):
        frag = self.upload("202612.4.0")
        (self.box_dir / "202612.4.0" / "libvirt-amd64.box").unlink()
        with mock.patch.object(publish.time, "sleep"):
            code, out, _ = self.release(frag)
        self.assertEqual(code, 1)
        self.assertIn("skipped", out)
        self.assertFalse((self.box_dir / "metadata.json").exists())

    def test_access_checks_the_store_before_anything_is_built(self):
        code, out, _ = self.run_tool("access", *self.target())
        self.assertEqual(code, 0)
        self.assertIn("takes these credentials", out)
        self.root.parent.joinpath("file").write_text("")
        code, _, err = self.run_tool(
            "access", "--store", self.tmp / "file", "--base-url", self.base
        )
        self.assertEqual(code, 1)
        self.assertIn("isn't a folder", err)

    def test_the_next_version_reads_what_is_published(self):
        self.release(self.upload("202612.4.0"))
        out = io.StringIO()
        with redirect_stdout(out):
            plan.main(
                ["version", "--base-url", self.base, "--boxes", "debian-13", "--date", "2026-12-04"]
            )
        self.assertEqual(out.getvalue().strip(), "202612.4.1")


class Media(unittest.TestCase):
    def test_a_sums_file_entry(self):
        text = "\n".join(
            [
                "abc  other.iso",
                "d" * 128 + "  debian-13.8.0-amd64-netinst.iso",
                "e" * 64 + " *ubuntu.iso",
            ]
        )
        self.assertEqual(media.sums_entry(text, "debian-13.8.0-amd64-netinst.iso"), "d" * 128)
        self.assertEqual(media.sums_entry(text, "ubuntu.iso"), "e" * 64)
        with self.assertRaises(media.VerifyError):
            media.sums_entry(text, "missing.iso")
        self.assertEqual(media.algo_of("e" * 64), "sha256")

    def test_a_bsd_style_checksum_file_entry(self):
        text = (
            "# Rocky-10.3-x86_64-boot.iso: 1 bytes\nSHA256 (Rocky-10.3-x86_64-boot.iso) = "
            + "A" * 64
        )
        self.assertEqual(media.sums_entry(text, "Rocky-10.3-x86_64-boot.iso"), "a" * 64)
        with self.assertRaises(media.VerifyError):
            media.sums_entry(text, "Rocky-10.3")

    def test_only_the_signed_text_of_an_inline_signature_is_read(self):
        block = (
            "-----BEGIN PGP SIGNED MESSAGE-----\nHash: SHA256\n\n"
            "SHA256 (f.iso) = " + "b" * 64 + "\n- -----dash-escaped\n"
            "-----BEGIN PGP SIGNATURE-----\n\nxyz\n-----END PGP SIGNATURE-----\n"
        )
        signed = media.clearsigned_text(block)
        self.assertEqual(media.sums_entry(signed, "f.iso"), "b" * 64)
        self.assertIn("\n-----dash-escaped", signed)
        for forged in (
            "SHA256 (g.iso) = " + "c" * 64 + "\n" + block,
            block + "SHA256 (g.iso) = " + "c" * 64 + "\n",
            block + block,
        ):
            with self.assertRaises(media.VerifyError):
                media.clearsigned_text(forged)

    def test_the_iso_cache_keeps_only_media_with_the_pinned_checksum(self):
        with tempfile.TemporaryDirectory() as tmp:
            iso = Path(tmp) / "upstream" / "x.iso"
            iso.parent.mkdir()
            iso.write_bytes(b"iso")
            good = "sha256:" + hashlib.sha256(b"iso").hexdigest()
            with mock.patch.object(media, "CACHE", Path(tmp) / "cache"):
                url = iso.as_uri()
                self.assertEqual(media.cached_iso(url, good).read_bytes(), b"iso")
                with self.assertRaisesRegex(media.VerifyError, "the manifest pins"):
                    media.cached_iso(url, "sha256:" + "0" * 64)
                self.assertFalse((Path(tmp) / "cache" / "x.iso").exists())


class Templates(unittest.TestCase):
    def test_the_windows_answer_file_is_well_formed_xml(self):
        # Windows Setup silently ignores an answer file it can't parse and waits at its first page.
        path = Path(__file__).resolve().parent.parent / "packer/windows/autounattend.xml.pkrtpl"
        text = re.sub(r"%\{[^}]*\}\n?", "", path.read_text()).replace("${image}", "x")
        minidom.parseString(text)


if __name__ == "__main__":
    unittest.main()
