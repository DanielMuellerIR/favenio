#!/usr/bin/env python3
"""Reproduzierbarer CLI-Vergleich für Archive, Mehrwortsuche und XLSX."""

import argparse
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import zipfile

from benchmark_content import LINE, MIB, measure, sized, summary, write_fixture
from xlsx_fixture import cell, xlsx_bytes


def fixtures(root, seven_zip):
    write_fixture(root)
    records = [f"Record {index} from the worksheet" for index in range(1, 48000)]
    records.append("NativeLate")
    inline = "".join(cell(f"A{index}", value, kind="str") for index, value in enumerate(records, 1))
    shared = "".join(cell(f"A{index}", index - 1) for index in range(1, len(records) + 1))
    strings = "".join(f"<si><t>{value}</t></si>" for value in records)
    (root / "inline.xlsx").write_bytes(xlsx_bytes(first=inline, second="", strings=False))
    (root / "shared.xlsx").write_bytes(xlsx_bytes(first=shared, second="", strings=strings))
    with zipfile.ZipFile(root / "mixed.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        archive.write(root / "binary.dat", "binary.dat")
        mixed = sized(LINE, 4 * MIB) + b"\xff\r\n" + sized(LINE, MIB) + b"\xffFavenioLate\n"
        archive.writestr("mixed.txt", mixed)
    with tempfile.TemporaryDirectory(dir=root) as staging:
        for index in range(12):
            data = sized(LINE, MIB)
            if index == 0:
                data = b"FavenioEarly\n" + data
            if index == 11:
                data += b"FavenioLate\n"
            (Path(staging) / f"{index:02}.txt").write_bytes(data)
        shutil.copyfile(root / "binary.dat", Path(staging) / "binary.dat")
        for solid in ("on", "off"):
            subprocess.run([seven_zip, "a", "-t7z", "-m0=lzma2", f"-ms={solid}", "-mx=3",
                            "-mmt=1", str(root / f"seven-{solid}.7z"), "."],
                           cwd=staging, check=True, capture_output=True, timeout=60)
    subprocess.run([seven_zip, "a", "-t7z", "-m0=lzma2", "-mx=3", "-mmt=1",
                    str(root / "seven-large.7z"), "large.txt"], cwd=root,
                   check=True, capture_output=True, timeout=60)


def cases():
    for archive in ("zip-large", "compressed", "mixed", "seven-on", "seven-off", "seven-large"):
        suffix = ".7z" if archive.startswith("seven-") else ".zip"
        for where in ("Early", "Late", "Missing"):
            if archive == "mixed" and where == "Early":
                continue
            yield f"{archive}/{where.lower()}", archive + suffix, ("--content", "Favenio" + where)
    for name in ("large.txt", "zip-large.zip", "seven-on.7z"):
        second = "ready" if name == "seven-on.7z" else "FavenioEarly"
        yield f"multi/{name}", name, ("--content", "--content-preview", f"--term={second}",
                                     "--term=reading", "FavenioLate")
    for name in ("inline.xlsx", "shared.xlsx"):
        yield f"xlsx/{name}", name, ("--document-text", "--content-preview", "NativeLate")
    yield "xlsx/missing", "shared.xlsx", ("--document-text", "__NOT_PRESENT__")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--repetitions", type=int, default=7)
    parser.add_argument("--case", action="append", default=[])
    args = parser.parse_args()
    if args.repetitions < 1:
        parser.error("--repetitions muss positiv sein")
    root = args.fixture.resolve()
    if not root.exists():
        seven_zip = next((path for name in ("7zz", "7z", "7za") if (path := shutil.which(name))), None)
        if seven_zip is None:
            parser.error("Zum Erzeugen des Bestands wird 7zz, 7z oder 7za benötigt")
        fixtures(root, seven_zip)
    print(f"# {platform.system()} {platform.machine()} Python {platform.python_version()}", flush=True)
    print("# Millisekunden min/median/max, jeweils erster Treffer und Suchende", flush=True)
    for label, filename, flags in cases():
        if args.case and label not in args.case:
            continue
        timings = [([], []), ([], [])]
        reference = None
        for repetition in range(args.repetitions + 1):
            for index in (0, 1) if repetition % 2 else (1, 0):
                script = (args.baseline, args.candidate)[index].resolve()
                first, total, output = measure([sys.executable, "-u", str(script), "--json",
                                                *flags, str(root / filename)])
                expected = 1 if label.endswith("/missing") else 0
                if output[0] != expected or output[2] or (reference is not None and output != reference):
                    raise RuntimeError((label, script, reference, output))
                reference = output
                if repetition:
                    if first is not None:
                        timings[index][0].append(first * 1000)
                    timings[index][1].append(total * 1000)
        print(label, *(f"{summary(first)} {summary(total)}" for first, total in timings), sep="\t", flush=True)


if __name__ == "__main__":
    main()
