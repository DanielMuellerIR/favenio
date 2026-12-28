#!/usr/bin/env python3
"""Gleicht Schrift- und Lizenzdateien im fertigen Linux-Archiv mit ihren Quellen ab."""

import hashlib
import json
from pathlib import Path
import sys
import tarfile


REPO = Path(__file__).resolve().parents[1]
FONT_SOURCE = REPO / "windows/App/Fonts/SOURCE.json"


def verify_package(path):
    root = path.name.removesuffix(".tar.gz") + "/"
    source_bytes = FONT_SOURCE.read_bytes()
    font_files = json.loads(source_bytes)["files"]
    with tarfile.open(path, "r:gz") as archive:
        def contents(relative):
            member = archive.getmember(root + relative)
            if not member.isfile():
                raise ValueError(f"{relative} ist keine reguläre Paketdatei")
            with archive.extractfile(member) as stream:
                return stream.read()

        font_dir = root + "fonts/"
        packaged = [member.name.removeprefix(font_dir) for member in archive
                    if member.name.startswith(font_dir) and not member.isdir()]
        expected = sorted(name for name in font_files if name != "OFL.txt")
        if sorted(packaged) != expected:
            raise ValueError("Schriftdateien im Paket weichen vom Quellnachweis ab")
        for name, info in font_files.items():
            relative = "licenses/Geist-OFL.txt" if name == "OFL.txt" else f"fonts/{name}"
            data = contents(relative)
            if len(data) != info["bytes"] or hashlib.sha256(data).hexdigest() != info["sha256"]:
                raise ValueError(f"Schrift- oder Lizenzdatei weicht vom Quellnachweis ab: {relative}")
        if contents("licenses/Geist-SOURCE.json") != source_bytes:
            raise ValueError("Paket enthält einen abweichenden Geist-Quellnachweis")
        if contents("licenses/Memchr-LICENSE.txt") != (
            REPO / "native/content/Memchr-LICENSE.txt"
        ).read_bytes():
            raise ValueError("Paket enthält eine abweichende memchr-Lizenzdatei")
        library = contents("libfavenio_content.so")
        if not library.startswith(b"\x7fELF") or contents("libfavenio-shared.so") != library:
            raise ValueError("Paket enthält keinen identischen nativen Inhaltsmatcher unter beiden Namen")


if __name__ == "__main__":
    try:
        verify_package(Path(sys.argv[1]))
    except (KeyError, OSError, ValueError, tarfile.TarError) as error:
        sys.exit(f"Linux-Paketprüfung fehlgeschlagen: {error}")
