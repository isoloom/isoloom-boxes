"""Unit tests for tools/: python3 -m unittest discover -s tests"""

import copy
import datetime
import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "tools"))
import manifest as mf  # noqa: E402
import media  # noqa: E402
import plan  # noqa: E402
import publish  # noqa: E402


def fragment(version="202612.4.0", provider="libvirt", arch="amd64", checksum="a" * 64, box="isoloom/debian-13"):
    return {"box": box, "version": version, "provider": provider, "arch": arch,
            "url": f"https://boxes.example/{box}/{version}/{provider}-{arch}.box", "size": 1,
            "checksum_type": "sha256", "checksum": checksum}


class Manifest(unittest.TestCase):
    def test_the_manifest_checks(self):
        m = mf.load()
        self.assertEqual(m["org"], "isoloom")
        self.assertIn("debian-13", m["boxes"])

    def test_every_box_has_a_build_and_windows_none_on_arm(self):
        m = mf.load()
        builds = mf.builds(m, private=True)
        for name in m["boxes"]:
            self.assertTrue([b for b in builds if b.box == name], name)
        self.assertFalse([b for b in builds if m["boxes"][b.box]["family"] == "windows" and b.arch == "arm64"])
        self.assertFalse([b for b in builds if b.provider == "utm" and b.arch == "amd64"])

    def test_boxes_that_may_not_be_redistributed_are_left_out_unless_asked(self):
        m = mf.load()
        public = {b.box for b in mf.builds(m)}
        self.assertNotIn("windows-11", public)
        self.assertNotIn("ubuntu-24.04", public)
        self.assertIn("debian-13", public)
        self.assertEqual({b.box for b in mf.builds(m, boxes=["windows-11"])}, {"windows-11"})
        for name, b in m["boxes"].items():
            if b["family"] in ("windows", "ubuntu"):
                self.assertFalse(b["public"], name)

    def test_a_missing_checksum_is_refused(self):
        m = mf.load()
        bad = copy.deepcopy(m)
        bad["boxes"]["debian-13"]["media"]["amd64"]["checksum"] = None
        with self.assertRaisesRegex(mf.ManifestError, r"debian-13\.media\.amd64\.checksum"):
            mf.check(bad)

    def test_a_signed_media_names_a_known_key(self):
        bad = copy.deepcopy(mf.load())
        bad["boxes"]["kali"]["media"]["arm64"]["verify"]["key"] = "nobody"
        with self.assertRaisesRegex(mf.ManifestError, r"kali\.media\.arm64\.verify\.key"):
            mf.check(bad)

    def test_an_http_url_is_refused(self):
        bad = copy.deepcopy(mf.load())
        bad["boxes"]["alpine-3.25"]["media"]["amd64"]["urls"] = ["http://dl-cdn.alpinelinux.org/x.iso"]
        with self.assertRaisesRegex(mf.ManifestError, "urls"):
            mf.check(bad)

    def test_the_matrix_names_runners_and_packer_sources(self):
        m = mf.load()
        x = plan.matrix(m, mf.builds(m, boxes=["debian-13"], runners=["linux-kvm"]))
        self.assertEqual({(i["provider"], i["arch"]) for i in x["include"]}, {("libvirt", "amd64"), ("virtualbox", "amd64")})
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
        self.assertEqual(sorted(vs, key=publish.version_key)[-1], "202701.2.0")
        self.assertLess(publish.version_key("202612.4.2"), publish.version_key("202612.4.10"))


