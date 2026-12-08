#!/usr/bin/env python3
"""Compare a packaged engine with and without its native matcher."""

import argparse
import codecs
from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
from unittest import mock
import zipfile

from xlsx_fixture import SML, cell, rich, worksheet, xlsx_bytes


CHUNK = 64 * 1024
FILLER = b"Filling the log with a regular line of text.\n" * 3700
LATE = b"Started Marker42 and completed the job"


def fixtures(root):
    def write(name, content):
        path = root / name
        path.write_bytes(content)
        return path

    ascii_text = write("ascii.txt", FILLER + LATE + b"\n")
    crlf = write("crlf.txt", b"x" * (CHUNK - 1) + b"\r\n" +
                 FILLER.replace(b"\n", b"\r\n") + LATE + b"\r\n")
    across = write("across.txt", b"x\n" * ((CHUNK - 8) // 2) + LATE + b"\n")
    alternate = write("separators.txt", FILLER + b"a\rb\vc\fd\x1ce\x1df\x1e" + LATE)
    unicode = write("unicode.txt", FILLER + b"x" * ((-len(FILLER) - 1) % CHUNK)
                    + "e\u0301\nKelvin\u2028ıstanbul\n".encode())
    binary = write("binary.dat", FILLER + b"\xf4\x90\x80\x80\x00\xe2\r\n" + LATE + b"\n")
    utf16 = write("utf16.txt", codecs.BOM_UTF16_LE + (FILLER + LATE).decode().encode("utf-16-le"))
    cp1252 = write("cp1252.txt", FILLER + "€ ".encode("cp1252") + LATE)
    long_line = write("long.txt", b"x" * (8 * 1024 ** 2 + CHUNK - 3) + LATE + b"\n" + FILLER)
    backtracking = write("backtracking.txt", FILLER + b"a" * 18 + b"!\n")
    repetitive = write("repetitive.txt", b"A" * (CHUNK - 1) + b"\n" + (b"a" * 2047 + b"B\n"))
    archive = root / "hits.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as zipped:
        zipped.writestr("z/first.txt", FILLER + LATE + b"\n")
        zipped.writestr("a/second.txt", FILLER + b"Marker42\n")
    corrupt = write("broken.zip", archive.read_bytes()[:200])
    mixed_archive = root / "mixed.zip"
    with zipfile.ZipFile(mixed_archive, "w", zipfile.ZIP_DEFLATED) as zipped:
        zipped.write(binary, "binary.dat")
        zipped.write(crlf, "crlf.txt")
        zipped.writestr("late-mixed.txt", FILLER * 2 + b"\xff\n" + LATE)
    crc_archive = root / "bad-crc.zip"
    with zipfile.ZipFile(crc_archive, "w") as zipped:
        zipped.writestr("entry.txt", FILLER + LATE)
    changed_crc = bytearray(crc_archive.read_bytes())
    crc_offset = changed_crc.index(b"PK\x01\x02") + 16
    changed_crc[crc_offset] ^= 1
    crc_archive.write_bytes(changed_crc)

    shared = write("shared.xlsx", xlsx_bytes(first=cell("A1", "0") +
                   cell("XFD1048576", rich("Ma", "rker42 & 雪"), "inlineStr")))
    encoded_sheet = ('<?xml version="1.0" encoding="windows-1252"?>' +
                     worksheet(cell("A1", rich("Marker42 €"), "inlineStr")))
    encoded = write("legacy.xlsx", xlsx_bytes(first=encoded_sheet.encode("cp1252"), second="", strings=False))
    doctype = write("doctype.xlsx", xlsx_bytes(first=(
        '<?xml version="1.0"?><!DOCTYPE worksheet [<!ENTITY injected "Marker42">]>'
        f'<worksheet xmlns="{SML}"><sheetData><row r="1"><c r="A1" t="str">'
        '<v>&injected;</v></c></row></sheetData></worksheet>'), second="", strings=False))
    malformed_sheet = worksheet(cell("A1", rich("Marker42"), "inlineStr"))
    malformed = write("malformed.xlsx", xlsx_bytes(first=malformed_sheet.replace("</worksheet>", "</wrong>"),
                      second="", strings=False))
    seven = None
    if shutil.which("7z") and shutil.which("bsdtar"):
        seven = root / "hits.7z"
        subprocess.run(["7z", "a", "-ms=on", str(seven), str(ascii_text), str(binary)],
                       check=True, capture_output=True, timeout=15)

    for path in (ascii_text, across, alternate, crlf, binary, long_line):
        yield "marker42", (path,), ("--content-preview",), 0
    yield "Marker42", (ascii_text,), ("--case-sensitive",), 0
    yield "marker42", (ascii_text,), ("--case-sensitive",), 1
    yield "Marker42", (ascii_text,), ("--term", "completed"), 0
    yield "Marker42", (mixed_archive,), ("--term", "completed", "--term", "regular", "--content-preview"), 0
    yield "Marker42", (ascii_text,), ("--exact",), 1
    yield "Started*completed", (archive,), (), 0
    yield "Filling\nthe", (ascii_text,), (), 1
    yield "\u00e9", (unicode,), ("--content-preview",), 0
    yield "kelvin", (unicode,), ("--content-preview",), 0
    yield "\ufffd", (binary,), ("--content-preview",), 0
    yield "marker42", (utf16,), ("--encoding", "auto", "--content-preview"), 0
    yield "marker42", (utf16,), ("--encoding", "utf-16-be"), 1
    yield "€ Started Marker42", (cp1252,), ("--encoding", "windows-1252"), 0
    yield "marker42", (cp1252,), ("--encoding", "windows-1252", "--content-preview"), 0
    yield "a" * 2047 + "b", (repetitive,), (), 0
    for regex in (r"^Started Marker.2 and completed the job$", r"^Filling.*$",
                  r"(?<=Marker)42", r"(?i:MARKER)(\d+) and \w+ \w+ \w+$",
                  r"(\w+) \1|Marker42", r"(?=Marker42)", r"^Marker42|completed"):
        yield regex, (ascii_text,), ("--regex", "--content-preview"), 0
    yield "^Started Marker.2", (crlf,), ("--regex", "--content-preview"), 0
    yield "^Marker42", (ascii_text,), ("--regex",), 1
    yield "istanbul", (unicode,), ("--regex",), 0
    yield "[", (ascii_text,), ("--regex",), 2
    yield "^(a+)+$", (backtracking,), ("--regex",), 1
    yield "^Started Marker.2", (long_line,), ("--regex",), 1
    yield "marker42", (archive, ascii_text), ("--content-preview",), 0
    yield "marker42", (archive,), ("--max-archive-total-bytes", "65536"), 1
    yield "marker42", (corrupt,), (), 1
    yield "marker42", (crc_archive,), (), 1
    yield "marker42", (mixed_archive,), ("--content-preview",), 0
    yield "no-present-needle", (mixed_archive,), (), 1
    if seven is not None:
        yield "marker42", (seven,), ("--content-preview",), 0
        yield "no-present-needle", (seven,), (), 1
    yield "Marker42", (shared,), ("--document-text", "--content-preview"), 0
    yield "Marker42 €", (encoded,), ("--document-text", "--content-preview"), 0
    yield "Marker42", (doctype,), ("--document-text",), 1
    yield "Marker42", (malformed,), ("--document-text", "--content-preview"), 0


def invoke(engine, arguments):
    return subprocess.run([sys.executable, "-u", str(engine), *arguments],
                          capture_output=True, timeout=15)


def verify_library(engine):
    spec = importlib.util.spec_from_file_location("favenio_native_probe", engine)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    bindings = module.native_bindings
    if bindings is None:
        raise RuntimeError(f"Native bindings are missing next to {engine}")
    literal = bindings.AsciiContentLiteral.for_needle("Marker42", False)
    block = (FILLER + LATE + b"\n").decode("ascii")
    if literal.contains(block) is not True or literal.lines(block, len(block)) != (
            FILLER.count(b"\n"), len(FILLER) + LATE.index(b"Marker42")):
        raise RuntimeError(f"Native matching did not load from {engine}")
    matchers = [module.build_matcher(word, False, False) for word in ("Marker42", "Started")]
    multiple = bindings.AsciiContentLiterals.for_matchers(matchers)
    if multiple is None or multiple.lines(block, len(block)) != (
            FILLER.count(b"\n") + 1,
            [(FILLER.count(b"\n"), len(FILLER)),
             (FILLER.count(b"\n"), len(FILLER) + LATE.index(b"Marker42"))]):
        raise RuntimeError(f"Native multi-term matching did not load from {engine}")
    return module


def verify_archive_stream(module, root):
    archive = root / "single-stream.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as zipped:
        zipped.writestr("large.txt", FILLER * 4 + LATE + b"\n")
        zipped.writestr("mixed.txt", b"\xff\n" + FILLER + LATE + b"\n")
    original = module.zipfile.ZipFile.open
    opens = []

    def opened(instance, name, *args, **kwargs):
        if isinstance(name, zipfile.ZipInfo) and name.filename in ("large.txt", "mixed.txt"):
            opens.append(name.filename)
        return original(instance, name, *args, **kwargs)

    with mock.patch.object(module.zipfile.ZipFile, "open", opened), redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
        code = module.main(["--json", "--content", "marker42", str(archive)])
    if code or opens != ["large.txt", "mixed.txt"]:
        raise RuntimeError((code, opens))


def cancel(engine, root):
    # The real Quick CLI pauses between chunks. No test hook holds the child.
    with subprocess.Popen([sys.executable, "-u", str(engine), "--json", "--search-report",
                           "--quick-pause-after", "0.000001", "--content", "marker42", str(root)],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
        try:
            if not select.select([process.stdout], [], [], 10)[0]:
                raise RuntimeError("Quick search never reported a pause")
            process.stdin.close()
            process.stdin = None
            output, errors = process.communicate(timeout=10)
            if process.returncode != 143 or b'"paused"' not in output or errors:
                raise RuntimeError((process.returncode, output, errors))
        finally:
            if process.poll() is None:
                process.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engine", type=Path, help="packaged favenio.py")
    options = parser.parse_args()
    engine = options.engine.resolve()
    module = verify_library(engine)
    with tempfile.TemporaryDirectory(prefix="favenio-native-content-") as directory:
        root = Path(directory)
        reference = root / "python" / "favenio.py"
        reference.parent.mkdir()
        shutil.copyfile(engine, reference)
        data = root / "data"
        data.mkdir()
        for count, (pattern, paths, flags, code) in enumerate(fixtures(data), 1):
            mode = () if "--document-text" in flags else ("--content",)
            arguments = ("--json", *mode, *flags, "--", pattern, *map(os.fspath, paths))
            before = invoke(reference, arguments)
            after = invoke(engine, arguments)
            if ((before.returncode, before.stdout, before.stderr)
                    != (after.returncode, after.stdout, after.stderr) or after.returncode != code):
                raise RuntimeError((pattern, paths, flags, code, before, after))
        cancel(reference, data)
        cancel(engine, data)
        verify_archive_stream(module, root)
    print(f"NATIVE CONTENT OK: {count} CLI output comparisons and Quick cancellation")


if __name__ == "__main__":
    main()
