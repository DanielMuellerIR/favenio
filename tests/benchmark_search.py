"""CLI-Durchsatz und maximalen Arbeitsspeicher mit festen Testdaten messen."""

import argparse
from dataclasses import dataclass
import io
import json
from pathlib import Path
import platform
import statistics
import subprocess
import sys
import tarfile
import tempfile
import time
import zipfile

if sys.platform in ("darwin", "linux"):
    import resource


MARKER = "favenio-benchmark"
TEXT_LINE = b"x" * 63 + b"\n"
HIT_LINE = MARKER.encode("ascii").ljust(63) + b"\n"
MIB = 1024 * 1024


@dataclass
class Fixture:
    label: str
    arguments: list[str]
    expected: set[tuple[str, str, int]]
    work: int
    unit: str


def name_fixture(root):
    root.mkdir()
    expected = set()
    for group in range(12):
        directory = root / f"group-{group:02d}"
        directory.mkdir()
        for index in range(1000):
            match = index % 8 == 0
            name = MARKER if match else "other"
            path = directory / f"{index:04d}-{name}.txt"
            path.touch()
            if match:
                expected.add((str(path), "file", 0))
    return Fixture("Dateinamen", ["--only", "files", "--no-archives", MARKER, str(root)],
                   expected, 12_000, "Dateien")


def text_payload(size, match):
    return TEXT_LINE * (size // len(TEXT_LINE) - 1) + (HIT_LINE if match else TEXT_LINE)


def content_fixture(root):
    root.mkdir()
    size = MIB
    expected = set()
    for index in range(64):
        path = root / f"{index:04d}.txt"
        match = index % 2 == 0
        path.write_bytes(text_payload(size, match))
        if match:
            expected.add((str(path), "file", size // len(TEXT_LINE)))
    return Fixture("Dateiinhalte", ["--content", "--no-archives", MARKER, str(root)],
                   expected, 64 * size, "MiB")


def archive_fixture(path, zipped):
    size = 8 * 1024
    expected = set()
    archive = (zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) if zipped
               else tarfile.open(path, "w:gz"))
    with archive:
        for index in range(2048):
            member = f"data/{index:05d}.txt"
            match = index % 8 == 0
            data = text_payload(size, match)
            if zipped:
                archive.writestr(member, data)
            else:
                info = tarfile.TarInfo(member)
                info.size = len(data)
                archive.addfile(info, io.BytesIO(data))
            if match:
                expected.add((f"{path}!/{member}", "member", size // len(TEXT_LINE)))
    return Fixture("ZIP-Inhalte" if zipped else "TAR.GZ-Inhalte",
                   ["--content", MARKER, str(path)], expected, 2048 * size, "MiB")


def measure_once(engine, arguments):
    # Ein frischer Messprozess startet genau einen eigenen Suchprozess.
    # RUSAGE_CHILDREN liefert deshalb dessen Maximum, ohne den Testspeicher.
    start = time.perf_counter()
    result = subprocess.run([sys.executable, "-B", engine, "--json", *arguments],
                            capture_output=True, timeout=60, check=False)
    seconds = time.perf_counter() - start
    peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    if sys.platform != "darwin":
        peak *= 1024  # Linux meldet KiB, macOS Byte.
    if result.returncode != 0 or result.stderr:
        detail = result.stderr.decode("utf-8", "replace").strip()
        raise RuntimeError(f"Suchlauf meldet Exit {result.returncode} und stderr {detail[:512]!r}.")
    rows = (json.loads(line) for line in result.stdout.splitlines())
    hits = [(row["path"], row["type"], row.get("line", 0)) for row in rows]
    print(json.dumps(dict(seconds=seconds, peakBytes=peak, hits=hits)))


def measure(engine, fixture, repetitions):
    runs = []
    for _ in range(repetitions):
        invocation = [sys.executable, "-B", __file__, "--measure-run", str(engine), *fixture.arguments]
        worker = subprocess.run(invocation, capture_output=True, text=True, timeout=70, check=False)
        if worker.returncode != 0:
            detail = worker.stderr.rstrip().splitlines()
            raise RuntimeError(f"{fixture.label}: {detail[-1] if detail else worker.returncode}")
        result = json.loads(worker.stdout)
        hits = result.pop("hits")
        if len(hits) != len(fixture.expected) or {tuple(hit) for hit in hits} != fixture.expected:
            raise RuntimeError(f"{fixture.label}: Trefferpfade, Typen oder Zeilen weichen vom Testbestand ab.")
        runs.append(result)
    seconds = statistics.median(run["seconds"] for run in runs)
    work = fixture.work / MIB if fixture.unit == "MiB" else fixture.work
    return dict(case=fixture.label, hits=len(fixture.expected), work=work, unit=fixture.unit,
                medianSeconds=seconds, throughput=work / seconds,
                peakBytes=max(run["peakBytes"] for run in runs), runs=runs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", type=Path, default=Path(__file__).resolve().parents[1] / "favenio.py",
                        help="Pfad zur CLI-Datei für diese Messung")
    parser.add_argument("--scratch", type=Path, help="Übergeordneter Ordner für die temporären Testdaten")
    parser.add_argument("--repetitions", type=int, default=3, help="Messläufe pro Fall (Standard 3)")
    parser.add_argument("--json", action="store_true", help="Messwerte als JSON statt als Tabelle ausgeben")
    args = parser.parse_args()
    if args.repetitions < 1:
        parser.error("--repetitions muss positiv sein")
    if not args.engine.is_file():
        parser.error("--engine muss auf eine Favenio-CLI-Datei zeigen")
    if sys.platform not in ("darwin", "linux"):
        parser.error("Die RSS-Messung benötigt macOS oder Linux")
    try:
        with tempfile.TemporaryDirectory(prefix="favenio-benchmark-", dir=args.scratch) as temporary:
            root = Path(temporary).resolve()
            fixtures = [name_fixture(root / "names"), content_fixture(root / "content"),
                        archive_fixture(root / "content.zip", zipped=True),
                        archive_fixture(root / "content.tar.gz", zipped=False)]
            results = [measure(args.engine.resolve(), fixture, args.repetitions) for fixture in fixtures]
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
        parser.exit(2, f"{parser.prog}: {error}\n")
    environment = f"{platform.system()} {platform.machine()}, Python {platform.python_version()}"
    if args.json:
        print(json.dumps(dict(environment=environment, repetitions=args.repetitions, cases=results),
                         ensure_ascii=False))
        return
    print(f"{environment} · {args.repetitions} Läufe je Fall")
    print(f"{'Suchlauf':<16} {'Treffer':>7} {'Median (s)':>11} {'Durchsatz':>19} {'Peak (MiB)':>11}")
    for result in results:
        throughput = f"{result['throughput']:.1f} {result['unit']}/s"
        print(f"{result['case']:<16} {result['hits']:>7} {result['medianSeconds']:>11.3f} "
              f"{throughput:>19} {result['peakBytes'] / MIB:>11.1f}")


if __name__ == "__main__":
    if len(sys.argv) > 3 and sys.argv[1] == "--measure-run":
        measure_once(sys.argv[2], sys.argv[3:])
    else:
        main()