class Merge(unittest.TestCase):
    def test_a_first_release_makes_the_metadata(self):
        meta = publish.merge(None, "isoloom/debian-13", "Debian", [fragment(), fragment(arch="arm64", checksum="b" * 64)])
        self.assertEqual(meta["name"], "isoloom/debian-13")
        self.assertEqual(meta["description"], "Debian")
        (v,) = meta["versions"]
        self.assertEqual(v["version"], "202612.4.0")
        self.assertEqual(v["status"], "active")
        self.assertEqual([(p["name"], p["architecture"], p["default_architecture"]) for p in v["providers"]],
                         [("libvirt", "amd64", True), ("libvirt", "arm64", False)])
        self.assertEqual(set(v["providers"][0]), {"name", "architecture", "default_architecture", "url", "checksum_type", "checksum"})

    def test_new_versions_and_providers_add_and_old_versions_stay(self):
        old = publish.merge(None, "isoloom/debian-13", "Debian", [fragment(version="202611.1.0")])
        new = publish.merge(old, "isoloom/debian-13", "Debian", [fragment(), fragment(provider="utm", arch="arm64")])
        self.assertEqual([v["version"] for v in new["versions"]], ["202612.4.0", "202611.1.0"])
        again = publish.merge(new, "isoloom/debian-13", "Debian", [fragment(provider="virtualbox")])
        self.assertEqual({p["name"] for p in again["versions"][0]["providers"]}, {"libvirt", "utm", "virtualbox"})
        self.assertEqual(old["versions"][0]["version"], "202611.1.0", "the input isn't changed")

    def test_an_arm_only_provider_defaults_to_arm(self):
        meta = publish.merge(None, "isoloom/debian-13", "D", [fragment(provider="utm", arch="arm64")])
        self.assertTrue(meta["versions"][0]["providers"][0]["default_architecture"])

    def test_a_published_build_never_changes_under_its_version(self):
        meta = publish.merge(None, "isoloom/debian-13", "D", [fragment()])
        self.assertEqual(publish.merge(meta, "isoloom/debian-13", "D", [fragment()]), meta)
        with self.assertRaisesRegex(publish.PublishError, "another checksum"):
            publish.merge(meta, "isoloom/debian-13", "D", [fragment(checksum="c" * 64)])
        replaced = publish.merge(meta, "isoloom/debian-13", "D", [fragment(checksum="c" * 64)], replace=True)
        self.assertEqual(replaced["versions"][0]["providers"][0]["checksum"], "c" * 64)

    def test_a_fragment_for_another_box_is_refused(self):
        with self.assertRaises(publish.PublishError):
            publish.merge(None, "isoloom/debian-13", "D", [fragment(box="isoloom/kali")])


