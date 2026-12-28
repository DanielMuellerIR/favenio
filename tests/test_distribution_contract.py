"""Prüft die Lizenz- und Bibliotheksnachweise des fertigen Linux-Archivs."""

import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]


class DistributionContractTest(unittest.TestCase):
    def test_linux_archive_compares_packaged_bytes_to_source_records(self):
        font_dir = REPO / "windows/App/Fonts"
        library = b"\x7fELF synthetic matcher"
        members = {f"fonts/{file.name}": file.read_bytes() for file in font_dir.glob("*.otf")}
        members.update({
            "licenses/Geist-OFL.txt": (font_dir / "OFL.txt").read_bytes(),
            "licenses/Geist-SOURCE.json": (font_dir / "SOURCE.json").read_bytes(),
            "licenses/Memchr-LICENSE.txt": (REPO / "native/content/Memchr-LICENSE.txt").read_bytes(),
            "libfavenio_content.so": library,
            "libfavenio-shared.so": library,
        })
        cases = (
            ({}, ""),
            ({"fonts/Geist-Regular.otf": b"anderer Inhalt"}, "Geist-Regular.otf"),
            ({"fonts/unbekannt.otf": b"extra font"}, "Schriftdateien im Paket"),
            ({"licenses/Geist-OFL.txt": b"abweichender Lizenztext"}, "Geist-OFL.txt"),
            ({"licenses/Geist-SOURCE.json": b"{}"}, "Geist-Quellnachweis"),
            ({"licenses/Memchr-LICENSE.txt": b"abweichender Lizenztext"}, "memchr-Lizenzdatei"),
            ({"libfavenio-shared.so": b"\x7fELF other matcher"}, "nativen Inhaltsmatcher"),
        )
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "favenio-test.tar.gz"
            for changes, error in cases:
                with self.subTest(changed_file=next(iter(changes), "keine")):
                    with tarfile.open(path, "w:gz") as archive:
                        for name, data in {**members, **changes}.items():
                            member = tarfile.TarInfo(f"favenio-test/{name}")
                            member.size = len(data)
                            archive.addfile(member, io.BytesIO(data))
                    result = subprocess.run(
                        [sys.executable, "-B", str(REPO / "linux/verify-package.py"), path],
                        text=True, capture_output=True, timeout=10,
                    )
                    self.assertEqual(result.returncode, int(bool(error)), result.stderr)
                    if error:
                        self.assertIn(error, result.stderr)

    def test_windows_inventory_checks_both_pdfium_architectures(self):
        test_path = REPO / "windows/Tests/test_bundle.py"
        spec = importlib.util.spec_from_file_location("windows_bundle_checks", test_path)
        checks = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checks)
        windows = REPO / "windows"
        manifest = json.loads((windows / "pdfium.json").read_text(encoding="utf-8"))
        for architecture, machine in (("x64", 0x8664), ("arm64", 0xAA64)):
            with self.subTest(architecture=architecture), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                pdfium = manifest[architecture]
                license_root = root / "Licenses/PDFium"
                for name in pdfium["files"].values():
                    if name.startswith("Licenses/PDFium/"):
                        path = root / name
                        path.parent.mkdir(parents=True, exist_ok=True)
                        path.write_text("Testdaten", encoding="utf-8")
                header = bytearray(70)
                header[60:64] = (64).to_bytes(4, "little")
                header[64:] = b"PE\0\0" + machine.to_bytes(2, "little")
                (root / "pdfium.dll").write_bytes(header)
                (root / "THIRD-PARTY-NOTICES.txt").write_bytes((windows / "THIRD-PARTY-NOTICES.txt").read_bytes())
                (root / "Licenses/Geist-OFL.txt").write_bytes((windows / "App/Fonts/OFL.txt").read_bytes())
                revision = license_root / "revinfo.json"
                revision.write_text(json.dumps({"pdfium": {"rev": pdfium["source"].rsplit("/", 1)[1]}}))
                checks.verify_notices(root)
                extra_license = license_root / "licenses/extra.txt"
                extra_license.write_text("Testdaten", encoding="utf-8")
                with self.assertRaises(AssertionError):
                    checks.verify_notices(root)
                extra_license.unlink()
                revision.write_text(json.dumps({"pdfium": {"rev": "0" * 40}}))
                with self.assertRaises(AssertionError):
                    checks.verify_notices(root)
