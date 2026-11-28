#!/usr/bin/env python3
"""Compare normal Favenio CLI searches on deterministic, warm-cache fixtures."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import select
import statistics
import subprocess
import sys
import time
import zipfile

MIB = 1024 ** 2
NEEDLES = ("FavenioEarly", "FavenioLate", "FavenioMissing")
LINE = (b"2026-11-28 entry: reading the configuration and opening the project files."
        b" Result: ready to continue.\n")
UNICODE_LINE = "München Θεσσαλονίκη 東京: Café et fichiers\u2028".encode()


def sized(line, size):
    return line * (size // len(line))


def write_fixture(root):
    root.mkdir()
    small = root / "small"
    small.mkdir()
    for index in range(2000):
        mark = b"FavenioEarly\n" if index == 0 else b"FavenioLate\n" if index == 1999 else b""
        (small / f"{index:04}.txt").write_bytes(mark + sized(LINE, 4096))
    large = root / "large.txt"
    with large.open("wb") as handle:
        handle.write(b"FavenioEarly\n")
        for _ in range(64):
            handle.write(sized(LINE, MIB))
        handle.write(b"FavenioLate\n")
    with (root / "crlf.txt").open("wb") as handle:
        for _ in range(32):
            handle.write(sized(LINE.replace(b"\n", b"\r\n"), MIB))
        handle.write(b"FavenioLate\r\n")
    with zipfile.ZipFile(root / "compressed.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        for index in range(32):
            data = sized(LINE, 2 * MIB)
            if index == 0:
                data = b"FavenioEarly\n" + data
            if index == 31:
                data += b"FavenioLate\n"
            entry = zipfile.ZipInfo(f"folder/{index:02}.txt", (2020, 1, 1, 0, 0, 0))
            entry.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(entry, data)
    with zipfile.ZipFile(root / "zip-large.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        entry = zipfile.ZipInfo("large.txt", (2020, 1, 1, 0, 0, 0))
        entry.compress_type = zipfile.ZIP_DEFLATED
        with archive.open(entry, "w") as member, large.open("rb") as handle:
            while chunk := handle.read(MIB):
                member.write(chunk)
    with (root / "unicode.txt").open("wb") as handle:
        for _ in range(8):
            handle.write(sized(UNICODE_LINE, MIB))
        handle.write("Le Cafe\u0301 final\n".encode())
    with (root / "binary.dat").open("wb") as handle:
        for _ in range(8):
            handle.write(sized(b"\x00\xf4\x90\x80\x80\xff error log \r\n", MIB))
        handle.write(b"\x00\xffFavenioLate\n")


def cases(root):
    for name in ("small", "large.txt", "compressed.zip", "zip-large.zip"):
        source = root / name
        for pattern in NEEDLES:
            yield f"{source.stem}/{pattern[7:].lower()}", (pattern, source), ()
    yield "large/sensitive-late", ("FavenioLate", root / "large.txt"), ("--case-sensitive",)
    yield "large/regex-late", (r"^FavenioL.te$", root / "large.txt"), ("--regex",)
    yield "large/regex-complex-late", (r"^Favenio(?:L|D)ate$", root / "large.txt"), ("--regex",)
    yield "large/preview-late", ("FavenioLate", root / "large.txt"), ("--content-preview",)
    yield "crlf/late", ("FavenioLate", root / "crlf.txt"), ("--content-preview",)
    yield "small/many-hits", ("reading the configuration", root / "small"), ()
    yield "compressed/preview-late", ("FavenioLate", root / "compressed.zip"), ("--content-preview",)
    yield "unicode/late", ("café final", root / "unicode.txt"), ()
    yield "unicode/missing", ("absent", root / "unicode.txt"), ()
    yield "binary/late", ("FavenioLate", root / "binary.dat"), ("--content-preview",)
    yield "binary/missing", ("FavenioMissing", root / "binary.dat"), ()
    yield "start/version", (), ("--version",)


def measure(command):
    started = time.perf_counter()
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
        try:
            if not select.select([process.stdout], [], [], 90)[0]:
                raise TimeoutError(command)
            first_line = process.stdout.readline()
            first = time.perf_counter() - started if first_line else None
            rest, errors = process.communicate(timeout=90)
        finally:
            if process.poll() is None:
                process.kill()
    return first, time.perf_counter() - started, (process.returncode, first_line + rest, errors)


def profile(root):
    for name in ("large.txt", "compressed.zip", "zip-large.zip"):
        values = []
        for _ in range(7):
            started = time.perf_counter()
            if name.endswith(".zip"):
                with zipfile.ZipFile(root / name) as archive:
                    for member in archive.infolist():
                        with archive.open(member) as handle:
                            while handle.read(65536):
                                pass
            else:
                with (root / name).open("rb") as handle:
                    while handle.read(65536):
                        pass
            values.append((time.perf_counter() - started) * 1000)
        print(f"# I/O {name}: {summary(values)} ms", flush=True)


def summary(values):
    if not values:
        return "-"
    return "/".join(f"{stat(values):.1f}" for stat in (min, statistics.median, max))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("scripts", nargs="+", type=Path)
    parser.add_argument("--repetitions", type=int, default=7)
    parser.add_argument("--case", action="append", default=[])
    parser.add_argument("--profile-io", action="store_true")
    arguments = parser.parse_args()
    if arguments.repetitions < 1:
        parser.error("--repetitions must be positive")
    if not arguments.fixture.exists():
        write_fixture(arguments.fixture)
    print(f"# {platform.system()} {platform.machine()} Python {platform.python_version()}", flush=True)
    for script in arguments.scripts:
        print(f"# {script.stem} {hashlib.sha256(script.read_bytes()).hexdigest()}", flush=True)
    if arguments.profile_io:
        profile(arguments.fixture)
    for case, positionals, flags in cases(arguments.fixture.resolve()):
        if arguments.case and case not in arguments.case:
            continue
        variants = [[[], []] for _ in arguments.scripts]
        reference = None
        for repetition in range(arguments.repetitions + 1):
            indices = range(len(variants))
            for index in reversed(indices) if repetition % 2 else indices:
                command = [sys.executable, "-u", str(arguments.scripts[index]), *flags]
                if positionals:
                    command.extend(("--content", "--json", *positionals))
                first, total, output = measure(command)
                expected = 1 if case.endswith("/missing") else 0
                if output[0] != expected or output[2]:
                    raise RuntimeError((case, output))
                if case != "start/version" and reference is not None and output != reference:
                    raise RuntimeError((case, reference, output))
                reference = output
                if repetition:
                    variants[index][0].extend([first * 1000] if first is not None else [])
                    variants[index][1].append(total * 1000)
        print(case, *(f"{summary(first)} {summary(total)}" for first, total in variants), sep="\t", flush=True)


if __name__ == "__main__":
    main()
