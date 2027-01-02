"""Verbindet temporäre Archivkopien der Windows-Oberfläche mit dem Suchkern."""
import contextlib
import io
import json
import os
import shutil
import sys
import time
import tempfile
from pathlib import Path

# Die isolierte Python-Distribution verwendet eine unveränderte ._pth-Datei.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import favenio as core


COPY_BUDGET = 1024 ** 3
PREVIEW_BYTES = 64 * 1024
PREVIEW_ARCHIVE_BYTES = 8 * 1024 ** 2


def source(hit, local_only):
    path = core.hit_filesystem_path(hit)
    if not core.absolute_filesystem_path(path):
        raise ValueError(core._tr("Dateiaktion braucht einen absoluten Pfad", "File action requires an absolute path"))
    if local_only and (reason := core.local_content_reason(path)) is not None:
        raise OSError(core.report_reason_label(reason))
    return path


def prepare(hit, root, local_only=False, member_limit=core.DEFAULT_MAX_ARCHIVE_MEMBER_BYTES):
    if not hit["archiveMembers"]:
        raise ValueError(core._tr("Kein Archivmitglied", "Not an archive member"))
    path = source(hit, local_only)
    before = core.source_generation(path)
    if not before:
        raise OSError(core._tr("Quelle nicht lesbar", "Cannot read source"))
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        code = core.extract_result(filesystem_path=path, archive_members=hit["archiveMembers"],
                                   archive_member_bytes=hit.get("archiveMemberBytes"),
                                   materialization_root=root, local_only=local_only,
                                   max_archive_member_bytes=member_limit)
    if code:
        raise OSError(core._tr("Archiv nicht lesbar oder geändert", "Unreadable or changed archive"))
    extracted = output.getvalue().removesuffix("\n")
    if not Path(extracted).is_relative_to(root) or Path(extracted) == Path(root):
        raise OSError(core._tr("Ungültiger Kopiepfad", "Invalid copy path"))
    try:
        if before != core.source_generation(source(hit, local_only)):
            raise OSError(core._tr("Archiv nicht lesbar oder geändert", "Unreadable or changed archive"))
    except OSError:
        shutil.rmtree(Path(extracted).parent, ignore_errors=True)
        raise
    generation = core.source_generation(extracted)
    if not generation:
        shutil.rmtree(Path(extracted).parent, ignore_errors=True)
        raise OSError(core._tr("Kopie nicht lesbar", "Cannot read copy"))
    return dict(filesystemPath=extracted, expectedGeneration=generation,
                sourceGuard=dict(filesystemPath=path, generation=before))


def present_path(hit, local_only):
    path = source(hit, local_only)
    if not core.search_path_exists(path, local_only):
        raise OSError(core._tr("Pfad existiert nicht", "Path does not exist") + ": " + hit["filesystemPath"])
    return path


def drag_paths(hits, root, local_only):
    remaining = COPY_BUDGET
    paths = []
    for hit in hits:
        if hit["archiveMembers"]:
            if remaining == 0:
                raise OSError(core._tr("Limit für Archivkopien erreicht", "Archive copy limit reached"))
            item = prepare(hit, root, local_only, min(remaining, core.DEFAULT_MAX_ARCHIVE_MEMBER_BYTES))
            remaining -= int(item["expectedGeneration"]["size"])
            paths.append(item["filesystemPath"])
        else:
            paths.append(present_path(hit, local_only))
    return paths


def peek(hit, root, local_only):
    extracted = None
    try:
        if hit["archiveMembers"]:
            extracted = prepare(hit, root, local_only, PREVIEW_ARCHIVE_BYTES)["filesystemPath"]
        path = extracted if extracted is not None else source(hit, local_only)
        before = core.source_generation(path)
        if before is None:
            raise OSError(core._tr("Datei nicht lesbar", "File not readable"))
        with core.open_regular_file(path) as handle:
            if before != core.source_generation(descriptor=handle.fileno()):
                raise OSError(core._tr("Datei wurde geändert", "File changed"))
            data = handle.read(PREVIEW_BYTES + 1)
            if before != core.source_generation(descriptor=handle.fileno()):
                raise OSError(core._tr("Datei wurde geändert", "File changed"))
        if extracted is None and before != core.source_generation(source(hit, local_only)):
            raise OSError(core._tr("Datei wurde geändert", "File changed"))
        truncated = len(data) > PREVIEW_BYTES
        info = {}
        text = "".join(core.decoded_text_chunks([data[:PREVIEW_BYTES]], "auto", info=info))
        if truncated:
            text = text.removesuffix("\ufffd")
        # Binäre Daten als solche belassen. Eine unvollständige letzte
        # Sequenz am Ausschnittrand ist als Ersatzzeichen erwartbar.
        if ("\ufffd" in text and info.get("hadReplacement")
                or any(ord(char) < 32 and char not in "\r\n\t" for char in text)):
            return dict(text=None, truncated=False)
        return dict(text=text, truncated=truncated)
    finally:
        if extracted is not None:
            shutil.rmtree(Path(extracted).parent, ignore_errors=True)


