import configparser
import hashlib
from importlib.machinery import SourceFileLoader
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[1]
LIB = REPO / "usr/lib/adaptation-daria-zahedan"
sys.path.insert(0, str(LIB))
import zahedan_mali as mali

loader = SourceFileLoader("waydroid_fix", str(LIB / "zahedan-waydroid-fix.sh"))
fix = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(fix)


class MaliTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.overlay = self.root / "overlay/vendor"
        self.overlay.mkdir(parents=True)
        self.base = self.root / "waydroid_base.prop"
        self.base.write_text("ro.hardware.egl=swiftshader\nother=keep\n")
        self.cfg = self.root / "waydroid.cfg"
        self.cfg.write_text("[waydroid]\nvendor_type = MAINLINE\n[properties]\nother = keep\n")
        self.source = self.root / "src"
        self.source.mkdir()
        self.host = self.root / "host"
        self.host.mkdir()
        for key, value in (("DATA", self.root), ("HOST", self.host)):
            self.enterContext(patch.object(mali, key, value))
        self.enterContext(patch.object(fix, "CFG_PATH", str(self.cfg)))
        (self.root / "zahedan_graphics.xml").write_text("<manifest/>")
        for name, source, files in (
            ("host", self.host, ["lib/libged.so", "lib64/libged.so"]),
            ("vendor", self.source, ["lib64/egl/libGLES_mali.so", "lib64/mt6877/libpq_prot.so",
                                    "lib64/hw/mapper-impl-mediatek.so", "bin/hw/allocator"]),
        ):
            with (self.root / (name + ".sha256")).open("w") as manifest:
                for relative in files:
                    path = source / relative
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(relative.encode())
                    print(hashlib.sha256(path.read_bytes()).hexdigest(), relative, file=manifest)

    def props(self):
        fix.patch_config()
        cfg = configparser.ConfigParser()
        cfg.read(self.cfg)
        return cfg["properties"]

    def test_opt_in_and_rollback(self):
        self.assertEqual(self.props()["ro.hardware.egl"], "angle")
        self.assertIn("swiftshader", self.base.read_text())
        inode = self.overlay.stat().st_ino
        mali.install(self.root, self.source, None, 100)
        self.assertTrue((self.overlay / "lib64/hw/mapper-impl.so").is_file())
        self.assertTrue((self.overlay / "lib64/libpq_prot.so").is_file())
        self.assertTrue((self.overlay / "bin/hw/allocator").stat().st_mode & 0o111)
        self.assertEqual(self.props()["ro.hardware.vulkan"], "mali")
        self.assertEqual(self.props()["ro.hardware.gralloc"], "default")
        self.assertEqual(self.base.read_text().count("ro.hardware.egl=mali"), 1)
        self.assertIn("other=keep", self.base.read_text())
        self.assertIn("anbox-binder", self.cfg.read_text())
        mali.remove(self.root)
        self.assertEqual(self.overlay.stat().st_ino, inode)
        self.assertFalse(list(self.overlay.iterdir()))
        self.assertEqual(self.props()["ro.hardware.vulkan"], "pastel")
        self.assertEqual(self.props()["other"], "keep")
        self.assertNotIn("ro.vendor.waydroid.render_percent", self.props())

    def test_mismatched_inputs_never_activate(self):
        for path in [self.source / "lib64/egl/libGLES_mali.so", self.host / "lib/libged.so"]:
            original = path.read_bytes()
            path.write_bytes(b"incorrect")
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                mali.install(self.root, self.source, None, 100)
            self.assertIsNone(mali.profile(self.root))
            self.assertFalse(list(self.overlay.iterdir()))
            path.write_bytes(original)

    def test_foreign_files_are_preserved(self):
        extra = self.overlay / "owned-by-user"
        extra.touch()
        with self.assertRaises(ValueError):
            mali.install(self.root, self.source, None, 100)
        extra.unlink()
        mali.install(self.root, self.source, None, 100)
        extra.touch()
        with self.assertRaises(ValueError):
            mali.remove(self.root)
        self.assertTrue(extra.exists())

    def test_render_scale_requires_a_matching_module(self):
        with self.assertRaises(ValueError):
            mali.install(self.root, self.source, None, 80)
        composer = self.root / "composer"
        composer.write_bytes(b"bad")
        with self.assertRaises(ValueError):
            mali.install(self.root, self.source, composer, 80)
        composer.write_bytes(b"\x7fELF\x02\x01" + bytes(10) + b"\x03\x00\xb7\x00")
        mali.install(self.root, self.source, composer, 80)
        self.assertEqual(self.props()["ro.vendor.waydroid.render_percent"], "80")
        self.assertIn("ro.vendor.waydroid.render_percent=80", self.base.read_text())

    def test_transient_download_failure(self):
        from io import BytesIO
        target = self.root / "download"
        attempts = [ConnectionResetError(), BytesIO(b"driver")]
        with patch.object(mali.urllib.request, "urlopen", side_effect=attempts), \
                patch.object(mali.time, "sleep") as sleep:
            mali.download("lib64/driver", target)
        sleep.assert_called_once_with(1)
        self.assertEqual(target.read_bytes(), b"driver")
