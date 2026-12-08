"""Release evidence uses the applied source, the built framework and the bytes in the archive."""
import hashlib
import io
import json
from pathlib import Path
import runpy
import subprocess
import tarfile
import tempfile
import unittest

verify = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts/security-manifest.py"))["verify"]


class EngineSecurityManifestTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.src = self.root / "src"
        self.src.mkdir()
        self.source = self.src / "engine.cc"
        self.source.write_text("first\nold\nlast\n")
        git = ["git", "-C", str(self.src), "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false"]
        subprocess.run(git + ["init", "-q"], check=True)
        subprocess.run(git + ["add", "engine.cc"], check=True)
        subprocess.run(git + ["-c", "user.name=test", "-c", "user.email=test@localhost", "commit", "-qm", "original"],
                       check=True)
        revision = subprocess.check_output(git + ["rev-parse", "HEAD"], text=True).strip()
        self.source.write_text("first\nnew\nlast\n")
        self.patches = self.root / "patches"
        security = self.patches / "security"
        security.mkdir(parents=True)
        cve, commit = "CVE-2000-0000", "a" * 40
        self.patch = security / f"{cve}.patch"
        self.patch.write_text(f"Upstream: https://chromium.googlesource.com/chromium/src/+/{commit}\nCVE: {cve}\n\n"
                              "--- a/engine.cc\n+++ b/engine.cc\n@@ -1,3 +1,3 @@\n first\n-old\n+new\n last\n")
        (self.patches / "series").write_text(f"security/{cve}.patch\n")
        self.entry = {"cve": cve, "upstream_commit": commit, "patch_sha256": hashlib.sha256(self.patch.read_bytes()).hexdigest()}
        self.config = security / "backports.json"
        self.version = "1.2.3.4"
        self.config.write_text(json.dumps({"chromium_version": self.version, "chromium_revision": revision,
            "backports": [{**self.entry, "files": {"engine.cc": hashlib.sha256(self.source.read_bytes()).hexdigest()}}]}))
        self.binary = self.root / "framework"
        self.binary.write_bytes(b"local build")
        self.record = self.root / "build.json"
        self.archive = self.root / "framework.tar.xz"
        self.sidecar = Path(str(self.archive) + ".security.json")
        self.args = (self.src, self.binary, self.record, self.version, revision)

    def build(self):
        verify("build", *self.args, patches=self.patches)

    def package(self, binary=b"local build", current=None, extra=None):
        base = "Lan Framework.framework/Versions"
        with tarfile.open(self.archive, "w:xz") as bundle:
            link = tarfile.TarInfo(f"{base}/Current")
            link.type, link.linkname = tarfile.SYMTYPE, current or self.version
            bundle.addfile(link)
            item = tarfile.TarInfo(f"{base}/{self.version}/Lan Framework")
            item.size = len(binary)
            bundle.addfile(item, io.BytesIO(binary))
            if extra:
                bundle.addfile(tarfile.TarInfo(extra))
        verify("package", *self.args, archive=self.archive, patches=self.patches)

    def test_archive_is_bound_to_revision_backports_and_archive_digest(self):
        self.build()
        self.package()
        self.assertEqual(json.loads(self.sidecar.read_text()), {
            "schema": 1, "chromium_version": self.version, "chromium_revision": self.args[-1],
            "backports": [self.entry], "archive_sha256": hashlib.sha256(self.archive.read_bytes()).hexdigest(),
        })

    def test_absent_series_or_modified_patch_is_rejected(self):
        original = self.patch.read_text()
        self.patch.write_text(original + "\n")
        with self.assertRaisesRegex(ValueError, "patch digest"):
            self.build()
        self.patch.write_text(original)
        (self.patches / "series").write_text("")
        with self.assertRaisesRegex(ValueError, "patch series"):
            self.build()

    def test_reverse_check_is_required_as_well_as_the_full_source_digest(self):
        self.source.write_text("first\nold\nlast\n")
        with self.assertRaisesRegex(ValueError, "patched source differs"):
            self.build()
        config = json.loads(self.config.read_text())
        config["backports"][0]["files"]["engine.cc"] = hashlib.sha256(self.source.read_bytes()).hexdigest()
        self.config.write_text(json.dumps(config))
        with self.assertRaisesRegex(ValueError, "cannot be reversed"):
            self.build()

    def test_a_previous_build_cannot_attest_to_a_different_framework(self):
        with self.assertRaisesRegex(ValueError, "make build"):
            self.package()
        self.build()
        self.binary.write_bytes(b"different build")
        with self.assertRaisesRegex(ValueError, "make build"):
            self.package()
        self.assertFalse(self.sidecar.exists())

    def test_packaged_binary_and_framework_versions_are_checked(self):
        self.build()
        with self.assertRaisesRegex(ValueError, "binary .* differs"):
            self.package(binary=b"old binary")
        with self.assertRaisesRegex(ValueError, "version link"):
            self.package(current="1.0.0.0")
        with self.assertRaisesRegex(ValueError, "unexpected framework version"):
            self.package(extra="Lan Framework.framework/Versions/1.0.0.0/Lan Framework")
        self.assertFalse(self.sidecar.exists())


if __name__ == "__main__":
    unittest.main()
