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
from types import SimpleNamespace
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


def windows_data(attributes, tag=0):
    stamp = SimpleNamespace(dwHighDateTime=0, dwLowDateTime=0)
    return SimpleNamespace(dwFileAttributes=attributes, dwReserved0=tag, nFileSizeLow=8,
                           nFileSizeHigh=0, ftCreationTime=stamp, ftLastWriteTime=stamp)


class PortableWindowsContracts(unittest.TestCase):
    def test_local_only_rejects_remote_arguments_before_stat(self):
        real_stat = os.stat

        def guarded_stat(candidate, *args, **kwargs):
            if candidate == path:
                raise AssertionError("network stat")
            return real_stat(candidate, *args, **kwargs)

        for path in (r"\\server\share\file", r"C:\Junction\file"):
            with self.subTest(path=path), mock.patch.object(favenio, "WINDOWS", True), \
                    mock.patch.object(favenio, "local_content_policy", return_value=mock.MagicMock()), \
                    mock.patch.object(favenio, "windows_local_functions", return_value=(lambda _: 3, None, None)), \
                    mock.patch.object(favenio, "windows_entry_data", return_value=windows_data(0x400, 0xA0000003)) as entry, \
                    mock.patch.object(favenio.os, "stat", side_effect=guarded_stat) as stat, \
                    mock.patch("sys.stdout", new_callable=io.StringIO), \
                    mock.patch("sys.stderr", new_callable=io.StringIO) as errors:
                self.assertEqual(favenio.main(["--local-only", "--min-size", "1", path]), 1, errors.getvalue())
                self.assertEqual(favenio.main(["--local-only", "--extract", path]), 2, errors.getvalue())
                self.assertNotIn(mock.call(path), stat.call_args_list)
                self.assertTrue(all(call.args == (r"C:\Junction",) for call in entry.call_args_list))

    def test_blocked_working_directory_does_not_promote_a_search_term(self):
        with mock.patch.object(favenio, "WINDOWS", True), \
                mock.patch.object(favenio.ntpath, "abspath", return_value=r"Z:\folder\report"), \
                mock.patch.object(favenio, "windows_local_functions", return_value=(lambda _: 4, None, None)), \
                mock.patch.object(favenio.os, "stat", side_effect=AssertionError("network stat")):
            self.assertFalse(favenio.search_path_exists("report", True))
            self.assertTrue(favenio.search_path_exists(r"Z:\folder\report", True))

    def test_local_path_promotion_distinguishes_offline_and_missing_leaves(self):
        with mock.patch.object(favenio, "WINDOWS", True), \
                mock.patch.object(favenio, "windows_local_functions", return_value=(lambda _: 3, None, None)), \
                mock.patch.object(favenio, "windows_entry_data", side_effect=[windows_data(0x1000), FileNotFoundError()]), \
                mock.patch.object(favenio.os, "stat", side_effect=AssertionError("unnecessary stat")):
            self.assertTrue(favenio.search_path_exists(r"C:\offline", True))
            self.assertFalse(favenio.search_path_exists(r"C:\missing", True))

    def test_explicit_offline_leaf_uses_known_facts_without_touching_content(self):
        path = r"C:\offline.zip"
        data = windows_data(0x1000)
        ticks = 116444736000000000 + 1700000000 * 10000000
        data.ftLastWriteTime = SimpleNamespace(dwHighDateTime=ticks >> 32, dwLowDateTime=ticks & 0xFFFFFFFF)
        real_stat = os.stat

        def guarded_stat(candidate, *args, **kwargs):
            if candidate == path:
                raise AssertionError("offline stat")
            return real_stat(candidate, *args, **kwargs)

        with mock.patch.object(favenio, "WINDOWS", True), \
                mock.patch.object(favenio.os.path, "isabs", side_effect=favenio.ntpath.isabs), \
                mock.patch.object(favenio.os.path, "basename", side_effect=favenio.ntpath.basename), \
                mock.patch.object(favenio, "local_content_policy", return_value=mock.MagicMock()), \
                mock.patch.object(favenio, "windows_local_functions", return_value=(lambda _: 3, None, None)), \
                mock.patch.object(favenio, "windows_entry_data", return_value=data), \
                mock.patch.object(favenio.os, "stat", side_effect=guarded_stat), \
                mock.patch.object(favenio, "open_regular_file", side_effect=AssertionError("offline bytes")), \
                mock.patch.object(favenio, "source_generation", side_effect=AssertionError("offline generation")), \
                mock.patch("sys.stdout", new_callable=io.StringIO) as output, \
                mock.patch("sys.stderr", new_callable=io.StringIO):
            self.assertEqual(favenio.main(["--local-only", "--json", "--search-report",
                                           "--min-size", "8", "--max-size", "8", path]), 0)
            rows = [json.loads(row) for row in output.getvalue().splitlines()]
            hit, = [row for row in rows if row["type"] == "file"]
            self.assertEqual((hit["filesystemPath"], hit["size"], hit["modified"]), (path, 8, 1700000000))
            output.seek(0)
            output.truncate()
            self.assertEqual(favenio.main(["--local-only", "--json", "--search-report",
                                           "--content", "word", path]), 1)
            rows = [json.loads(row) for row in output.getvalue().splitlines()]
            self.assertTrue(all(row["type"] == "searchReport" for row in rows))
            self.assertIn("localContentNotLocal", [reason["id"] for reason in rows[-1]["reasons"]])

            path = r"C:\offline.docx"
            output.seek(0)
            output.truncate()
            self.assertEqual(favenio.main(["--local-only", "--json", "--search-report",
                                           "--document-text", "word", path]), 1)
            rows = [json.loads(row) for row in output.getvalue().splitlines()]
            self.assertTrue(all(row["type"] == "searchReport" for row in rows))
            reasons = [reason["id"] for reason in rows[-1]["reasons"]]
            self.assertIn("localContentNotLocal", reasons)
            self.assertNotIn("documentSourceChanged", reasons)

    def test_external_metadata_reader_only_sees_a_bounded_local_copy(self):
        search = favenio.Search(lambda name: True, False, 1, True, local_only=True)
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "photo.jpg"
            path.write_bytes(b"metadata")
            probe = favenio.FileProbe(search, str(path), path.name, None, None, str(path))
            seen = []

            def read(name):
                copy = Path(name)
                self.assertNotEqual(copy, path)
                self.assertEqual(copy.suffix, path.suffix)
                self.assertEqual(copy.read_bytes(), b"metadata")
                seen.append(copy)
                return {"Model": "test"}

            token = favenio._windows_local_only.set(True)
            try:
                with mock.patch.object(search, "exiftool_stream") as reader, \
                        mock.patch.object(probe, "local_content_allowed", return_value=True):
                    reader.return_value.read.side_effect = read
                    self.assertEqual(probe.metadata(), {"Model": "test"})
                self.assertFalse(seen[0].exists())
                with mock.patch.object(favenio, "DEFAULT_MAX_ARCHIVE_TOTAL_BYTES", 2), \
                        self.assertRaises(favenio.ArchiveLimitError):
                    favenio.copy_local_helper_source(str(path), io.BytesIO())
            finally:
                favenio._windows_local_only.reset(token)

    def test_local_walk_never_resolves_links_while_classifying_entries(self):
        search = favenio.Search(lambda name: True, False, 1, True, local_only=True)
        entries = [mock.Mock(path=os.path.join("root", name)) for name in ("link", ".hidden", "file")]
        for entry in entries:
            entry.name = os.path.basename(entry.path)
            entry.is_dir.side_effect = AssertionError("resolved a link")
            entry.stat.side_effect = AssertionError("opened a placeholder")
        with mock.patch.object(favenio, "WINDOWS", True), \
                mock.patch.object(favenio.os.path, "isdir", return_value=True), \
                mock.patch.object(favenio.os, "walk", side_effect=AssertionError("unsafe walk")), \
                mock.patch.object(favenio.os, "scandir") as scan, \
                mock.patch.object(favenio, "windows_entry_data", side_effect=[
                    windows_data(0x410, 0xA000000C), windows_data(0x10), windows_data(0x400400, 0x9000001A)]), \
                mock.patch.object(favenio, "windows_local_reason", return_value=None), \
                mock.patch.object(search, "windows_directory_can_descend", side_effect=[True, False]) as check, \
                mock.patch.object(search, "visit_file") as visit, \
                mock.patch.object(search, "evaluate"):
            scan.return_value.__enter__.return_value = entries
            search._search_path("root")
            scan.assert_called_once_with("root")
            self.assertEqual(check.call_args_list, [mock.call("root"), mock.call(entries[0].path)])
            visit.assert_called_once_with(entries[2].path, root="root", directory_facts=(8, None, None))

    def test_local_only_never_stats_a_blocked_link_for_a_name_or_archive_hit(self):
        search = favenio.Search(lambda name: True, False, 1, True, local_only=True)
        with mock.patch.object(favenio, "WINDOWS", True), \
                mock.patch.object(favenio, "local_content_reason", return_value="localContentUnknown"), \
                mock.patch.object(favenio.os, "stat", side_effect=AssertionError("followed a blocked link")), \
                mock.patch("sys.stdout", new_callable=io.StringIO) as output, \
                mock.patch("sys.stderr", new_callable=io.StringIO):
            search.visit_file("link.zip")
            self.assertEqual(json.loads(output.getvalue())["filesystemPath"], "link.zip")

    def test_local_only_checks_parents_before_touching_child(self):
        fixed = mock.Mock(return_value=3)
        with mock.patch.object(favenio, "windows_local_functions", return_value=(fixed, None, None)), \
                mock.patch.object(favenio, "windows_entry_data") as entry:
            for flag in (0x1000, 0x40000, 0x400000):
                entry.reset_mock()
                entry.return_value = windows_data(flag | 16, 0)
                self.assertEqual(favenio.windows_local_reason(r"C:\Cloud\report.docx"), "localContentNotLocal")
                entry.assert_called_once_with(r"C:\Cloud")
            entry.return_value = windows_data(0x400, 0xA0000003)
            self.assertEqual(favenio.windows_local_reason(r"C:\Junction\file"), "localContentUnknown")
            entry.return_value = windows_data(0x400, 0x9000301A)
            for state, reason in [(1, None), (0x11, "localContentNotLocal"), (0xffffffff, "localContentUnknown")]:
                with mock.patch.object(favenio, "windows_placeholder_state", return_value=state):
                    self.assertEqual(favenio.windows_local_reason(r"C:\Cloud\file"), reason)
            entry.reset_mock()
            fixed.return_value = 4
            for path in (r"Z:\remote", r"\\server\share\file", r"\\?\UNC\server\share\file"):
                self.assertEqual(favenio.windows_local_reason(path), "localContentUnknown")
            entry.assert_not_called()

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

    @unittest.skipUnless(os.name == "nt", "Windows-Dateinamen erforderlich")
    def test_local_size_filter_keeps_regex_as_pattern(self):
        for name in ("foo.txt", "other.txt"):
            (self.root / name).write_bytes(b"x")
        result = cli("--json", "--local-only", "--min-size", "1", "--regex", "foo|bar", self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([Path(row["filesystemPath"]).name for row in records(result)], ["foo.txt"])

    @unittest.skipUnless(os.name == "nt", "Windows-Dateiattribute erforderlich")
    def test_local_only_skips_offline_bytes_and_preserves_known_names(self):
        import ctypes
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        source = self.root / "Büro.txt"
        source.write_text("München", encoding="utf-8")
        # Echte NTFS-Attribute an einer Wegwerfdatei, kein Cloudkonto erforderlich.
        original = source.stat().st_file_attributes
        self.assertTrue(kernel.SetFileAttributesW(str(source), original | 0x1000))
        try:
            self.assertTrue(source.stat().st_file_attributes & 0x1000)
            result = cli("--json", "--local-only", "--content", "--content-preview", "--search-report",
                         "München", self.root)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn("localContentNotLocal", [r["id"] for r in records(result)[-1]["reasons"]])
            names = cli("--json", "--local-only", "--content-preview", "Büro", self.root)
            self.assertEqual(records(names)[0]["filesystemPath"], str(source))
            filtered = cli("--json", "--local-only", "--min-size", "8", "--max-size", "8",
                           "--modified-from", "2000-01-01T00:00Z", "--created-from", "2000-01-01T00:00Z",
                           "Büro", self.root)
            self.assertEqual(filtered.returncode, 0, filtered.stderr)
            row = records(filtered)[0]
            self.assertEqual(row["size"], 8)
            self.assertAlmostEqual(row["modified"], source.stat().st_mtime, places=5)
            self.assertAlmostEqual(row["created"], source.stat().st_birthtime, places=5)
        finally:
            self.assertTrue(kernel.SetFileAttributesW(str(source), original))
        result = cli("--json", "--local-only", "--content", "--content-preview", "München", self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(records(result)[0]["contentPreview"]["status"], "ready")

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