def duplicates(records, root, local_only):
    end = time.monotonic() + core.DUPLICATE_MAX_SECONDS
    remaining = COPY_BUDGET
    items = []
    for index, hit in enumerate(records):
        item = dict(id=str(index), filesystemPath=core.hit_filesystem_path(hit))
        if hit["archiveMembers"]:
            if remaining < core.DEFAULT_MAX_ARCHIVE_MEMBER_BYTES:
                item.update(unavailable=dict(reason="archiveLimit", message=core._tr(
                    "Limit für Archivkopien erreicht", "Archive copy limit reached")))
            else:
                try:
                    item.update(prepare(hit, root, local_only))
                    remaining -= int(item["expectedGeneration"]["size"])
                except OSError as error:
                    remaining -= core.DEFAULT_MAX_ARCHIVE_MEMBER_BYTES
                    item.update(unavailable=dict(reason="archiveError", message=str(error)[:1024]))
        items.append(item)
        if time.monotonic() >= end:
            raise TimeoutError(core._tr("Zeitlimit erreicht", "Time limit reached"))
    request = dict(schemaVersion=3, items=items, limits=dict(maxSeconds=end - time.monotonic()))
    if len(json.dumps(request)) > core.DUPLICATE_MAX_JSON_BYTES:
        raise ValueError(core._tr("Auftrag über 32 MiB", "Request exceeds 32 MiB"))
    check = core.DuplicateCheck(request, local_only, lambda row: print(json.dumps(row), flush=True))
    result = check.run()
    print(json.dumps(result))
    return (0 if result["groups"] else 1) if result["complete"] else 2


def reload_preview(request, root, local_only):
    """Dem Leser nur das selbst zugeordnete Blatt und seine Generation übergeben."""
    hit = core.unwrap_hit(request["hit"])
    path = source(hit, local_only)
    expected = hit["contentPreview"]["sourceGeneration"]
    extracted = None
    try:
        # Eine geänderte äußere Datei nicht erneut auspacken. Der Kern liefert
        # in diesem Fall den üblichen Status sourceChanged.
        if hit["archiveMembers"] and core.source_generation(path) == expected:
            item = prepare(hit, root, local_only)
            extracted = path = item["filesystemPath"]
            generation = item["expectedGeneration"]
        else:
            generation = expected
        replay = dict(schemaVersion=1, hit=hit, queryIndex=request["queryIndex"],
                      occurrence=request["occurrence"], context=request.get("context") is True,
                      filePath=path, fileGeneration=generation)
        return core.load_content_preview(replay, local_only)
    finally:
        if extracted is not None:
            shutil.rmtree(Path(extracted).parent, ignore_errors=True)


def image_source_copy(hit, root, *, file_limit, member_limit, archive_limit=None):
    """Prüft die lokale Quelle und kopiert sie mit den Grenzen des Lesers."""
    path = source(hit, True)
    before = core.source_generation(path)
    error = core._tr("Keine lokale, unveränderte Bildquelle", "No unchanged local image source")
    limit_error = core._tr("Bildquelle überschreitet die Kopiergrenze", "Image source exceeds the copy limit")
    expected = (hit.get("contentPreview") or {}).get("sourceGeneration")
    if not before or hit["isDirectory"] or (expected and expected != before):
        raise OSError(error)
    limit = archive_limit if hit["archiveMembers"] else file_limit
    if limit is not None and int(before["size"]) > limit:
        raise OSError(limit_error)
    if hit["archiveMembers"]:
        item = prepare(hit, root, True, member_limit)
        copied = Path(item["filesystemPath"])
        try:
            if item["sourceGuard"]["generation"] != before:
                raise OSError(error)
            if int(item["expectedGeneration"]["size"]) > member_limit:
                raise OSError(limit_error)
            with tempfile.NamedTemporaryFile(dir=root, delete=False, suffix=".image") as file:
                destination = file.name
            try:
                os.replace(copied, destination)
            except BaseException:
                Path(destination).unlink(missing_ok=True)
                raise
            return dict(filePath=destination, temporary=True)
        finally:
            shutil.rmtree(copied.parent, ignore_errors=True)
    file = None
    try:
        with core.open_regular_file(path) as reader:
            if core.source_generation(descriptor=reader.fileno()) != before:
                raise OSError(error)
            with tempfile.NamedTemporaryFile(dir=root, delete=False, suffix=".image") as writer:
                file = writer.name
                remaining = file_limit
                while data := reader.read(min(remaining + 1, 256 * 1024)):
                    if len(data) > remaining:
                        raise OSError(limit_error)
                    writer.write(data)
                    remaining -= len(data)
            if core.source_generation(descriptor=reader.fileno()) != before or core.source_generation(path) != before:
                raise OSError(error)
        return dict(filePath=file, temporary=True)
    except BaseException:
        if file:
            Path(file).unlink(missing_ok=True)
        raise


