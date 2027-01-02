import base64
import contextlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import zipfile

from windows import engine_actions as actions


def hit(path, *members):
    return dict(filesystemPath=str(path), filesystemPathBytes=base64.b64encode(os.fsencode(path)).decode(),
                archiveMembers=list(members),
                archiveMemberBytes=[base64.b64encode(name.encode()).decode() for name in members])


class WindowsActionTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()
        self.copy_root = self.root / "Kopien"
        self.copy_root.mkdir()

    def test_drag_exact_archive_chain_and_plain_file(self):
        folder = self.root / "ordinary!"
        folder.mkdir()
        plain = folder / "Größe.txt"
        plain.write_text("Original", encoding="utf-8")
        outer = self.root / "Äußeres.zip"
        inner = io.BytesIO()
        with zipfile.ZipFile(inner, "w") as archive:
            archive.writestr("a!/Größe.txt", "Richtiger Treffer")
            archive.writestr("Größe.txt", "Anderer Treffer")
        with zipfile.ZipFile(outer, "w") as archive:
            archive.writestr("b!/innen.zip", inner.getvalue())
        original = outer.read_bytes()

        paths = actions.drag_paths([hit(plain), hit(outer, "b!/innen.zip", "a!/Größe.txt")], self.copy_root, False)

        self.assertEqual(paths[0], str(plain))
        copied = Path(paths[1])
        self.assertTrue(copied.is_relative_to(self.copy_root))
        self.assertEqual(copied.read_text(encoding="utf-8"), "Richtiger Treffer")
        self.assertEqual(outer.read_bytes(), original)
        self.assertEqual(plain.read_text(encoding="utf-8"), "Original")

    def test_peek_is_bounded_and_understands_bom(self):
        text = self.root / "README.txt"
        text.write_bytes(("Änderungen\n" + "A" * actions.PREVIEW_BYTES).encode("utf-16"))
        preview = actions.peek(hit(text), self.copy_root, False)
        self.assertTrue(preview["text"].startswith("Änderungen\n"))
        self.assertLess(len(preview["text"]), actions.PREVIEW_BYTES)
        self.assertTrue(preview["truncated"])
        text.write_bytes(b"\x00\x01\xff\xfe")
        self.assertEqual(actions.peek(hit(text), self.copy_root, False), dict(text=None, truncated=False))

    def test_peek_releases_archive_copy(self):
        outer = self.root / "Vorlage.zip"
        with zipfile.ZipFile(outer, "w") as archive:
            archive.writestr("Texte/Datei.txt", "Vorschau")
        self.assertEqual(actions.peek(hit(outer, "Texte/Datei.txt"), self.copy_root, False),
                         dict(text="Vorschau", truncated=False))
        self.assertEqual(list(self.copy_root.iterdir()), [])

    def test_nonlocal_policy_checks_before_source_generation_and_reads(self):
        outer = self.root / "Nicht lokal.zip"
        plain = hit(self.root / "Nicht lokal.txt")
        archived = hit(outer, "Treffer.txt")
        with mock.patch.object(actions.core, "local_content_reason", return_value="localContentNotLocal"), \
                mock.patch.object(actions.core, "source_generation") as generation, \
                mock.patch.object(actions.core, "open_regular_file") as open_file, \
                mock.patch.object(actions.core, "extract_result") as extract:
            for operation, record in ((actions.prepare, archived), (actions.peek, plain), (actions.peek, archived)):
                with self.subTest(operation=operation, record=record), self.assertRaises(OSError):
                    operation(record, self.copy_root, True)
            with self.assertRaises(OSError):
                actions.drag_paths([archived], self.copy_root, True)
            with self.assertRaises(OSError):
                actions.present_path(plain, True)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(actions.duplicates([plain, archived], self.copy_root, True), 2)
            result = json.loads(output.getvalue().splitlines()[-1])
            self.assertEqual({issue["reason"] for issue in result["issues"]}, {"localContentNotLocal", "archiveError"})
            generation.assert_not_called()
            open_file.assert_not_called()
            extract.assert_not_called()

    def test_visual_reader_can_use_an_archive_beyond_the_thumbnail_limit(self):
        outer = self.root / "Bild.zip"
        limit = 256 * 1024**2
        # Eine dünn belegte Datei hält die Archivgrenze ohne großen Schreibaufwand.
        with outer.open("wb") as stream:
            stream.truncate(limit)
        with outer.open("r+b") as stream, zipfile.ZipFile(stream, "a") as archive:
            archive.writestr("bild.png", b"reader input")
        record = hit(outer, "bild.png")
        record["isDirectory"] = False
        record["contentPreview"] = {"sourceGeneration": actions.core.source_generation(str(outer))}
        fingerprint = "0" * 64
        with self.assertRaisesRegex(OSError, "Kopiergrenze|copy limit"):
            actions.thumbnail_copy(record, self.copy_root)
        with mock.patch.object(actions.core, "PDFTextReader") as reader:
            def exchange(request, deadline):
                self.assertEqual(Path(request["path"]).read_bytes(), b"reader input")
                return dict(page=None, readerFingerprint=fingerprint, image="raster")
            reader.return_value.exchange.side_effect = exchange
            self.assertEqual(actions.visual_preview(dict(hit=record, fingerprint=fingerprint), self.copy_root),
                             dict(image="raster", page=None))
        self.assertEqual(list(self.copy_root.iterdir()), [])

    def test_changed_archive_drops_copy(self):
        outer = self.root / "Vorlage.zip"
        with zipfile.ZipFile(outer, "w") as archive:
            archive.writestr("Datei.txt", "Vorschau")
        with mock.patch.object(actions.core, "source_generation", side_effect=[{"inode": "1"}, {"inode": "2"}]):
            with self.assertRaises(OSError):
                actions.prepare(hit(outer, "Datei.txt"), self.copy_root)
        self.assertEqual(list(self.copy_root.iterdir()), [])
