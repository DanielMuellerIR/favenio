"""Verträge des gemeinsamen Kerns mit Windows-Pfaden und echten Prozess-Pipes."""

import base64
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
from unittest import mock
import zipfile

from docx_fixture import docx_bytes, paragraph

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import favenio


def cli(*args, stdin=None):
    return subprocess.run(
        [sys.executable, "-B", favenio.__file__, *map(str, args)],
        input=stdin, capture_output=True, timeout=30,
        env={**os.environ, "FAVENIO_LANG": "en", "PYTHONIOENCODING": "cp1252:strict"},
    )


def records(result):
    return [json.loads(row) for row in result.stdout.splitlines()]


class PortableWindowsContracts(unittest.TestCase):
    def test_windows_path_namespaces(self):
        for path in (r"C:\Users\Daniel\groß.txt", "Z:/Schriften/Angaben", r"\\server\share\file",
                     r"\\?\C:\onedrive\data", r"\\?\UNC\server\share\file",
                     r"\\?\Volume{12345678-9abc-def0-1234-56789abcdef0}\file"):
            with self.subTest(path=path), mock.patch.object(favenio, "WINDOWS", True):
                self.assertTrue(favenio.absolute_filesystem_path(path))
        for path in (r"\\.\PhysicalDrive0", r"\\?\GLOBALROOT\Device\Harddisk0",
                     r"\\server\PIPE\name", r"\\server\IPC$\name", r"\\server",
                     r"\\?\UNC\server\mailslot\name", r"C:\folder\NUL.txt",
                     r"C:\folder\COM¹.log", r"C:\file.txt:secret", "C:\\nul .txt",
                     r"C:current-drive.txt", r"\current-drive.txt", "relative.txt"):
            with self.subTest(path=path), mock.patch.object(favenio, "WINDOWS", True):
                self.assertFalse(favenio.absolute_filesystem_path(path))

    def test_windows_materialization_preserves_identity_outside_filename(self):
        with mock.patch.object(favenio, "WINDOWS", True):
            self.assertEqual(favenio.materialization_name(r"folder/..\NUL:stream.txt"), ".._NUL_stream.txt")
            self.assertEqual(favenio.materialization_name("folder/COM9.txt. "), "_COM9.txt")
            self.assertEqual(favenio.materialization_name("folder/.."), "_")
            basename = favenio.materialization_name("folder/" + ("😀" * 200))
            self.assertEqual(len(basename.encode("utf-16-le")) // 2, 254)
            self.assertEqual(favenio.bsdtar_listing_names(b"a.txt\r\nreal\\rchar.txt\r\n"),
                             ["a.txt", "real\rchar.txt"])

    def test_null_confidence_requires_windows_ocr_reader(self):
        block = dict(block=1, text="needle", confidence=None, region=[0.1, 0.1, 0.5, 0.3])
        position = dict(kind="imageOCR", reader="windows-image-v1")
        self.assertEqual(favenio.validated_ocr_blocks([block], position),
                         [(dict(position, block=1, confidence=None, region=block["region"]), "needle")])
        with self.assertRaises(favenio.DocumentReadError):
            favenio.validated_ocr_blocks([block], dict(kind="imageOCR", reader="tesseract-image-v1"))

    def test_windows_pipe_reply_and_timeout_use_real_process_pipes(self):
        reader = favenio.PDFTextReader(None)
        program = '''
import sys
for raw in sys.stdin.buffer:
    if raw == b"wait\\n":
        sys.stdin.buffer.read()
    else:
        sys.stdout.buffer.write(raw)
        sys.stdout.buffer.flush()
'''
        with subprocess.Popen([sys.executable, "-I", "-B", "-c", program],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as process:
            reader.process = process
            self.assertEqual(reader.windows_exchange_bytes(process, b"one\n", time.monotonic() + 5),
                             b"one\n")
            self.assertEqual(reader.windows_exchange_bytes(process, b"two\n", time.monotonic() + 5),
                             b"two\n")
            with self.assertRaises(favenio.DocumentReadError) as failure:
                reader.windows_exchange_bytes(process, b"wait\n", time.monotonic() + 0.2)
            self.assertEqual(failure.exception.reason, "documentTimeout")
            self.assertIsNotNone(process.poll())
            self.assertIsNone(reader.process)


class WindowsEngineIntegration(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def test_unicode_search_criteria_and_result_filter(self):
        folder = self.root / "Büro mit Leerzeichen"
        folder.mkdir()
        (folder / "Fündig 😀.txt").write_bytes("vorher\r\nNadel für Köln".encode("utf-8"))
        (folder / "ignorieren").mkdir()
        (folder / "ignorieren" / "Fündig.txt").write_text("Nadel", encoding="utf-8")
        query = {"schemaVersion": 1, "root": {
            "id": "rel", "field": "relativePath", "operator": "contains", "value": "Büro mit Leerzeichen/"}}
        result = cli("--json", "--json-path-bytes", "--search-report", "--content",
                     "--exclude", "Büro mit Leerzeichen/ignorieren",
                     "--criteria-json", json.dumps(query), "Nadel", self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        hit, = [item for item in records(result) if item["type"] == "hitV2"]
        body = hit["hit"]
        self.assertEqual(body["line"], 2)
        self.assertEqual(body["filesystemPath"], str(folder / "Fündig 😀.txt"))
        self.assertEqual(os.fsdecode(base64.b64decode(body["filesystemPathBytes"])), body["filesystemPath"])
        self.assertEqual(body["criteriaEvidence"][0]["value"], "Büro mit Leerzeichen/Fündig 😀.txt")
        self.assertEqual(records(result)[-1]["state"], "finished")
        self.assertEqual([item["id"] for item in records(result)[-1]["reasons"]], ["excludedPattern"])
        filtered = cli("--filter-results", "-", "--results-root", self.root,
                       "--criteria-json", json.dumps(query),
                       stdin=json.dumps(hit, ensure_ascii=False).encode("utf-8") + b"\n")
        self.assertEqual(filtered.returncode, 0, filtered.stderr)
        self.assertEqual(records(filtered), [hit])

    def test_archive_path_bytes_distinguish_backslash_and_slash_in_zip(self):
        zipped = io.BytesIO()
        with zipfile.ZipFile(zipped, "w") as archive:
            archive.writestr("folder/leaf.txt", b"forward slash")
            archive.writestr("folderXleaf.txt", b"backslash")
        path = self.root / "Archiv !.zip"
        # Der ZIP-Schreiber auf Windows würde den Originalnamen normalisieren.
        path.write_bytes(zipped.getvalue().replace(b"folderXleaf.txt", b"folder\\leaf.txt"))
        result = cli("--json", "leaf.txt", path)
        self.assertEqual(result.returncode, 0, result.stderr)
        hits = {item["archiveMembers"][0]: item for item in records(result)}
        self.assertEqual(set(hits), {"folder/leaf.txt", r"folder\leaf.txt"})
        for name, payload in (("folder/leaf.txt", b"forward slash"), (r"folder\leaf.txt", b"backslash")):
            item = hits[name]
            self.assertEqual(base64.b64decode(item["archiveMemberBytes"][0]), name.encode("ascii"))
            extracted = cli("--extract-root", self.root, "--extract-json", json.dumps(item))
            self.assertEqual(extracted.returncode, 0, extracted.stderr)
            leaf = Path(extracted.stdout.decode("utf-8").strip())
            self.assertEqual(leaf.parent.parent, self.root)
            self.assertEqual(leaf.read_bytes(), payload)

    def test_archive_materialization_keeps_raw_tar_names_and_byte_budget(self):
        path = self.root / "raw.tar"
        name = "folder/café.txt"
        with tarfile.open(path, "w", format=tarfile.GNU_FORMAT, encoding="latin-1") as archive:
            item = tarfile.TarInfo(name)
            item.size = 6
            archive.addfile(item, io.BytesIO(b"Nadel!"))
        search = cli("--json", "--content", "Nadel", path)
        self.assertEqual(search.returncode, 0, search.stderr)
        hit, = records(search)
        self.assertEqual(hit["archiveMembers"], ["folder/caf�.txt"])
        self.assertEqual(base64.b64decode(hit["archiveMemberBytes"][0]), name.encode("latin-1"))
        request = json.dumps(hit)
        limited = cli("--extract-root", self.root, "--max-archive-member-bytes", 3, "--extract-json", request)
        self.assertEqual(limited.returncode, 2, limited.stderr)
        self.assertEqual(list(self.root.iterdir()), [path])
        materialized = cli("--extract-root", self.root, "--extract-json", request)
        self.assertEqual(materialized.returncode, 0, materialized.stderr)
        self.assertEqual(Path(materialized.stdout.decode("utf-8").strip()).read_bytes(), b"Nadel!")

    def test_preview_replay_and_snapshot_preserve_generation_and_utf16_position(self):
        path = self.root / "Büro 😀.txt"
        path.write_bytes("😀\r\nNadel in Köln\r\nnoch eine Nadel".encode("utf-8"))
        search = cli("--json", "--content-preview", "--content", "Nadel", path)
        self.assertEqual(search.returncode, 0, search.stderr)
        hit, = records(search)
        generation = hit["contentPreview"]["sourceGeneration"]
        self.assertEqual(hit["contentPreview"]["status"], "ready")
        self.assertEqual(hit["contentPreview"]["snippets"][0]["line"], 2)
        self.assertEqual(generation, favenio.source_generation(path))
        with favenio.open_regular_file(path) as handle:
            self.assertEqual(generation, favenio.source_generation(descriptor=handle.fileno()))
        request = dict(schemaVersion=1, hit=hit, filePath=str(path), fileGeneration=generation,
                       queryIndex=0, occurrence=1, context=False)
        replay = cli("--preview-request", json.dumps(request))
        self.assertEqual(replay.returncode, 0, replay.stderr)
        preview = records(replay)[0]["contentPreview"]
        self.assertEqual(preview["navigation"]["reason"], "ready")
        self.assertEqual(preview["snippets"][0]["line"], 3)
        snapshot = cli("--snapshot-position-json", json.dumps(dict(
            path=str(path), mode="content", pattern="Nadel", terms=[], regex=False,
            caseSensitive=False, exact=False, literalWildcards=False)))
        self.assertEqual(snapshot.returncode, 0, snapshot.stderr)
        self.assertEqual(records(snapshot)[0]["location"], 4)
        path.write_bytes("anderer Inhalt".encode("utf-8"))
        stale = cli("--preview-request", json.dumps(request))
        self.assertEqual(stale.returncode, 0, stale.stderr)
        self.assertEqual(records(stale)[0]["contentPreview"]["status"], "sourceChanged")

    def test_archived_docx_uses_same_document_reader_and_generation(self):
        path = self.root / "signed notes.zip"
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("Unterlagen/Grüße.docx", docx_bytes(paragraph("die Nadel in Köln")))
        result = cli("--json", "--content-preview", "--document-text", "Nadel", path)
        self.assertEqual(result.returncode, 0, result.stderr)
        hit, = records(result)
        self.assertEqual(hit["archiveMembers"], ["Unterlagen/Grüße.docx"])
        self.assertEqual(hit["documentPosition"]["kind"], "docxParagraph")
        self.assertEqual(hit["documentSourceGeneration"], favenio.source_generation(path))
        self.assertEqual(hit["contentPreview"]["snippets"][0]["query"]["documentReader"], "docx-v1")

    def test_duplicate_links_use_physical_file_identity(self):
        first, alias, copy = (self.root / name for name in ("Datei.txt", "Hardlink.txt", "Kopie.txt"))
        first.write_bytes(b"identical")
        os.link(first, alias)
        copy.write_bytes(first.read_bytes())
        items = [dict(id=label, filesystemPath=str(path)) for label, path in
                 (("first", first), ("alias", alias), ("copy", copy))]
        result = cli("--duplicates-file", "-", stdin=json.dumps(dict(schemaVersion=1, items=items)).encode("utf-8"))
        self.assertEqual(result.returncode, 0, result.stderr)
        checked = records(result)[-1]
        group, = checked["groups"]
        self.assertEqual(set(group["memberIDs"]), {"first", "alias", "copy"})
        self.assertEqual(group["physicalFiles"], 2)
        self.assertEqual(checked["files"]["alias"]["linkKind"], "hardlink")
        self.assertEqual(checked["files"]["alias"]["sourceGeneration"], checked["files"]["first"]["sourceGeneration"])

    @unittest.skipUnless(os.name == "nt", "Windows-System-ICU erforderlich")
    def test_windows_calendar_uses_system_iana_rules_without_zoneinfo_data(self):
        with mock.patch.object(favenio, "ZoneInfo", side_effect=favenio.ZoneInfoNotFoundError):
            zone = favenio.DateRangeResolver.zone("Europe/Berlin")
            resolver = favenio.DateRangeResolver("2026-03-29T12:00:00Z")
            span = resolver.resolve(dict(kind="relative", preset="today", timeZone="Europe/Berlin"), "date")
            self.assertEqual(span["lowerISO"], "2026-03-28T23:00:00Z")
            self.assertEqual(span["upperExclusiveISO"], "2026-03-29T22:00:00Z")
            with self.assertRaises(ValueError):
                resolver.local_time("2026-03-29T02:15:00", zone)
            with self.assertRaises(ValueError):
                resolver.local_time("2026-10-25T02:15:00", zone)
            first = resolver.local_time("2026-10-25T02:15:00", zone, 0)
            last = resolver.local_time("2026-10-25T02:15:00", zone, 1)
            self.assertEqual(last - first, 3600)
            with self.assertRaises(ValueError):
                resolver.zone("Invalid/Zone")

    @unittest.skipUnless(os.name == "nt", "Windows-Junction erforderlich")
    def test_windows_search_does_not_follow_ntfs_junction(self):
        (self.root / "visible.txt").write_bytes(b"needle")
        junction = self.root / "repeat"
        created = subprocess.run(
            [os.environ["COMSPEC"], "/d", "/c", "mklink", "/J", str(junction), str(self.root)],
            capture_output=True, timeout=10,
        )
        self.assertEqual(created.returncode, 0, (created.stdout, created.stderr))
        try:
            result = cli("--json", "--search-report", "--content", "needle", self.root)
            self.assertEqual(result.returncode, 0, result.stderr)
            hits = [item["filesystemPath"] for item in records(result) if item["type"] == "file"]
            self.assertEqual(hits, [str(self.root / "visible.txt")])
            self.assertEqual(records(result)[-1]["reasons"][0]["id"], "symlinkDirectory")
        finally:
            junction.rmdir()

    @unittest.skipUnless(os.name == "nt", "Windows-Handle erforderlich")
    def test_windows_disk_handles_preserve_binary_data_and_reject_device(self):
        path = self.root / "data.bin"
        data = b"before\r\n\x1a\0after\r\n"
        path.write_bytes(data)
        with favenio.open_regular_file(path) as handle:
            self.assertEqual(handle.read(), data)
        with self.assertRaises(favenio.ArchiveReadError) as failure:
            favenio.open_regular_file(self.root / "NUL")
        self.assertEqual(failure.exception.reason, "notRegularFile")
        result = cli("--json", "data", "\\\\?\\" + str(path))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(records(result)[0]["filesystemPath"], "\\\\?\\" + str(path))
        self.assertIsInstance(records(result)[0]["created"], (int, float))

    @unittest.skipUnless(os.name == "nt", "Windows-Prozess-Pipe erforderlich")
    def test_closed_windows_stdout_keeps_successful_search_exit(self):
        for index in range(100):
            (self.root / ("hit-%03d-" % index + "x" * 120)).touch()
        with subprocess.Popen([sys.executable, "-B", favenio.__file__, "--json", "hit", str(self.root)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            self.assertEqual(json.loads(process.stdout.readline())["type"], "file")
            process.stdout.close()
            self.assertEqual(process.wait(timeout=10), 0, process.stderr.read())
            self.assertEqual(process.stderr.read(), b"")


if __name__ == "__main__":
    unittest.main()
