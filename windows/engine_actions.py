"""Verbindet temporäre Archivkopien der Windows-Oberfläche mit dem Suchkern."""
import contextlib
import io
import json
import os
import sys
import time
from pathlib import Path

# Die isolierte Python-Distribution verwendet eine unveränderte ._pth-Datei.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import favenio as core


def prepare(hit, root):
    path = core.hit_filesystem_path(hit)
    before = core.source_generation(path)
    if not before:
        raise OSError(core._tr("Quelle nicht lesbar", "Cannot read source"))
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        code = core.extract_result(filesystem_path=path, archive_members=hit["archiveMembers"],
                                   archive_member_bytes=hit.get("archiveMemberBytes"),
                                   materialization_root=root)
    if code or before != core.source_generation(path):
        raise OSError(core._tr("Archiv nicht lesbar oder geändert", "Unreadable or changed archive"))
    extracted = output.getvalue().removesuffix("\n")
    generation = core.source_generation(extracted)
    if not generation or not Path(extracted).is_relative_to(root):
        raise OSError(core._tr("Kopie nicht lesbar", "Cannot read copy"))
    return dict(filesystemPath=extracted, expectedGeneration=generation,
                sourceGuard=dict(filesystemPath=path, generation=before))


def main(action, root):
    core.use_locale_independent_streams()
    data = sys.stdin.buffer.read(core.DUPLICATE_MAX_JSON_BYTES + 1)
    if len(data) > core.DUPLICATE_MAX_JSON_BYTES:
        raise ValueError(core._tr("Auftrag über 32 MiB", "Request exceeds 32 MiB"))
    records = json.loads(data)
    if action == "open":
        print(json.dumps(prepare(records, root)))
        return 0
    if action != "duplicates" or len(records) > core.DUPLICATE_MAX_ITEMS:
        raise ValueError(core._tr("Ungültiger Auftrag", "Invalid request"))
    end = time.monotonic() + core.DUPLICATE_MAX_SECONDS
    remaining = 1024 ** 3
    items = []
    for index, hit in enumerate(records):
        item = dict(id=str(index), filesystemPath=core.hit_filesystem_path(hit))
        if hit["archiveMembers"]:
            if remaining < core.DEFAULT_MAX_ARCHIVE_MEMBER_BYTES:
                item.update(unavailable=dict(reason="archiveLimit", message=core._tr(
                    "Limit für Archivkopien erreicht", "Archive copy limit reached")))
            else:
                try:
                    item.update(prepare(hit, root))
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
    check = core.DuplicateCheck(request, False, lambda row: print(json.dumps(row), flush=True))
    result = check.run()
    print(json.dumps(result))
    return (0 if result["groups"] else 1) if result["complete"] else 2


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except (ValueError, KeyError, OSError, TypeError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(2)