def thumbnail_copy(record, root):
    """WPF decodiert nur eine begrenzte lokale Kopie, niemals die Quell-URL."""
    limit = 64 * 1024 ** 2
    return image_source_copy(core.unwrap_hit(record), root, file_limit=limit,
                             member_limit=limit, archive_limit=4 * limit)


def visual_preview(request, root):
    """Die OCR-Fläche gehört zum Bild desselben Lesers und derselben Quelle."""
    hit = core.unwrap_hit(request["hit"])
    expected = (hit.get("contentPreview") or {}).get("sourceGeneration")
    fingerprint, page = request.get("fingerprint"), request.get("page")
    if (not expected or not isinstance(fingerprint, str) or len(fingerprint) != 64
            or (page is not None and (type(page) is not int or not 1 <= page <= 128))):
        raise ValueError(core._tr("Ungültiger Bildbeleg", "Invalid image evidence"))
    reader = core.PDFTextReader(core.find_pdf_helper() if page is not None else core.find_ocr_helper())
    copied = image_source_copy(hit, root, file_limit=core.DEFAULT_MAX_ARCHIVE_TOTAL_BYTES,
                               member_limit=core.DEFAULT_MAX_ARCHIVE_MEMBER_BYTES)["filePath"]
    try:
        deadline = time.monotonic() + 5.0
        if page is None:
            reply = reader.exchange(dict(operation="previewImage", path=copied), deadline)
        else:
            reader.exchange(dict(operation="open", path=copied), deadline)
            reply = reader.exchange(dict(operation="previewPage", index=page - 1), deadline)
        if (reply.get("page") != page or reply.get("readerFingerprint") != fingerprint
                or not isinstance(reply.get("image"), str) or len(reply["image"]) > 1_600_000
                or core.source_generation(source(hit, True)) != expected):
            raise OSError(core._tr("Quelle oder Bildleser wurde geändert", "Source or image reader changed"))
        return dict(image=reply["image"], page=page)
    finally:
        reader.close()
        Path(copied).unlink(missing_ok=True)


def main(action, root, policy=None):
    core.use_locale_independent_streams()
    if policy not in (None, "--local-only"):
        raise ValueError(core._tr("Unbekannte Richtlinie für Dateiaktion", "Unknown file action policy"))
    root = os.path.abspath(root)
    data = sys.stdin.buffer.read(core.DUPLICATE_MAX_JSON_BYTES + 1)
    if len(data) > core.DUPLICATE_MAX_JSON_BYTES:
        raise ValueError(core._tr("Auftrag über 32 MiB", "Request exceeds 32 MiB"))
    records = json.loads(data)
    local_only = policy is not None
    with core.local_content_policy(local_only):
        if action == "open":
            result = prepare(records, root, local_only)
        elif action == "preview":
            result = reload_preview(records, root, local_only)
        elif action == "thumbnail" and local_only:
            result = thumbnail_copy(records, root)
        elif action == "visual-preview" and local_only:
            result = visual_preview(records, root)
        elif action == "peek":
            result = peek(records, root, local_only)
        elif action in ("drag", "duplicates", "local-paths"):
            if not isinstance(records, list) or not 1 <= len(records) <= core.DUPLICATE_MAX_ITEMS:
                raise ValueError(core._tr("Ungültige Dateiliste", "Invalid file list"))
            if action == "duplicates":
                return duplicates(records, root, local_only)
            if action == "drag":
                result = drag_paths(records, root, local_only)
            else:
                for hit in records:
                    present_path(hit, local_only)
                result = True
        else:
            raise ValueError(core._tr("Ungültiger Auftrag", "Invalid request"))
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except (ValueError, KeyError, OSError, TypeError, core.ArchiveReadError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(2)