class FolderRegistry(unittest.TestCase):
    """upload, release, index, retire and verify against a folder served as file://."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.join(self.tmp.name, "registry")
        self.base = "file://" + self.root
        self.box = os.path.join(self.tmp.name, "libvirt-amd64.box")
        with open(self.box, "wb") as f:
            f.write(b"not really a box")

    def tearDown(self):
        self.tmp.cleanup()

    def run_tool(self, *args):
        out = io.StringIO()
        with redirect_stdout(out):
            code = publish.main(list(args))
        return code, out.getvalue()

    def upload(self, version, provider="libvirt", arch="amd64"):
        frag = os.path.join(self.tmp.name, f"{version}-{provider}-{arch}.json")
        code, out = self.run_tool("upload", "debian-13", self.box, "--version", version, "--provider", provider,
                                  "--arch", arch, "--store", self.root, "--base-url", self.base, "--out", frag)
        self.assertEqual(code, 0, out)
        return frag

    def test_a_release_vagrant_can_read(self):
        f1 = self.upload("202612.4.0")
        f2 = self.upload("202612.4.0", "libvirt", "arm64")
        code, out = self.run_tool("release", f1, f2, "--store", self.root, "--base-url", self.base)
        self.assertEqual(code, 0, out)
        meta = json.load(open(os.path.join(self.root, "isoloom", "debian-13", "metadata.json")))
        (p_amd, p_arm) = meta["versions"][0]["providers"]
        self.assertEqual(p_amd["url"], f"{self.base}/isoloom/debian-13/202612.4.0/libvirt-amd64.box")
        self.assertEqual(p_amd["checksum"], publish.sha256_file(self.box))
        self.assertTrue(os.path.exists(os.path.join(self.root, "isoloom", "debian-13", "202612.4.0", "libvirt-arm64.box")))
        index = json.load(open(os.path.join(self.root, "index.json")))
        self.assertEqual(index, [{
            "box": "isoloom/debian-13",
            "description": mf.load()["boxes"]["debian-13"]["description"],
            "metadata": f"{self.base}/isoloom/debian-13/metadata.json",
            "versions": ["202612.4.0"],
            "providers": ["libvirt/amd64", "libvirt/arm64"],
        }])
        self.assertEqual(self.run_tool("verify", "debian-13", "--base-url", self.base)[0], 0)

    def test_an_uploaded_file_is_never_overwritten(self):
        self.upload("202612.4.0")
        frag = os.path.join(self.tmp.name, "again.json")
        err = io.StringIO()
        with redirect_stdout(io.StringIO()), unittest.mock.patch("sys.stderr", err):
            code = publish.main(["upload", "debian-13", self.box, "--version", "202612.4.0", "--provider", "libvirt",
                                 "--arch", "amd64", "--store", self.root, "--base-url", self.base, "--out", frag])
        self.assertEqual(code, 1)
        self.assertIn("already in the store", err.getvalue())

    def test_a_box_that_may_not_be_redistributed_goes_only_to_a_private_store(self):
        frag = os.path.join(self.tmp.name, "w.json")
        args = ["upload", "windows-11", self.box, "--version", "202612.4.0", "--provider", "libvirt", "--arch", "amd64",
                "--store", self.root, "--base-url", self.base, "--out", frag]
        err = io.StringIO()
        with redirect_stdout(io.StringIO()), unittest.mock.patch("sys.stderr", err):
            self.assertEqual(publish.main(args), 1)
        self.assertIn("may not be redistributed", err.getvalue())
        self.assertEqual(self.run_tool(*args, "--private-store")[0], 0)

    def test_a_release_keeps_old_versions_until_one_is_retired(self):
        self.run_tool("release", self.upload("202611.1.0"), "--store", self.root, "--base-url", self.base)
        self.run_tool("release", self.upload("202612.4.0"), "--store", self.root, "--base-url", self.base)
        path = os.path.join(self.root, "isoloom", "debian-13", "metadata.json")
        self.assertEqual([v["version"] for v in json.load(open(path))["versions"]], ["202612.4.0", "202611.1.0"])
        code, out = self.run_tool("retire", "debian-13", "202611.1.0", "--delete-files", "--store", self.root, "--base-url", self.base)
        self.assertEqual(code, 0, out)
        self.assertEqual([v["version"] for v in json.load(open(path))["versions"]], ["202612.4.0"])
        self.assertFalse(os.path.exists(os.path.join(self.root, "isoloom", "debian-13", "202611.1.0", "libvirt-amd64.box")))

    def test_a_fragment_whose_file_isnt_served_is_left_out(self):
        frag = self.upload("202612.4.0")
        os.remove(os.path.join(self.root, "isoloom", "debian-13", "202612.4.0", "libvirt-amd64.box"))
        code, out = self.run_tool("release", frag, "--store", self.root, "--base-url", self.base)
        self.assertEqual(code, 1)
        self.assertIn("skipped", out)
        self.assertFalse(os.path.exists(os.path.join(self.root, "isoloom", "debian-13", "metadata.json")))

    def test_the_next_version_reads_what_is_published(self):
        self.run_tool("release", self.upload("202612.4.0"), "--store", self.root, "--base-url", self.base)
        out = io.StringIO()
        with redirect_stdout(out):
            plan.main(["version", "--base-url", self.base, "--boxes", "debian-13", "--date", "2026-12-04"])
        self.assertEqual(out.getvalue().strip(), "202612.4.1")


class Sums(unittest.TestCase):
    def test_a_sums_file_entry(self):
        text = "abc  other.iso\n" + "d" * 128 + "  debian-13.8.0-amd64-netinst.iso\n" + "e" * 64 + " *ubuntu.iso\n"
        self.assertEqual(media.sums_entry(text, "debian-13.8.0-amd64-netinst.iso"), "d" * 128)
        self.assertEqual(media.sums_entry(text, "ubuntu.iso"), "e" * 64)
        with self.assertRaises(media.VerifyError):
            media.sums_entry(text, "missing.iso")
        self.assertEqual(media.algo_of("e" * 64), "sha256")


import unittest.mock  # noqa: E402

if __name__ == "__main__":
    unittest.main()
