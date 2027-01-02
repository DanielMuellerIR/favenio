#!/usr/bin/env python3
"""Favenio — „facile invenio", ich finde mit Leichtigkeit.

Dateisuche im Stil von EasyFind (Suche ohne Index, direkt im Dateisystem),
mit einer zusätzlichen Fähigkeit: Favenio schaut auch IN Archive hinein
(Zip- und Tar-Familien, einzeln komprimierte .gz/.bz2/.xz-Dateien, auf
Wunsch auch Archive in Archiven). Mit den externen Werkzeugen bsdtar
(macOS-Bordmittel) und zstd kommen 7z, ISO und Zstandard dazu.

Grundprinzipien:
- Standardmäßig wird nach DATEINAMEN gesucht (Ordner zählen mit).
- Mit --content wird stattdessen im DATEIINHALT gesucht, mit --metadata in
  den Metadaten-Textfeldern (Stichwörter, Titel, Beschreibung …; braucht
  das optionale exiftool).
- --min-width/--max-width/--min-height/--max-height filtern Bilder nach
  Pixelmaßen; sie gelten immer zusätzlich (UND) zum Suchmuster.
- --min-size/--max-size filtern Dateigrößen, --modified-from/--modified-to
  und --created-from/--created-to Zeitpunkte; alle Grenzen sind inklusive.
- Ohne Platzhalter (* ? [) gilt „Name enthält den Suchtext";
  mit Platzhaltern gilt Glob-Matching auf den ganzen Namen. --exact verlangt
  in jedem Fall den ganzen Namen.
- Groß-/Kleinschreibung ist standardmäßig egal (--case-sensitive schaltet um).
- Treffer in Archiven werden als  archiv.zip!/pfad/im/archiv  ausgegeben.

Für Skripte und Automatisierung: --json liefert einen Treffer pro Zeile als
JSON-Objekt (JSONL); Exit-Code 0 = Treffer, 1 = kein Treffer, 2 = Fehler.
Nur Python-Standardbibliothek, keine Abhängigkeiten.
"""

import argparse
import base64
import bz2
import codecs
import collections
import contextlib
import contextvars
import ctypes
from dataclasses import dataclass
import datetime
import errno
import fnmatch
from functools import lru_cache
import gzip
import hashlib
import html.entities
import html.parser
import importlib.util
import io
from itertools import chain
import json
import lzma
import math
import ntpath
import os
import posixpath
import queue
import re
import select
import shutil
import signal
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import traceback
from typing import Any, Callable, Optional, Sequence
import unicodedata
import uuid
import urllib.parse
import xml.parsers.expat
import zipfile
import zlib
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

__version__ = "0.77.5"
# Datum dieser Version (ISO 8601). Zweite Single-Source neben __version__;
# das Build-Skript gießt beides in eine Swift-Konstante für die Fenstertitel.
__date__ = "2026-12-31"

WINDOWS = os.name == "nt"
# Externe Konsolenprogramme dürfen in einer grafischen Suche keine Fenster öffnen.
HELPER_PROCESS_OPTIONS = {"creationflags": subprocess.CREATE_NO_WINDOW} if WINDOWS else {}


def _locale_is_german(favenio_lang=None, language=None, lc_all=None, lc_messages=None, lang=None):
    explicit = (favenio_lang or "").strip()
    if explicit:
        code = re.split(r"[_.\-@]", explicit, maxsplit=1)[0].lower()
        if code == "de":
            return True
        if code == "en":
            return False
    for key, raw in (("LANGUAGE", language), ("LC_ALL", lc_all), ("LC_MESSAGES", lc_messages), ("LANG", lang)):
        value = (raw or "").strip()
        if not value:
            continue
        first = value.split(":", 1)[0].strip() if key == "LANGUAGE" else value
        if not first:
            continue
        code = re.split(r"[_.\-@]", first, maxsplit=1)[0].lower()
        if code in ("c", "posix"):
            return False
        return code == "de"
    return False


def _is_german():
    return _locale_is_german(
        os.environ.get("FAVENIO_LANG"),
        os.environ.get("LANGUAGE"),
        os.environ.get("LC_ALL"),
        os.environ.get("LC_MESSAGES"),
        os.environ.get("LANG"),
    )


def _tr(de, en):
    return de if _is_german() else en


def _error_prefix():
    return "favenio: fehler: " if _is_german() else "favenio: error: "


def _warning_prefix():
    return "favenio: warnung: " if _is_german() else "favenio: warning: "

def load_native_bindings():
    """Lädt nur die mitgelieferte Erweiterung neben diesem CLI-Einstieg."""
    directory = os.path.dirname(os.path.realpath(__file__))
    path = os.path.join(directory, "favenio_native.py")
    try:
        with open(path, "rb") as source:
            code = compile(source.read(), path, "exec")
    except FileNotFoundError:
        return None
    spec = importlib.util.spec_from_file_location("favenio_native", path)
    module = importlib.util.module_from_spec(spec)
    # Der Aufruf darf in signierten App-Ressourcen keinen Bytecode ablegen.
    exec(code, vars(module))
    return module


native_bindings = load_native_bindings()


# Dateiendungen, die wir als Zip-Container behandeln.
# (Viele Formate sind „Zip in Verkleidung": Java-Archive, Python-Wheels,
#  E-Books und die Office-Formate von Microsoft/LibreOffice.)
ZIP_EXTENSIONS = (
    ".zip", ".jar", ".whl", ".epub",
    ".docx", ".xlsx", ".pptx", ".odt", ".ods", ".odp",
    # Die iWork-Formate sind auf einem Mac die häufigsten Zip-Dokumente
    # überhaupt. Ohne sie fand `--content Rechnungsnummer` den Text in
    # einer .docx, in einer .pages daneben aber nicht — und meldete das
    # als erfolgreiche Suche.
    ".pages", ".numbers", ".key",
)

# Dateiendungen der Tar-Familie (unkomprimiert und komprimiert).
TAR_EXTENSIONS = (
    ".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz",
)

# Einzeln komprimierte Dateien: EINE Datei im Kompressionsmantel, kein
# Container wie Zip oder Tar. Die Endung bestimmt das Entpackwerkzeug aus
# der Standardbibliothek. Wichtig: classify_archive() prüft die Tar-Familie
# ZUERST, sonst würde ".tar.gz" hier als einzelnes ".gz" hängenbleiben.
SINGLE_COMPRESSION_OPENERS = {
    ".gz": gzip.open,
    ".bz2": bz2.open,
    ".xz": lzma.open,
}

# --- Optionale Formate über externe Werkzeuge -------------------------------
# Diese Formate kann die Standardbibliothek nicht lesen. Sie funktionieren
# nur, wenn die Werkzeuge auf dem System vorhanden sind — sonst verhalten
# sich die Dateien wie vor dieser Integration (normale Dateien, bei
# --content wird der rohe Inhalt durchsucht). macOS bringt bsdtar mit;
# Zstandard braucht zusätzlich ein zstd-Programm (z. B. aus Homebrew).

# Liest bsdtar von Haus aus (auf diesem Weg real geprüft: 7-Zip und ISO-9660).
BSDTAR_NATIVE_EXTENSIONS = (".7z", ".iso")
# Tar mit Zstandard-Kompression: bsdtar ruft dafür intern "zstd" auf.
BSDTAR_ZSTD_TAR_EXTENSIONS = (".tar.zst", ".tzst")
# Einzeln Zstandard-komprimierte Datei: direkt über das zstd-Programm,
# denn bsdtar erkennt einen rohen zst-Strom nicht als Archiv.
ZSTD_SINGLE_EXTENSION = ".zst"

# Alle Endungen, die für EINE Datei im Kompressionsmantel stehen. Ihr
# Eintragsname entsteht allein aus dem Dateinamen, ohne die Datei zu
# öffnen; deshalb entscheidet bei ihnen die Signatur schon VOR dem
# Abstieg, ob überhaupt ein Archiv vorliegt (search_archive).
SINGLE_COMPRESSION_KINDS = tuple(SINGLE_COMPRESSION_OPENERS) \
    + (ZSTD_SINGLE_EXTENSION,)

# Orte, an denen zstd liegen kann, wenn es nicht im PATH steht (die Apps
# starten mit dem knappen launchd-PATH ohne Homebrew).
ZSTD_FALLBACK_CANDIDATES = (
    "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/opt/local/bin/zstd",
)

# Cache der einmaligen Werkzeugsuche: (bsdtar_pfad, zstd_pfad, env).
# None = noch nicht ermittelt. Tests dürfen den Cache gezielt setzen,
# um „Werkzeug fehlt" zu simulieren.
_EXTERNAL_TOOLS = None


def find_external_program(name):
    """Windows-Argumente an native Programme übergeben, nie an Batchdateien."""
    if not WINDOWS:
        return shutil.which(name)
    for directory in os.get_exec_path():
        directory = directory.strip('"')
        if absolute_filesystem_path(directory):
            candidate = os.path.join(directory, name + ".exe")
            if os.path.isfile(candidate):
                return candidate
    return None


def external_archive_tools():
    """Ermittelt einmalig, welche externen Entpackwerkzeuge nutzbar sind.

    Liefert (bsdtar_pfad, zstd_pfad, env): env ist die Umgebung für
    bsdtar-Unterprozesse, mit dem zstd-Fundort vorn im PATH — bsdtar
    findet sein zstd-Filterprogramm ausschließlich über den PATH."""
    global _EXTERNAL_TOOLS
    if _EXTERNAL_TOOLS is None:
        bsdtar = find_external_program("bsdtar")
        if WINDOWS and bsdtar is None:
            # Das mit Windows gelieferte tar.exe verwendet libarchive.
            system_root = os.environ.get("SystemRoot")
            if system_root:
                bundled = os.path.join(system_root, "System32", "tar.exe")
                if os.path.isfile(bundled):
                    bsdtar = bundled
        zstd = find_external_program("zstd")
        if zstd is None and not WINDOWS:
            for candidate in ZSTD_FALLBACK_CANDIDATES:
                if os.access(candidate, os.X_OK):
                    zstd = candidate
                    break
        env = None
        if zstd is not None:
            env = dict(os.environ)
            env["PATH"] = (os.path.dirname(zstd) + os.pathsep
                           + env.get("PATH", ""))
        _EXTERNAL_TOOLS = (bsdtar, zstd, env)
    return _EXTERNAL_TOOLS


def bsdtar_escape(member):
    """Entschärft Glob-Zeichen in einem Eintragsnamen.

    bsdtar interpretiert das Eintrags-Argument als Muster; ein
    unescaptes „a*.txt" würde auch „abc.txt" treffen und beide
    Inhalte aneinanderhängen. Ein Backslash macht das Zeichen wörtlich
    (verifiziert am 2026-07-29 mit bsdtar 3.5.3)."""
    escaped = re.sub(r"([\\*?\[\]])", r"\\\1", member)
    # libarchive deutet ein Caret nur am Musteranfang als Negation. Ohne
    # Maskierung findet `^bericht.txt` deshalb gerade NICHT diesen Eintrag.
    if escaped.startswith("^"):
        escaped = "\\" + escaped
    return escaped


# Kurzformen, die bsdtar beim AUFLISTEN für Steuerzeichen ausgibt (libarchive
# „safe_fprintf"): Aus einem Tabulator im Eintragsnamen wird die Zeichenfolge
# \t, aus einem Backslash \\. Alles andere nicht Druckbare kommt als \NNN —
# dreistellig oktal, eine Folge je Byte.
BSDTAR_LISTING_ESCAPES = {
    ord("a"): 0x07, ord("b"): 0x08, ord("f"): 0x0C, ord("n"): 0x0A,
    ord("r"): 0x0D, ord("t"): 0x09, ord("v"): 0x0B, ord("\\"): 0x5C,
}


def bsdtar_unescape(raw_line):
    """Macht die Maskierung einer `bsdtar -tf`-Zeile rückgängig
    (Bytes rein, Bytes raus).

    bsdtar gibt Eintragsnamen NICHT wörtlich aus, sondern maskiert
    Steuerzeichen und den Backslash selbst — auch wenn die Ausgabe in eine
    Pipe geht. Ohne diese Rückabbildung liefe ein Eintrag mit Tabulator im
    Namen unter dem maskierten Namen: Der Treffer zeigte einen falschen Pfad,
    und Inhaltssuche wie Extraktion fänden ihn nicht mehr (verifiziert am
    2026-08-03 mit bsdtar 3.5.3).

    Die Rückabbildung ist eindeutig, weil ein echter Backslash im Namen selbst
    schon maskiert ankommt. Oktale Folgen stehen für einzelne Bytes; deshalb
    arbeitet die Funktion auf Bytes und die UTF-8-Dekodierung passiert erst
    danach."""
    out = bytearray()
    index = 0
    length = len(raw_line)
    while index < length:
        byte = raw_line[index]
        if byte != 0x5C or index + 1 >= length:   # 0x5C = Backslash
            out.append(byte)
            index += 1
            continue
        marker = raw_line[index + 1]
        if marker in BSDTAR_LISTING_ESCAPES:
            out.append(BSDTAR_LISTING_ESCAPES[marker])
            index += 2
            continue
        digits = raw_line[index + 1:index + 4]
        if len(digits) == 3 and all(0x30 <= digit <= 0x37 for digit in digits):
            out.append(int(digits, 8) & 0xFF)
            index += 4
            continue
        # Unbekannte Folge: den Backslash wörtlich nehmen und weitergehen.
        out.append(byte)
        index += 1
    return bytes(out)


class ToolStream:
    """Liest die stdout eines Entpack-Unterprozesses wie eine Datei.

    close() räumt den Prozess in jedem Fall auf. Ein Fehlerstatus des
    Werkzeugs wird nur gemeldet, wenn der Strom bis zum Ende gelesen
    wurde — wer nach einem frühen Treffer abbricht, schließt die Pipe,
    das Werkzeug endet mit SIGPIPE, und das ist KEIN Fehler."""

    def __init__(self, proc, label, cleanup_path=None):
        self.proc = proc
        self.label = label
        self.cleanup_path = cleanup_path
        self.saw_eof = False

    def read(self, size=-1):
        chunk = self.proc.stdout.read(size)
        if not chunk:
            self.saw_eof = True
        return chunk

    def close(self):
        try:
            try:
                self.proc.stdout.close()
            except OSError:
                pass
            if WINDOWS and not self.saw_eof and self.proc.poll() is None:
                self.proc.kill()
            returncode = self.proc.wait()
        finally:
            if self.cleanup_path is not None:
                try:
                    os.unlink(self.cleanup_path)
                except OSError:
                    pass
                self.cleanup_path = None
        if self.saw_eof and returncode != 0:
            raise ArchiveReadError(
                _tr("%s: Entpackwerkzeug endete mit Status %d",
                    "%s: extraction tool exited with status %d")
                % (self.label, returncode))

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        if exc_type is not None:
            # Es fliegt bereits eine Ausnahme — keine zweite aus close().
            try:
                self.close()
            except ArchiveReadError:
                pass
        else:
            self.close()
        return False


def zstd_open(source, mode="rb"):
    """Öffnet eine .zst-Datei als entpackten Datenstrom über das externe
    zstd-Programm (die Standardbibliothek kann Zstandard nicht lesen).

    source ist ein Pfad oder ein BytesIO mit den komprimierten Bytes
    (Archiv im Archiv). Speicherdaten gehen über eine Temp-Datei statt
    über stdin: gleichzeitiges Schreiben und Lesen zweier Pipes kann
    sich gegenseitig blockieren. mode wird nur für die Signatur-
    Gleichheit mit gzip.open/bz2.open/lzma.open akzeptiert."""
    _, zstd, _ = external_archive_tools()
    if zstd is None:
        raise ArchiveReadError(_tr("zstd-Programm nicht gefunden",
                                   "zstd executable not found"))
    cleanup_path = None
    try:
        if hasattr(source, "getvalue") or _windows_local_only.get():
            handle = tempfile.NamedTemporaryFile(suffix=".zst", delete=False)
            cleanup_path = handle.name
            with handle:
                if hasattr(source, "getvalue"):
                    handle.write(source.getvalue())
                    label = _tr("zst-Daten im Speicher", "in-memory zst data")
                else:
                    label = os.fspath(source)
                    copy_local_helper_source(label, handle)
            path = cleanup_path
        else:
            label = os.fspath(source)
            path = label
        proc = subprocess.Popen([zstd, "-dcq", "--", path],
                                stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, **HELPER_PROCESS_OPTIONS)
    except BaseException:
        # Erst nach dem Prozessstart kann ToolStream die Datei übernehmen.
        if cleanup_path is not None:
            try:
                os.unlink(cleanup_path)
            except OSError:
                pass
        raise
    return ToolStream(proc, label, cleanup_path=cleanup_path)


def single_opener(extension):
    """Liefert die Öffnen-Funktion für eine Einzelkompressions-Endung."""
    if extension == ZSTD_SINGLE_EXTENSION:
        return zstd_open
    return SINGLE_COMPRESSION_OPENERS[extension]


def archive_source(path, fileobj=None):
    return open_regular_file(path) if fileobj is None else contextlib.nullcontext(fileobj)


@contextlib.contextmanager
def open_single_archive(extension, path, fileobj=None):
    opener = single_opener(extension)
    if extension == ZSTD_SINGLE_EXTENSION:
        with opener(path if fileobj is None else fileobj, "rb") as stream:
            yield stream
    else:
        with archive_source(path, fileobj) as source, opener(source, "rb") as stream:
            yield stream


def open_zip_archive(source):
    archive = zipfile.ZipFile(source)
    if WINDOWS:
        # ZipInfo ersetzt Backslashes unter Windows durch /, auch beim Lesen.
        # Der Katalogname ist POSIX-relativ; ein Backslash bleibt ein Zeichen
        # und kann neben einem Eintrag mit Schrägstrich vorkommen.
        archive.NameToInfo.clear()
        for info in archive.infolist():
            info.filename = info.orig_filename.partition("\0")[0]
            archive.NameToInfo[info.filename] = info
    return archive


def archive_leaf_name(path, members):
    return (posixpath.basename(members[-1].rstrip("/")) if members else
            os.path.basename(path))


def zip_member_mtime(info):
    """Änderungszeit eines Zip-Eintrags als Unix-Zeit — oder None.

    Zip speichert die Zeit als sechs Felder in ORTSZEIT ohne Zeitzone
    (`ZipInfo.date_time`); `time.mktime()` deutet sie wie der Finder in der
    Zeitzone dieses Rechners. Ein Eintrag mit unsinnigem Datum (Jahr 1980
    ist der Nullwert, alles darunter ungültig) oder einem Wert außerhalb
    des Bereichs von mktime liefert None statt eines Abbruchs."""
    date_time = getattr(info, "date_time", None)
    if not date_time or len(date_time) != 6 or date_time[0] < 1980:
        return None
    try:
        # mktime normalisiert etwa den 31. Februar still zum März. Zuerst
        # Kalenderfelder prüfen, danach weiterhin die lokale Zone verwenden.
        datetime.datetime(*date_time)
        return time.mktime(tuple(date_time) + (0, 0, -1))
    except (OverflowError, ValueError):
        return None


def single_member_name(container_name, extension):
    """Der Eintragsname einer einzeln komprimierten Datei: der Dateiname ohne
    die Kompressionsendung („notiz.txt.gz" enthält „notiz.txt").

    Suche und Extraktion müssen dieselbe Regel anwenden: `walk_single()` gibt
    diesen Namen als Archiv-Eintrag aus, `extract_result()` akzeptiert genau
    ihn wieder und lehnt jeden anderen mit KeyError ab. Zwei getrennte Kopien
    der Regel könnten auseinanderdriften — dann wäre ein .gz-Treffer nicht
    mehr auszupacken. Sonderfall: Heißt die Datei nur „.gz", bleibt der Name
    er selbst, statt leer zu werden."""
    return container_name[:-len(extension)] or container_name

# Häppchengrösse für die Inhaltssuche. Dateien werden nicht am Stück
# eingelesen, sondern in Portionen dieser Grösse — das hält den Speicher
# klein und erlaubt den Abbruch beim ersten Treffer.
CHUNK_SIZE = 64 * 1024
DEFAULT_MAX_ARCHIVE_MEMBER_BYTES = 256 * 1024 * 1024
DEFAULT_MAX_ARCHIVE_TOTAL_BYTES = 1024 * 1024 * 1024
DEFAULT_MAX_ARCHIVE_RATIO = 1000.0

# Alle Zeichen, an denen str.splitlines() eine Zeile umbricht (nicht nur \n:
# auch \r, Seitenvorschub und die Unicode-Trenner). Wir brauchen die Liste,
# um zu erkennen, ob ein Häppchen mit einer vollständigen Zeile endet.
LINE_BREAKS = "\n\r\v\f\x1c\x1d\x1e\x85\u2028\u2029"

# Ab wann eine Zeile ohne Umbruch abschnittsweise geprüft wird, und wie viel
# Text dabei aus dem vorigen Abschnitt stehen bleibt.
#
# Minifiziertes JSON, ein Base64-Block oder eine mysqldump-Zeile haben über
# hunderte Megabyte keinen einzigen Umbruch. Ohne Grenze puffert
# match_content() eine solche Datei vollständig: gemessen am 2026-09-03 mit
# dem System-Python auf 144 MB Text 488 MB Spitzenspeicher, gegenüber 18 MB
# bei derselben Datenmenge MIT Umbrüchen. Eine 4-GB-Datei dieser Bauart
# hätte den Prozess vom System abschießen lassen. Mit Grenze sind es 58 MB,
# bei unveränderten Ergebnissen und leicht besserer Laufzeit.
#
# Die Überlappung ist der Preis dafür, dass ein Treffer an der Schnittstelle
# nicht verlorengeht: Der Schwanz des vorigen Abschnitts bleibt stehen.
# Gefunden wird damit jeder Treffer, der nicht länger als die Überlappung
# ist — 64 Ki Zeichen, also weit jenseits jedes realistischen Suchbegriffs.
MAX_LINE_CHARS = 8 * 1024 * 1024
LINE_OVERLAP_CHARS = 64 * 1024


# Die beiden Kleinformen des griechischen Sigma. Welche davon str.lower() aus
# einem großen „Σ" macht, hängt davon ab, ob das Zeichen am Wortende steht —
# der einzige Fall, in dem Kleinschreibung vom Zusammenhang abhängt. Warum das
# für den Vortest wichtig ist, steht in ContentProbe.
GREEK_SMALL_SIGMA = "σ"   # σ
GREEK_FINAL_SIGMA = "ς"   # ς
GREEK_SIGMAS = GREEK_SMALL_SIGMA + GREEK_FINAL_SIGMA


class ArchiveReadError(Exception):
    """Kontrollierter Lesefehler EINES Eintrags oder EINER Datei.

    Der Name kommt aus der Archivsuche, gilt aber allgemein: Alles, was
    hiermit endet, wird als Warnung gemeldet und übersprungen — der
    restliche Suchlauf läuft weiter."""

    def __init__(self, message, reason="readError"):
        super().__init__(message)
        self.reason = reason


class ArchiveLimitError(ArchiveReadError):
    """Ein Archivmitglied überschreitet eine konfigurierte Sicherheitsgrenze."""

    def __init__(self, message, reason="archiveBudget"):
        super().__init__(message, reason)


class DirectoryMemberError(ArchiveReadError):
    """`--extract` zielt auf einen Ordner-Eintrag eines Archivs.

    Die Suche gibt Ordner im Archiv als Treffer aus (`isDirectory: true`);
    materialisiert wird aber nur eine Datei. Die Apps prüfen das vorher
    selbst, die CLI nennt den Grund statt eines nackten `KeyError`."""

    def __init__(self, member):
        super().__init__(_tr("Ordner-Eintrag, wird nicht materialisiert: %s",
                             "directory entry cannot be materialized: %s")
                         % member)


class OutputClosed(Exception):
    """Der Leser von stdout oder stderr ist weg (`favenio … | head -1`,
    `favenio … 2>&1 | head -1`).

    Absichtlich KEIN OSError: `BrokenPipeError` ist einer, und
    `search_archive()` fängt OSError als Lesefehler eines Archivs ab. Ein
    geschlossener Leser innerhalb eines Archivs wurde deshalb als Warnung
    je Archiv gemeldet, und die Suche lief bis zum Ende weiter, ohne dass
    jemand zuhörte (belegt 2026-09-17). Diese Ausnahme läuft an allen
    Lesefehler-Fängen vorbei bis zu `main()`."""


def write_output(text, flush=False, file=None):
    """Schreibt eine Zeile nach stdout (mit `file=sys.stderr` nach stderr);
    ein geschlossener Leser wird zu OutputClosed (siehe dort).

    Auch stderr braucht das: Bei `2>&1 | head -1` trifft die nächste
    Warnung den geschlossenen Leser, und ein nackter BrokenPipeError aus
    `warn()` innerhalb eines Archivs wäre wieder ein OSError, den ein
    Lesefehler-Fang als Warnung behandeln will."""
    try:
        if WINDOWS and not text.isascii():
            # Win32-Dateinamen können einzelne UTF-16-Surrogate enthalten.
            # Die Textausgabe maskiert die von surrogateescape nicht
            # abbildbaren Zeichen; der strukturierte Treffer behält die Bytes.
            text = re.sub(r"[\ud800-\udc7f\udd00-\udfff]",
                          lambda match: "\\u%04x" % ord(match[0]), text)
        print(text, file=file, flush=flush)
    except BrokenPipeError:
        raise OutputClosed() from None


def discard_closed_output():
    """Biegt stdout UND stderr auf /dev/null um, nachdem ein Leser weg ist.

    Python leert beim Interpreter-Ende beide Puffer. Steckt in einem noch
    Text für die geschlossene Pipe, scheitert das erneut — mit „Exception
    ignored" und Status 120 statt 0/1. Bis 2026-09-17 wurde nur stdout
    umgebogen; `favenio … 2>&1 | head -1` mit Warnungen endete deshalb
    weiter mit 120. Ein Strom ohne Dateideskriptor (StringIO in den Tests)
    bleibt, wie er ist."""
    try:
        devnull = os.open(os.devnull, os.O_WRONLY)
    except OSError:
        return
    try:
        for stream in (sys.stdout, sys.stderr):
            try:
                os.dup2(devnull, stream.fileno())
            except (OSError, ValueError):
                pass
    finally:
        os.close(devnull)


def write_result(lines):
    """Gibt das Ergebnis eines Aufrufs ohne Suchlauf aus (`--extract`,
    `--list-metadata-fields`). Ein geschlossener Leser ist dort kein
    Fehler — die Arbeit ist schon getan —, darf aber auch nicht erst beim
    Interpreter-Ende mit Status 120 auffallen: Deshalb wird hier geleert."""
    try:
        for line in lines:
            write_output(line)
        sys.stdout.flush()
    except (OutputClosed, BrokenPipeError):
        discard_closed_output()


def json_safe_text(text):
    """Ersetzt alleinstehende Surrogatzeichen für gültiges UTF-8-JSON.

    Dateinamenbytes bleiben getrennt als Base64-Identität erhalten; diese
    Darstellung ist nur für Anzeige und die bisherigen Textfelder."""
    return re.sub(r"[\ud800-\udfff]", "\ufffd", text)


def archive_member_bytes(member):
    """Kodiert einen internen Archivnamen verlustfrei für JSON und Swift."""
    raw = member.encode("utf-8", "surrogateescape")
    return base64.b64encode(raw).decode("ascii")


def decode_archive_member(encoded):
    """Stellt einen Archivnamen aus seiner Base64-Identität wieder her."""
    raw = base64.b64decode(encoded.encode("ascii"), validate=True)
    return raw.decode("utf-8", "surrogateescape")


def use_locale_independent_streams():
    """stdout und stderr so einstellen, wie Python sie ohne jede Locale
    hätte (UTF-8-Modus, so starten die Apps über launchd).

    Ein Dateisystemname mit nicht als UTF-8 lesbaren Bytes kann als
    Surrogatzeichen ankommen. Unter einer strikten UTF-8-Locale warf
    `print()` daran `UnicodeEncodeError`, und der GESAMTE Lauf endete mit
    Exit 2. `surrogateescape` auf stdout hält die Textausgabe robust.
    Tar-Eintragsnamen bleiben intern per `surrogateescape` verlustfrei;
    `emit()` trennt für JSONL die UTF-8-sichere Anzeige von der Base64-
    Identität. So bleibt der Strom gültig und die Extraktion eindeutig.
    stderr behält Pythons eigene Voreinstellung `backslashreplace` — dort
    genügt eine lesbare Diagnose —, bekommt aber wie stdout
    UTF-8 statt der Kodierung einer Nicht-UTF-8-Locale.

    Ein Strom ohne `reconfigure()` (StringIO in den Tests) oder ein schon
    geschlossener bleibt, wie er ist."""
    for stream, errors in ((sys.stdout, "surrogateescape"),
                           (sys.stderr, "backslashreplace")):
        try:
            stream.reconfigure(encoding="utf-8", errors=errors,
                               **({"newline": "\n"} if WINDOWS else {}))
        except (AttributeError, ValueError):
            pass


class ArchiveBudget:
    """Begrenzt entpackte Einzel- und Gesamtbytes eines Suchlaufs."""

    def __init__(self, maximum_member, maximum_total, maximum_ratio):
        self.maximum_member = maximum_member
        self.maximum_total = maximum_total
        self.maximum_ratio = maximum_ratio
        self.consumed = 0

    def validate(self, label, declared_size=None, compressed_size=None):
        if declared_size is not None and declared_size > self.maximum_member:
            raise ArchiveLimitError(
                _tr("%s: entpackte Größe %d überschreitet Einzelgrenze %d",
                    "%s: uncompressed size %d exceeds per-member limit %d")
                % (label, declared_size, self.maximum_member), "archiveMemberBytes")
        if declared_size and compressed_size is not None:
            ratio = declared_size / max(1, compressed_size)
            if ratio > self.maximum_ratio:
                raise ArchiveLimitError(
                    _tr("%s: Kompressionsverhältnis %.1f überschreitet Grenze %.1f",
                        "%s: compression ratio %.1f exceeds limit %.1f")
                    % (label, ratio, self.maximum_ratio), "archiveRatio")

    def iter_chunks(self, handle, label, declared_size=None,
                    compressed_size=None, free_bytes=0):
        """Liefert die entpackten Bytes eines Archiv-Eintrags in Häppchen und
        bricht ab, sobald eine Grenze überschritten wäre.

        free_bytes sind die ersten n Bytes DIESES Eintrags, die schon einmal
        gegen das Gesamtbudget des Suchlaufs gezählt wurden. Das brauchen wir
        für den zweiten Durchlauf über ein Mitglied, dessen Anfang der Vortest
        (ContentProbe) bereits gelesen hat: derselbe Eintrag soll das Budget
        nicht doppelt belasten. Alles, was DARÜBER hinaus gelesen wird, zählt
        wieder voll — sonst käme ein Mitglied, dessen Vortest früh fertig war,
        am Gesamtbudget vorbei (der genaue Lauf liest bei --exact und einer
        sehr langen Zeile weiter als der Vortest). Die Einzelgrenze pro
        Eintrag gilt in beiden Durchläufen."""
        self.validate(label, declared_size, compressed_size)
        member_bytes = 0
        while True:
            chunk = handle.read(CHUNK_SIZE)
            if not chunk:
                return
            start = member_bytes
            member_bytes += len(chunk)
            # Nur der Teil des Häppchens hinter dem schon gezählten Anfang
            # belastet das Gesamtbudget; ohne free_bytes ist das das ganze
            # Häppchen.
            self.consumed += max(0, member_bytes - max(free_bytes, start))
            if member_bytes > self.maximum_member:
                raise ArchiveLimitError(
                    _tr("%s: Einzelgrenze %d überschritten",
                        "%s: per-member limit %d exceeded")
                    % (label, self.maximum_member), "archiveMemberBytes")
            if self.consumed > self.maximum_total:
                raise ArchiveLimitError(
                    _tr("%s: Gesamtbudget %d überschritten",
                        "%s: total budget %d exceeded")
                    % (label, self.maximum_total), "archiveTotalBytes")
            yield chunk

    def read_all(self, handle, label, declared_size=None,
                 compressed_size=None):
        return b"".join(self.iter_chunks(
            handle, label, declared_size, compressed_size))


EXPECTED_ARCHIVE_ERRORS = (
    ArchiveReadError,
    OSError,               # deckt auch gzip.BadGzipFile ab
    RuntimeError,          # z. B. verschlüsseltes ZIP-Mitglied
    NotImplementedError,   # nicht unterstützte ZIP-Kompression
    KeyError,
    EOFError,              # abgeschnittener gzip-/bz2-/xz-Strom
    zipfile.BadZipFile,
    zipfile.LargeZipFile,
    tarfile.TarError,
    lzma.LZMAError,        # kaputter xz-Strom
    zlib.error,            # kaputte Deflate-Daten in gzip
    UnicodeDecodeError,    # Zip mit gesetztem UTF-8-Flag, dessen
                           # Eintragsnamen aber CP932-/Latin-1-Bytes
                           # tragen (verbreitet bei Windows-Packern).
                           # zipfile wirft schon beim Öffnen; ohne diesen
                           # Eintrag beendete EIN solches Archiv den
                           # ganzen Suchlauf statt nur sich selbst.
)


# Die Fehler, die zipfile und tarfile werfen, wenn sich eine Datei nicht als
# das versprochene Format öffnen lässt. Sie sagen NICHT, warum: Dieselbe
# BadZipFile kommt bei einem Klartext mit der Endung `.zip` wie bei einem
# echten, aber abgeschnittenen Zip. Erst die Signatur unten trennt beides.
FORMAT_MISMATCH_ERRORS = (zipfile.BadZipFile, tarfile.ReadError)


# Die Bytes, mit denen ein Archiv sich selbst ankündigt, je Format als
# (Position, Bytefolge). Die Endung ist nur ein Hinweis — `.key` ist weit
# häufiger ein TLS-Schlüssel als eine Keynote-Datei —, die Signatur dagegen
# ist eine Zusage.
# Zstandard erlaubt vor dem eigentlichen Daten-Frame beliebige überspringbare
# Frames. Deren Magic-Wert reicht in Little-Endian von 50 2a 4d 18 bis
# 5f 2a 4d 18; nur den normalen Daten-Magic zu prüfen verliert gültige Dateien.
ZSTANDARD_SIGNATURES = ((0, b"\x28\xb5\x2f\xfd"),) + tuple(
    (0, bytes((value, 0x2a, 0x4d, 0x18))) for value in range(0x50, 0x60)
)


ARCHIVE_SIGNATURES = {
    # Lokaler Eintrag, leeres Archiv, gespanntes Archiv.
    "zip": ((0, b"PK\x03\x04"), (0, b"PK\x05\x06"), (0, b"PK\x07\x08")),
    # tarfile öffnet mit "r:*" und erkennt die Kompression selbst; deshalb
    # zählen auch die Hüllen gzip, bzip2 und xz. Ein blankes Tar trägt sein
    # "ustar" erst ab Position 257. Ein sehr altes v7-Tar hat gar keine
    # Signatur und bleibt deshalb beim stillen Rückfall auf „normale Datei".
    "tar": ((0, b"\x1f\x8b"), (0, b"BZh"), (0, b"\xfd7zXZ\x00"),
            (257, b"ustar")),
    # Einzelkompression: die Hülle selbst, immer am Anfang.
    ".gz": ((0, b"\x1f\x8b"),),
    ".bz2": ((0, b"BZh"),),
    ".xz": ((0, b"\xfd7zXZ\x00"),),
    ".zst": ZSTANDARD_SIGNATURES,
    # Die Formate, die nur bsdtar liest. tar.zst trägt die Zstandard-Hülle.
    ".7z": ((0, b"7z\xbc\xaf\x27\x1c"),),
    ".tar.zst": ZSTANDARD_SIGNATURES,
    # ISO 9660 schreibt seine Kennung erst ab Sektor 16 (0x8001); weitere
    # Volume Descriptors folgen sektorweise. Das kostet 36 KB Kopf — die
    # liest nur, wessen Endung ein ISO verspricht UND dessen Öffnen
    # scheiterte, also kein normaler Suchlauf.
    ".iso": ((0x8001, b"CD001"), (0x8801, b"CD001"), (0x9001, b"CD001")),
}


def signature_head_bytes(key):
    """So viel Anfang braucht die Signaturprüfung dieses Formats.

    Für Zip sind es vier Bytes, für ein Tar 262 (257 + „ustar"), für ein
    ISO 36 870. Je Format nur so viel zu lesen ist der Unterschied
    zwischen einem billigen Blick und 36 KB für jede Datei."""
    return max((start + len(magic)
                for start, magic in ARCHIVE_SIGNATURES.get(key, ())),
               default=0)


def archive_head(key, fs_path, fileobj):
    """Der Anfang des Archivs für die Signaturprüfung.

    Gelesen wird nur, was das Format `key` wirklich braucht — vier
    Bytes für ein Zip, 36 KB für ein ISO.

    Lässt der Anfang sich nicht lesen, gilt die Datei als nicht
    angekündigt und wird als ganz normale Datei behandelt — der stille
    Rückfall ist der schonendere der beiden Wege."""
    length = signature_head_bytes(key)
    if not length:
        return b""
    try:
        if fileobj is not None:
            fileobj.seek(0)
            return fileobj.read(length)
        with open_regular_file(fs_path) as handle:
            return handle.read(length)
    except EXPECTED_ARCHIVE_ERRORS:
        return b""


def archive_signature_key(kind, name):
    """Welche Signaturliste gilt für diese Datei?

    `kind` aus classify_archive() sagt, WER das Archiv öffnet, nicht
    welches Format es ist: Hinter "bsdtar" stecken 7z, ISO und tar.zst mit
    drei verschiedenen Signaturen. Für alle anderen Arten ist `kind`
    selbst schon der Schlüssel ("zip", "tar", ".gz", ".bz2", ".xz",
    ".zst")."""
    if kind != "bsdtar":
        return kind
    lowered = name.lower()
    if lowered.endswith(BSDTAR_ZSTD_TAR_EXTENSIONS):
        return ".tar.zst"
    for extension in BSDTAR_NATIVE_EXTENSIONS:
        if lowered.endswith(extension):
            return extension
    return kind


def tar_envelope_kind(name, head):
    """Die Endung sagt „Tar in einer Hülle" — aber steckt wirklich ein Tar
    darin?

    `ARCHIVE_SIGNATURES["tar"]` zählt gzip, bzip2 und xz mit, weil
    `tarfile` mit "r:*" die Kompression selbst erkennt. Diese Bytes
    kündigen aber nur die HÜLLE an, kein Tar. Ein
    `gzip -c notiz.txt > notiz.tar.gz` — ein verbreiteter
    Benennungsfehler — ist ein gültiges gzip ohne Tar darin: `tarfile`
    scheitert, die Signatur sagt trotzdem „ist ein Tar", und die Datei
    fiel bis 0.34.13 mit der Warnung „beschädigtes Archiv" aus der Suche.
    Als `rein.gz` benannt fand favenio denselben Inhalt.

    Liefert die Endung der Einzelkompression, wenn der Dateiname auf
    genau sie endet UND der Anfang ihre Hülle ankündigt; sonst None.
    Der Name muss passen, weil `single_member_name()` die Endung
    abschneidet: `notiz.tgz` ergäbe mit ".gz" den Eintrag `notiz.t`.
    Für `.tgz`, `.tbz2`, `.txz` und `.tzst` bleibt es deshalb bei der
    Warnung. Nur „ustar" ab Position 257 beweist ein Tar unmittelbar.

    Dieselbe Regel gilt für `.tar.zst` (seit 2026-09-17), das bsdtar statt
    `tarfile` öffnet: `zstd -c notiz.txt > notiz.tar.zst` scheiterte an
    „bsdtar: Unrecognized archive format", während dieselben Bytes als
    `notiz.tar.gz` gefunden wurden. Deshalb über alle Einzelkompressionen,
    `.zst` eingeschlossen."""
    lowered = name.lower()
    for extension in SINGLE_COMPRESSION_KINDS:
        if lowered.endswith(extension) \
                and announces_archive_format(extension, head):
            return extension
    return None


def announces_archive_format(key, head):
    """Sagen die ersten Bytes selbst, dass das ein Archiv dieses Formats ist?

    `key` ist der Formatschlüssel aus archive_signature_key(), nicht die
    Öffner-Art aus classify_archive(): "bsdtar" hat selbst keine Signatur,
    seine drei Formate haben je eine eigene.

    Nur mit Signatur ist ein Öffnungsfehler ein BESCHÄDIGTES Archiv und
    damit eine Warnung wert. Ohne Signatur war die Endung schlicht
    mehrdeutig, und die Datei ist eine ganz normale Datei."""
    return any(head[start:start + len(magic)] == magic
               for start, magic in ARCHIVE_SIGNATURES.get(key, ()))


# Obergrenze für die Namensliste EINES Archivs, das nur bsdtar lesen kann.
#
# ArchiveBudget zählt nur Eintrags-INHALTE; der Namenskatalog läuft daran
# vorbei. Bei 7z, ISO und tar.zst liegt er komprimiert im Archiv und wirkt
# deshalb mit Verstärkungsfaktor: gemessen am 2026-09-03 trieb ein .tar.zst
# von 307 KB mit 200 000 Einträgen den Speicher auf 182 MB — Faktor 600.
# Dieselbe Bauart im zweistelligen MB-Bereich reichte für den GB-Bereich.
# Mit Grenze sind es 58 MB, und das Archiv wird mit Meldung übersprungen.
MAX_ARCHIVE_LISTING_BYTES = 32 * 1024 * 1024

# Python hält beim Durchlaufen eines Tar-Archivs jedes TarInfo-Objekt im
# Katalog. Ein stark komprimiertes tar.gz mit hunderttausenden leeren
# Einträgen kann deshalb viel mehr Arbeitsspeicher belegen als seine Datei
# vermuten lässt. Die Inhaltsbudgets greifen hier nicht: Sie zählen nur
# gelesene Eintragsdaten. 65 536 Einträge lassen große reale Archive zu,
# deckeln aber den Katalog, bevor er in den dreistelligen MB-Bereich wächst.
MAX_TAR_MEMBERS = 65_536

# `search_archive()` ruft sich für Archive in Archiven rekursiv auf. Bei etwa
# 330 verschachtelten Zips kann der C-Stack schon vor einer auffangbaren
# RecursionError-Grenze abbrechen. Die CLI lehnt solche Werte deshalb ab.
MAX_ARCHIVE_DEPTH = 100


def bounded_tar_members(archive, check_pause=None):
    """Liest den Tar-Katalog vollständig, aber nie über die feste Grenze.

    Suche UND Extraktion müssen denselben Wächter verwenden. Erst der
    vollständige Katalog darf Ergebnisse freigeben: Ein abgeschnittenes Tar
    liefert sonst Treffer aus seinem lesbaren Anfang und erst danach eine
    Warnung."""
    for index, _ in enumerate(archive):
        if check_pause is not None:
            check_pause()
        if index >= MAX_TAR_MEMBERS:
            raise ArchiveLimitError(
                _tr("mehr als %d Tar-Einträge — Archiv übersprungen",
                    "more than %d tar entries — archive skipped")
                % MAX_TAR_MEMBERS, "archiveMemberCount")
    # TarFile hat beim Durchlaufen schon alle Einträge gespeichert.
    return archive.getmembers()


def bsdtar_list(bsdtar, path, env, limit=None, verbose=False):
    """Die Ausgabe von `bsdtar -tf` (mit `verbose` von `bsdtar -tvf`),
    aber höchstens `limit` Bytes lang.

    `subprocess.run(stdout=PIPE)` liest, was kommt — hier ist genau das
    die Lücke (siehe MAX_ARCHIVE_LISTING_BYTES). Deshalb wird der Strom
    häppchenweise gelesen und der Prozess beendet, sobald die Grenze
    überschritten ist.

    stderr geht in eine temporäre Datei statt in eine Pipe: Eine zweite
    Pipe, die niemand leert, während wir stdout lesen, könnte volllaufen
    und beide Seiten blockieren.

    Liefert (stdout, stderr, returncode). Reißt die Grenze, ist das ein
    ArchiveReadError — das Archiv wird übersprungen und gemeldet, statt
    den Speicher des ganzen Laufs aufzubrauchen."""
    if limit is None:
        limit = MAX_ARCHIVE_LISTING_BYTES
    listing = io.BytesIO()
    total = 0
    too_large = False
    with tempfile.TemporaryFile() as errors:
        process = subprocess.Popen([bsdtar, "-tvf" if verbose else "-tf",
                                    path],
                                   stdout=subprocess.PIPE,
                                   stderr=errors, env=env, **HELPER_PROCESS_OPTIONS)
        try:
            while True:
                chunk = process.stdout.read(CHUNK_SIZE)
                if not chunk:
                    break
                total += len(chunk)
                if total > limit:
                    too_large = True
                    process.kill()
                    break
                listing.write(chunk)
        except BaseException:
            if process.poll() is None:
                process.kill()
            raise
        finally:
            process.stdout.close()
            process.wait()
        errors.seek(0)
        stderr = errors.read(CHUNK_SIZE)
    if too_large:
        raise ArchiveLimitError(
            _tr("Eintragsliste größer als %d Bytes — Archiv übersprungen",
                "entry listing exceeds %d bytes — archive skipped")
            % limit, "archiveListingBytes")
    return listing.getvalue(), stderr, process.returncode


def bsdtar_listing_lines(raw):
    # Kein zweiter kompletter Katalog aus den beim Split kopierten Zeilen.
    # Der Windows-CRT kann CRLF ausgeben. Echte CR im Eintragsnamen kommen
    # bereits maskiert als zwei Zeichen an.
    for line in io.BytesIO(raw):
        line = line.removesuffix(b"\n")
        yield line.removesuffix(b"\r") if WINDOWS else line


def bsdtar_listing_name(line):
    name = bsdtar_unescape(line).decode("utf-8", "replace")
    return name[2:] if name.startswith("./") else name


def bsdtar_listing_names(raw_stdout):
    """Die Eintragsnamen aus der Ausgabe von `bsdtar -tf`.

    Suche und `--extract` müssen hier dasselbe sehen: Findet die Suche einen
    Eintrag, dessen Name die Maskierung oder ein "./"-Präfix trägt, muss
    `pick_member()` beim Materialisieren genau diesen Namen wiedererkennen.
    Vorher las nur der Suchpfad die Maskierung zurück, und ein 7z-Eintrag mit
    Tabulator und "!/" im Namen ließ sich nicht mehr auspacken.

    Erst die Maskierung zurücknehmen (bsdtar schreibt z. B. für einen
    Tabulator die zwei Zeichen \\t), dann dekodieren — echte Zeilenumbrüche im
    Namen kommen ebenfalls maskiert an, die Zeilenaufteilung bleibt dadurch
    heil. ISO listet ein "."-Wurzelelement; "./"-Präfixe würden als
    versteckte Komponente gelten. Beides wird normalisiert."""
    names = []
    for raw_line in bsdtar_listing_lines(raw_stdout):
        raw = bsdtar_listing_name(raw_line)
        if raw in ("", ".", "./"):
            continue
        names.append(raw)
    return names


def bsdtar_member_is_directory(bsdtar, path, env, member):
    """Ob `member` in einem bsdtar-Archiv (7z, ISO, tar.zst) ein Ordner ist.

    Für `extract_result()`, und nur dann, wenn das Auspacken null Bytes
    lieferte: Die zwei Auflistungen kosten je einen bsdtar-Prozess samt
    Entpacken des Katalogs. Typ wie in walk_bsdtar() über
    bsdtar_listing_entries(); passen die Auflistungen nicht zusammen,
    gilt dieselbe Heuristik (Schrägstrich am Ende oder Einträge darunter).
    Ist nicht einmal `-tf` lesbar, bleibt es beim bisherigen Ergebnis —
    einer leeren Datei —, denn das Auspacken selbst war ja erfolgreich."""
    try:
        raw, _, status = bsdtar_list(bsdtar, path, env)
    except ArchiveReadError:
        return False
    if status != 0:
        return False
    try:
        verbose, _, verbose_status = bsdtar_list(bsdtar, path, env,
                                                 verbose=True)
    except ArchiveReadError:
        verbose, verbose_status = None, 1
    below = member + "/"
    for name, is_dir in bsdtar_listing_entries(
            raw, verbose if verbose_status == 0 else None):
        clean = name.rstrip("/")
        if is_dir is not None:
            if clean == member:
                return is_dir
        elif name == below or clean.startswith(below):
            return True
    return False


def bsdtar_listing_entries(raw_stdout, raw_verbose):
    """Die Eintragsnamen samt Typ aus `bsdtar -tf` UND `bsdtar -tvf`.

    Liefert eine Liste von (name, is_dir); `is_dir` ist None, wenn der Typ
    nicht bestimmbar war. Die Namen kommen ausschließlich aus `-tf`
    (siehe bsdtar_listing_names), der Typ aus Spalte 0 der Zeile mit
    derselben Nummer in `-tvf` — ein `d` ist ein Ordner.

    Warum zwei Auflistungen statt nur der ausführlichen: Aus einer
    `-tvf`-Zeile lässt sich der Name nicht sicher herauslösen. Die Zeile
    ist im Stil von `ls -l` gebaut, Nutzer- und Gruppennamen dürfen
    Leerzeichen enthalten, und ein Symlink endet mit „ -> ziel" — genau
    das darf aber auch ein normaler Dateiname enthalten
    (verifiziert am 2026-09-05 mit bsdtar 3.5.3: „a -> b.txt" und ein
    Symlink darauf sind in der Ausgabe nicht zu unterscheiden). Der
    Zeilenzähler dagegen ist verlässlich: Beide Ausgaben maskieren
    Zeilenumbrüche im Namen, jede Zeile ist genau ein Eintrag.

    Warum das nötig ist: ISO listet Ordner OHNE Schrägstrich, 7z und Tar
    mit. Ein LEERER Ordner in einem ISO war deshalb bis 0.31.3 eine Datei —
    `--only files` zeigte ihn, `--only dirs` nicht. Stimmen die
    Zeilenzahlen nicht überein (raw_verbose None oder anders lang), bleibt
    `is_dir` None; der Aufrufer fällt dann auf die alte Heuristik zurück
    (Schrägstrich am Ende oder Einträge darunter)."""
    aligned = raw_verbose is not None and raw_verbose.count(b"\n") == raw_stdout.count(b"\n")
    modes = bsdtar_listing_lines(raw_verbose) if aligned else iter(())
    entries = []
    for raw_line in bsdtar_listing_lines(raw_stdout):
        # Auch Zeilen mit später verworfenem Namen haben eine Typzeile.
        # Die erste Stelle der Rechtemaske ist der Typ (d = Ordner).
        mode = next(modes, b"")[:1]
        name = bsdtar_listing_name(raw_line)
        if name not in ("", ".", "./"):
            entries.append((name, mode == b"d" if mode else None))
    return entries


def classify_archive(name):
    """Liefert "zip", "tar", "bsdtar", eine Kompressionsendung (".gz",
    ".bz2", ".xz", ".zst") oder None — je nachdem, ob der Dateiname wie
    ein unterstütztes Archiv aussieht (nur anhand der Endung, damit wir
    nicht jede Datei öffnen müssen). Die Tar-Familie gewinnt gegen die
    Einzelkompression, damit ".tar.gz" als Tar behandelt wird und nicht
    als einzelnes ".gz".

    Die bsdtar- und zstd-Formate zählen nur als Archiv, wenn das jeweilige
    Werkzeug auf dem System gefunden wurde — sonst bleiben diese Dateien
    normale Dateien wie vor der Integration."""
    lowered = name.lower()
    if lowered.endswith(ZIP_EXTENSIONS):
        return "zip"
    if lowered.endswith(TAR_EXTENSIONS):
        return "tar"
    for extension in SINGLE_COMPRESSION_OPENERS:
        if lowered.endswith(extension):
            return extension
    bsdtar, zstd, _ = external_archive_tools()
    # Tar-mit-Zstandard zuerst, und zwar mit eigenem Rückgabepunkt: „.tar.zst"
    # endet auch auf „.zst" und fiele sonst ohne bsdtar in den Roh-.zst-Zweig
    # darunter. Der entpackte Tar-Strom erschiene dann als EIN Mitglied
    # „a.tar" — versprochen ist aber, dass die Datei ohne Werkzeug eine
    # normale Datei bleibt.
    if lowered.endswith(BSDTAR_ZSTD_TAR_EXTENSIONS):
        if bsdtar is not None and zstd is not None:
            return "bsdtar"
        return None
    if bsdtar is not None and lowered.endswith(BSDTAR_NATIVE_EXTENSIONS):
        return "bsdtar"
    if zstd is not None and lowered.endswith(ZSTD_SINGLE_EXTENSION):
        return ZSTD_SINGLE_EXTENSION
    return None


TEXT_ENCODINGS = {
    "utf-8": "utf-8", "utf-16-le": "utf-16-le", "utf-16-be": "utf-16-be",
    "windows-1252": "cp1252", "iso-8859-1": "latin-1", "mac-roman": "mac_roman",
}

class DecoderChoiceError(ArchiveReadError):
    """Die ausdrücklich gewählte Kodierung lässt sich nicht anwenden."""


def decoded_text_chunks(chunks, requested="utf-8", errors="replace", info=None):
    """Ein Decoder für Vortest, Zeilen und Positionsbindung; Budgets zählen Rohbytes."""
    if requested not in TEXT_ENCODINGS and requested != "auto":
        raise DecoderChoiceError(_tr("Unbekannte Textkodierung: ", "Unknown text encoding: ") + requested)
    chunks = iter(chunks)
    header = b""
    remainder = b""
    encoding = requested
    skipped = 0
    if requested in ("auto", "utf-16-le", "utf-16-be"):
        while len(header) < 4:
            try:
                chunk = next(chunks)
            except StopIteration:
                break
            needed = 4 - len(header)
            header += chunk[:needed]
            remainder = chunk[needed:]
        if requested == "auto":
            if header.startswith((codecs.BOM_UTF32_LE, codecs.BOM_UTF32_BE)):
                raise DecoderChoiceError(_tr("UTF-32-BOM wird von dieser Positivliste nicht unterstützt",
                                             "UTF-32 BOM is not supported by this allowlist"))
            encoding = "utf-8"
            for bom, candidate in ((codecs.BOM_UTF8, "utf-8"),
                                   (codecs.BOM_UTF16_LE, "utf-16-le"),
                                   (codecs.BOM_UTF16_BE, "utf-16-be")):
                if header.startswith(bom):
                    encoding = candidate
                    skipped = len(bom)
                    break
        else:
            own = codecs.BOM_UTF16_LE if requested == "utf-16-le" else codecs.BOM_UTF16_BE
            opposite = codecs.BOM_UTF16_BE if requested == "utf-16-le" else codecs.BOM_UTF16_LE
            if header.startswith(opposite):
                raise DecoderChoiceError(_tr("BOM widerspricht ausdrücklich gewählter Byteordnung",
                                             "BOM conflicts with explicitly selected byte order"))
            if header.startswith(own):
                skipped = len(own)
    if info is not None:
        info.update(requested=requested, decoder=encoding, consumedBOMBytes=skipped)
    decoder = codecs.getincrementaldecoder(TEXT_ENCODINGS[encoding])(errors=errors)

    def decode(chunk, final=False):
        if info is None or errors != "replace":
            return decoder.decode(chunk, final=final)
        state = decoder.getstate()
        decoder.errors = "strict"
        try:
            return decoder.decode(chunk, final=final)
        except UnicodeDecodeError:
            info["hadReplacement"] = True
            decoder.setstate(state)
            decoder.errors = "replace"
            return decoder.decode(chunk, final=final)
        finally:
            decoder.errors = errors
    if header:
        text = decode(header[skipped:])
        if text:
            yield text
    if remainder:
        text = decode(remainder)
        if text:
            yield text
    for chunk in chunks:
        text = decode(chunk)
        if text:
            yield text
    text = decode(b"", final=True)
    if text:
        yield text


def native_ascii_literal(needle, case_sensitive, sufficient=True):
    if native_bindings is None:
        return None
    return native_bindings.AsciiContentLiteral.for_needle(needle, case_sensitive, sufficient)


def ascii_hit_line(buffer, position):
    start = buffer.rfind("\n", 0, position) + 1
    end = buffer.index("\n", position)
    if buffer[end - 1] == "\r":
        end -= 1
    return buffer[start:end]


LinePiece = collections.namedtuple("LinePiece",
                                   "number text complete ends_line")
LinePiece.__doc__ = """Ein Stück Text aus iter_line_pieces() — die Namen
seiner vier Felder.

`number` ist die Zeilennummer (1-basiert). `complete` sagt, ob `text` die
GANZE Zeile ist; ein Bruchstück einer zu langen Zeile hat complete=False —
auch ihr letztes Stück, denn der Anfang der Zeile ist längst weg.
`ends_line` sagt, ob mit diesem Stück die Zeile zu Ende ist (bei einer
vollständigen Zeile immer, bei Bruchstücken nur beim letzten).

Der Generator liefert aus Kostengründen NACKTE Tupel dieser Form, keine
LinePiece-Objekte: 64 MiB in 80-Zeichen-Zeilen sind 840 000 Zeilen, und
ein namedtuple je Zeile kostete gemessen am 2026-09-05 0,14 s auf 0,17 s
Gesamtlauf (`tests/LINE_READER_MEASUREMENTS.md`). Ein Tupel vergleicht
sich gleich mit dem LinePiece derselben Werte; wer Feldnamen will, nimmt
`LinePiece._make(piece)`."""


def iter_line_pieces(chunks, max_line_chars=None, overlap_chars=None,
                     text_encoding="utf-8", decoder_info=None, ascii_literal=None,
                     ascii_literals=None):
    """Liest Byte-Häppchen in der gewählten Kodierung als LinePiece.

    Das ist der Leser der Inhaltssuche, herausgelöst aus match_content()
    (0.32.1, verhaltensneutral — die Tests vergleichen beide Fassungen
    Eingabe für Eingabe). Was er zusagt:

    - Dekodiert wird in der gewählten Textkodierung mit errors="replace", damit die Suche auch
      in „halb-binären" Dateien funktioniert. Der inkrementelle Decoder
      setzt Mehrbyte-Zeichen über Häppchengrenzen hinweg zusammen; das
      Ergebnis ist identisch zum Dekodieren der ganzen Datei am Stück.
    - Zeilen enden an allem, woran str.splitlines() sie beendet
      (LINE_BREAKS). Ein CRLF über eine Häppchengrenze ist EIN Umbruch:
      Ein \r am Häppchenende wartet, ob ein \n folgt.
    - Eine Zeile ohne Umbruch wird nicht vollständig gepuffert
      (MAX_LINE_CHARS): Läuft sie darüber hinaus, kommt der bisherige Text
      als Bruchstück (complete=False), und nur der Schwanz
      (LINE_OVERLAP_CHARS) bleibt für das nächste Stück stehen — damit
      ein Treffer an der Schnittstelle nicht verlorengeht. Die
      Überlappung darf nicht 0 werden: `segment[-0:]` ist in Python der
      GANZE String, die Grenze verschwände lautlos.
    - Die letzte Zeile ohne Umbruch kommt trotzdem, mit ends_line=True —
      auch dann, wenn von ihr schon Bruchstücke gingen und (Überlappung
      0) nichts mehr im Puffer steht: Dann schließt ein leeres Stück die
      Zeile ab, damit ends_line einmal je Zeile wahr ist.

    Die Grenzen werden beim Aufruf aus den Modulkonstanten gelesen (Tests
    setzen sie klein), lassen sich aber auch direkt übergeben.

    Beim Einzelmatcher darf `ascii_literal` vollständige ASCII-Zeilen ohne
    den nötigen Text überspringen. Ein hinreichender Treffer beendet den Leser
    nach seiner Fundzeile. Für Regex-Kandidaten bleibt die Positionsprüfung
    beim Python-Matcher, und Bruchstücke gehen immer durch den normalen Pfad.
    """
    if max_line_chars is None:
        max_line_chars = MAX_LINE_CHARS
    if overlap_chars is None:
        overlap_chars = LINE_OVERLAP_CHARS
    pending = []          # Bruchstücke der noch nicht beendeten Zeile
    pending_chars = 0     # deren Gesamtlänge, ohne sie zusammenzusetzen
    number = 0
    fragmented = False    # von der aktuellen Zeile gingen schon Stücke raus
    # Eine beendete Zeile ist vollständig, wenn nichts von ihr schon als
    # Bruchstück ging — das steht an drei Stellen unten wörtlich gleich,
    # statt in einer Hilfsfunktion: Ein Aufruf je Zeile wäre für den
    # Normalfall (kurze Zeilen) der teuerste Schritt des Lesers.
    for text in decoded_text_chunks(chunks, text_encoding, info=decoder_info):
        if not text:
            continue
        pending.append(text)
        pending_chars += len(text)
        # Steckt in diesem Häppchen überhaupt ein Umbruch? Wenn nicht,
        # gibt es keine fertige Zeile und wir puffern nur weiter — würden
        # wir den wachsenden Puffer bei jedem Häppchen neu zusammensetzen,
        # bekämen Dateien ohne Zeilenumbrüche quadratischen Aufwand.
        # Der \n-Test ist der billige Normalfall; erst wenn er scheitert,
        # kosten die selteneren Umbruchzeichen einen splitlines()-Lauf.
        if "\n" not in text and len(text.splitlines()) == 1 \
                and text[-1] not in LINE_BREAKS:
            if pending_chars > max_line_chars:
                segment = "".join(pending)
                # Im Puffer kann trotzdem ein Zeilenende stecken: ein
                # einzelnes "\r" aus einem früheren Häppchen, das dort
                # wartete, weil ein "\n" daraus ein CRLF machen könnte.
                # DIESES Häppchen hat keinen Umbruch, also wird daraus
                # keines mehr — die Zeilen sind fertig und werden ganz
                # normal gezählt. Ohne diesen Schritt verschwanden sie
                # mit dem Abschnitt, und jede folgende Zeilennummer war
                # um eins zu klein.
                finished = segment.splitlines()
                if len(finished) > 1:
                    for line in finished[:-1]:
                        number += 1
                        yield (number, line, not fragmented, True)
                        fragmented = False
                    segment = finished[-1]
                if len(segment) > max_line_chars:
                    # Die Zeile ist noch nicht zu Ende, aber schon zu
                    # lang. Die Zeilennummer bleibt dieselbe, denn es
                    # ist weiterhin EINE Zeile.
                    yield (number + 1, segment, False, False)
                    fragmented = True
                    # Nicht segment[-overlap_chars:] ohne Prüfung: Bei
                    # einer Überlappung von 0 wäre das segment[0:], also
                    # der GANZE Abschnitt — die Grenze verschwände
                    # lautlos, und genau der Speicherfehler wäre zurück.
                    segment = (segment[-overlap_chars:]
                               if overlap_chars > 0 else "")
                pending = [segment]
                pending_chars = len(segment)
            continue
        buffer = "".join(pending)
        pending.clear()
        pending_chars = 0
        if ascii_literal is not None and not fragmented and 8192 <= len(buffer) <= 262144:
            last_break = buffer.rfind("\n")
            if last_break >= 0:
                result = ascii_literal.lines(buffer, last_break + 1)
                if result is not None:
                    offset, position = result
                    number += offset
                    if position >= 0:
                        if ascii_literal.sufficient:
                            yield number + 1, ascii_hit_line(buffer, position), True, True
                            return
                        start = buffer.rfind("\n", 0, position) + 1
                        buffer = buffer[start:]
                    else:
                        rest = buffer[last_break + 1:]
                        if rest:
                            pending.append(rest)
                            pending_chars = len(rest)
                        continue
        if ascii_literals is not None and not fragmented and 8192 <= len(buffer) <= 262144:
            last_break = buffer.rfind("\n")
            if last_break >= 0 and (result := ascii_literals.lines(buffer, last_break + 1)) is not None:
                count, hits = result
                previous_line = None
                for offset, position in hits:
                    if offset != previous_line:
                        yield number + offset + 1, ascii_hit_line(buffer, position), True, True
                        previous_line = offset
                number += count
                rest = buffer[last_break + 1:]
                if rest:
                    pending.append(rest)
                    pending_chars = len(rest)
                continue
        lines = buffer.splitlines()
        if buffer[-1] not in LINE_BREAKS:
            # Die letzte Zeile ist noch offen; sie wird im nächsten
            # Häppchen fortgesetzt.
            rest = lines.pop()
            pending.append(rest)
            pending_chars = len(rest)
        elif buffer.endswith("\r"):
            # Umbruch noch offen: folgt im nächsten Häppchen ein \n,
            # sind beide zusammen EIN Umbruch (CRLF) — sonst zählten
            # wir hier eine Zeile zu viel.
            rest = lines.pop() + "\r"
            pending.append(rest)
            pending_chars = len(rest)
        if fragmented and lines:
            # Nur die ERSTE Zeile dieses Häppchens kann der Rest einer
            # zu langen Zeile sein.
            number += 1
            yield (number, lines[0], False, True)
            fragmented = False
            lines = lines[1:]
        for line in lines:
            number += 1
            yield (number, line, True, True)
    # Rest: die letzte noch offene Zeile. Den Decoder leert iterdecode()
    # selbst — ein angebrochenes Mehrbyte-Zeichen am Dateiende steht dann
    # schon als Ersatzzeichen im Puffer.
    rest = "".join(pending).splitlines()
    if not rest and fragmented:
        # Von der letzten Zeile gingen Stücke, aber kein Rest steht mehr
        # im Puffer (nur bei Überlappung 0). Ohne Abschluss hätte diese
        # Zeile nie ein ends_line=True — der Vertrag oben verspricht es.
        rest = [""]
    for line in rest:
        number += 1
        yield (number, line, not fragmented, True)
        fragmented = False


MAX_NORMALIZATION_CHARS = 64 * 1024


class NormalizationLimit(Exception):
    pass


def normalized_parts(text, final=False):
    text = unicodedata.normalize("NFC", text)
    if final:
        return text, ""
    boundary = max(0, len(text) - 1)
    while boundary > 0 and unicodedata.combining(text[boundary]):
        boundary -= 1
    return text[:boundary], text[boundary:]


def normalized_text_chunks(chunks):
    tail = ""
    for text in chunks:
        prefix, tail = normalized_parts(tail + text)
        if prefix:
            yield prefix
        if len(tail) > MAX_NORMALIZATION_CHARS:
            raise NormalizationLimit()
    if tail:
        yield tail


def iter_matching_pieces(chunks, normalize, text_encoding="utf-8", decoder_info=None,
                         ascii_literal=None, ascii_literals=None):
    """Rohzeilen für Regex/Belege, stabile NFC-Stücke für normale Matcher.

    Die Rohüberlappung darf nicht ein zweites Mal in den NFC-Rest gelangen.
    Eine eigene normalisierte Überlappung erhält Treffer über Stückgrenzen.
    """
    previous = None
    raw_overlap = 0
    tail = overlap = ""
    overflow = False
    for number, raw, complete, ends_line in iter_line_pieces(
            chunks, text_encoding=text_encoding, decoder_info=decoder_info,
            ascii_literal=ascii_literal, ascii_literals=ascii_literals):
        if not normalize or complete:
            yield number, raw, complete, unicodedata.normalize("NFC", raw) if normalize else raw, False
            continue
        if previous != number:
            previous = number
            raw_overlap = 0
            tail = overlap = ""
            overflow = False
        unique = raw[raw_overlap:]
        raw_overlap = min(len(raw), LINE_OVERLAP_CHARS)
        if overflow:
            yield number, raw, False, None, True
            continue
        prefix, tail = normalized_parts(tail + unique, final=ends_line)
        window = overlap + prefix
        overlap = window[-LINE_OVERLAP_CHARS:] if LINE_OVERLAP_CHARS else ""
        overflow = len(tail) > MAX_NORMALIZATION_CHARS
        yield number, raw, False, window, overflow


def match_content_piece(matcher, raw, complete, normalized, uncertain):
    if not complete and not getattr(matcher, "substring_only", False):
        return None
    canonical = getattr(matcher, "canonical_matcher", None)
    if canonical is None:
        return bool(matcher(raw))
    if normalized is None:
        return None
    matched = bool(canonical(normalized))
    return None if not matched and uncertain else matched


class ContentProbe:
    """Schneller Vortest für die Inhaltssuche: Kommt der Suchtext überhaupt vor?

    Der genaue Weg (`match_content`) zerlegt jeden Inhalt in Zeilen und prüft
    jede einzeln — nur so lässt sich die Zeilennummer eines Treffers ausgeben.
    Das Zerlegen und die Schleife über die Zeilen kosten den Großteil der
    Suchzeit, obwohl die allermeisten Dateien den Suchtext gar nicht enthalten
    (gemessen am 2026-07-28 auf 72,8 MB Text: 0,56 s gesamt, davon 0,07 s
    Lesen und 0,13 s Dekodieren — der Rest ist die Arbeit pro Zeile).

    Dieser Vortest sucht deshalb im ganzen Häppchen auf einmal, also mit einem
    einzigen Aufruf in C statt einer Schleife in Python, und liefert nur ein
    Ja/Nein. Erst bei Ja liest der Aufrufer denselben Inhalt ein zweites Mal
    und bestimmt die Zeilennummer genau.

    Warum das keinen Treffer verschluckt: Jede Zeile ist ein Teilstück des
    gesamten Inhalts. Enthält eine Zeile den Suchtext, enthält ihn der Inhalt
    zwangsläufig auch. Umgekehrt darf der Vortest ruhig einmal zu viel „ja"
    sagen — etwa wenn der Suchtext über einen Zeilenumbruch hinweg steht.
    Diesen Fall verwirft dann der genaue Lauf.
    """

    def __init__(self, needle, case_sensitive, text_encoding="utf-8"):
        self.text_encoding = text_encoding
        # `needle` ist EIN Suchtext oder eine Liste (Mehrwortsuche, --term):
        # Dann müssen ALLE vorkommen, geprüft in demselben Durchlauf — der
        # Inhalt wird nicht je Begriff neu gelesen.
        needles = [needle] if isinstance(needle, str) else list(needle)
        # Bei egaler Groß-/Kleinschreibung vergleichen wir kleingeschrieben —
        # genau wie der Matcher aus build_matcher() es pro Zeile tut.
        needles = [unicodedata.normalize("NFC", text) for text in needles]
        needles = [text if case_sensitive else text.lower()
                   for text in needles]
        # str.lower() hängt an genau EINER Stelle vom Zusammenhang ab: Ein
        # großes Sigma wird am Wortende zu „ς", sonst zu „σ". Der Vortest sieht
        # Häppchen, der genaue Lauf ganze Zeilen — dieselbe Stelle kann deshalb
        # unterschiedlich herauskommen, und der Vortest würde einen echten
        # Treffer verschlucken (verifiziert am 2026-08-03 mit „ΟΣ" an der
        # Häppchengrenze). Enthält der Suchtext ein Sigma, gleicht der Vortest
        # deshalb beide Formen an. Er sagt dadurch höchstens einmal zu oft
        # „ja"; das ist erlaubt, „nein" zu Unrecht dagegen nicht. Ohne Sigma im
        # Suchtext kann es den Unterschied nicht geben — dann bleibt der heiße
        # Pfad unverändert.
        self.fold_sigma = not case_sensitive and any(
            char in text for text in needles for char in GREEK_SIGMAS)
        if self.fold_sigma:
            needles = [text.replace(GREEK_FINAL_SIGMA, GREEK_SMALL_SIGMA)
                       for text in needles]
        self.needles = needles
        self.case_sensitive = case_sensitive
        self.ascii_literal = (native_ascii_literal(needles[0], case_sensitive)
                              if len(needles) == 1 else None)

    def hits(self, chunks):
        """True, wenn der Suchtext in den Häppchen vorkommt.

        Dekodiert wird wie in `match_content` in der gewählten Textkodierung mit
        errors="replace" — beide sehen also denselben Text."""
        # Der Suchtext kann genau auf einer Häppchengrenze liegen. Deshalb
        # wandert das Ende des bisher Gesehenen (Suchtextlänge minus ein
        # Zeichen) vorne an das nächste Häppchen. Wichtig: Das Fenster wird
        # aus carry UND Häppchen gebildet, nicht nur aus dem Häppchen —
        # sonst reicht es bei sehr kleinen Häppchen nicht über den Suchtext.
        overlap = max(0, max(len(text) for text in self.needles) - 1)
        remaining = list(self.needles)
        carry = ""
        try:
            decoded = decoded_text_chunks(chunks, self.text_encoding)
            for text in normalized_text_chunks(decoded):
                if self.ascii_literal is not None:
                    window = carry + text
                    matched = self.ascii_literal.contains(window)
                    if matched is not None:
                        if matched:
                            return True
                        carry = window[-overlap:] if overlap else ""
                        if not self.case_sensitive:
                            carry = carry.lower()
                        continue
                if not self.case_sensitive:
                    text = text.lower()
                    if self.fold_sigma:
                        text = text.replace(GREEK_FINAL_SIGMA, GREEK_SMALL_SIGMA)
                window = carry + text
                for needle in remaining[:]:
                    if needle in window:
                        remaining.remove(needle)
                if not remaining:
                    return True
                carry = window[-overlap:] if overlap else ""
        except NormalizationLimit:
            return True  # Der Vortest darf bei einem begrenzten Rest nur offenlassen.
        return False


def archive_literal_line(chunks, literal, probe):
    """Erste ASCII-Fundzeile, None bei sicherem Fehlen, MISSING zur Nachprüfung.

    Geprüfte Blöcke enden am LF. Ein ASCII-Literal ohne Zeilentrenner kann
    weder durch diese Grenze noch durch NFC über diese Grenze entstehen.
    Der normale Vortest kann daher am Rest desselben Entpackstroms ansetzen.
    """
    pending = b""
    number = 0
    for chunk in chain(chunks, (b"",)):
        block = pending + chunk
        end = block.rfind(b"\n") + 1 if chunk else len(block)
        scan = literal.byte_lines(block, end, raw=True) if len(block) <= 4 * CHUNK_SIZE else None
        if scan is None:
            return MISSING if probe.hits(chain((block,), chunks)) else None
        lines, position = scan
        if position >= 0:
            start = block.rfind(b"\n", 0, position) + 1
            stop = block.find(b"\n", position)
            raw = block[start:stop if stop >= 0 else len(block)].removesuffix(b"\r")
            return number + lines + 1, raw.decode("ascii")
        number += lines
        pending = block[end:]
    return None


def build_content_probe(pattern, use_regex, case_sensitive, literal_wildcards=False,
                        text_wildcards=False, text_encoding="utf-8"):
    """Baut den Vortest für die Inhaltssuche — oder None, wenn keiner möglich
    ist.

    Möglich ist er nur, wenn wir einen festen Suchtext kennen. --regex und
    Namens-Globs bleiben beim genauen Lauf. Bei Text-Sternmustern können
    dagegen alle festen Teile geprobt werden; Reihenfolge und Zeilengrenzen
    prüft weiterhin der genaue Lauf.
    `--exact` ist dagegen unkritisch: Dort muss die ganze Zeile dem Muster
    entsprechen, der Suchtext kommt also erst recht vor.

    `pattern` darf eine Liste sein (Mehrwortsuche): Geprobt werden dann alle
    Begriffe OHNE Platzhalter; schon einer, der fehlt, ist ein sicheres
    Nein. Begriffe mit Platzhaltern bleiben dem genauen Lauf überlassen."""
    patterns = [pattern] if isinstance(pattern, str) else list(pattern)
    if text_wildcards and not literal_wildcards:
        # Jeder feste Teil muss vorkommen; Reihenfolge und Zeilengrenzen
        # prüft erst der genaue Lauf. Leere Teile stellen keine Bedingung.
        fixed = list(dict.fromkeys(part for text in patterns
                                   for part in re.split(r"\*+", text) if part))
    else:
        fixed = [text for text in patterns
                 if literal_wildcards or not any(char in text for char in "*?[")]
    if use_regex or not fixed:
        return None
    return ContentProbe(fixed, case_sensitive, text_encoding)


def build_matcher(pattern, use_regex, case_sensitive, exact=False,
                  literal_wildcards=False, text_wildcards=False):
    if use_regex:
        matcher = _build_matcher(pattern, True, case_sensitive, exact, literal_wildcards, text_wildcards)
        matcher.preview_spec = (pattern, True, case_sensitive, exact, literal_wildcards, text_wildcards)
        # In einem unverzweigten Muster aus Literalen, Punkten und Ankern
        # ist jedes Literalstück Pflicht. Python prüft weiterhin die Regex.
        if not any(char in pattern for char in r"\[](){}|*+?"):
            required = max(re.split(r"[.^$]", pattern), key=len)
            if len(required) >= 4:
                matcher.ascii_literal = native_ascii_literal(required, case_sensitive, sufficient=False)
        return matcher
    pattern = unicodedata.normalize("NFC", pattern)
    canonical = _build_matcher(pattern, False, case_sensitive, exact, literal_wildcards, text_wildcards)
    def matcher(text):
        return canonical(unicodedata.normalize("NFC", text))
    matcher.canonical_matcher = canonical
    matcher.preview_spec = (pattern, False, case_sensitive, exact, literal_wildcards, text_wildcards)
    if getattr(canonical, "substring_only", False):
        matcher.substring_only = True
        matcher.ascii_literal = native_ascii_literal(pattern, case_sensitive)
    return matcher


def name_within_edits(pattern, name, limit):
    """Prüft kleine Damerau-Levenshtein-Distanzen (Optimal String Alignment)."""
    if abs(len(pattern) - len(name)) > limit:
        return False
    if pattern == name:
        return True
    # Nur die Diagonalen im Budget sind erreichbar. Drei Zeilen genügen
    # auch für eine Vertauschung. Außerhalb des Bands liegt der Fehlerwert.
    too_far = limit + 1
    earlier = {}
    previous = {column: column for column in range(min(limit, len(name)) + 1)}
    for row, char in enumerate(pattern, 1):
        current = {0: row} if row <= limit else {}
        for column in range(max(1, row - limit), min(len(name), row + limit) + 1):
            other = name[column - 1]
            distance = min(previous.get(column, too_far) + 1,
                           current.get(column - 1, too_far) + 1,
                           previous.get(column - 1, too_far) + (char != other))
            if row > 1 and column > 1 and char == name[column - 2] and pattern[row - 2] == other:
                distance = min(distance, earlier.get(column - 2, too_far) + 1)
            current[column] = distance
        if min(current.values(), default=too_far) > limit:
            return False
        previous, earlier = current, previous
    return previous.get(len(name), too_far) <= limit


def build_fuzzy_name_matcher(pattern, case_sensitive):
    def canonical(text):
        text = unicodedata.normalize("NFC", text)
        return text if case_sensitive else text.lower()

    if "/" in pattern or (WINDOWS and "\\" in pattern):
        raise ValueError(_tr("--fuzzy-name erwartet einen Namen ohne Pfadtrenner",
                             "--fuzzy-name requires a name without path separators"))
    normalized = canonical(pattern)
    if not 3 <= len(normalized) <= 128:
        raise ValueError(_tr("--fuzzy-name braucht je Begriff 3 bis 128 Zeichen",
                             "--fuzzy-name requires 3 to 128 characters per term"))
    limit = 1 if len(normalized) < 8 else 2
    with_extension = bool(posixpath.splitext(normalized)[1])

    def matches(name):
        name = canonical(name)
        if not with_extension:
            stem, extension = posixpath.splitext(name)
            if extension and name_within_edits(normalized, stem, limit):
                return True
        return name_within_edits(normalized, name, limit)
    return matches


MAX_PREVIEW_SNIPPETS = 32
MAX_PREVIEW_SNIPPET_CHARS = 256
MAX_PREVIEW_HIT_CHARS = 2048
MAX_PREVIEW_MAPPING_CHARS = 65536
MAX_PREVIEW_TOTAL_BYTES = 8 * 1024 * 1024
PREVIEW_CONTEXT_CHARS = 48
PREVIEW_CAPTURE_SECONDS = 0.1


def source_generation(path=None, status=None, descriptor=None):
    try:
        if WINDOWS:
            if descriptor is not None:
                changed_ns = windows_change_time(descriptor)
            elif path is not None:
                # Fakten und ChangeTime stammen auch für den Pfad aus einem
                # einzigen Handle. os.stat() liefert st_ctime als Erstellungszeit.
                handle = open_windows_disk_handle(path, access=0x80, flags=0x02000000)
                descriptor = windows_descriptor(handle)
                try:
                    return source_generation(descriptor=descriptor)
                finally:
                    os.close(descriptor)
            else:
                changed_ns = status.st_ctime_ns
        if status is None:
            status = os.fstat(descriptor) if descriptor is not None else os.stat(path)
        if WINDOWS and not status.st_ino:
            return None
    except (OSError, ArchiveReadError):
        return None
    return dict(device=str(status.st_dev), inode=str(status.st_ino),
                size=str(status.st_size), modifiedNS=str(status.st_mtime_ns),
                changedNS=str(changed_ns if WINDOWS else status.st_ctime_ns))


def original_normalized_span(raw, canonical, start, end):
    # NFD trägt die Herkunft auch über kanonische Umordnung und Hangul hinweg.
    # Präfix-NFC je Zeichen wäre quadratisch; dieser Weg bleibt begrenzt linear/loglinear.
    mapped, tail = [], []
    for index, char in enumerate(raw):
        for part in unicodedata.normalize("NFD", char):
            if unicodedata.combining(part):
                tail.append((part, index))
            else:
                mapped.extend(sorted(tail, key=lambda item: unicodedata.combining(item[0])))
                tail.clear()
                mapped.append((part, index))
    mapped.extend(sorted(tail, key=lambda item: unicodedata.combining(item[0])))
    left = len(unicodedata.normalize("NFD", canonical[:start]))
    right = len(unicodedata.normalize("NFD", canonical[:end]))
    if left == right:
        point = mapped[left][1] if left < len(mapped) else len(raw)
        return point, point
    origins = [item[1] for item in mapped[left:right]]
    return (min(origins), max(origins) + 1) if origins else None


def preview_match_span(matcher, raw, after=0):
    spec = getattr(matcher, "preview_spec", None)
    if spec is None or len(raw) > MAX_PREVIEW_MAPPING_CHARS:
        return None
    pattern, regex, sensitive, exact, literal, wildcards = spec
    if regex:
        compiled = re.compile(pattern, 0 if sensitive else re.IGNORECASE)
        match = (compiled.fullmatch(raw) if after == 0 else None) if exact else compiled.search(raw, after)
        return None if match is None else match.span()
    canonical = unicodedata.normalize("NFC", raw)
    target = canonical if sensitive else canonical.lower()
    needle = pattern if sensitive else pattern.lower()
    prefix = unicodedata.normalize("NFC", raw[:after])
    offset = len(prefix if sensitive else prefix.lower())
    if exact and after:
        return None
    if wildcards and not literal and "*" in needle:
        parts = re.split(r"\*+", needle)
        start = 0 if exact and target.startswith(parts[0]) else target.find(parts[0], offset)
        if start < 0 or (exact and start != 0):
            return None
        end = start + len(parts[0])
        for index, part in enumerate(parts[1:], 1):
            position = (len(target) - len(part) if exact and index == len(parts) - 1
                        else target.find(part, end + 1))
            if position < end + 1 or not target.startswith(part, position):
                return None
            end = position + len(part)
    elif exact:
        if target != needle:
            return None
        start, end = 0, len(target)
    elif not literal and not wildcards and any(char in needle for char in "*?["):
        match = re.compile(fnmatch.translate(pattern), 0 if sensitive else re.IGNORECASE).match(canonical)
        if match is None:
            return None
        start, end = match.span()
        sensitive = True
    else:
        start = target.find(needle, offset)
        if start < 0:
            return None
        end = start + len(needle)
    if not sensitive:
        origins = [index for index, char in enumerate(canonical) for _ in char.lower()]
        if len(origins) != len(target):
            return None
        if start == end:
            start = end = origins[start] if start < len(origins) else len(canonical)
        else:
            start, end = origins[start], origins[end - 1] + 1
    if canonical == raw:
        return start, end
    return original_normalized_span(raw, canonical, start, end)


def content_snippet(number, raw, complete, span, limit=MAX_PREVIEW_SNIPPET_CHARS, context=PREVIEW_CONTEXT_CHARS):
    start, end = span if span is not None else (0, 0)
    left = max(0, start - context)
    right = min(len(raw), left + limit, max(start + 1, end) + context)
    text = raw[left:right]
    binding = "excerptUTF16" if span is not None else "unavailable"
    snippet = dict(line=number, text=text, positionBinding=binding,
                   prefixTruncated=left > 0 or not complete,
                   suffixTruncated=right < len(raw) or not complete,
                   excerptSHA256=hashlib.sha256(text.encode("utf-8")).hexdigest())
    if span is not None:
        snippet.update(location=len(raw[left:start].encode("utf-16-le")) // 2,
                       length=len(raw[start:min(end, right)].encode("utf-16-le")) // 2,
                       matchTruncated=end > right)
    return snippet


class ContentPreviewCapture:
    def __init__(self, probe):
        self.probe = probe
        self.snippets = {}
        self.chars = 0
        self.spent = 0.0
        self.changed = False

    def record(self, matcher, number, raw, complete):
        if matcher in self.snippets:
            return
        if len(self.snippets) >= MAX_PREVIEW_SNIPPETS or self.chars >= MAX_PREVIEW_HIT_CHARS \
                or self.spent >= PREVIEW_CAPTURE_SECONDS:
            return
        started = time.monotonic()
        span = preview_match_span(matcher, raw)
        limit = min(MAX_PREVIEW_SNIPPET_CHARS, MAX_PREVIEW_HIT_CHARS - self.chars)
        snippet = content_snippet(number, raw, complete, span, limit)
        position = getattr(self.probe, "document_position", None)
        if position is not None:
            snippet["documentPosition"] = position
        self.snippets[matcher] = snippet
        self.chars += len(snippet["text"])
        self.spent += time.monotonic() - started

    def finish(self):
        probe = self.probe
        search = probe.search
        expected = probe.preview_generation
        wanted = []
        if search.text_mode == "content":
            wanted.extend((matcher, {"termIndex": index + 1, "label": json_safe_text(term[:128])})
                          for index, (matcher, term) in enumerate(zip(search.matchers, search.terms)))
        evidence = {item["id"] for item in probe.criteria_evidence or []
                    if item.get("field") == "content" and not item.get("negated")}
        if search.options.criteria_query is not None:
            wanted.extend((condition.matcher, {"criterionID": condition.identifier,
                                               "label": json_safe_text(condition.value[:128])})
                          for condition in search.options.criteria_query.conditions
                          if isinstance(condition, ContentCondition) and condition.identifier in evidence)
        if not wanted:
            return dict(schemaVersion=1, status="noContentEvidence", snippets=[], omitted=0)
        if self.changed or expected is None or source_generation(probe.filesystem_path) != expected:
            return dict(schemaVersion=1, status="sourceChanged", snippets=[], omitted=len(wanted))
        snippets = []
        for matcher, identity in wanted[:MAX_PREVIEW_SNIPPETS]:
            if matcher in self.snippets:
                snippet = dict(self.snippets[matcher], **identity)
                spec = matcher.preview_spec
                if not any(0xD800 <= ord(char) <= 0xDFFF for char in spec[0]):
                    snippet["query"] = dict(pattern=spec[0], regex=spec[1], caseSensitive=spec[2],
                                           exact=spec[3], literalWildcards=spec[4], encoding=search.options.text_encoding)
                    if search.options.document_mode:
                        snippet["query"]["documentReader"] = next(reader for reader, encoding in DOCUMENT_READERS.items() if encoding == probe.decoder_info.get("decoder"))
                if probe.decoder_info.get("hadReplacement"):
                    snippet["positionBinding"] = "invalidDecoding"
                    snippet.pop("location", None)
                    snippet.pop("length", None)
                snippets.append(snippet)
        return dict(schemaVersion=1, status="ready" if snippets else "noContentEvidence",
                    sourceGeneration=expected, contentEncoding=probe.decoder_info.get("decoder"),
                    snippets=snippets, omitted=max(0, len(wanted) - len(snippets)),
                    archiveLimits=dict(memberBytes=min(search.archive_budget.maximum_member, DEFAULT_MAX_ARCHIVE_MEMBER_BYTES),
                                       totalBytes=min(search.archive_budget.maximum_total, DEFAULT_MAX_ARCHIVE_TOTAL_BYTES),
                                       ratio=min(search.archive_budget.maximum_ratio, DEFAULT_MAX_ARCHIVE_RATIO)))



PREVIEW_LOAD_BYTES = 64 * 1024 * 1024
PREVIEW_LOAD_SECONDS = 3.0
PREVIEW_REQUEST_BYTES = 128 * 1024


class PreviewLoadLimit(Exception):
    pass


def has_schema_version(value: Any, versions: tuple[int, ...]) -> bool:
    return (isinstance(value, dict)
            and type(value.get("schemaVersion")) is int
            and value["schemaVersion"] in versions)


def unwrap_hit(record):
    if isinstance(record, dict) and record.get("type") == "hitV2":
        if set(record) != {"type", "schemaVersion", "hit"} or not has_schema_version(record, (2,)):
            raise ValueError(_tr("ungültiger Treffertransport", "invalid hit envelope"))
        record = record["hit"]
    if not isinstance(record, dict):
        raise ValueError(_tr("Treffer muss ein Objekt sein", "hit must be an object"))
    return record


def hit_filesystem_path(record):
    record = unwrap_hit(record)
    visible = record.get("filesystemPath")
    if not isinstance(visible, str) or not visible or "\0" in visible:
        raise ValueError(_tr("ungültiger Dateisystempfad", "invalid filesystem path"))
    raw = record.get("filesystemPathBytes")
    if raw is None:
        return visible
    if not isinstance(raw, str):
        raise ValueError(_tr("ungültige rohe Pfadidentität", "invalid raw path identity"))
    try:
        value = base64.b64decode(raw, validate=True)
    except (ValueError, TypeError):
        raise ValueError(_tr("ungültige rohe Pfadidentität", "invalid raw path identity")) from None
    if not value or b"\0" in value or base64.b64encode(value).decode("ascii") != raw:
        raise ValueError(_tr("ungültige rohe Pfadidentität", "invalid raw path identity"))
    try:
        path = os.fsdecode(value)
    except UnicodeError:
        raise ValueError(_tr("ungültige rohe Pfadidentität", "invalid raw path identity")) from None
    if os.fsencode(path) != value or json_safe_text(path) != visible:
        raise ValueError(_tr("Pfadanzeige widerspricht der rohen Identität",
                             "display path conflicts with raw identity"))
    return path


@dataclass(frozen=True)
class PreviewReplayRequest:
    hit: dict[str, Any]
    actual_path: str
    path: str
    expected: dict[str, str]
    leaf_expected: dict[str, str]
    original: dict[str, Any]
    query: dict[str, Any]
    encoding: str
    requested_encoding: str
    document_reader: Optional[str]
    index: int
    occurrence: int
    context: bool


def parse_preview_replay_request(request: Any) -> PreviewReplayRequest:
    if not has_schema_version(request, (1, 2)):
        raise ValueError(_tr("Nachladeauftrag braucht Schema 1/2",
                             "preview reload request requires schema 1 or 2"))
    hit = unwrap_hit(request.get("hit"))
    if not isinstance(hit, dict) or not isinstance(hit.get("filesystemPath"), str) \
            or not isinstance(hit.get("archiveMembers"), list) or hit.get("isDirectory") is not False:
        raise ValueError(_tr("ungültige Trefferidentität", "invalid hit identity"))
    actual_path = hit_filesystem_path(hit)
    preview = hit.get("contentPreview")
    if not isinstance(preview, dict) or preview.get("status") != "ready":
        raise ValueError(_tr("kein positiver Vorschaubeleg", "no positive preview evidence"))
    snippets = preview.get("snippets")
    if not isinstance(snippets, list) or len(snippets) > 32:
        raise ValueError(_tr("ungültige Belegliste", "invalid evidence list"))
    index = request.get("queryIndex")
    occurrence = request.get("occurrence")
    if type(index) is not int or not 0 <= index < len(snippets) \
            or type(occurrence) is not int or not 0 <= occurrence <= 1000000:
        raise ValueError(_tr("ungültige Fundnummer oder Inhaltsbedingung",
                             "invalid occurrence index or content query index"))
    original = snippets[index]
    if not isinstance(original, dict):
        raise ValueError(_tr("ungültiger Inhaltsbeleg", "invalid content evidence"))
    query = original.get("query")
    if not isinstance(query, dict):
        raise ValueError(_tr("Mustervertrag fehlt", "pattern contract missing"))
    pattern = query.get("pattern")
    if not isinstance(pattern, str) or not pattern or len(pattern) > 65536:
        raise ValueError(_tr("kein fortsetzbarer positiver Inhaltsbeleg",
                             "no continuable positive content evidence"))
    for key in ("regex", "caseSensitive", "exact", "literalWildcards"):
        if type(query.get(key)) is not bool:
            raise ValueError(_tr("ungültige Musteroption", "invalid pattern option"))
    encoding = preview.get("contentEncoding")
    document_reader = query.get("documentReader")
    if document_reader is not None and not isinstance(document_reader, str):
        raise ValueError(_tr("unbekannter Dokumentleser", "unknown document reader"))
    replay_pptx_ocr = document_reader in PPTX_OCR_READERS
    document = document_reader in DOCUMENT_READERS
    if replay_pptx_ocr and document_reader != PPTX_OCR_READER:
        raise ValueError(_tr("Originaler PPTX-OCR-Leser ist auf dieser Plattform nicht verfügbar",
                             "original PPTX OCR reader is not available on this platform"))
    if (document_reader in PLATFORM_DOCUMENT_READERS
            and document_reader not in (PDF_READER, PDF_OCR_READER, IMAGE_OCR_READER)):
        raise ValueError(_tr("Originaler Dokument-/OCR-Leser ist auf dieser Plattform nicht verfügbar",
                             "original document/OCR reader is not available on this platform"))
    if document_reader is not None and not document:
        raise ValueError(_tr("unbekannter Dokumentleser", "unknown document reader"))
    if not isinstance(encoding, str) or (encoding != DOCUMENT_READERS[document_reader] if document else encoding not in TEXT_ENCODINGS):
        raise ValueError(_tr("ungültiger tatsächlicher Decoder", "invalid effective decoder"))
    requested_encoding = query.get("encoding", encoding)
    if not isinstance(requested_encoding, str) or (requested_encoding not in TEXT_ENCODINGS and requested_encoding != "auto"):
        raise ValueError(_tr("ungültige angeforderte Kodierung", "invalid requested encoding"))
    path = request.get("filePath")
    if request["schemaVersion"] == 2:
        if "filePathBytes" not in request:
            raise ValueError(_tr("Nachladeauftrag Schema 2 braucht POSIX-Blattbytes",
                                 "preview reload request schema 2 requires POSIX leaf path bytes"))
        path = hit_filesystem_path(dict(filesystemPath=path, filesystemPathBytes=request["filePathBytes"]))
    elif "filePathBytes" in request:
        raise ValueError(_tr("POSIX-Blattbytes brauchen Nachladeschema 2",
                             "POSIX leaf path bytes require preview reload schema 2"))
    if not isinstance(path, str) or not path:
        raise ValueError(_tr("Blattdatei fehlt", "leaf file missing"))
    expected = preview.get("sourceGeneration")
    leaf_expected = request.get("fileGeneration")
    if not isinstance(expected, dict) or not isinstance(leaf_expected, dict):
        raise ValueError(_tr("Quellengeneration fehlt", "source generation missing"))
    if not hit["archiveMembers"] and os.path.abspath(path) != os.path.abspath(actual_path):
        raise ValueError(_tr("Blattdatei passt nicht zum Treffer",
                             "leaf file does not match the hit"))
    return PreviewReplayRequest(hit, actual_path, path, expected, leaf_expected, original, query,
                                encoding, requested_encoding, document_reader, index, occurrence,
                                request.get("context") is True)


def load_content_preview(request, local_only=False):
    """Lädt einen Beleg mit eigener Frist, ohne fremde Alarmzustände zu ändern."""
    if (not WINDOWS and threading.current_thread() is threading.main_thread()
            and signal.SIGALRM not in signal.pthread_sigmask(signal.SIG_BLOCK, ())
            and signal.getsignal(signal.SIGALRM) == signal.SIG_DFL
            and signal.getitimer(signal.ITIMER_REAL) == (0.0, 0.0)):
        return replay_content_preview(request, local_only)
    return preview_in_worker(request, local_only)


def preview_in_worker(request, local_only):
    try:
        payload = json.dumps(request, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    except UnicodeEncodeError:
        payload = json.dumps(request, ensure_ascii=True, separators=(",", ":")).encode("ascii")
    if len(payload) > PREVIEW_REQUEST_BYTES:
        raise ValueError(_tr("Nachladeauftrag ist größer als 128 KiB",
                             "preview reload request exceeds 128 KiB"))
    entry = ('import runpy, sys; runpy.run_path(sys.argv[1])'
             '["_preview_worker_entry"](sys.argv[2] == "1")')
    command = [sys.executable, "-I", "-B", "-c", entry, os.path.abspath(__file__), str(int(local_only))]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, start_new_session=not WINDOWS,
                          **HELPER_PROCESS_OPTIONS) as process:
        try:
            stdout, stderr = process.communicate(payload, timeout=PREVIEW_LOAD_SECONDS + 2)
        except subprocess.TimeoutExpired:
            raise ValueError(_tr("Nachladen im Hilfsprozess hat die Zeitgrenze überschritten",
                                 "preview reload helper process timed out")) from None
        finally:
            if process.poll() is None:
                try:
                    if WINDOWS:
                        process.kill()
                    else:
                        os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
    if process.returncode != 0:
        raise RuntimeError(_tr("Nachladen im Hilfsprozess fehlgeschlagen: ",
                               "preview reload helper process failed: ")
                           + stderr.decode("utf-8", "replace").strip())
    ok, value = json.loads(stdout)
    if not ok:
        raise ValueError(value)
    return value


def _preview_worker_entry(local_only):
    use_locale_independent_streams()
    try:
        payload = sys.stdin.buffer.read(PREVIEW_REQUEST_BYTES + 1)
        if len(payload) > PREVIEW_REQUEST_BYTES:
            raise ValueError(_tr("Nachladeauftrag ist größer als 128 KiB",
                                 "preview reload request exceeds 128 KiB"))
        # exec() übernimmt die Signalmaske des aufrufenden Threads.
        if not WINDOWS:
            signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGALRM})
        with local_content_policy(local_only):
            result = replay_content_preview(json.loads(payload), local_only)
        reply = (True, result)
    except (ValueError, OSError, UnicodeError, re.error, RecursionError) as error:
        reply = (False, str(error))
    write_output(json.dumps(reply))


def replay_content_preview(request, local_only=False):
    """Gezieltes Wiederlesen eines bereits gewählten Blatts, keine Suche im Baum.

    Die Fortsetzungsmarke ist eine Fundnummer pro Muster/Quellengeneration.
    Sie ist kein Byteoffset: Auch Decoder und künftige Dokumentleser können
    denselben Vertrag bedienen. Wiederlesen bleibt pro Auftrag gedeckelt.
    """
    replay = parse_preview_replay_request(request)
    hit, path, actual_path = replay.hit, replay.path, replay.actual_path
    expected, leaf_expected = replay.expected, replay.leaf_expected
    encoding, requested_encoding = replay.encoding, replay.requested_encoding
    index, occurrence, context = replay.index, replay.occurrence, replay.context
    original, query = replay.original, replay.query
    preview = hit["contentPreview"]
    original_position = original.get("documentPosition")
    document_reader = replay.document_reader
    replay_pptx_ocr = document_reader in PPTX_OCR_READERS
    document = document_reader in DOCUMENT_READERS
    pattern = query["pattern"]
    matcher = build_matcher(pattern, query["regex"], query["caseSensitive"],
                            query["exact"], query["literalWildcards"], True)
    result = dict(hit)
    state = dict(queryIndex=index, occurrence=occurrence, reason="end", contextLines=[])
    updated = dict(schemaVersion=1, status="ready", sourceGeneration=expected,
                   contentEncoding=encoding, snippets=[], omitted=0, navigation=state)
    result["contentPreview"] = updated
    def unchanged():
        return source_generation(actual_path) == expected and source_generation(path) == leaf_expected
    def changed():
        updated.update(status="sourceChanged", snippets=[])
        state.update(reason="sourceChanged", contextLines=[])
    if local_only:
        reason = local_content_reason(actual_path) or local_content_reason(path)
        if reason is not None:
            updated.update(status="noContentEvidence", snippets=[])
            state.update(reason="documentUnavailable", documentMessage=report_reason_label(reason))
            return result
    if not unchanged():
        changed()
        return result
    deadline = time.monotonic() + PREVIEW_LOAD_SECONDS
    read_bytes = 0
    info = {}
    before = []
    found = None
    count = 0
    last_line, base, previous_length, last_end = None, 0, 0, -1
    overlap = min(32768, max(1024, len(pattern) * 3))
    def context_line(number, raw, complete, position=None):
        text = raw[:256]
        item = dict(line=number, text=text, truncated=len(raw) > 256 or not complete,
                    excerptSHA256=hashlib.sha256(text.encode("utf-8")).hexdigest())
        if position is not None:
            item["documentPosition"] = position
        return item
    def chunks(handle):
        nonlocal read_bytes
        while True:
            if time.monotonic() >= deadline or read_bytes >= PREVIEW_LOAD_BYTES:
                raise PreviewLoadLimit()
            chunk = handle.read(min(8192, PREVIEW_LOAD_BYTES - read_bytes))
            if not chunk:
                return
            read_bytes += len(chunk)
            yield chunk
    def expired(signum, frame):
        raise PreviewLoadLimit()
    reader = None
    pieces = None
    snapshots = contextlib.ExitStack()
    alarm = start_deadline_alarm(deadline, expired)
    try:
        with open_regular_file(path) as handle:
            if source_generation(descriptor=handle.fileno()) != leaf_expected:
                changed()
                return result
            # Reine Enthält-Muster können auch minifizierte Zeilen stückweise
            # belegen. Verankerte Muster behalten die Grenzen der normalen Suche.
            substring = getattr(matcher, "substring_only", False)
            options = dict(max_line_chars=32768 if substring else None,
                           overlap_chars=overlap if substring else None)
            if document:
                read_bytes = os.fstat(handle.fileno()).st_size
                if read_bytes > DOCUMENT_BYTES:
                    raise PreviewLoadLimit()
                if replay_pptx_ocr or document_reader in PACKAGE_QUERY_READERS:
                    limits = preview.get("archiveLimits", {})
                    if not isinstance(limits, dict) or any(type(limits.get(key, default)) not in (int, float) or
                            not math.isfinite(limits.get(key, default)) or limits.get(key, default) <= 0
                            for key, default in (("memberBytes", DEFAULT_MAX_ARCHIVE_MEMBER_BYTES),
                                                 ("totalBytes", DEFAULT_MAX_ARCHIVE_TOTAL_BYTES),
                                                 ("ratio", DEFAULT_MAX_ARCHIVE_RATIO))):
                        raise ValueError(_tr("ungültige Archivgrenzen", "invalid archive limits"))
                    budget = ArchiveBudget(
                        min(DEFAULT_MAX_ARCHIVE_MEMBER_BYTES, limits.get("memberBytes", DEFAULT_MAX_ARCHIVE_MEMBER_BYTES)),
                        min(DEFAULT_MAX_ARCHIVE_TOTAL_BYTES, limits.get("totalBytes", DEFAULT_MAX_ARCHIVE_TOTAL_BYTES)),
                        min(DEFAULT_MAX_ARCHIVE_RATIO, limits.get("ratio", DEFAULT_MAX_ARCHIVE_RATIO)))
                    if replay_pptx_ocr:
                        reader = PPTXTextReader(budget, OCRTextReader(find_ocr_helper()))
                        # Die erste Fundstelle hat einen eigenen Lokator. Weitere
                        # Fundnummern brauchen den lückenlos gelesenen Strom.
                        def require_projection(reason):
                            if reason not in ("ocrProjection", "ocrNoText") and (occurrence > 0 or found is not None):
                                raise DocumentReadError(reason)
                        reader.on_issue = require_projection
                    else:
                        reader = PACKAGE_QUERY_READERS[document_reader](budget)
                elif document_reader == PDF_OCR_READER:
                    reader = PDFOCRTextReader(find_pdf_helper())
                elif document_reader == IMAGE_OCR_READER:
                    reader = OCRTextReader(find_ocr_helper())
                else:
                    reader = PDFTextReader(find_pdf_helper())
                reader_path = path
                if _windows_local_only.get():
                    temporary = snapshots.enter_context(open_document_temporary(os.path.splitext(path)[1]))
                    copy_helper_stream(handle, temporary, DOCUMENT_BYTES, deadline)
                    reader_path = finish_document_temporary(temporary)
                pieces = document_line_pieces(reader, reader_path, deadline, **options)
                info["decoder"] = encoding
            else:
                pieces = ((number, raw, complete, ends_line, None) for number, raw, complete, ends_line in
                    iter_line_pieces(chunks(handle), text_encoding=requested_encoding, decoder_info=info, **options))
            for number, raw, complete, ends_line, position in pieces:
                bound_reader = document_reader in FINGERPRINTED_DOCUMENT_READERS
                if document_reader in FINGERPRINTED_PPTX_OCR_READERS and position.get("kind") == "pptxOCR":
                    bound_reader = isinstance(original_position, dict) and original_position.get("kind") == "pptxOCR"
                if bound_reader and (not isinstance(original_position, dict) or original_position.get("readerFingerprint") != position.get("readerFingerprint")):
                    raise DocumentReadError("documentReaderChanged")
                if time.monotonic() >= deadline:
                    raise PreviewLoadLimit()
                if found is not None:
                    if number != found["line"] and len(state["contextLines"]) < 6:
                        state["contextLines"].append(context_line(number, raw, complete, position))
                    if len(state["contextLines"]) >= len(before) + 3:
                        break
                    continue
                if last_line != number:
                    base, last_end = 0, -1
                else:
                    base += previous_length - min(previous_length, overlap if substring else LINE_OVERLAP_CHARS)
                last_line, previous_length = number, len(raw)
                if (not complete and not substring) or len(raw) > MAX_PREVIEW_MAPPING_CHARS:
                    state["reason"] = "positionLimit"
                    break
                stable_end = len(raw)
                if substring and not ends_line:
                    canonical = unicodedata.normalize("NFC", raw)
                    prefix, tail = normalized_parts(raw)
                    stable_end = (len(prefix) if canonical == raw else
                                  original_normalized_span(raw, canonical, len(prefix), len(canonical))[0])
                after = 0
                at_original_position = True
                if replay_pptx_ocr and count == 0:
                    # Konfidenz und Bildregion sind keine Ortskennung.
                    at_original_position = isinstance(original_position, dict) and all(
                        original_position.get(key) == value for key, value in position.items()
                        if key not in ("confidence", "region"))
                while after <= len(raw) and (occurrence > 0 or at_original_position):
                    if time.monotonic() >= deadline:
                        raise PreviewLoadLimit()
                    span = preview_match_span(matcher, raw, after)
                    if span is None:
                        break
                    start, end = span
                    if end > stable_end:
                        break
                    after = max(end, start + 1)
                    if base + start < last_end:
                        continue
                    last_end = base + max(end, start + 1)
                    if not at_original_position:
                        raise DocumentReadError("documentReaderChanged")
                    if count < occurrence:
                        count += 1
                        continue
                    found = dict(original, **content_snippet(number, raw, complete, span,
                                                               context=120 if context else PREVIEW_CONTEXT_CHARS))
                    if position is not None:
                        found["documentPosition"] = position
                    updated["snippets"] = [found]
                    state["reason"] = "ready"
                    if context:
                        state["contextLines"] = list(before)
                    break
                if found is not None and not context:
                    break
                if found is None and len(raw) - stable_end > overlap:
                    state["reason"] = "positionLimit"
                    break
                if found is None and ends_line:
                    before.append(context_line(number, raw, complete, position))
                    before = before[-3:]
            if replay_pptx_ocr and count == 0 and found is None and state["reason"] == "end":
                raise DocumentReadError("documentReaderChanged")
            if source_generation(descriptor=handle.fileno()) != leaf_expected:
                changed()
    except PreviewLoadLimit:
        state["reason"] = "readLimit"
    except ArchiveLimitError:
        state.update(reason="documentUnavailable", documentReason="documentLimit", documentMessage=report_reason_label("documentLimit"))
    except DocumentReadError as err:
        if err.reason == "documentSourceChanged":
            changed()
        elif not (replay_pptx_ocr and err.reason == "ocrNoText" and found is not None):
            state.update(reason="documentUnavailable", documentReason=err.reason, documentMessage=str(err))
    finally:
        stop_deadline_alarm(alarm)
        try:
            if pieces is not None:
                pieces.close()
        finally:
            try:
                if isinstance(reader, PDFTextReader):
                    reader.close()
                elif isinstance(reader, PPTXTextReader) and reader.ocr_reader is not None:
                    reader.ocr_reader.close()
            finally:
                try:
                    snapshots.close()
                finally:
                    restore_deadline_alarm(alarm)
    state["readBytes"] = read_bytes
    if info.get("decoder", encoding) != encoding:
        raise ValueError(_tr("Decoder stimmt nicht mehr mit dem Beleg überein",
                             "decoder no longer matches the recorded evidence"))
    if info.get("hadReplacement") and found is not None:
        found["positionBinding"] = "invalidDecoding"
        found.pop("location", None); found.pop("length", None)
    if not unchanged():
        changed()
    # Ein leeres Ergebnis ist keine neue Trefferentscheidung. Es meldet nur
    # das Ende/die Grenze des angeforderten Belegstroms.
    if not updated["snippets"] and updated["status"] == "ready":
        updated["status"] = "noContentEvidence"
    return result

def _build_matcher(pattern, use_regex, case_sensitive, exact=False,
                   literal_wildcards=False, text_wildcards=False):
    """Baut den Matcher: Regex, Namens-Glob oder Text mit Sternplatzhaltern.

    Inhalt und Metadaten suchen * wie fastra innerhalb einer Zeile
    (mindestens ein Zeichen); andere Sonderzeichen sind wörtlich.
    Namen behalten Ganznamen-Globs. --literal-wildcards unterdrückt beide
    Platzhalterarten. --exact verlangt immer das gesamte Ziel.
    """
    flags = 0 if case_sensitive else re.IGNORECASE

    if use_regex:
        # Ungültige Regexes fängt main() ab und meldet sie als Fehler.
        compiled = re.compile(pattern, flags)
        if exact:
            return lambda text: compiled.fullmatch(text) is not None
        return lambda text: compiled.search(text) is not None

    if text_wildcards and not literal_wildcards and "*" in pattern:
        parts = re.split(r"\*+", pattern if case_sensitive else pattern.lower())

        def matches_line(text):
            # Früheste feste Teile lassen für alle folgenden Teile den
            # größten Rest frei. str.find läuft in C; kein Regex-Backtracking
            # bei langen Abständen oder einem fehlenden letzten Teil.
            if exact:
                if not text.startswith(parts[0]):
                    return False
                position = len(parts[0])
            else:
                start = text.find(parts[0])
                if start < 0:
                    return False
                position = start + len(parts[0])
            for index, part in enumerate(parts[1:], 1):
                if exact and index == len(parts) - 1:
                    start = len(text) - len(part)
                    return start >= position + 1 and text.endswith(part)
                start = text.find(part, position + 1)
                if start < 0:
                    return False
                position = start + len(part)
            return True

        def wildcard_matcher(text):
            if not case_sensitive:
                text = text.lower()
            if exact:
                return (not text or (len(text.splitlines()) == 1
                                     and text[-1] not in LINE_BREAKS)) and matches_line(text)
            return any(matches_line(line) for line in text.splitlines())

        return wildcard_matcher

    if not literal_wildcards and not text_wildcards and any(char in pattern for char in "*?["):
        # fnmatch.translate macht aus dem Glob-Muster einen Regex,
        # der den kompletten String matchen muss.
        compiled = re.compile(fnmatch.translate(pattern), flags)
        return lambda text: compiled.match(text) is not None

    if exact:
        if case_sensitive:
            return lambda text: text == pattern
        lowered_exact = pattern.lower()
        return lambda text: text.lower() == lowered_exact

    # Nur der reine „enthält"-Test darf auf einem BRUCHSTÜCK einer Zeile
    # laufen (siehe match_content und MAX_LINE_CHARS): Ein Teilstring bleibt
    # ein Teilstring, egal wo die Zeile zerschnitten wird. Bei --regex, bei
    # Glob-Mustern und bei --exact gilt das nicht — sie sind am Zeilenanfang
    # oder -ende verankert und träfen auf einem Bruchstück falsch.
    if case_sensitive:
        matcher = lambda text: pattern in text        # noqa: E731
    else:
        lowered_pattern = pattern.lower()
        matcher = lambda text: lowered_pattern in text.lower()  # noqa: E731
    matcher.substring_only = True
    return matcher


class _GermanHelpFormatter(argparse.HelpFormatter):
    def _format_usage(self, usage, actions, groups, prefix):
        if prefix is None:
            prefix = "Aufruf: "
        if usage is not None:
            usage = usage.lstrip(" ")
        return super()._format_usage(usage, actions, groups, prefix)


class FavenioArgumentParser(argparse.ArgumentParser):
    """Auch argparse-Fehler tragen das gemeinsame stderr-Präfix der Apps.

    Die normale Usage bleibt für die CLI erhalten. Den konkreten Grund
    lesen beide Frontends über SearchDiagnostics aus der folgenden Zeile."""

    def __init__(self, *args, **kwargs):
        if _is_german() and "formatter_class" not in kwargs:
            kwargs["formatter_class"] = _GermanHelpFormatter
        super().__init__(*args, **kwargs)
        if _is_german():
            self._positionals.title = "Positionsargumente"
            self._optionals.title = "Optionen"

    def error(self, message):
        # argparse liefert seine eigenen Diagnosen je nach Python-Installation
        # auf Englisch. Nur die bekannten Rahmen übersetzen, Eingaben erhalten.
        if _is_german():
            if message.startswith("unrecognized arguments: "):
                message = "Unbekannte Argumente: " + message.split(": ", 1)[1]
            elif message.startswith("ambiguous option: "):
                message = "Mehrdeutige Option: " + message.split(": ", 1)[1].replace(
                    " could match ", " – mögliche Optionen: ", 1)
            elif message.startswith("argument "):
                option, _, detail = message[len("argument "):].partition(": ")
                if detail == "expected one argument":
                    detail = "erwartet einen Wert"
                elif detail.startswith("not allowed with argument "):
                    detail = "nicht kombinierbar mit " + detail[len("not allowed with argument "):]
                elif detail.startswith("invalid choice: "):
                    choice = detail[len("invalid choice: "):]
                    value, separator, options = choice.rpartition(" (choose from ")
                    detail = "ungültige Auswahl: " + (value + " (zulässig: " + options if separator else choice)
                elif detail.startswith("ignored explicit argument "):
                    detail = "unerwarteter Wert " + detail[len("ignored explicit argument "):]
                else:
                    detail = re.sub(r"^invalid \w+ value: ", "ungültiger Wert: ", detail)
                message = "Argument " + option + ": " + detail
        self.print_usage(sys.stderr)
        self.exit(2, "%s%s\n" % (_error_prefix(), message))


def byte_size(value):
    """Ganze nichtnegative Bytezahl; Binäreinheiten sind ausdrücklich benannt."""
    match = re.fullmatch(r"([0-9]+)\s*(B|KiB|MiB|GiB|TiB)?", value.strip())
    if match is None:
        raise argparse.ArgumentTypeError(_tr(
            "erwartet eine ganze Zahl ab 0 in Bytes, optional B/KiB/MiB/GiB/TiB "
            "(z. B. 2048 oder '2 KiB')",
            "expected a non-negative integer in bytes, optionally with B/KiB/MiB/GiB/TiB "
            "(e.g. 2048 or '2 KiB')"))
    multipliers = {None: 1, "B": 1, "KiB": 1024, "MiB": 1024 ** 2,
                   "GiB": 1024 ** 3, "TiB": 1024 ** 4}
    try:
        return int(match.group(1)) * multipliers[match.group(2)]
    except ValueError:
        # Neuere Python-Versionen begrenzen die Länge gelesener Ganzzahlen.
        raise argparse.ArgumentTypeError(_tr("Bytezahl ist zu lang",
                                             "byte count is too long")) from None


def file_timestamp(value):
    """ISO-Zeitpunkt mit ausdrücklicher Zone; keine implizite lokale Uhrzeit."""
    text = value.strip()
    syntax = (r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}"
              r"(?::[0-9]{2}(?:\.[0-9]{1,6})?)?"
              r"(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])")
    try:
        if re.fullmatch(syntax, text) is None:
            raise ValueError(_tr("Zeitformat", "time format"))
        # Python 3.9 liest nur drei oder sechs Bruchstellen und versteht
        # +00:00, aber noch kein abschließendes Z. Nach der Syntaxprüfung
        # sind fehlende Bruchstellen eindeutig Nullen, keine Rundung.
        text = re.sub(r"\.([0-9]+)",
                      lambda match: "." + match.group(1).ljust(6, "0"), text)
        parsed = datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))
        return parsed.timestamp()
    except (ValueError, OverflowError):
        raise argparse.ArgumentTypeError(_tr(
            "erwartet einen gültigen ISO-Zeitpunkt mit Z oder Offset "
            "(z. B. 2024-01-01T00:00:00Z oder 2024-01-01T01:00+01:00); "
            "ein Datum ohne Uhrzeit/Zone reicht nicht",
            "expected a valid ISO timestamp with Z or offset "
            "(e.g. 2024-01-01T00:00:00Z or 2024-01-01T01:00+01:00); "
            "a date without time/zone is not sufficient")) from None


def file_timestamp_end(value):
    """Obergrenze eines Zeitfilters (--modified-to, --created-to).

    Die Grenze ist inklusive, und zwar so genau, wie sie genannt wurde:
    Ohne Sekundenbruchteile gehört die ganze genannte Sekunde dazu, ohne
    Sekunden die ganze Minute. Eine Datei mit Änderungszeit 23:59:59,7
    fiel bis 0.34.0 aus `--modified-to …T23:59:59Z` heraus, obwohl die
    Hilfe „inklusive" verspricht — Dateisysteme führen Bruchteile, der
    Nutzer nennt sie nicht. Mit genannten Bruchteilen gilt der Zeitpunkt
    genau."""
    stamp = file_timestamp(value)
    text = value.strip()
    clock = text[11:]                  # hinter dem T: Uhrzeit samt Zone
    if "." in clock:
        return stamp                   # Bruchteile genannt: genau so
    # Die Zone trägt selbst einen Doppelpunkt (+01:00); die Uhrzeit hat
    # dann mit Sekunden drei, ohne zwei. Mit „Z" ist es einer weniger.
    zone_colons = 0 if clock.endswith("Z") else 1
    has_seconds = clock.count(":") - zone_colons >= 2
    # Dateisysteme können feiner als Mikrosekunden auflösen. Eine feste
    # .999999-Grenze verlöre deren letzte Werte: genau vor der Folgegrenze
    # endet stattdessen das inklusive Intervall.
    return math.nextafter(stamp + (1 if has_seconds else 60), -math.inf)


DATE_RANGE_BYTES = 65536
DATE_PRESETS = ("today", "last7CalendarDays", "thisMonth")
UTC_EPOCH = datetime.datetime(1970, 1, 1, tzinfo=datetime.timezone.utc)


@lru_cache(maxsize=1)
def windows_calendar_bindings():
    # Windows 11 liefert die IANA/CLDR-Zonendaten mit der System-ICU.
    library = ctypes.CDLL("icu.dll", winmode=0x800)  # LOAD_LIBRARY_SEARCH_SYSTEM32
    handle, integer = ctypes.c_void_p, ctypes.c_int32
    wide, error = ctypes.c_wchar_p, ctypes.POINTER(integer)
    signatures = {
        "ucal_getCanonicalTimeZoneID": (integer, wide, integer, wide, integer, ctypes.POINTER(ctypes.c_int8), error),
        "ucal_open": (handle, wide, integer, ctypes.c_char_p, integer, error),
        "ucal_close": (None, handle),
        "ucal_setGregorianChange": (None, handle, ctypes.c_double, error),
        "ucal_setAttribute": (None, handle, integer, integer),
        "ucal_clear": (None, handle),
        "ucal_setDateTime": (None, handle, integer, integer, integer, integer, integer, integer, error),
        "ucal_setMillis": (None, handle, ctypes.c_double, error),
        "ucal_getMillis": (ctypes.c_double, handle, error),
        "ucal_get": (integer, handle, integer, error),
    }
    for name, (result, *arguments) in signatures.items():
        function = getattr(library, name)
        function.restype, function.argtypes = result, arguments
    return library


class WindowsCalendarZone:
    def __init__(self, name):
        self.icu = windows_calendar_bindings()
        canonical = ctypes.create_unicode_buffer(256)
        known, error = ctypes.c_int8(), ctypes.c_int32()
        self.icu.ucal_getCanonicalTimeZoneID(name, -1, canonical, len(canonical),
                                             ctypes.byref(known), ctypes.byref(error))
        if error.value > 0 or not known.value:
            raise ValueError(name)
        self.name = canonical.value

    @contextlib.contextmanager
    def calendar(self):
        error = ctypes.c_int32()
        calendar = self.icu.ucal_open(self.name, -1, b"en_US_POSIX", 1, ctypes.byref(error))  # UCAL_GREGORIAN
        try:
            if not calendar or error.value > 0:
                raise ValueError(self.name)
            # datetime verwendet auch vor 1582 den gregorianischen Kalender.
            self.icu.ucal_setGregorianChange(calendar, -8.64e15, ctypes.byref(error))
            if error.value > 0:
                raise ValueError(self.name)
            self.icu.ucal_setAttribute(calendar, 0, 0)  # UCAL_LENIENT = false
            yield calendar
        finally:
            if calendar:
                self.icu.ucal_close(calendar)

    def wall_time(self, stamp):
        with self.calendar() as calendar:
            error = ctypes.c_int32()
            self.icu.ucal_setMillis(calendar, stamp * 1000, ctypes.byref(error))
            offset = (self.icu.ucal_get(calendar, 15, ctypes.byref(error))  # UCAL_ZONE_OFFSET
                      + self.icu.ucal_get(calendar, 16, ctypes.byref(error)))  # UCAL_DST_OFFSET
            if error.value > 0:
                raise ValueError(self.name)
        return (UTC_EPOCH + datetime.timedelta(seconds=stamp, milliseconds=offset)).replace(tzinfo=None)

    def local_candidates(self, wall):
        candidates = {}
        with self.calendar() as calendar:
            for fold, preference in enumerate((1, 0)):  # UCAL_WALLTIME_FIRST, UCAL_WALLTIME_LAST
                error = ctypes.c_int32()
                self.icu.ucal_clear(calendar)
                self.icu.ucal_setAttribute(calendar, 3, preference)  # UCAL_REPEATED_WALL_TIME
                self.icu.ucal_setDateTime(calendar, wall.year, wall.month - 1, wall.day,
                                          wall.hour, wall.minute, wall.second, ctypes.byref(error))
                stamp = self.icu.ucal_getMillis(calendar, ctypes.byref(error)) / 1000
                if error.value <= 0 and self.wall_time(stamp) == wall:
                    candidates[fold] = stamp
        return candidates


def date_json(text):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(_tr("doppeltes JSON-Feld: ", "duplicate JSON field: ") + key)
            result[key] = value
        return result
    if not isinstance(text, str) or len(text.encode("utf-8")) > DATE_RANGE_BYTES:
        raise ValueError(_tr("Datumsauftrag überschreitet 64 KiB",
                             "date request exceeds 64 KiB"))
    return json.loads(text, object_pairs_hook=unique)


class DateRangeResolver:
    """Ein expliziter Laufzeitpunkt für alle Kalenderbereiche eines Auftrags."""

    def __init__(self, reference_time=None, frozen=None):
        if reference_time is not None and not isinstance(reference_time, str):
            raise ValueError(_tr("Laufzeitpunkt muss ein ISO-Text sein",
                                 "reference time must be an ISO string"))
        if reference_time is not None and reference_time != reference_time.strip():
            raise ValueError(_tr("Laufzeitpunkt braucht ISO-Text ohne Rand-Leerraum",
                                 "reference time requires an ISO string without surrounding whitespace"))
        self.reference = None if reference_time is None else file_timestamp(reference_time)
        self.reference_input = reference_time
        self.entries = []
        self.frozen = None if frozen is None else self.read_frozen(date_json(frozen))

    @staticmethod
    def same_instant(value, expected):
        return (type(value) in (int, float) and math.isfinite(value)
                and abs(value - expected) <= max(math.ulp(value), math.ulp(expected)))

    def read_frozen(self, value):
        if (not isinstance(value, dict) or set(value) != {"schemaVersion", "referenceInput", "referenceTime", "referenceISO", "entries"}
                or not has_schema_version(value, (1,))
                or value["referenceInput"] != self.reference_input
                or not isinstance(value["entries"], list) or not 1 <= len(value["entries"]) <= 130):
            raise ValueError(_tr("eingefrorener Datumsbeleg passt nicht zum Laufzeitpunkt oder Schema",
                                 "frozen date resolution does not match reference time or schema"))
        if len(json.dumps(value).encode("utf-8")) > DATE_RANGE_BYTES:
            raise ValueError(_tr("eingefrorener Datumsbeleg überschreitet 64 KiB",
                                 "frozen date resolution exceeds 64 KiB"))
        if self.reference is None:
            if value["referenceTime"] is not None or value["referenceISO"] is not None:
                raise ValueError(_tr("widersprüchlicher Referenzzeitpunkt im Datumsbeleg",
                                     "conflicting reference time in date resolution"))
        elif (not self.same_instant(value["referenceTime"], self.reference)
              or not isinstance(value["referenceISO"], str)
              or value["referenceISO"] != value["referenceISO"].strip()
              or not self.same_instant(file_timestamp(value["referenceISO"]), self.reference)):
            raise ValueError(_tr("widersprüchlicher Referenzzeitpunkt im Datumsbeleg",
                                 "conflicting reference time in date resolution"))
        result = {}
        for entry in value["entries"]:
            if (not isinstance(entry, dict) or set(entry) != {"id", "question", "lowerISO", "upperISO", "lowerEpoch", "upperEpoch", "upperExclusiveISO"}
                    or not isinstance(entry["id"], str) or not 1 <= len(entry["id"].encode("utf-8")) <= 80
                    or entry["id"] in result or not isinstance(entry["question"], dict)):
                raise ValueError(_tr("ungültiger oder doppelter eingefrorener Datumsbereich",
                                     "invalid or duplicate frozen date range"))
            question = entry["question"]
            zone = question.get("timeZone")
            if not isinstance(zone, str) or not zone or len(zone.encode("utf-8")) > 128 or "\0" in zone:
                raise ValueError(_tr("eingefrorener Bereich braucht eine benannte Zeitzone",
                                     "frozen range requires a named time zone"))
            if question.get("kind") == "relative":
                if set(question) != {"kind", "preset", "timeZone"} or question["preset"] not in DATE_PRESETS or self.reference is None:
                    raise ValueError(_tr("ungültige eingefrorene relative Frage",
                                         "invalid frozen relative query"))
            elif question.get("kind") == "fixed":
                if (set(question) != {"kind", "lower", "upper", "timeZone"}
                        or question["lower"] != entry["lowerISO"] or question["upper"] != entry["upperISO"]):
                    raise ValueError(_tr("eingefrorene feste Grenzen passen nicht zur Frage",
                                         "frozen fixed bounds do not match query"))
            else:
                raise ValueError(_tr("unbekannte eingefrorene Datumsfrage",
                                     "unknown frozen date query"))
            for key in ("lowerISO", "upperISO"):
                if not isinstance(entry[key], str) or entry[key] != entry[key].strip():
                    raise ValueError(_tr("ungültiger eingefrorener ISO-Beleg",
                                         "invalid frozen ISO value"))
            lower, upper = file_timestamp(entry["lowerISO"]), file_timestamp_end(entry["upperISO"])
            if (not self.same_instant(entry["lowerEpoch"], lower) or not self.same_instant(entry["upperEpoch"], upper)
                    or entry["lowerEpoch"] > entry["upperEpoch"]):
                raise ValueError(_tr("ISO- und Epochgrenzen widersprechen sich",
                                     "ISO and epoch bounds conflict"))
            if "." in entry["upperISO"][11:]:
                if entry["upperExclusiveISO"] is not None:
                    raise ValueError(_tr("exakter Sekundenbruch hat keine folgende exklusive Grenze",
                                         "exact fractional second has no following exclusive bound"))
            else:
                end = entry["upperExclusiveISO"]
                if (not isinstance(end, str) or end != end.strip()
                        or file_timestamp(end) != math.nextafter(upper, math.inf)
                        or entry["upperEpoch"] != math.nextafter(file_timestamp(end), -math.inf)):
                    raise ValueError(_tr("inklusive und exklusive Obergrenze widersprechen sich",
                                         "inclusive and exclusive upper bounds conflict"))
            result[entry["id"]] = entry
        return result

    def finish(self):
        if self.frozen is not None and set(self.frozen) != {entry["id"] for entry in self.entries}:
            raise ValueError(_tr("eingefrorener Datumsbeleg beschreibt nicht genau alle Datumsbedingungen",
                                 "frozen date resolution does not describe the exact set of date conditions"))

    @staticmethod
    def iso(stamp):
        return (UTC_EPOCH + datetime.timedelta(seconds=stamp)).isoformat().replace("+00:00", "Z")

    @staticmethod
    def zone(name):
        if (not isinstance(name, str) or not name or len(name.encode("utf-8")) > 128
                or "\0" in name):
            raise ValueError(_tr("eine ausdrückliche IANA-Zeitzone ist erforderlich",
                                 "an explicit IANA time zone is required"))
        if WINDOWS and name in ("UTC", "Etc/UTC"):
            return datetime.timezone.utc
        try:
            return ZoneInfo(name)
        except (ZoneInfoNotFoundError, ValueError):
            if WINDOWS:
                try:
                    return WindowsCalendarZone(name)
                except (OSError, ValueError, AttributeError):
                    pass
            raise ValueError(_tr("unbekannte oder nicht verfügbare IANA-Zeitzone: ",
                                 "unknown or unavailable IANA time zone: ") + name) from None

    @staticmethod
    def local_time(text, zone, fold=None):
        if (not isinstance(text, str)
                or re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}", text) is None
                or (fold is not None and (type(fold) is not int or fold not in (0, 1)))):
            raise ValueError(_tr("lokale Kalenderzeit braucht Datum, Uhrzeit mit Sekunden und gegebenenfalls fold 0/1",
                                 "local calendar time requires date, time with seconds, and optional fold 0/1"))
        wall = datetime.datetime.fromisoformat(text)
        if isinstance(zone, WindowsCalendarZone):
            candidates = zone.local_candidates(wall)
        else:
            candidates = {}
            for choice in (0, 1):
                stamp = wall.replace(tzinfo=zone, fold=choice).timestamp()
                back = (UTC_EPOCH + datetime.timedelta(seconds=stamp)).astimezone(zone)
                if back.replace(tzinfo=None) == wall:
                    candidates[choice] = stamp
        if not candidates:
            raise ValueError(_tr("lokale Uhrzeit existiert in dieser Zeitzone nicht: ",
                                 "local time does not exist in this time zone: ") + text)
        if len(set(candidates.values())) > 1 and fold is None:
            raise ValueError(_tr("lokale Uhrzeit ist zweideutig; frühere/spätere Uhrzeit (fold 0/1) ausdrücklich wählen: ",
                                 "local time is ambiguous; choose earlier/later time (fold 0/1) explicitly: ") + text)
        return candidates.get(0 if fold is None else fold, next(iter(candidates.values())))

    def resolve(self, spec, identifier):
        if not isinstance(spec, dict) or not isinstance(spec.get("kind"), str):
            raise ValueError(_tr("Datumsbereich muss ein typisiertes Objekt sein",
                                 "date range must be a typed object"))
        kind = spec["kind"]
        if self.frozen is not None:
            entry = self.frozen.get(identifier)
            if entry is None or entry["question"] != spec:
                raise ValueError(_tr("eingefrorener Datumsbereich passt nicht zur Frage: ",
                                     "frozen date range does not match query: ") + identifier)
            self.entries.append(entry)
            return entry
        zone = self.zone(spec.get("timeZone"))
        exclusive = None
        if kind == "relative":
            if set(spec) != {"kind", "preset", "timeZone"} or spec["preset"] not in DATE_PRESETS:
                raise ValueError(_tr("unbekannter relativer Datumsbereich",
                                     "unknown relative date range"))
            if self.reference is None:
                raise ValueError(_tr("relative Datumsbereiche brauchen --date-reference-time mit Z oder Offset",
                                     "relative date ranges require --date-reference-time with Z or offset"))
            stamp = math.floor(self.reference)
            day = (zone.wall_time(stamp) if isinstance(zone, WindowsCalendarZone) else
                   (UTC_EPOCH + datetime.timedelta(seconds=stamp)).astimezone(zone)).date()
            if spec["preset"] == "today":
                first, after = day, day + datetime.timedelta(days=1)
            elif spec["preset"] == "last7CalendarDays":
                first, after = day - datetime.timedelta(days=6), day + datetime.timedelta(days=1)
            else:
                first = day.replace(day=1)
                after = (first.replace(year=first.year + 1, month=1)
                         if first.month == 12 else first.replace(month=first.month + 1))
            lower = self.local_time(first.isoformat() + "T00:00:00", zone)
            exclusive = self.local_time(after.isoformat() + "T00:00:00", zone)
            upper = math.nextafter(exclusive, -math.inf)
            lower_iso, upper_iso = self.iso(lower), self.iso(exclusive - 1)
        elif kind == "fixed":
            if set(spec) != {"kind", "lower", "upper", "timeZone"}:
                raise ValueError(_tr("fester Datumsbereich braucht lower, upper und timeZone",
                                     "fixed date range requires lower, upper, and timeZone"))
            if not isinstance(spec["lower"], str) or not isinstance(spec["upper"], str):
                raise ValueError(_tr("feste Grenzen müssen ISO-Zeitpunkte sein",
                                     "fixed bounds must be ISO timestamps"))
            if any(spec[key] != spec[key].strip() for key in ("lower", "upper")):
                raise ValueError(_tr("feste Kalendergrenzen brauchen ISO-Text ohne Rand-Leerraum",
                                     "fixed calendar bounds require ISO strings without surrounding whitespace"))
            lower, upper = file_timestamp(spec["lower"]), file_timestamp_end(spec["upper"])
            lower_iso, upper_iso = spec["lower"], spec["upper"]
            if "." not in upper_iso[11:]:
                exclusive = math.nextafter(upper, math.inf)
        elif kind == "calendar":
            required = {"kind", "fromLocal", "toLocal", "timeZone"}
            if (not required.issubset(spec) or not set(spec).issubset(required | {"fold", "fromFold", "toFold"})
                    or ("fold" in spec and ("fromFold" in spec or "toFold" in spec))):
                raise ValueError(_tr("Kalenderauftrag braucht fromLocal, toLocal und timeZone",
                                     "calendar request requires fromLocal, toLocal, and timeZone"))
            lower = self.local_time(spec["fromLocal"], zone, spec.get("fromFold", spec.get("fold")))
            last_second = self.local_time(spec["toLocal"], zone, spec.get("toFold", spec.get("fold")))
            upper = math.nextafter(last_second + 1, -math.inf)
            exclusive = last_second + 1
            lower_iso, upper_iso = self.iso(lower), self.iso(last_second)
        else:
            raise ValueError(_tr("unbekannte Datumsbereichsart", "unknown date range kind"))
        if not math.isfinite(lower) or not math.isfinite(upper) or lower > upper:
            raise ValueError(_tr("Datumsbereich ist ungültig oder die Untergrenze liegt nach der Obergrenze",
                                 "date range is invalid or lower bound is after upper bound"))
        entry = {"id": identifier, "question": spec, "lowerISO": lower_iso, "upperISO": upper_iso,
                 "lowerEpoch": lower, "upperEpoch": upper,
                 "upperExclusiveISO": None if exclusive is None else self.iso(exclusive)}
        self.entries.append(entry)
        if len(self.entries) > 130 or len(json.dumps(self.snapshot()).encode("utf-8")) > DATE_RANGE_BYTES:
            raise ValueError(_tr("aufgelöste Datumsbereiche überschreiten die Beleggrenze von 64 KiB/130 Einträgen",
                                 "resolved date ranges exceed the 64 KiB / 130 entry limit"))
        return entry

    def snapshot(self):
        return {"schemaVersion": 1, "referenceTime": self.reference,
                "referenceInput": self.reference_input,
                "referenceISO": None if self.reference is None else self.iso(self.reference),
                "entries": self.entries}


def positive_int(value):
    parsed = int(value)
    if parsed <= 0:
        raise argparse.ArgumentTypeError(_tr("muss größer als 0 sein",
                                             "must be greater than 0"))
    return parsed


def metadata_tag(value):
    """Ein Feldname aus --metadata-field — nur aus METADATA_TEXT_FIELDS.

    Eine POSITIVLISTE, keine Zeichenregel. Der Name wird mit "-" verkettet
    und geht als Argument an exiftool; die Argumentdatei von `-stay_open`
    ist dabei zeilenweise. Eine Zeichenregel reicht dagegen nicht: Sie
    ließe `execute`, `charset`, `p`, `b`, `w`, `if` und `ver` durch —
    allesamt echte exiftool-Optionen. Schon `--metadata-field execute`
    zerlegte jede Anfrage in zwei Kommandos, und die Suche lieferte für
    JEDE Datei „keine Treffer". Ein Zeilenumbruch im Wert schöbe darüber
    hinaus beliebige weitere Optionen ein, über `-p` mit einem
    Perl-Ausdruck bis hin zum Shell-Aufruf.

    Die Liste ist ohnehin der Vertrag: `--list-metadata-fields` gibt genau
    sie aus, und die Oberflächen bauen ihr Feldmenü daraus. Die
    Schreibweise ist frei — exiftool unterscheidet dort keine Groß- und
    Kleinschreibung —, zurück kommt die kanonische Form."""
    erlaubt = {field.lower(): field for field in METADATA_TEXT_FIELDS}
    kanonisch = erlaubt.get(value.strip().lower())
    if kanonisch is None:
        raise argparse.ArgumentTypeError(_tr(
            "unbekanntes Metadatenfeld %r — erlaubt sind: %s "
            "(siehe --list-metadata-fields)",
            "unknown metadata field %r — allowed: %s "
            "(see --list-metadata-fields)")
            % (value, ", ".join(METADATA_TEXT_FIELDS)))
    return kanonisch


def install_termination_handlers():
    """Übersetzt SIGTERM und SIGHUP in ein normales Programmende.

    Ohne das läuft der `finally`-Block in main() NICHT, und der
    exiftool-Prozess mit `-stay_open` bleibt als Waise stehen. Das ist
    kein Randfall: Beide Apps brechen jede Suche mit `terminate()` ab —
    also SIGTERM —, und die Schnellsuche startet die Suche bei jedem
    Tastendruck neu. SIGINT braucht nichts, das ist bereits ein
    KeyboardInterrupt. Gegen SIGKILL hilft nichts; das lässt sich nicht
    abfangen.

    Liefert die vorherigen Handler zurück, damit ein Aufrufer im selben
    Prozess (die Tests rufen main() direkt) sie wiederherstellen kann."""
    previous = {}

    def stop(signal_number, _frame):
        raise SystemExit(128 + signal_number)

    for name in ("SIGTERM", "SIGHUP", "SIGBREAK"):
        number = getattr(signal, name, None)
        if number is None:
            continue
        try:
            previous[number] = signal.signal(number, stop)
        except (ValueError, OSError):
            pass          # etwa beim Aufruf aus einem Nebenthread
    return previous


def restore_termination_handlers(previous):
    """Setzt zurück, was install_termination_handlers() gesetzt hat."""
    for number, handler in previous.items():
        try:
            signal.signal(number, handler)
        except (ValueError, OSError):
            pass


def start_deadline_alarm(deadline, expired):
    # Windows verwendet monotone Fristen und, beim Vorschau-Nachladen,
    # einen beendbaren Hilfsprozess. Ein Timer-Thread könnte I/O nicht abbrechen.
    if WINDOWS:
        return None
    timer = signal.getitimer(signal.ITIMER_REAL)
    handler = signal.signal(signal.SIGALRM, expired)
    signal.setitimer(signal.ITIMER_REAL, max(0.001, deadline - time.monotonic()))
    return handler, timer


def stop_deadline_alarm(alarm):
    if alarm is not None:
        signal.setitimer(signal.ITIMER_REAL, 0)


def restore_deadline_alarm(alarm):
    if alarm is not None:
        handler, timer = alarm
        signal.signal(signal.SIGALRM, handler)
        signal.setitimer(signal.ITIMER_REAL, *timer)


@contextlib.contextmanager
def block_signals(*names):
    if WINDOWS:
        yield
        return
    previous = signal.pthread_sigmask(signal.SIG_BLOCK, {getattr(signal, name) for name in names})
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous)


def positive_float(value):
    parsed = float(value)
    if not math.isfinite(parsed) or parsed <= 0:
        raise argparse.ArgumentTypeError(_tr("muss endlich und größer als 0 sein",
                                             "must be finite and greater than 0"))
    return parsed


def nonnegative_int(value):
    """Wie positive_int, lässt aber die 0 zu — nur für --archive-depth.

    Dort heißt 0 ausdrücklich „gar nicht in Archive schauen". Eine negative
    Zahl hat dagegen keine Bedeutung: Sie lief bisher stillschweigend wie 0,
    ein Tippfehler wie „--archive-depth -1" hat also kommentarlos alle
    Archivtreffer unterschlagen."""
    parsed = int(value)
    if parsed < 0:
        raise argparse.ArgumentTypeError(_tr("darf nicht negativ sein",
                                             "must not be negative"))
    return parsed


def parse_archive_depth(value):
    """Begrenzt die rekursive Archivtiefe auf einen C-Stack-sicheren Wert."""
    parsed = nonnegative_int(value)
    if parsed > MAX_ARCHIVE_DEPTH:
        raise argparse.ArgumentTypeError(
            _tr("darf höchstens %d sein", "must be at most %d") % MAX_ARCHIVE_DEPTH)
    return parsed



# --- Metadaten und Bildmaße -------------------------------------------------

# Die Metadatenfelder, in denen --metadata liest: bewusst EINE kuratierte
# Liste, die sich leicht ändern lässt. „Alle Felder" wäre als Suchraum
# unbrauchbar — in 357 realen Dateien (Bilder, PDFs, Audio; Messung
# 2026-09-01) waren die häufigsten Felder ICC-Profil-Rauschen wie
# ProfileCMMType, nutzerrelevanter Text steckte in etwa 15 Feldern.
# Die Namen sind die von exiftool mit `-use MWG` (das legt EXIF, IPTC und
# XMP übereinander); --list-metadata-fields gibt sie aus.
METADATA_TEXT_FIELDS = (
    "Keywords", "Subject", "Title", "Description", "ImageDescription",
    "Caption-Abstract", "Headline", "UserComment", "Comment", "XPComment",
    "XPKeywords", "Artist", "Creator", "Author", "Copyright", "PersonInImage",
    "Album", "AlbumArtist", "Genre", "Composer", "Category",
)

# Nur Dateien mit diesen Endungen gehen überhaupt an exiftool. Ein Lauf über
# ein Quellcodeverzeichnis darf exiftool nicht auf jede .o werfen — der
# Aufruf kostet je Datei 0,7 ms (Bilder) bis 61 ms (PDF).
METADATA_EXTENSIONS = frozenset((
    ".jpg", ".jpeg", ".jpe", ".png", ".gif", ".tif", ".tiff", ".bmp", ".webp",
    ".heic", ".heif", ".avif", ".psd", ".dng", ".cr2", ".cr3", ".nef", ".arw",
    ".raf", ".orf", ".rw2", ".pdf", ".mp3", ".m4a", ".flac", ".wav", ".aif",
    ".aiff", ".ogg", ".opus", ".aac", ".mp4", ".mov", ".m4v", ".mkv", ".avi",
))

# Formate, deren Maße der eingebaute Leser nicht kennt. Nur hier fragt der
# Rückfall exiftool nach ImageWidth/ImageHeight — und nur, wenn es da ist.
EXIFTOOL_DIMENSION_EXTENSIONS = frozenset((
    ".heic", ".heif", ".avif", ".psd", ".dng", ".cr2", ".cr3", ".nef", ".arw",
    ".raf", ".orf", ".rw2", ".mp4", ".mov", ".m4v", ".mkv", ".avi",
))

# Orte, an denen exiftool liegen kann, wenn es nicht im PATH steht (die Apps
# starten mit dem knappen launchd-PATH ohne Homebrew).
EXIFTOOL_FALLBACK_CANDIDATES = (
    "/opt/homebrew/bin/exiftool", "/usr/local/bin/exiftool",
    "/opt/local/bin/exiftool",
)

# Cache der einmaligen Suche: None = noch nicht gesucht, "" = nicht da.
# Tests setzen "" um „exiftool fehlt" zu simulieren.
_EXIFTOOL_PATH = None


def find_exiftool():
    """Pfad zu exiftool oder None, wenn es nicht installiert ist."""
    global _EXIFTOOL_PATH
    if _EXIFTOOL_PATH is None:
        found = find_external_program("exiftool")
        if found is None and not WINDOWS:
            # Arch-Desktops erben den Vendor-Perl-Pfad nicht zuverlässig.
            candidates = EXIFTOOL_FALLBACK_CANDIDATES + (("/usr/bin/vendor_perl/exiftool",) if sys.platform.startswith("linux") else ())
            for candidate in candidates:
                if os.access(candidate, os.X_OK):
                    found = candidate
                    break
        _EXIFTOOL_PATH = found or ""
    return _EXIFTOOL_PATH or None


# So viele Bytes darf der Maß-Leser höchstens durchgehen. Ein JPEG trägt
# seine Maße hinter den APP-Segmenten (EXIF, ICC, XMP) — normalerweise nach
# wenigen KB, bei eingebetteten Vorschaubildern nach ein paar hundert KB.
DIMENSION_SCAN_LIMIT = 4 * 1024 * 1024

# Längste Kante, die noch als Bildmaß durchgeht. PNG erlaubt laut
# Spezifikation höchstens 2^31-1 Pixel je Kante, und kein reales Format geht
# darüber hinaus; größere Werte stammen aus einem beschädigten oder absichtlich
# präparierten Kopf. Ohne diese Schranke liefert ein 30-Byte-PNG-Kopf mit
# 0xffffffff je Kante einen Treffer, dessen Fläche in der App beim Sortieren
# über Int.max läuft und den Prozess beendet.
MAX_IMAGE_EDGE = 2 ** 31 - 1


def plausible_dimensions(width, height):
    """(Breite, Höhe) — oder None, wenn die Werte kein Bild beschreiben
    können. Gilt für den eigenen Kopf-Leser wie für den exiftool-Rückfall."""
    if not isinstance(width, int) or not isinstance(height, int):
        return None
    if width <= 0 or height <= 0:
        return None
    if width > MAX_IMAGE_EDGE or height > MAX_IMAGE_EDGE:
        return None
    return width, height


class _BudgetedStream:
    """Macht aus den Byte-Häppchen eines Chunkers ein lesbares Objekt.

    Der Maß-Leser will `read(n)`; der Chunker liefert Häppchen und zählt sie
    dabei gegen die Entpackgrenzen des Suchlaufs. Nur über diesen Umweg gilt
    für den Bildkopf eines Archiv-Eintrags dieselbe Einzel- und Gesamtgrenze
    wie für die Inhaltssuche — sonst käme eine Maßsuche an den Grenzen
    vorbei. `fetched` sagt hinterher, wie viele Bytes dem Budget belastet
    wurden; der Inhaltsdurchlauf zählt genau diesen Anfang nicht noch einmal.
    """

    def __init__(self, chunks):
        self.chunks = iter(chunks)
        self.pending = b""      # vom letzten Häppchen übrig geblieben
        self.fetched = 0        # so viele Bytes kamen aus dem Chunker

    def read(self, count):
        parts = []
        have = 0
        if self.pending:
            take = self.pending[:count]
            self.pending = self.pending[len(take):]
            parts.append(take)
            have = len(take)
        while have < count:
            try:
                chunk = next(self.chunks)
            except StopIteration:
                break
            self.fetched += len(chunk)
            take = min(count - have, len(chunk))
            parts.append(chunk[:take])
            self.pending = chunk[take:]
            have += take
        return b"".join(parts)


class _ForwardReader:
    """Liest einen Datenstrom nur vorwärts, mit Zurücklegen des Kopfes.

    Der Maß-Leser bekommt keinen Pfad, sondern einen Strom — so gilt er
    unverändert für Archiv-Einträge, die sich nicht zurückspulen lassen
    (bsdtar liefert einen Pipe-Strom). Deshalb kein seek(): Überspringen
    heißt Weglesen, und die anfangs gelesenen Kopfbytes werden zurückgelegt,
    damit jedes Format bei Byte 0 beginnt."""

    def __init__(self, handle):
        self.handle = handle
        self.pending = b""
        self.position = 0

    def push_back(self, data):
        self.pending = data + self.pending
        self.position -= len(data)

    def read(self, count):
        """Bis zu `count` Bytes; am Ende weniger oder b""."""
        parts = []
        if self.pending:
            parts.append(self.pending[:count])
            self.pending = self.pending[count:]
            count -= len(parts[0])
        if count > 0:
            chunk = self.handle.read(count)
            if chunk:
                parts.append(chunk)
        data = b"".join(parts)
        self.position += len(data)
        if self.position > DIMENSION_SCAN_LIMIT:
            raise ValueError(_tr("Bildkopf zu lang", "image header too long"))
        return data

    def read_exact(self, count):
        data = self.read(count)
        if len(data) < count:
            raise EOFError(_tr("Bildkopf abgeschnitten", "image header truncated"))
        return data

    def skip(self, count):
        while count > 0:
            chunk = self.read(min(count, CHUNK_SIZE))
            if not chunk:
                raise EOFError(_tr("Bildkopf abgeschnitten", "image header truncated"))
            count -= len(chunk)


def image_dimensions(handle):
    """(Breite, Höhe) in Pixeln aus dem Dateikopf — oder None.

    Nur Standardbibliothek, liest nur vorwärts und nur so weit wie nötig:
    PNG (IHDR), GIF, BMP, WebP (VP8/VP8L/VP8X), TIFF (erstes IFD) und JPEG
    (erster SOF-Marker). Alles andere — HEIC, RAW, Video — beantwortet der
    Rückfall über exiftool. Gemessen am 2026-09-01: 0,198 ms je Datei über
    239 reale Bilder, 239 davon korrekt."""
    try:
        dims = _image_dimensions(_ForwardReader(handle))
    except (EOFError, ValueError, struct.error, IndexError):
        # IndexError als Netz: Ein kaputter Kopf darf nie den ganzen
        # Suchlauf beenden. Ein Bild ohne lesbare Maße erfüllt einen
        # Maßfilter einfach nie — so steht es auch im Vertrag.
        return None
    if dims is None:
        return None
    return plausible_dimensions(*dims)


def _image_dimensions(reader):
    head = reader.read(30)
    reader.push_back(head)
    if head[:8] == b"\x89PNG\r\n\x1a\n" and head[12:16] == b"IHDR":
        return struct.unpack(">II", head[16:24])
    if head[:6] in (b"GIF87a", b"GIF89a"):
        return struct.unpack("<HH", head[6:10])
    if head[:2] == b"BM" and len(head) >= 26:
        header_size = struct.unpack("<I", head[14:18])[0]
        if header_size == 12:                      # altes OS/2-Format
            return struct.unpack("<HH", head[18:22])
        width, height = struct.unpack("<ii", head[18:26])
        return abs(width), abs(height)             # negativ = von oben
    if head[:4] == b"RIFF" and head[8:12] == b"WEBP":
        chunk = head[12:16]
        # Die Längenprüfungen sind Pflicht, nicht Vorsicht: Bei einer
        # abgeschnittenen Datei (halber Download) liefert read(30) weniger
        # Bytes. VP8L griff dann mit bits[1] ins Leere — ein IndexError,
        # den image_dimensions() nicht fing und der den GANZEN Suchlauf
        # beendete; VP8X las aus leeren Slices still 1×1 Pixel und erzeugte
        # damit einen Falschtreffer. Die Zahlen sind das jeweils zuletzt
        # gebrauchte Byte: VP8L braucht 25, VP8 und VP8X je 30.
        if chunk == b"VP8 " and len(head) >= 30:
            width, height = struct.unpack("<HH", head[26:30])
            return width & 0x3FFF, height & 0x3FFF
        if chunk == b"VP8L" and len(head) >= 25:
            bits = head[21:25]
            width = 1 + (((bits[1] & 0x3F) << 8) | bits[0])
            height = 1 + (((bits[3] & 0x0F) << 10) | (bits[2] << 2)
                          | ((bits[1] & 0xC0) >> 6))
            return width, height
        if chunk == b"VP8X" and len(head) >= 30:
            return (int.from_bytes(head[24:27], "little") + 1,
                    int.from_bytes(head[27:30], "little") + 1)
        return None
    if head[:2] == b"\xff\xd8":
        return _jpeg_dimensions(reader)
    if head[:4] in (b"II*\x00", b"MM\x00*"):
        return _tiff_dimensions(reader, "<" if head[:2] == b"II" else ">")
    return None


def _jpeg_dimensions(reader):
    """Sucht den ersten SOF-Marker; davor liegen nur Segmente mit Länge."""
    reader.skip(2)
    while True:
        byte = reader.read(1)
        if not byte:
            return None
        if byte != b"\xff":
            continue
        while byte == b"\xff":
            byte = reader.read_exact(1)
        marker = byte[0]
        if marker in (0x01, 0xD8) or 0xD0 <= marker <= 0xD7:
            continue                               # Marker ohne Länge
        if marker in (0xD9, 0xDA):
            return None                            # Bilddaten ohne SOF
        if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
            reader.skip(3)                         # Länge + Farbtiefe
            height, width = struct.unpack(">HH", reader.read_exact(4))
            return width, height
        length = struct.unpack(">H", reader.read_exact(2))[0]
        reader.skip(length - 2)


def _tiff_dimensions(reader, endian):
    """Breite (Tag 0x100) und Höhe (0x101) aus dem ersten IFD."""
    header = reader.read_exact(8)
    offset = struct.unpack(endian + "I", header[4:8])[0]
    reader.skip(offset - 8)
    count = struct.unpack(endian + "H", reader.read_exact(2))[0]
    width = height = None
    for _ in range(count):
        entry = reader.read_exact(12)
        tag, kind = struct.unpack(endian + "HH", entry[:4])
        if tag not in (0x0100, 0x0101):
            continue
        if kind == 3:                              # SHORT
            value = struct.unpack(endian + "H", entry[8:10])[0]
        elif kind == 4:                            # LONG
            value = struct.unpack(endian + "I", entry[8:12])[0]
        else:
            continue
        if tag == 0x0100:
            width = value
        else:
            height = value
        if width is not None and height is not None:
            return width, height
    return None


class ExifToolStream:
    """EIN exiftool-Prozess für den ganzen Suchlauf.

    Ein Prozess je Datei kostet 44 ms; mit `-stay_open True` werden die
    Pfade laufend über die Argumentdatei (hier: stdin) nachgereicht und
    kosten 0,75 ms je Bild (Messung 2026-09-01). Die Suche streamt damit
    weiter, statt erst alle Pfade zu sammeln. Je Datei kommt ein JSON-Array
    zurück, abgeschlossen durch die Zeile `{ready}`."""

    def __init__(self, executable, fields, warn=None):
        self.executable = executable
        self.fields = list(fields)
        self.broken = False
        # Ohne Warnkanal blieb der Tod des Prozesses unsichtbar: read()
        # lieferte danach für JEDE weitere Datei None, der Lauf endete mit
        # „keine Treffer" und war von einer wirklich leeren Suche nicht zu
        # unterscheiden.
        self.warn = warn if warn is not None else (lambda message: None)
        self.process = subprocess.Popen(
            [executable, "-stay_open", "True", "-@", "-"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, **HELPER_PROCESS_OPTIONS)

    def arguments(self, path):
        """Die exiftool-Argumente für EINE Datei.

        `-use MWG` legt EXIF, IPTC und XMP übereinander (Keywords ist dann
        ein Feld statt drei); `-m` übergeht kleine Formatfehler, wie es auch
        ein Bildbetrachter täte."""
        arguments = ["-json", "-use", "MWG", "-m", "-charset",
                     "filename=utf8"]
        arguments.extend("-" + field for field in self.fields)
        # Die Argumentdatei von -stay_open ist zeilenweise, und exiftool
        # deutet den Zeilenanfang: "-" beginnt eine Option, "#" einen
        # Kommentar, führender Leerraum wird abgeschnitten. Ein "./" davor
        # macht aus JEDEM relativen Pfad einen eindeutigen Dateinamen, der
        # auf dieselbe Datei zeigt. Vorher galt die Regel nur für "-", und
        # "#tag.jpg" wie " bilder/foto.jpg" fielen ohne jede Meldung aus
        # der Suche. Ein absoluter Pfad beginnt mit "/" und braucht nichts.
        arguments.append(os.path.abspath(path) if WINDOWS else
                         path if path.startswith("/") else "./" + path)
        return arguments

    @staticmethod
    def parse(raw):
        """Das JSON-Array eines exiftool-Laufs als dict — oder None."""
        text = raw.decode("utf-8", "replace").strip()
        if not text:
            return None
        try:
            records = json.loads(text)
        except ValueError:
            return None
        return records[0] if records else None

    def read(self, path):
        """Die angeforderten Felder EINER Datei als dict — oder None."""
        if self.broken:
            return None
        # Leerraum am Zeilenende schneidet exiftool ab; ein Zeilenumbruch
        # im Pfad zerlegte die Zeile ganz. Beides beantwortet ein eigener
        # Prozess. Führenden Leerraum und ein "#" am Anfang entschärft
        # dagegen schon das "./" aus arguments().
        if "\n" in path or "\r" in path or path != path.rstrip():
            return self.read_once(path)
        arguments = self.arguments(path) + ["-execute"]
        try:
            self.process.stdin.write(
                ("\n".join(arguments) + "\n").encode("utf-8"))
            self.process.stdin.flush()
            buffer = []
            while True:
                line = self.process.stdout.readline()
                if not line:
                    raise BrokenPipeError(_tr("exiftool hat sich beendet",
                                              "exiftool exited unexpectedly"))
                if line.strip() == b"{ready}":
                    break
                buffer.append(line)
        except (OSError, ValueError) as err:
            self.broken = True
            self.warn(_tr("exiftool weggebrochen, ab hier gibt es keine "
                          "Metadaten und keine Maße daraus mehr: %s",
                          "exiftool terminated; no further metadata or dimensions "
                          "from it will be available: %s") % err)
            return None
        return self.parse(b"".join(buffer))

    def read_once(self, path):
        """Rückfall für Pfade, die der laufende Prozess nicht annehmen kann.

        Die Argumentdatei von `-stay_open` ist zeilenweise; ein Zeilenumbruch
        im Dateinamen ließe sich darüber nicht übertragen. macOS erlaubt in
        einem Dateinamen aber jedes Zeichen außer "/" und NUL. Für diese
        seltenen Pfade deshalb EIN eigener Prozess (44 ms statt 0,75 ms) —
        besser als der frühere stille Ausfall, bei dem eine getaggte Datei
        ohne jede Meldung aus der Trefferliste fiel."""
        try:
            completed = subprocess.run(
                [self.executable] + self.arguments(path),
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                check=False, **HELPER_PROCESS_OPTIONS)
        except OSError:
            return None
        return self.parse(completed.stdout)

    def close(self):
        """Beendet den Prozess sauber — auch nach einem Abbruch der Suche."""
        try:
            self.process.stdin.write(b"-stay_open\nFalse\n")
            self.process.stdin.flush()
            self.process.stdin.close()
            self.process.wait(timeout=5)
        except (OSError, ValueError, subprocess.TimeoutExpired):
            self.process.kill()
            self.process.wait()
        finally:
            # Beide Pipes gehören uns. Ohne dieses Schließen bleibt je
            # Suchlauf ein Dateideskriptor offen, bis der Sammler ihn
            # irgendwann einzieht (sichtbar als ResourceWarning) — und auf
            # dem Fehlerpfad, wo der Prozess schon tot ist und der Aufruf
            # oben gar nicht bis zum stdin.close() kommt, sogar zwei.
            # Mehrfaches close() ist gefahrlos.
            for pipe in (self.process.stdin, self.process.stdout):
                if pipe is not None:
                    try:
                        pipe.close()
                    except OSError:
                        pass


def metadata_values(value):
    """Ein Metadatenfeld als Liste von Texten: Listen (Keywords) Element
    für Element, alles andere als ein Text."""
    if isinstance(value, list):
        return [str(item) for item in value]
    return [str(value)]


MISSING = object()   # „noch nicht ermittelt" — auch None ist ein Ergebnis
DEFERRED = object()  # ein anderer Zweig hat die Frage bereits entschieden


class LocalContentPolicyError(ValueError):
    pass


_windows_local_only = contextvars.ContextVar("windows_local_only", default=False)


@contextlib.contextmanager
def local_content_policy(enabled):
    """Die macOS-Sperre gilt auch für Zwischenordner und erbt sich an Helfer.

    Ein stat-Vortest allein hat eine Lücke zwischen Prüfung und Öffnen.
    TN3150 verlangt deshalb zusätzlich die Materialisierungssperre.
    """
    if not enabled:
        yield
        return
    if sys.platform == "win32":
        # Windows hat keine entsprechende prozessweite Sperre. Vor dem
        # Abstieg und beim Öffnen werden die Pfadkomponenten einzeln geprüft.
        token = _windows_local_only.set(True)
        try:
            yield
        finally:
            _windows_local_only.reset(token)
        return
    if sys.platform != "darwin" or int(os.uname().release.split(".")[0]) < 22:
        raise LocalContentPolicyError(_tr("--local-only benötigt macOS 13 oder neuer oder Windows",
                                          "--local-only requires macOS 13 or newer or Windows"))
    try:
        library = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
        get_policy, set_policy = library.getiopolicy_np, library.setiopolicy_np
    except (OSError, AttributeError) as error:
        raise LocalContentPolicyError(_tr("Materialisierungssperre nicht verfügbar; lokale Suche nicht gestartet",
                                          "materialization lock unavailable; local-only search not started")) from error
    get_policy.argtypes = (ctypes.c_int, ctypes.c_int)
    set_policy.argtypes = (ctypes.c_int, ctypes.c_int, ctypes.c_int)
    get_policy.restype = set_policy.restype = ctypes.c_int
    # Öffentliche Konstanten aus sys/resource.h: VFS_DATALESS, PROCESS, OFF.
    previous = get_policy(3, 0)
    if previous < 0 or set_policy(3, 0, 1) != 0:
        raise LocalContentPolicyError(_tr("Materialisierungssperre nicht verfügbar; lokale Suche nicht gestartet",
                                          "materialization lock unavailable; local-only search not started"))
    try:
        if get_policy(3, 0) != 1:
            raise LocalContentPolicyError(_tr("Materialisierungssperre nicht bestätigt; lokale Suche nicht gestartet",
                                              "materialization lock not confirmed; local-only search not started"))
        yield
    finally:
        if set_policy(3, 0, previous) != 0:
            raise RuntimeError(_tr("Materialisierungssperre konnte nicht zurückgesetzt werden",
                                   "could not restore materialization lock"))


class DarwinFileSystem(ctypes.Structure):
    """Öffentliches statfs64-Layout aus sys/mount.h, einschließlich Reserve."""
    _fields_ = [("blockSize", ctypes.c_uint32), ("ioSize", ctypes.c_int32),
                ("blocks", ctypes.c_uint64), ("freeBlocks", ctypes.c_uint64),
                ("availableBlocks", ctypes.c_uint64), ("files", ctypes.c_uint64),
                ("freeFiles", ctypes.c_uint64), ("identifier", ctypes.c_int32 * 2),
                ("owner", ctypes.c_uint32), ("kind", ctypes.c_uint32),
                ("flags", ctypes.c_uint32), ("subtype", ctypes.c_uint32),
                ("name", ctypes.c_char * 16), ("mountPoint", ctypes.c_char * 1024),
                ("source", ctypes.c_char * 1024), ("extendedFlags", ctypes.c_uint32),
                ("reserved", ctypes.c_uint32 * 7)]


def local_file_system(path):
    library = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
    query = library.statfs64
    query.argtypes = (ctypes.c_char_p, ctypes.POINTER(DarwinFileSystem))
    query.restype = ctypes.c_int
    information = DarwinFileSystem()
    if query(os.fsencode(path), ctypes.byref(information)) != 0:
        return False
    return bool(information.flags & 0x1000)  # MNT_LOCAL


def unverified_provider_location(path, provider_root=None):
    """Die Providergrenze gilt auch über Links, Großschreibung und Firmlinks."""
    if provider_root is None:
        provider_root = os.path.join(os.path.expanduser("~"), "Library", "CloudStorage")
    try:
        root = os.stat(provider_root)
    except FileNotFoundError:
        return False
    if not stat.S_ISDIR(root.st_mode):
        return False
    identity = root.st_dev, root.st_ino
    visited = set()
    for candidate in (os.path.abspath(path), os.path.realpath(path)):
        while candidate not in visited:
            visited.add(candidate)
            information = os.stat(candidate)
            if (information.st_dev, information.st_ino) == identity:
                return True
            parent = os.path.dirname(candidate)
            if parent == candidate:
                break
            candidate = parent
    return False


@lru_cache(maxsize=1)
def windows_local_functions():
    from ctypes import wintypes
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    drive_type = kernel.GetDriveTypeW
    drive_type.argtypes, drive_type.restype = (wintypes.LPCWSTR,), wintypes.UINT
    find = kernel.FindFirstFileW
    find.argtypes = (wintypes.LPCWSTR, ctypes.POINTER(wintypes.WIN32_FIND_DATAW))
    find.restype = wintypes.HANDLE
    close = kernel.FindClose
    close.argtypes, close.restype = (wintypes.HANDLE,), wintypes.BOOL
    return drive_type, find, close


def windows_entry_data(path):
    # RECALL_ON_OPEN ist nur in Verzeichnisinformationen zuverlässig sichtbar.
    # FindFirstFileW folgt im letzten Pfadteil keinem Reparse Point.
    from ctypes import wintypes
    _, find, close = windows_local_functions()
    data = wintypes.WIN32_FIND_DATAW()
    handle = find(path, ctypes.byref(data))
    if handle == ctypes.c_void_p(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    close(handle)
    return data


def windows_offline_facts(data):
    """Nur Fakten des Blattes übernehmen, nie die einer Umleitung."""
    attributes = data.dwFileAttributes
    if attributes & 0x10:
        return None
    if attributes & 0x400 and data.dwReserved0 & ~0xF000 != 0x9000001A:
        return None
    if not attributes & (0x1000 | 0x40000 | 0x400000 | 0x400):
        return None

    def timestamp(value):
        ticks = value.dwHighDateTime << 32 | value.dwLowDateTime
        return (ticks - 116444736000000000) / 10000000 if ticks else None

    return (data.nFileSizeHigh << 32 | data.nFileSizeLow,
            timestamp(data.ftLastWriteTime), timestamp(data.ftCreationTime))


def windows_path_status(path):
    """(Sperrgrund, Existenz, Offline-Blatteintrag) ohne Umleitungen.

    Bei einer gesperrten Zwischenkomponente bleibt die Existenz unbekannt.
    Ein gelistetes Offline-Blatt ist dagegen nachweislich vorhanden.
    """
    exists = None
    try:
        full = ntpath.abspath(os.fsdecode(path))
        if not windows_filesystem_path(full):
            return "localContentUnknown", exists, None
        drive, tail = ntpath.splitdrive(full)
        if not re.fullmatch(r"(?:\\\\\?\\)?[A-Za-z]:", drive) or not tail.startswith("\\"):
            return "localContentUnknown", exists, None
        if windows_local_functions()[0](drive + "\\") not in (2, 3, 5, 6):
            return "localContentUnknown", exists, None  # Netzlaufwerke und unbekannte Volumes.
        current = drive + "\\"
        for part in tail.split("\\"):
            if not part:
                continue
            if part in (".", "..") or "*" in part or "?" in part:
                return "localContentUnknown", exists, None
            current = ntpath.join(current, part)
            data = windows_entry_data(current)
            if current == full.rstrip("\\"):
                exists = True
            attributes, tag = data.dwFileAttributes, data.dwReserved0
            # OFFLINE, RECALL_ON_OPEN, RECALL_ON_DATA_ACCESS.
            if attributes & (0x1000 | 0x40000 | 0x400000):
                return "localContentNotLocal", exists, data if exists else None
            if attributes & 0x400:  # FILE_ATTRIBUTE_REPARSE_POINT
                # Nur vollständig vorliegende Cloud-Files-Platzhalter zulassen.
                # Insbesondere Mountpoints und Symlinks nicht weiter auflösen.
                if tag & ~0xF000 != 0x9000001A:  # IO_REPARSE_TAG_CLOUD[_1…F]
                    return "localContentUnknown", exists, None
                state = windows_placeholder_state(attributes, tag)
                if state == 0xFFFFFFFF or not state & 1:
                    return "localContentUnknown", exists, None
                if state & 0x30:  # PARTIAL oder PARTIALLY_ON_DISK
                    return "localContentNotLocal", exists, data if exists else None
    except FileNotFoundError:
        return "localContentUnknown", False, None
    except (OSError, ValueError, AttributeError):
        return "localContentUnknown", exists, None
    return None, True, None


def windows_local_reason(path, *, allow_missing=False):
    reason, exists, _ = windows_path_status(path)
    return None if allow_missing and exists is False else reason


@lru_cache(maxsize=32)
def windows_placeholder_state(attributes, tag):
    # Die Funktion wertet ausschließlich das übergebene Attributpaar aus.
    state = ctypes.WinDLL("cldapi").CfGetPlaceholderStateFromAttributeTag
    state.argtypes = (ctypes.c_uint32, ctypes.c_uint32)
    state.restype = ctypes.c_uint32
    return state(attributes, tag)


def local_content_reason(path):
    """None bedeutet lokal lesbar; andere Provider bleiben ausdrücklich unbekannt."""
    if WINDOWS:
        return windows_local_reason(path)
    try:
        information = os.stat(path)
        flags = getattr(information, "st_flags", None)
        if flags is None:
            return "localContentUnknown"
        if flags & 0x40000000:  # SF_DATALESS, auch während Materialisierung.
            return "localContentNotLocal"
        if not local_file_system(path) or unverified_provider_location(path):
            return "localContentUnknown"
    except OSError as error:
        return ("localContentNotLocal" if error.errno in (errno.EDEADLK, errno.EAGAIN)
                else "localContentUnknown")
    except AttributeError:
        return "localContentUnknown"
    return None


def search_path_exists(path, local_only):
    if WINDOWS and not windows_filesystem_path(path):
        return False
    if not local_only:
        return os.path.exists(path)
    if WINDOWS:
        # Ein ungültiger Dateiname kann ein gültiger Suchausdruck sein.
        if re.search(r'[<>"|?*\x00-\x1f]', path.removeprefix("\\\\?\\")):
            return False
        _, exists, _ = windows_path_status(path)
        # Ein gesperrtes Arbeitsverzeichnis macht einen bloßen Suchbegriff
        # nicht zum Startpfad. Explizite Pfade als Auslassung melden.
        return exists if exists is not None else bool(ntpath.dirname(path))
    try:
        os.stat(path)
        return True
    except OSError as error:
        # Ein gesperrter Zwischenordner ist kein Beweis für einen fehlenden
        # Startpfad. Der Lauf meldet diesen Bereich als unbekannt/ausgelassen.
        return error.errno in (errno.EDEADLK, errno.EAGAIN)


class LocalContentError(ArchiveReadError):
    def __init__(self, reason):
        super().__init__(report_reason_label(reason), reason)


WINDOWS_DOS_DEVICES = frozenset(("CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$")) | {
    prefix + digit for prefix in ("COM", "LPT") for digit in "123456789¹²³"
}


def windows_device_name(component):
    return component.rstrip(" .").partition(".")[0].rstrip(" ").upper() in WINDOWS_DOS_DEVICES


def windows_filesystem_path(path):
    """Erlaubt Win32-Dateipfade und UNC-Shares außerhalb der Gerätenamensräume."""
    path = os.fsdecode(path).replace("/", "\\")
    if "\0" in path:
        return False
    extended = path.startswith("\\\\?\\")
    if extended:
        path = path[4:]
        if path[:4].upper() == "UNC\\":
            path = "\\\\" + path[4:]
        else:
            volume, separator, tail = path.partition("\\")
            if re.fullmatch(r"Volume\{[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\}", volume, re.I):
                return bool(separator) and ":" not in tail
            if re.match(r"[A-Za-z]:\\", path) is None:
                return False
    drive, tail = ntpath.splitdrive(path)
    if path.startswith("\\\\"):
        parts = drive[2:].split("\\")
        if (len(parts) != 2 or not all(parts)
                or any(part in (".", "..", "?") for part in parts)
                or parts[1].rstrip(" .").casefold() in ("pipe", "mailslot", "ipc$")):
            return False
    elif drive and re.fullmatch("[A-Za-z]:", drive) is None:
        return False
    if ":" in tail or (drive.startswith("\\\\") and ":" in drive):
        return False
    return extended or not any(windows_device_name(part) for part in tail.split("\\"))


def absolute_filesystem_path(path):
    if not isinstance(path, str) or "\0" in path:
        return False
    if WINDOWS:
        native = path.replace("/", "\\")
        # Ein einzelner führender Trenner ist relativ zum aktuellen Laufwerk.
        return (native.startswith("\\\\") or re.match(r"[A-Za-z]:\\", native) is not None) \
            and windows_filesystem_path(path)
    return os.path.isabs(path)


def relative_filesystem_path(path, root):
    relative = os.path.relpath(path, root) if root is not None else os.path.basename(path)
    # Der Kriterien-/Ausschlussvertrag verwendet / auch bei Windows-Dateien.
    return relative.replace("\\", "/") if WINDOWS else relative


def not_regular_file():
    return ArchiveReadError(
        _tr("keine reguläre Datei (Pipe, Socket oder Gerät)",
            "not a regular file (pipe, socket, or device)"), "notRegularFile")


@lru_cache(maxsize=1)
def windows_file_functions():
    from ctypes import wintypes
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    create = kernel.CreateFileW
    create.argtypes = (wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                       wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE)
    create.restype = wintypes.HANDLE
    file_type = kernel.GetFileType
    file_type.argtypes, file_type.restype = (wintypes.HANDLE,), wintypes.DWORD
    close = kernel.CloseHandle
    close.argtypes, close.restype = (wintypes.HANDLE,), wintypes.BOOL
    info = kernel.GetFileInformationByHandleEx
    info.argtypes = (wintypes.HANDLE, ctypes.c_int, wintypes.LPVOID, wintypes.DWORD)
    info.restype = wintypes.BOOL
    return create, file_type, close, info


def open_windows_disk_handle(path, access=0x80000000, flags=0, share=7):
    if not windows_filesystem_path(path):
        raise not_regular_file()
    if _windows_local_only.get():
        reason = windows_local_reason(path)
        if reason:
            raise LocalContentError(reason)
        flags |= 0x00100000  # FILE_FLAG_OPEN_NO_RECALL, zusätzlicher Schutz bei Remote Storage.
    create, file_type, close, _ = windows_file_functions()
    # Standard: SHARE_READ | SHARE_WRITE | SHARE_DELETE; immer OPEN_EXISTING.
    handle = create(os.fsdecode(path), access, share, None, 3, flags, None)
    if handle == ctypes.c_void_p(-1).value:
        code = ctypes.get_last_error()
        raise OSError(0, ctypes.FormatError(code).rstrip(), path, code)
    if file_type(handle) != 1:  # FILE_TYPE_DISK, auch wenn der Pfad ein Link war.
        close(handle)
        raise not_regular_file()
    return handle


def windows_descriptor(handle):
    import msvcrt
    try:
        return msvcrt.open_osfhandle(handle, os.O_RDONLY | os.O_BINARY | os.O_NOINHERIT)
    except BaseException:
        windows_file_functions()[2](handle)
        raise


class WindowsFileBasicInfo(ctypes.Structure):
    _fields_ = [("created", ctypes.c_int64), ("accessed", ctypes.c_int64),
                ("modified", ctypes.c_int64), ("changed", ctypes.c_int64),
                ("attributes", ctypes.c_uint32)]


def windows_change_time(descriptor):
    import msvcrt
    info = WindowsFileBasicInfo()
    query = windows_file_functions()[3]
    if not query(msvcrt.get_osfhandle(descriptor), 0, ctypes.byref(info), ctypes.sizeof(info)):
        raise ctypes.WinError(ctypes.get_last_error())
    # FILETIME zählt 100-ns-Intervalle seit 1601.
    return (info.changed - 116444736000000000) * 100


def open_regular_file(path):
    """Öffnet NUR eine reguläre Datei zum Lesen.

    Eine benannte Pipe (FIFO) ohne Schreiber lässt ein gewöhnliches
    `open()` unbegrenzt warten: Die Suche steht dann still — kein
    Ergebnis, kein Fehler, kein Abbruch. `O_NONBLOCK` kehrt beim Öffnen
    sofort zurück, danach sagt `fstat`, was wirklich dahintersteckt.
    Für das anschließende Lesen wird das Blockieren wieder eingeschaltet,
    sonst bräche `read()` auf einer langsamen Quelle vorzeitig ab.

    Die Namenssuche ist nicht betroffen — sie öffnet die Datei gar nicht.
    Betroffen waren `--content` und jeder Maßfilter."""
    descriptor = (windows_descriptor(open_windows_disk_handle(path)) if WINDOWS else
                  os.open(path, os.O_RDONLY | os.O_NONBLOCK))
    try:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise not_regular_file()
        if not WINDOWS:
            os.set_blocking(descriptor, True)
        return open(descriptor, "rb")
    except BaseException:
        os.close(descriptor)
        raise


DOCUMENT_BYTES = 64 * 1024 * 1024
DOCUMENT_TEXT_BYTES = 8 * 1024 * 1024
DOCUMENT_PAGE_BYTES = 256 * 1024
DOCUMENT_PAGES = 512
DOCUMENT_SECONDS = 5.0
PDF_READER = ("windows-pdf-v1" if WINDOWS else
              "poppler-v1" if sys.platform.startswith("linux") else "pdfkit-v1")
PDF_OCR_READER = ("windows-pdf-ocr-v1" if WINDOWS else
                  "poppler-tesseract-v1" if sys.platform.startswith("linux") else "pdfkit-vision-v1")
IMAGE_OCR_READER = ("windows-image-v1" if WINDOWS else
                    "tesseract-image-v1" if sys.platform.startswith("linux") else "vision-image-v1")
PLATFORM_DOCUMENT_READERS = {
    "pdfkit-v1": "pdfkit-text-v1", "poppler-v1": "poppler-text-v1", "windows-pdf-v1": "windows-pdf-text-v1",
    "pdfkit-vision-v1": "pdfkit-vision-text-v1", "poppler-tesseract-v1": "poppler-tesseract-text-v1",
    "windows-pdf-ocr-v1": "windows-pdf-ocr-text-v1",
    "vision-image-v1": "vision-ocr-text-v1", "tesseract-image-v1": "tesseract-ocr-text-v1",
    "windows-image-v1": "windows-image-ocr-text-v1",
}
FINGERPRINTED_DOCUMENT_READERS = frozenset(("poppler-v1", "tesseract-image-v1", "poppler-tesseract-v1",
                                           "windows-pdf-v1", "windows-pdf-ocr-v1", "windows-image-v1"))
DOCUMENT_ENCODING = PLATFORM_DOCUMENT_READERS[PDF_READER]
ODT_ENCODING = "odt-text-v1"
EPUB_ENCODING = "epub-text-v1"
DOCX_ENCODING = "docx-text-v1"
PPTX_ENCODING = "pptx-text-v1"
PPTX_SLIDES = 64
PPTX_OBJECTS = 32768
PPTX_TABLE_CELLS = 131072
PPTX_TABLE_ROWS = 131072
PPTX_OCR_IMAGES = 8
PPTX_OCR_IMAGE_BYTES = 8 * 1024 * 1024
PPTX_OCR_TOTAL_BYTES = 24 * 1024 * 1024
PPTX_OCR_SECONDS = 3.0
PPTX_OCR_READERS = {"pptx-vision-v1": "pptx-vision-text-v1", "pptx-tesseract-v1": "pptx-tesseract-text-v1"}
if WINDOWS:
    PPTX_OCR_READERS["pptx-windows-v1"] = "pptx-windows-ocr-text-v1"
FINGERPRINTED_PPTX_OCR_READERS = frozenset(("pptx-tesseract-v1", "pptx-windows-v1"))
PPTX_OCR_READER = ("pptx-windows-v1" if WINDOWS else
                   "pptx-tesseract-v1" if sys.platform.startswith("linux") else "pptx-vision-v1")
PPTX_OCR_ENCODING = PPTX_OCR_READERS[PPTX_OCR_READER]
XLSX_ENCODING = "xlsx-text-v1"
XLSX_CELLS = 131072
XLSX_SHARED_STRINGS = 65536
XLSX_SHARED_TEXT_BYTES = 8 * 1024 * 1024
DOCUMENT_PARTS = 64
DOCUMENT_PARAGRAPHS = 32768
DOCUMENT_PARAGRAPH_BYTES = 256 * 1024
DOCUMENT_XML_BYTES = 8 * 1024 * 1024
DOCUMENT_TOTAL_XML_BYTES = 32 * 1024 * 1024
DOCUMENT_METADATA_BYTES = 256 * 1024
DOCUMENT_ZIP_ENTRIES = 4096
DOCUMENT_CATALOG_BYTES = 1024 * 1024
DOCUMENT_XML_DEPTH = 128
PDF_OCR_ENCODING = PLATFORM_DOCUMENT_READERS[PDF_OCR_READER]
PDF_OCR_SECONDS = 10
PDF_OCR_PAGES = 128
PDF_OCR_RENDERED_PAGES = 16
PDF_OCR_DPI = 150
PDF_OCR_RENDER_PIXELS = 6_000_000
PDF_OCR_TOTAL_RENDER_PIXELS = 32_000_000
PDF_OCR_RENDER_EDGE = 4096
OCR_ENCODING = PLATFORM_DOCUMENT_READERS[IMAGE_OCR_READER]
OCR_EXTENSIONS = frozenset((".png", ".jpg", ".jpeg", ".tif", ".tiff", ".bmp", ".gif", ".heic", ".heif"))
OCR_PIXELS = 12_000_000
OCR_EDGE = 8192
OCR_BLOCKS = 4096
OCR_TEXT_BYTES = 1024 * 1024
OCR_BLOCK_BYTES = 65_536
OCR_MINIMUM_CONFIDENCE = 0.5
VISION_MINIMUM_TEXT_HEIGHT = 0.003
VISION_MAXIMUM_BIT_DEPTH = 16
OCR_REASONS = frozenset(("ocrHelperUnavailable", "ocrDamaged", "ocrLimit", "ocrReadError", "ocrMultipleFrames", "ocrNoText", "ocrTimeout"))
DOCUMENT_READERS = dict(PLATFORM_DOCUMENT_READERS, **{
    "docx-v1": DOCX_ENCODING, "odt-v1": ODT_ENCODING, "epub-v1": EPUB_ENCODING,
    "xlsx-v1": XLSX_ENCODING, "pptx-v1": PPTX_ENCODING,
})
DOCUMENT_READERS.update(PPTX_OCR_READERS)


def linux_document_helper():
    if not sys.platform.startswith("linux"):
        return None
    root = os.path.dirname(os.path.abspath(__file__))
    for candidate in (os.path.join(root, "helpers", "favenio-document"), os.path.join(root, "linux", "helpers", "favenio-document")):
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


def document_position_reader(position, reader):
    if reader in FINGERPRINTED_DOCUMENT_READERS:
        return dict(position, reader=reader)
    return position


def windows_document_helper(path):
    if (path and path.lower().endswith(".exe") and absolute_filesystem_path(path)
            and os.path.isfile(path)):
        return path
    return None


def find_pdf_helper():
    override = os.environ.get("FAVENIO_PDF_HELPER")
    if WINDOWS:
        return windows_document_helper(override)
    if override is not None:
        return override if override and os.path.isfile(override) and os.access(override, os.X_OK) else None
    if sys.platform.startswith("linux"):
        return linux_document_helper()
    root = os.path.dirname(os.path.abspath(__file__))
    for candidate in (os.path.join(root, "..", "Helpers", "favenio-pdf"),
                      os.path.join(root, ".build", "favenio-pdf")):
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return os.path.abspath(candidate)
    return shutil.which("favenio-pdf")


def find_ocr_helper():
    override = os.environ.get("FAVENIO_OCR_HELPER")
    if WINDOWS:
        return windows_document_helper(override)
    if override is not None:
        return override if override and os.path.isfile(override) and os.access(override, os.X_OK) else None
    if sys.platform.startswith("linux"):
        return linux_document_helper()
    root = os.path.dirname(os.path.abspath(__file__))
    for candidate in (os.path.join(root, "..", "Helpers", "favenio-ocr"),
                      os.path.join(root, ".build", "favenio-ocr")):
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return os.path.abspath(candidate)
    return shutil.which("favenio-ocr")


class DocumentReadError(ArchiveReadError):
    def __init__(self, reason):
        super().__init__(report_reason_label(reason), reason)


class ZIPDocumentReader:
    """Begrenzter ZIP-/XML-Zugang für logische Dokumentprojektionen."""
    REL_NAMESPACE = "http://schemas.openxmlformats.org/package/2006/relationships"
    REL_PREFIXES = ("http://schemas.openxmlformats.org/officeDocument/2006/relationships/",
                    "http://purl.oclc.org/ooxml/officeDocument/relationships/")
    def __init__(self, budget):
        self.budget = budget
        self.xml_bytes = self.text_bytes = self.paragraphs = 0
        self.on_issue = None

    @staticmethod
    def parser():
        parser = xml.parsers.expat.ParserCreate(namespace_separator="}")
        def forbidden(*args):
            raise DocumentReadError("documentDamaged")
        parser.StartDoctypeDeclHandler = forbidden
        parser.EntityDeclHandler = forbidden
        parser.ExternalEntityRefHandler = forbidden
        return parser

    @staticmethod
    def catalog(handle):
        handle.seek(0, os.SEEK_END)
        size = handle.tell()
        if size > DOCUMENT_BYTES:
            raise DocumentReadError("documentLimit")
        handle.seek(max(0, size - 65557))
        tail = handle.read(65557)
        offset = tail.rfind(b"PK\x05\x06")
        if offset < 0 or len(tail) - offset < 22:
            raise DocumentReadError("documentDamaged")
        disk, central_disk, disk_count, count, central_bytes, central_offset, comment = struct.unpack_from("<4H2IH", tail, offset + 4)
        if disk or central_disk or disk_count != count or len(tail) - offset != 22 + comment:
            raise DocumentReadError("documentDamaged")
        if count > DOCUMENT_ZIP_ENTRIES or central_bytes > DOCUMENT_CATALOG_BYTES or central_offset == 0xffffffff:
            raise DocumentReadError("documentLimit")
        handle.seek(0)

    def relations(self, archive, part, base):
        nodes = self.metadata(archive, part, paths=True)
        ns = self.REL_NAMESPACE + "}"
        if not nodes or nodes[0][0] != ns + "Relationships":
            raise DocumentReadError("documentDamaged")
        result, identifiers = {}, set()
        for tag, attrs, path in nodes[1:]:
            if tag != ns + "Relationship" or path != (ns + "Relationships", tag):
                raise DocumentReadError("documentDamaged")
            identifier, kind = attrs.get("Id"), attrs.get("Type", "")
            if not identifier or identifier in identifiers or attrs.get("TargetMode") not in (None, "Internal", "External"):
                raise DocumentReadError("documentDamaged")
            identifiers.add(identifier)
            if not any(kind.startswith(prefix) for prefix in self.REL_PREFIXES):
                continue
            result[identifier] = (kind.rsplit("/", 1)[-1], None if attrs.get("TargetMode") == "External" else self.target(base, attrs.get("Target")))
        return result

    def chunks(self, archive, name, metadata=False):
        try:
            info = archive.getinfo(name)
        except KeyError:
            raise DocumentReadError("documentDamaged")
        if info.flag_bits & 1:
            raise DocumentReadError("documentEncrypted")
        limit = DOCUMENT_METADATA_BYTES if metadata else DOCUMENT_XML_BYTES
        if info.is_dir() or info.file_size > limit:
            raise DocumentReadError("documentLimit")
        with archive.open(info) as stream:
            for chunk in self.budget.iter_chunks(stream, name, info.file_size, info.compress_size):
                self.xml_bytes += len(chunk)
                if self.xml_bytes > DOCUMENT_TOTAL_XML_BYTES:
                    raise DocumentReadError("documentLimit")
                # ArchiveBudget liefert größere Häppchen; der XML-Parser soll
                # vor einem frühen Treffer höchstens 8 KiB auf einmal sehen.
                for start in range(0, len(chunk), 8192):
                    yield chunk[start:start + 8192]

    def metadata(self, archive, name, paths=False):
        parser = self.parser()
        nodes = []
        depth = 0
        stack = []
        def start(tag, attributes):
            nonlocal depth
            depth += 1
            if depth > DOCUMENT_XML_DEPTH or len(nodes) >= DOCUMENT_ZIP_ENTRIES:
                raise DocumentReadError("documentLimit")
            stack.append(tag)
            nodes.append((tag, attributes, tuple(stack)) if paths else (tag, attributes))
        def end(tag):
            nonlocal depth
            depth -= 1
            stack.pop()
        parser.StartElementHandler, parser.EndElementHandler = start, end
        for chunk in self.chunks(archive, name, metadata=True):
            parser.Parse(chunk, False)
        parser.Parse(b"", True)
        return nodes

    @staticmethod
    def target(base, value):
        if not isinstance(value, str) or not value or len(value) > 1024:
            raise DocumentReadError("documentDamaged")
        parsed = urllib.parse.urlsplit(value)
        if parsed.scheme or parsed.netloc or parsed.query or parsed.fragment:
            raise DocumentReadError("documentDamaged")
        value = urllib.parse.unquote(parsed.path, errors="strict")
        path = posixpath.normpath(posixpath.join(base, value)) if not value.startswith("/") else posixpath.normpath(value[1:])
        if path in ("", ".", "..") or path.startswith("../") or "\\" in path or "\x00" in path or len(path) > 256:
            raise DocumentReadError("documentDamaged")
        return path

    @contextlib.contextmanager
    def package(self, path):
        try:
            with open_regular_file(path) as handle:
                self.catalog(handle)
                with open_zip_archive(handle) as archive:
                    names = [item.filename for item in archive.infolist()]
                    if len(names) > DOCUMENT_ZIP_ENTRIES:
                        raise DocumentReadError("documentLimit")
                    if len(names) != len(set(names)):
                        raise DocumentReadError("documentDamaged")
                    yield archive
        except (zipfile.BadZipFile, xml.parsers.expat.ExpatError, KeyError, UnicodeError,
                ValueError, NotImplementedError, RuntimeError):
            raise DocumentReadError("documentDamaged")


class DOCXTextReader(ZIPDocumentReader):
    """WordprocessingML-Textläufe und Absätze, ohne Suchsemantik."""
    WORD_NAMESPACES = ("http://schemas.openxmlformats.org/wordprocessingml/2006/main",
                       "http://purl.oclc.org/ooxml/wordprocessingml/main")
    PART_KINDS = {"header": "header", "footer": "footer", "footnotes": "footnote", "endnotes": "endnote"}

    def __init__(self, budget):
        super().__init__(budget)
        self.relationship_ids = {}

    def relationships(self, archive, name, base):
        result = []
        ids = set()
        for tag, attrs in self.metadata(archive, name):
            if tag != self.REL_NAMESPACE + "}Relationship":
                continue
            identifier, kind = attrs.get("Id"), attrs.get("Type", "")
            if not identifier or identifier in ids:
                raise DocumentReadError("documentDamaged")
            ids.add(identifier)
            if not any(kind.startswith(prefix) for prefix in self.REL_PREFIXES):
                continue
            kind = kind.rsplit("/", 1)[-1]
            if kind not in ("officeDocument", *self.PART_KINDS):
                continue
            target = None if attrs.get("TargetMode") == "External" else self.target(base, attrs.get("Target"))
            self.relationship_ids[identifier] = (kind, target)
            result.append((kind, target))
        return result

    def paragraphs_in(self, archive, part, kind):
        parser = self.parser()
        queue = collections.deque()
        stack = []
        skip = None
        number = 0
        paragraph = None
        text_size = 0
        root = None
        unresolved = False
        def word(tag):
            namespace, _, local = tag.rpartition("}")
            return local if namespace in self.WORD_NAMESPACES else None
        def start(tag, attrs):
            nonlocal skip, paragraph, text_size, number, root, unresolved
            local = word(tag)
            stack.append(local)
            if root is None:
                root = local
                expected = {"document": "document", "header": "hdr", "footer": "ftr", "footnote": "footnotes", "endnote": "endnotes"}[kind]
                if root != expected:
                    raise DocumentReadError("documentDamaged")
            if len(stack) > DOCUMENT_XML_DEPTH:
                raise DocumentReadError("documentLimit")
            if skip is not None:
                return
            note_type = next((attrs.get(ns + "}type") for ns in self.WORD_NAMESPACES if ns + "}type" in attrs), None)
            if local in ("del", "moveFrom", "txbxContent") or (local in ("footnote", "endnote") and note_type in ("separator", "continuationSeparator", "continuationNotice")):
                skip = len(stack)
                return
            if local == "altChunk":
                raise DocumentReadError("documentReadError")
            if kind == "document" and local in ("headerReference", "footerReference", "footnoteReference", "endnoteReference"):
                reference_kind = local.removesuffix("Reference")
                if reference_kind in ("header", "footer"):
                    identifier = next((attrs.get(prefix.rstrip("/") + "}id") for prefix in self.REL_PREFIXES
                                       if prefix.rstrip("/") + "}id" in attrs), None)
                    relation = self.relationship_ids.get(identifier)
                    unresolved |= relation is None or relation[0] != reference_kind or relation[1] is None
                else:
                    unresolved |= not any(item[0] == reference_kind + "s" and item[1] is not None for item in self.relationship_ids.values())
            if local == "p":
                if paragraph is not None or (kind == "document" and "body" not in stack):
                    raise DocumentReadError("documentDamaged")
                number += 1
                self.paragraphs += 1
                if self.paragraphs > DOCUMENT_PARAGRAPHS:
                    raise DocumentReadError("documentLimit")
                paragraph, text_size = [], 0
            if local in ("tab", "br", "cr") and paragraph is not None:
                append("\t" if local == "tab" else "\n")
        def append(value):
            nonlocal text_size
            size = len(value.encode("utf-8"))
            text_size += size
            self.text_bytes += size
            if text_size > DOCUMENT_PARAGRAPH_BYTES or self.text_bytes > DOCUMENT_TEXT_BYTES:
                raise DocumentReadError("documentLimit")
            paragraph.append(value)
        def data(value):
            if skip is None and paragraph is not None and stack[-1] == "t":
                append(value)
        def end(tag):
            nonlocal skip, paragraph
            if skip == len(stack):
                skip = None
            elif skip is None and word(tag) == "p":
                queue.append((dict(kind="docxParagraph", part=part, partKind=kind, paragraph=number), "".join(paragraph)))
                paragraph = None
            stack.pop()
        parser.StartElementHandler, parser.EndElementHandler, parser.CharacterDataHandler = start, end, data
        for chunk in self.chunks(archive, part):
            try:
                parser.Parse(chunk, False)
            except (DocumentReadError, xml.parsers.expat.ExpatError):
                # Bereits abgeschlossene Absätze vor einem späteren Defekt
                # bleiben positive Belege. Erst weiteres Lesen sieht den Fehler.
                while queue:
                    yield queue.popleft()
                raise
            while queue:
                yield queue.popleft()
        parser.Parse(b"", True)
        while queue:
            yield queue.popleft()
        if unresolved:
            raise DocumentReadError("documentDamaged")

    def sections(self, path, deadline):
        try:
            with open_regular_file(path) as handle:
                self.catalog(handle)
                with open_zip_archive(handle) as archive:
                    names = [item.filename for item in archive.infolist()]
                    if len(names) > DOCUMENT_ZIP_ENTRIES or len(names) != len(set(names)):
                        raise DocumentReadError("documentDamaged")
                    roots = [target for kind, target in self.relationships(archive, "_rels/.rels", "") if kind == "officeDocument"]
                    if len(roots) != 1 or roots[0] is None:
                        raise DocumentReadError("documentDamaged")
                    main = roots[0]
                    self.relationship_ids = {}
                    types = self.metadata(archive, "[Content_Types].xml")
                    if not any(tag == "http://schemas.openxmlformats.org/package/2006/content-types}Override" and
                               attrs.get("PartName") == "/" + main and attrs.get("ContentType") ==
                               "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
                               for tag, attrs in types):
                        raise DocumentReadError("documentDamaged")
                    directory, name = posixpath.split(main)
                    rels = posixpath.join(directory, "_rels", name + ".rels")
                    parts = [("document", main)]
                    pending_error = None
                    try:
                        if rels in names:
                            parts += [(self.PART_KINDS[kind], target) for kind, target in self.relationships(archive, rels, directory) if kind in self.PART_KINDS]
                    except DocumentReadError as err:
                        pending_error = err
                    seen = set()
                    for kind, part in parts:
                        if time.monotonic() >= deadline:
                            raise DocumentReadError("documentTimeout")
                        if part is None:
                            raise DocumentReadError("documentReadError")
                        if part in seen:
                            continue
                        seen.add(part)
                        if len(seen) > DOCUMENT_PARTS:
                            raise DocumentReadError("documentLimit")
                        yield from self.paragraphs_in(archive, part, kind)
                    if pending_error:
                        raise pending_error
        except (zipfile.BadZipFile, xml.parsers.expat.ExpatError, KeyError, UnicodeError, ValueError, NotImplementedError, RuntimeError):
            raise DocumentReadError("documentDamaged")


class ODTTextReader(ZIPDocumentReader):
    OFFICE = "urn:oasis:names:tc:opendocument:xmlns:office:1.0}"
    TEXT = "urn:oasis:names:tc:opendocument:xmlns:text:1.0}"

    def paragraphs_in(self, archive):
        parser = self.parser()
        stack, queue = [], collections.deque()
        paragraph, skip, number, size = None, None, 0, 0
        body_seen = False
        def append(value):
            nonlocal size
            amount = len(value.encode("utf-8"))
            size += amount
            self.text_bytes += amount
            if size > DOCUMENT_PARAGRAPH_BYTES or self.text_bytes > DOCUMENT_TEXT_BYTES:
                raise DocumentReadError("documentLimit")
            paragraph.append(value)
        def start(tag, attrs):
            nonlocal paragraph, skip, number, size, body_seen
            stack.append(tag)
            if len(stack) > DOCUMENT_XML_DEPTH:
                raise DocumentReadError("documentLimit")
            if len(stack) == 1 and tag != self.OFFICE + "document-content":
                raise DocumentReadError("documentDamaged")
            if skip is not None:
                return
            if tag in (self.OFFICE + "annotation", *(self.TEXT + name for name in ("tracked-changes", "note", "table-of-content", "alphabetical-index", "bibliography", "user-index", "illustration-index", "table-index", "object-index"))) or tag.startswith("urn:oasis:names:tc:opendocument:xmlns:draw:1.0}"):
                skip = len(stack)
                return
            if tag == self.OFFICE + "text" and stack[-2:] == [self.OFFICE + "body", tag]:
                body_seen = True
            if not body_seen or self.OFFICE + "text" not in stack:
                return
            if tag in (self.TEXT + "p", self.TEXT + "h"):
                if paragraph is not None:
                    raise DocumentReadError("documentDamaged")
                number += 1
                if number > DOCUMENT_PARAGRAPHS:
                    raise DocumentReadError("documentLimit")
                paragraph, size = [], 0
            if paragraph is not None:
                if tag == self.TEXT + "s":
                    count = attrs.get(self.TEXT + "c", "1")
                    if not count.isascii() or not count.isdecimal() or len(count) > 6 or not 1 <= int(count) <= DOCUMENT_PARAGRAPH_BYTES:
                        raise DocumentReadError("documentLimit")
                    append(" " * int(count))
                elif tag in (self.TEXT + "tab", self.TEXT + "line-break"):
                    append("\t" if tag == self.TEXT + "tab" else "\n")
        def data(value):
            if skip is None and paragraph is not None:
                append(value)
        def end(tag):
            nonlocal paragraph, skip
            if skip == len(stack):
                skip = None
            elif skip is None and tag in (self.TEXT + "p", self.TEXT + "h") and paragraph is not None:
                queue.append((dict(kind="odtParagraph", part="content.xml", paragraph=number), "".join(paragraph)))
                paragraph = None
            stack.pop()
        parser.StartElementHandler, parser.EndElementHandler, parser.CharacterDataHandler = start, end, data
        for chunk in self.chunks(archive, "content.xml"):
            try:
                parser.Parse(chunk, False)
            except (DocumentReadError, xml.parsers.expat.ExpatError):
                while queue:
                    yield queue.popleft()
                raise
            while queue:
                yield queue.popleft()
        parser.Parse(b"", True)
        if not body_seen:
            raise DocumentReadError("documentDamaged")

    def sections(self, path, deadline):
        with self.package(path) as archive:
            # Der Manifesteintrag ist erforderlich; verschlüsselte Textteile
            # sind auch bei unverschlüsseltem ZIP keine lesbare Projektion.
            manifest = self.metadata(archive, "META-INF/manifest.xml")
            ns = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0}"
            if not manifest or manifest[0][0] != ns + "manifest":
                raise DocumentReadError("documentDamaged")
            if any(tag == ns + "encryption-data" for tag, attrs in manifest):
                raise DocumentReadError("documentEncrypted")
            if not any(tag == ns + "file-entry" and attrs.get(ns + "full-path") == "/" and
                       attrs.get(ns + "media-type") == "application/vnd.oasis.opendocument.text" for tag, attrs in manifest):
                raise DocumentReadError("documentDamaged")
            yield from self.paragraphs_in(archive)


class EPUBHTMLProjection(html.parser.HTMLParser):
    """Begrenzte statische HTML-Projektion; kein CSS-/Script-Interpreter."""
    VOID = frozenset("area base br col embed hr img input link meta param source track wbr".split())
    BLOCK = frozenset("address article aside blockquote div dl dt dd fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hr li main ol p pre section table tbody td th thead tfoot tr ul".split())
    EXCLUDED = frozenset("head script style nav template noscript svg math iframe object".split())

    def __init__(self, reader, part, chapter):
        super().__init__(convert_charrefs=False)
        self.reader, self.part, self.chapter = reader, part, chapter
        self.stack, self.queue, self.text = [], collections.deque(), []
        self.skip = None
        self.body_seen = False
        self.number = self.size = 0
        self.pending_space = False

    def append(self, value, literal=False):
        if self.skip is not None or "body" not in self.stack:
            return
        if not literal and "pre" not in self.stack:
            # ASCII-HTML-Leerraum kollabiert auch über Inline-Grenzen hinweg.
            pieces = re.split(r"([ \t\r\n\f]+)", value)
            for piece in pieces:
                if not piece:
                    continue
                if re.fullmatch(r"[ \t\r\n\f]+", piece):
                    self.pending_space = bool(self.text)
                else:
                    if self.pending_space:
                        self.append(" ", literal=True)
                    self.pending_space = False
                    self.append(piece, literal=True)
            return
        amount = len(value.encode("utf-8"))
        self.size += amount
        self.reader.text_bytes += amount
        if self.size > DOCUMENT_PARAGRAPH_BYTES or self.reader.text_bytes > DOCUMENT_TEXT_BYTES:
            raise DocumentReadError("documentLimit")
        self.text.append(value)

    def flush(self):
        if self.text:
            self.number += 1
            self.reader.paragraphs += 1
            if self.reader.paragraphs > DOCUMENT_PARAGRAPHS:
                raise DocumentReadError("documentLimit")
            self.queue.append((dict(kind="epubParagraph", part=self.part, chapter=self.chapter, paragraph=self.number), "".join(self.text)))
        self.text, self.size, self.pending_space = [], 0, False

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if len(self.stack) >= DOCUMENT_XML_DEPTH:
            raise DocumentReadError("documentLimit")
        if (tag == "html" and self.stack) or (tag == "body" and (self.body_seen or self.stack != ["html"])) or (tag in self.BLOCK and "p" in self.stack):
            raise DocumentReadError("documentDamaged")
        if tag == "body":
            self.body_seen = True
        excluded = tag in self.EXCLUDED or "hidden" in attrs or attrs.get("aria-hidden", "").lower() == "true"
        if self.skip is None and tag in self.BLOCK:
            self.flush()
        if tag in self.VOID:
            if tag == "br":
                self.append("\n", literal=True)
            return
        self.stack.append(tag)
        if self.skip is None and excluded:
            # Unterdrückter Inline-Text darf zwei sichtbare Wörter nicht kleben.
            self.flush()
            self.skip = len(self.stack)

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in self.VOID:
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        if tag in self.VOID or not self.stack or self.stack[-1] != tag:
            raise DocumentReadError("documentDamaged")
        if self.skip == len(self.stack):
            self.skip = None
        elif self.skip is None and (tag in self.BLOCK or tag == "body"):
            self.flush()
        self.stack.pop()

    def handle_data(self, value):
        self.append(value)

    def handle_entityref(self, name):
        value = html.entities.html5.get(name + ";")
        if value is None:
            raise DocumentReadError("documentDamaged")
        self.append(value)

    def handle_charref(self, name):
        try:
            value = chr(int(name[1:], 16) if name.lower().startswith("x") else int(name))
            if value == "\0" or 0xD800 <= ord(value) <= 0xDFFF:
                raise ValueError()
        except (ValueError, OverflowError):
            raise DocumentReadError("documentDamaged")
        self.append(value)

    def handle_decl(self, decl):
        if decl.lower().strip() != "doctype html":
            raise DocumentReadError("documentDamaged")

    def unknown_decl(self, data):
        raise DocumentReadError("documentDamaged")

    def finish(self):
        self.close()
        if self.stack or self.rawdata or not self.body_seen:
            raise DocumentReadError("documentDamaged")
        self.flush()


class EPUBTextReader(ZIPDocumentReader):
    CONTAINER = "urn:oasis:names:tc:opendocument:xmlns:container}"
    OPF = "http://www.idpf.org/2007/opf}"

    def chapters(self, archive):
        nodes = self.metadata(archive, "META-INF/container.xml", paths=True)
        if not nodes or nodes[0][0] != self.CONTAINER + "container":
            raise DocumentReadError("documentDamaged")
        roots = [attrs.get("full-path") for tag, attrs, parents in nodes if parents == (self.CONTAINER + "container", self.CONTAINER + "rootfiles", self.CONTAINER + "rootfile") and
                 attrs.get("media-type") == "application/oebps-package+xml"]
        if not roots:
            raise DocumentReadError("documentDamaged")
        # Bei mehreren Renditions ist die erste Paketbeschreibung maßgeblich.
        root = self.target("", roots[0])
        nodes = self.metadata(archive, root, paths=True)
        if not nodes or nodes[0][0] != self.OPF + "package":
            raise DocumentReadError("documentDamaged")
        manifest, spine = {}, []
        for tag, attrs, parents in nodes:
            if tag == self.OPF + "item":
                if parents != (self.OPF + "package", self.OPF + "manifest", tag):
                    raise DocumentReadError("documentDamaged")
                identifier = attrs.get("id")
                if not identifier or identifier in manifest:
                    raise DocumentReadError("documentDamaged")
                manifest[identifier] = attrs
            elif tag == self.OPF + "itemref":
                if parents != (self.OPF + "package", self.OPF + "spine", tag) or attrs.get("linear", "yes") not in ("yes", "no"):
                    raise DocumentReadError("documentDamaged")
                spine.append(attrs)
        if not spine:
            raise DocumentReadError("documentDamaged")
        for chapter, item in enumerate(spine, 1):
            attrs = manifest.get(item.get("idref"))
            if attrs is None:
                yield chapter, None
                continue
            if item.get("linear", "yes") == "no" or "nav" in attrs.get("properties", "").split():
                continue
            if attrs.get("media-type") not in ("application/xhtml+xml", "text/html"):
                yield chapter, None
                continue
            yield chapter, self.target(posixpath.dirname(root), attrs.get("href"))

    def paragraphs_in(self, archive, part, chapter):
        parser = EPUBHTMLProjection(self, part, chapter)
        decoder = None
        for chunk in self.chunks(archive, part):
            if decoder is None:
                encoding = "utf-8-sig"
                if chunk.startswith((codecs.BOM_UTF16_LE, codecs.BOM_UTF16_BE)):
                    encoding = "utf-16"
                else:
                    declaration = re.match(br'<\?xml\s+[^>]*encoding=[\'"]([^\'"]+)', chunk)
                    if declaration:
                        encoding = declaration[1].decode("ascii").lower()
                        if encoding not in ("utf-8", "utf-16", "iso-8859-1", "windows-1252"):
                            raise DocumentReadError("documentReadError")
                decoder = codecs.getincrementaldecoder(encoding)(errors="strict")
            try:
                parser.feed(decoder.decode(chunk))
                if len(parser.rawdata) > DOCUMENT_PARAGRAPH_BYTES:
                    raise DocumentReadError("documentLimit")
            except DocumentReadError:
                while parser.queue:
                    yield parser.queue.popleft()
                raise
            while parser.queue:
                yield parser.queue.popleft()
        if decoder is not None:
            parser.feed(decoder.decode(b"", final=True))
        parser.finish()
        while parser.queue:
            yield parser.queue.popleft()

    def sections(self, path, deadline):
        with self.package(path) as archive:
            if "META-INF/encryption.xml" in archive.namelist():
                # Font-Obfuscation ist für Kapiteltext irrelevant. Verschlüsselte
                # Kapitel werden erst beim angefragten Textteil abgewiesen.
                encryption = self.metadata(archive, "META-INF/encryption.xml")
                encrypted = {self.target("", attrs.get("URI")) for tag, attrs in encryption
                             if tag == "http://www.w3.org/2001/04/xmlenc#}CipherReference"}
            else:
                encrypted = set()
            pending_error = None
            count = 0
            for chapter, part in self.chapters(archive):
                count += 1
                if count > DOCUMENT_PARTS or chapter > DOCUMENT_ZIP_ENTRIES:
                    raise DocumentReadError("documentLimit")
                if time.monotonic() >= deadline:
                    raise DocumentReadError("documentTimeout")
                try:
                    if part is None:
                        raise DocumentReadError("documentReadError")
                    if part in encrypted:
                        raise DocumentReadError("documentEncrypted")
                    yield from self.paragraphs_in(archive, part, chapter)
                except (DocumentReadError, xml.parsers.expat.ExpatError, UnicodeError, KeyError, zipfile.BadZipFile) as err:
                    pending_error = err if isinstance(err, DocumentReadError) else DocumentReadError("documentDamaged")
                    if pending_error.reason in ("documentLimit", "documentTimeout"):
                        raise pending_error
                    if self.on_issue:
                        self.on_issue(pending_error.reason)
            if pending_error:
                raise pending_error


class _XLSXSharedStrings:
    def __init__(self, reader, archive, part):
        self.reader = reader
        self.archive = archive
        self.part = part
        self.stream = None
        self.cache = []
        self.error = None

    def lookup(self, raw):
        if not re.fullmatch(r"[0-9]{1,6}", raw):
            raise DocumentReadError("documentDamaged")
        index = int(raw)
        if index >= XLSX_SHARED_STRINGS:
            raise DocumentReadError("documentLimit")
        # Ein Fehler im ungelesenen Rest entwertet bereits gelesene Strings nicht.
        if index < len(self.cache):
            return self.cache[index]
        if self.error:
            raise self.error
        if self.part is None:
            raise DocumentReadError("documentDamaged")
        if self.stream is None:
            self.stream = self.reader.strings_in(self.archive, self.part)
        try:
            while index >= len(self.cache):
                self.cache.append(next(self.stream))
        except (StopIteration, xml.parsers.expat.ExpatError, UnicodeError):
            self.error = DocumentReadError("documentDamaged")
            raise self.error
        except DocumentReadError as error:
            self.error = error
            raise
        return self.cache[index]

    def close(self):
        if self.stream is not None:
            self.stream.close()


class XLSXTextReader(ZIPDocumentReader):
    """Zellprojektion mit fortsetzbarer Shared-String-Tabelle, ohne Berechnung."""
    NAMESPACES = ("http://schemas.openxmlformats.org/spreadsheetml/2006/main",
                  "http://purl.oclc.org/ooxml/spreadsheetml/main")
    VALUE_KINDS = ("text", "number", "boolean", "date", "cachedString", "cachedNumber", "cachedBoolean", "cachedDate")

    def __init__(self, budget):
        super().__init__(budget)
        self.cells = self.shared_bytes = 0
        self.pending_error = None

    @staticmethod
    def decoded(value):
        # OOXML maskiert Steuerzeichen und auch den maskierenden Unterstrich.
        # Ein Ersetzen in einem Durchlauf bewahrt _x005F_x0041_ als Literal.
        value = re.sub(r"_x([0-9a-fA-F]{4})_", lambda match: chr(int(match[1], 16)), value)
        return value.encode("utf-16-le", "surrogatepass").decode("utf-16-le", "strict")

    @staticmethod
    def address(value):
        match = re.fullmatch(r"([A-Z]{1,3})([1-9][0-9]{0,6})", value or "")
        if match is None:
            raise DocumentReadError("documentDamaged")
        column = 0
        for char in match[1]:
            column = column * 26 + ord(char) - 64
        if column > 16384 or int(match[2]) > 1048576:
            raise DocumentReadError("documentDamaged")
        return int(match[2]), column

    def issue(self, reason):
        if reason in ("documentLimit", "documentTimeout"):
            raise DocumentReadError(reason)
        self.pending_error = DocumentReadError(reason)
        if self.on_issue:
            self.on_issue(reason)

    def workbook(self, archive):
        roots = [target for kind, target in self.relations(archive, "_rels/.rels", "").values() if kind == "officeDocument"]
        if len(roots) != 1 or roots[0] is None:
            raise DocumentReadError("documentDamaged")
        main = roots[0]
        types = self.metadata(archive, "[Content_Types].xml")
        if not any(tag == "http://schemas.openxmlformats.org/package/2006/content-types}Override" and
                   attrs.get("PartName") == "/" + main and attrs.get("ContentType") ==
                   "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml" for tag, attrs in types):
            raise DocumentReadError("documentDamaged")
        directory, name = posixpath.split(main)
        relations = self.relations(archive, posixpath.join(directory, "_rels", name + ".rels"), directory)
        shared = [target for kind, target in relations.values() if kind == "sharedStrings"]
        if len(shared) > 1:
            raise DocumentReadError("documentDamaged")
        nodes = self.metadata(archive, main, paths=True)
        ns = nodes[0][0].rpartition("}")[0] if nodes else ""
        if ns not in self.NAMESPACES or nodes[0][0] != ns + "}workbook":
            raise DocumentReadError("documentDamaged")
        sheets, identifiers, names = [], set(), set()
        for tag, attrs, path in nodes:
            if tag != ns + "}sheet":
                continue
            if path != (ns + "}workbook", ns + "}sheets", tag):
                raise DocumentReadError("documentDamaged")
            sheet = self.decoded(attrs.get("name", ""))
            identifier = next((attrs[prefix.rstrip("/") + "}id"] for prefix in self.REL_PREFIXES if prefix.rstrip("/") + "}id" in attrs), None)
            if not sheet or len(sheet) > 256 or "\0" in sheet or sheet in names or not identifier or identifier in identifiers:
                raise DocumentReadError("documentDamaged")
            identifiers.add(identifier); names.add(sheet)
            sheets.append((sheet, relations.get(identifier)))
        if not sheets:
            raise DocumentReadError("documentDamaged")
        return sheets, shared[0] if shared else None

    def strings_in(self, archive, part):
        parser = self.parser()
        stack, queue = [], collections.deque()
        text, size, count = None, 0, 0
        def local(tag):
            ns, _, name = tag.rpartition("}")
            return name if ns in self.NAMESPACES else None
        def start(tag, attrs):
            nonlocal text, size, count
            name = local(tag); stack.append(name)
            if len(stack) > DOCUMENT_XML_DEPTH:
                raise DocumentReadError("documentLimit")
            if len(stack) == 1 and name != "sst":
                raise DocumentReadError("documentDamaged")
            if name == "si":
                if stack != ["sst", "si"]:
                    raise DocumentReadError("documentDamaged")
                count += 1
                if count > XLSX_SHARED_STRINGS:
                    raise DocumentReadError("documentLimit")
                text, size = [], 0
        def data(value):
            nonlocal size
            if text is not None and (stack == ["sst", "si", "t"] or stack == ["sst", "si", "r", "t"]):
                size += len(value.encode("utf-8"))
                if size > DOCUMENT_PARAGRAPH_BYTES:
                    raise DocumentReadError("documentLimit")
                text.append(value)
        def end(tag):
            nonlocal text
            if stack == ["sst", "si"]:
                value = self.decoded("".join(text))
                self.shared_bytes += len(value.encode("utf-8"))
                if self.shared_bytes > XLSX_SHARED_TEXT_BYTES:
                    raise DocumentReadError("documentLimit")
                queue.append(value); text = None
            stack.pop()
        parser.StartElementHandler, parser.EndElementHandler, parser.CharacterDataHandler = start, end, data
        for chunk in self.chunks(archive, part):
            try:
                parser.Parse(chunk, False)
            except (DocumentReadError, xml.parsers.expat.ExpatError, UnicodeError):
                while queue:
                    yield queue.popleft()
                raise
            while queue:
                yield queue.popleft()
        parser.Parse(b"", True)

    def cells_in(self, archive, part):
        with contextlib.closing(self.chunks(archive, part)) as chunks:
            functions = native_bindings.native_xlsx_functions() if native_bindings is not None else None
            if functions is not None:
                first = next(chunks, b"")
                chunks = chain((first,), chunks) if first else iter(())
                if native_bindings.native_xlsx_utf8(first):
                    yield from self.native_cells_in(chunks, functions)
                    return
            yield from self.python_cells_in(chunks)

    def native_cells_in(self, chunks, functions):
        _, api, create, read, free = functions
        sheet = None
        previous_cells = self.cells
        try:
            # Die Dokumentfrist darf den Rückgabewert des Allokators nicht
            # vor der Übergabe an die Python-Aufräumlogik verwerfen.
            with block_signals("SIGALRM"):
                sheet = create(api, DOCUMENT_XML_DEPTH, XLSX_CELLS - self.cells, DOCUMENT_PARAGRAPH_BYTES)
            if not sheet:
                yield from self.python_cells_in(chunks)
                return
            batch = native_bindings.XlsxWorksheetBatch()
            for chunk in chain(chunks, (b"",)):
                status = read(sheet, chunk, len(chunk), not chunk, ctypes.byref(batch))
                self.cells = previous_cells + batch.cells
                if batch.size:
                    yield from native_bindings.native_xlsx_records(ctypes.string_at(batch.data, batch.size))
                if status:
                    raise DocumentReadError("documentDamaged" if status == 1 else "documentLimit")
        finally:
            if sheet:
                free(sheet)

    def python_cells_in(self, chunks):
        parser = self.parser()
        stack, queue, seen = [], collections.deque(), set()
        cell = None
        size = 0
        sheet_data = False
        row_number = None
        def local(tag):
            ns, _, name = tag.rpartition("}")
            return name if ns in self.NAMESPACES else None
        def start(tag, attrs):
            nonlocal cell, size, sheet_data, row_number
            name = local(tag); stack.append(name)
            if len(stack) > DOCUMENT_XML_DEPTH:
                raise DocumentReadError("documentLimit")
            if len(stack) == 1 and name != "worksheet":
                raise DocumentReadError("documentDamaged")
            if name == "sheetData" and stack == ["worksheet", "sheetData"]:
                if sheet_data:
                    raise DocumentReadError("documentDamaged")
                sheet_data = True
            if name == "row" and stack == ["worksheet", "sheetData", "row"]:
                raw = attrs.get("r")
                if raw is not None and (not re.fullmatch(r"[1-9][0-9]{0,6}", raw) or int(raw) > 1048576):
                    raise DocumentReadError("documentDamaged")
                row_number = int(raw) if raw is not None else None
            if name == "c":
                if stack != ["worksheet", "sheetData", "row", "c"]:
                    raise DocumentReadError("documentDamaged")
                self.cells += 1
                if self.cells > XLSX_CELLS:
                    raise DocumentReadError("documentLimit")
                address = attrs.get("r")
                row, column = self.address(address)
                if row_number is not None and row != row_number:
                    raise DocumentReadError("documentDamaged")
                if address in seen:
                    raise DocumentReadError("documentDamaged")
                seen.add(address)
                cell, size = dict(address=address, type=attrs.get("t", "n"), formula=False, value=None, text=None), 0
            if cell is not None and len(stack) == 5:
                if name == "f":
                    if cell["formula"]:
                        raise DocumentReadError("documentDamaged")
                    cell["formula"] = True
                if name in ("v", "is"):
                    key = "value" if name == "v" else "text"
                    if cell[key] is not None:
                        raise DocumentReadError("documentDamaged")
                    cell[key] = []
        def data(value):
            nonlocal size
            if cell is None:
                return
            key = None
            if stack == ["worksheet", "sheetData", "row", "c", "v"]:
                key = "value"
            elif stack in (["worksheet", "sheetData", "row", "c", "is", "t"], ["worksheet", "sheetData", "row", "c", "is", "r", "t"]):
                key = "text"
            if key is not None:
                size += len(value.encode("utf-8"))
                if size > DOCUMENT_PARAGRAPH_BYTES:
                    raise DocumentReadError("documentLimit")
                cell[key].append(value)
        def end(tag):
            nonlocal cell
            if stack == ["worksheet", "sheetData", "row", "c"]:
                queue.append(cell); cell = None
            stack.pop()
        parser.StartElementHandler, parser.EndElementHandler, parser.CharacterDataHandler = start, end, data
        for chunk in chunks:
            try:
                parser.Parse(chunk, False)
            except (DocumentReadError, xml.parsers.expat.ExpatError):
                while queue:
                    yield queue.popleft()
                raise
            while queue:
                yield queue.popleft()
        parser.Parse(b"", True)
        if not sheet_data:
            raise DocumentReadError("documentDamaged")

    def _cell_value(self, cell, strings):
        kind, formula = cell["type"], cell["formula"]
        if kind not in ("s", "str", "inlineStr", "n", "b", "d"):
            raise DocumentReadError("documentReadError")
        if kind == "inlineStr":
            if formula or cell["text"] is None or cell["value"] is not None:
                raise DocumentReadError("documentDamaged")
            return self.decoded("".join(cell["text"])), "text"
        if cell["text"] is not None:
            raise DocumentReadError("documentDamaged")
        if cell["value"] is None:
            if formula:
                raise DocumentReadError("documentReadError")
            return None
        raw = "".join(cell["value"])
        if kind in ("s", "str"):
            text = strings.lookup(raw) if kind == "s" else self.decoded(raw)
            return text, "cachedString" if formula else "text"
        if kind == "n":
            if not re.fullmatch(r"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?", raw):
                raise DocumentReadError("documentReadError")
            return raw, "cachedNumber" if formula else "number"
        if kind == "b" and raw in ("0", "1"):
            text = "TRUE" if raw == "1" else "FALSE"
            return text, "cachedBoolean" if formula else "boolean"
        if kind == "d":
            try:
                datetime.datetime.fromisoformat(raw.replace("Z", "+00:00"))
            except ValueError:
                raise DocumentReadError("documentReadError")
            return raw, "cachedDate" if formula else "date"
        raise DocumentReadError("documentReadError")

    def _sheet_sections(self, archive, part, sheet, sheet_index, strings):
        for cell in self.cells_in(archive, part):
            try:
                projected = self._cell_value(cell, strings)
                if projected is None:
                    continue
                text, value_kind = projected
                self.text_bytes += len(text.encode("utf-8"))
                if self.text_bytes > DOCUMENT_TEXT_BYTES:
                    raise DocumentReadError("documentLimit")
            except (DocumentReadError, UnicodeError) as err:
                self.issue(err.reason if isinstance(err, DocumentReadError) else "documentDamaged")
                continue
            yield dict(kind="xlsxCell", part=part, sheet=sheet, sheetIndex=sheet_index,
                       cell=cell["address"], valueKind=value_kind), text

    def sections(self, path, deadline):
        with self.package(path) as archive:
            sheets, shared_part = self.workbook(archive)
            with contextlib.closing(_XLSXSharedStrings(self, archive, shared_part)) as strings:
                for sheet_index, (sheet, relation) in enumerate(sheets, 1):
                    if sheet_index > DOCUMENT_PARTS:
                        raise DocumentReadError("documentLimit")
                    if time.monotonic() >= deadline:
                        raise DocumentReadError("documentTimeout")
                    try:
                        if relation is None or relation[0] != "worksheet" or relation[1] is None:
                            raise DocumentReadError("documentReadError")
                        yield from self._sheet_sections(archive, relation[1], sheet, sheet_index, strings)
                    except (DocumentReadError, xml.parsers.expat.ExpatError, UnicodeError, zipfile.BadZipFile) as err:
                        self.issue(err.reason if isinstance(err, DocumentReadError) else "documentDamaged")
                if self.pending_error:
                    raise self.pending_error


@dataclass
class _PPTXSlideObject:
    depth: int
    kind: str
    identifier: Optional[str] = None
    paragraph: int = 0
    row: int = 0
    column: int = 0
    bodies: int = 0
    table: bool = False
    embed: Optional[str] = None
    blip_seen: bool = False


class _PPTXSlideXML:
    SHAPE_TREE = ("p:sld", "p:cSld", "p:spTree")
    NONVISUAL = {"p:sp": "p:nvSpPr", "p:graphicFrame": "p:nvGraphicFramePr",
                 "p:grpSp": "p:nvGrpSpPr", "p:pic": "p:nvPicPr", "p:cxnSp": "p:nvCxnSpPr"}
    GRAPHIC_DATA = ("a:graphic", "a:graphicData")
    TABLE = GRAPHIC_DATA + ("a:tbl",)
    TABLE_ROW = TABLE + ("a:tr",)
    TABLE_CELL = TABLE_ROW + ("a:tc",)
    TABLE_BODY = TABLE_CELL + ("a:txBody",)

    def __init__(self, reader, part, slide):
        self.reader = reader
        self.part = part
        self.slide = slide
        self.stack = []
        self.objects = []
        self.identifiers = set()
        self.queue = collections.deque()
        self.tree_seen = False
        self.paragraph = None
        self.paragraph_path = None
        self.text_size = 0

    def _identifier(self, value):
        if not re.fullmatch(r"[+]?[0-9]{1,10}", value.strip()):
            raise DocumentReadError("documentDamaged")
        number = int(value)
        if number > 4294967295 or number in self.identifiers:
            raise DocumentReadError("documentDamaged")
        self.identifiers.add(number)
        return str(number)

    def start(self, tag, attrs):
        name = self.reader.local(tag)
        self.stack.append(name)
        depth = len(self.stack)
        if depth > DOCUMENT_XML_DEPTH:
            raise DocumentReadError("documentLimit")
        if depth == 1 and name != "p:sld":
            raise DocumentReadError("documentDamaged")
        if depth == 3 and tuple(self.stack) == self.SHAPE_TREE:
            if self.tree_seen:
                raise DocumentReadError("documentDamaged")
            self.tree_seen = True
        if name in self.NONVISUAL:
            self._start_object(name, depth)
        if name == "p:cNvPr" and tuple(self.stack) == self.SHAPE_TREE + ("p:nvGrpSpPr", "p:cNvPr"):
            self._identifier(attrs.get("id", ""))
        if self.objects:
            obj = self.objects[-1]
            self._start_object_element(obj, tuple(self.stack[obj.depth:]), attrs)
        if self.paragraph is not None and tuple(self.stack) == self.paragraph_path + ("a:br",):
            self._append_text("\n")

    def _start_object(self, name, depth):
        if tuple(self.stack[:-1]) != self.SHAPE_TREE:
            if not self.objects:
                return
            parent = self.objects[-1]
            if parent.kind != "p:grpSp" or depth != parent.depth + 1:
                return
        self.reader.objects += 1
        if self.reader.objects > PPTX_OBJECTS:
            raise DocumentReadError("documentLimit")
        self.objects.append(_PPTXSlideObject(depth, name))

    def _start_object_element(self, obj, relative, attrs):
        if relative == (self.NONVISUAL[obj.kind], "p:cNvPr"):
            if obj.identifier is not None:
                raise DocumentReadError("documentDamaged")
            obj.identifier = self._identifier(attrs.get("id", ""))
        elif obj.kind == "p:graphicFrame":
            self._start_table_element(obj, relative, attrs)
        elif obj.kind == "p:sp":
            self._start_text_element(obj, relative, ("p:txBody",), "shape")
        elif obj.kind == "p:pic" and self.reader.ocr_reader is not None and relative == ("p:blipFill", "a:blip"):
            embeds = [attrs[key] for prefix in self.reader.REL_PREFIXES
                      if (key := prefix.rstrip("/") + "}embed") in attrs]
            obj.embed = embeds[0] if len(embeds) == 1 and not obj.blip_seen else None
            obj.blip_seen = True

    def _start_table_element(self, obj, relative, attrs):
        if relative == self.GRAPHIC_DATA:
            obj.table = attrs.get("uri") in tuple(ns + "/table" for ns in self.reader.DRAWING)
        elif relative == self.TABLE:
            if not obj.table:
                raise DocumentReadError("documentDamaged")
        elif relative == self.TABLE_ROW:
            obj.row += 1
            if obj.row > PPTX_TABLE_ROWS:
                raise DocumentReadError("documentLimit")
            obj.column = 0
        elif relative == self.TABLE_CELL:
            self.reader.cells += 1
            if self.reader.cells > PPTX_TABLE_CELLS:
                raise DocumentReadError("documentLimit")
            obj.column += 1
            obj.paragraph = obj.bodies = 0
        else:
            self._start_text_element(obj, relative, self.TABLE_BODY, "table")

    def _start_text_element(self, obj, relative, body_path, kind):
        if relative == body_path:
            obj.bodies += 1
            if obj.bodies > 1:
                raise DocumentReadError("documentDamaged")
        elif relative == body_path + ("a:p",):
            self._start_paragraph(obj, kind)

    def _start_paragraph(self, obj, kind):
        if obj.identifier is None or self.paragraph is not None:
            raise DocumentReadError("documentDamaged")
        self.reader.paragraphs += 1
        obj.paragraph += 1
        if self.reader.paragraphs > DOCUMENT_PARAGRAPHS:
            raise DocumentReadError("documentLimit")
        position = dict(kind="pptxParagraph", part=self.part, slide=self.slide,
                        objectID=obj.identifier, objectKind=kind, paragraph=obj.paragraph)
        if kind == "table":
            position.update(row=obj.row, column=obj.column)
        self.paragraph, self.paragraph_path, self.text_size = (position, []), tuple(self.stack), 0

    def _append_text(self, value):
        size = len(value.encode("utf-8"))
        self.text_size += size
        self.reader.text_bytes += size
        if self.text_size > DOCUMENT_PARAGRAPH_BYTES or self.reader.text_bytes > DOCUMENT_TEXT_BYTES:
            raise DocumentReadError("documentLimit")
        self.paragraph[1].append(value)

    def data(self, value):
        if self.paragraph is not None and tuple(self.stack) == self.paragraph_path + ("a:r", "a:t"):
            self._append_text(value)

    def end(self, tag):
        if self.paragraph is not None and tuple(self.stack) == self.paragraph_path:
            position, runs = self.paragraph
            self.queue.append((position, "".join(runs)))
            self.paragraph = self.paragraph_path = None
        if self.objects:
            self._end_object_element(self.objects[-1])
        self.stack.pop()

    def _end_object_element(self, obj):
        if obj.kind == "p:graphicFrame" and tuple(self.stack[obj.depth:]) == self.TABLE_CELL and obj.bodies != 1:
            raise DocumentReadError("documentDamaged")
        if obj.depth != len(self.stack):
            return
        self.objects.pop()
        if obj.identifier is None:
            raise DocumentReadError("documentDamaged")
        if self.reader.ocr_reader is not None and obj.kind == "p:pic":
            position = dict(kind="pptxOCR", part=self.part, slide=self.slide,
                            objectID=obj.identifier, objectKind="picture")
            self.queue.append((position, obj.embed))


class PPTXTextReader(ZIPDocumentReader):
    """Gespeicherter Folientext in Präsentations-/Objektreihenfolge, ohne Layout."""
    PRESENTATION = ("http://schemas.openxmlformats.org/presentationml/2006/main",
                    "http://purl.oclc.org/ooxml/presentationml/main")
    DRAWING = ("http://schemas.openxmlformats.org/drawingml/2006/main",
               "http://purl.oclc.org/ooxml/drawingml/main")

    def __init__(self, budget, ocr_reader=None):
        super().__init__(budget)
        self.objects = self.cells = 0
        self.pending_error = None
        self.ocr_reader = ocr_reader
        self.image_attempts = self.image_bytes = 0
        self.ocr_seconds = 0.0

    def issue(self, reason):
        if reason in ("documentLimit", "documentTimeout"):
            raise DocumentReadError(reason)
        self.pending_error = DocumentReadError(reason)
        if self.on_issue:
            self.on_issue(reason)

    @classmethod
    def local(cls, tag):
        ns, _, name = tag.rpartition("}")
        if ns in cls.PRESENTATION:
            return "p:" + name
        if ns in cls.DRAWING:
            return "a:" + name
        return None

    def presentation(self, archive):
        roots = [target for kind, target in self.relations(archive, "_rels/.rels", "").values() if kind == "officeDocument"]
        if len(roots) != 1 or roots[0] is None:
            raise DocumentReadError("documentDamaged")
        main = roots[0]
        types = self.metadata(archive, "[Content_Types].xml")
        if not any(tag == "http://schemas.openxmlformats.org/package/2006/content-types}Override" and
                   attrs.get("PartName") == "/" + main and attrs.get("ContentType") ==
                   "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml" for tag, attrs in types):
            raise DocumentReadError("documentDamaged")
        directory, name = posixpath.split(main)
        relations = self.relations(archive, posixpath.join(directory, "_rels", name + ".rels"), directory)
        nodes = self.metadata(archive, main, paths=True)
        if not nodes or self.local(nodes[0][0]) != "p:presentation":
            raise DocumentReadError("documentDamaged")
        slides, seen = [], set()
        for tag, attrs, path in nodes:
            if self.local(tag) == "p:sldId":
                if [self.local(value) for value in path] != ["p:presentation", "p:sldIdLst", "p:sldId"]:
                    raise DocumentReadError("documentDamaged")
                identifier = next((attrs.get(prefix.rstrip("/") + "}id") for prefix in self.REL_PREFIXES
                                   if prefix.rstrip("/") + "}id" in attrs), None)
                if not identifier or identifier in seen:
                    raise DocumentReadError("documentDamaged")
                seen.add(identifier)
                slides.append(relations.get(identifier))
        return slides

    def paragraphs_in(self, archive, part, slide):
        parser = self.parser()
        state = _PPTXSlideXML(self, part, slide)
        parser.StartElementHandler = state.start
        parser.EndElementHandler = state.end
        parser.CharacterDataHandler = state.data
        for chunk in self.chunks(archive, part):
            try:
                parser.Parse(chunk, False)
            except (DocumentReadError, xml.parsers.expat.ExpatError):
                # Fertige Absätze können vor einem Fehler im selben Block belegen.
                while state.queue:
                    yield state.queue.popleft()
                raise
            while state.queue:
                yield state.queue.popleft()
        parser.Parse(b"", True)
        if not state.tree_seen:
            raise DocumentReadError("documentDamaged")

    def picture_sections(self, archive, position, relation, deadline):
        if self.image_attempts >= PPTX_OCR_IMAGES or self.image_bytes >= PPTX_OCR_TOTAL_BYTES or self.ocr_seconds >= PPTX_OCR_SECONDS:
            raise DocumentReadError("ocrLimit")
        self.image_attempts += 1
        if relation is None or relation[0] != "image" or not relation[1]:
            raise DocumentReadError("ocrReadError")
        part = relation[1]
        suffix = posixpath.splitext(part)[1].lower()
        if suffix not in OCR_EXTENSIONS:
            raise DocumentReadError("ocrDamaged")
        info = archive.getinfo(part)
        if info.flag_bits & 1 or info.is_dir():
            raise DocumentReadError("ocrDamaged")
        if info.file_size > min(PPTX_OCR_IMAGE_BYTES, PPTX_OCR_TOTAL_BYTES - self.image_bytes):
            raise DocumentReadError("ocrLimit")
        if not self.ocr_reader.path:
            raise DocumentReadError("ocrHelperUnavailable")
        started = time.monotonic()
        image_deadline = min(deadline, started + PPTX_OCR_SECONDS - self.ocr_seconds)
        try:
            with open_document_temporary(suffix) as image, archive.open(info) as member:
                for chunk in self.budget.iter_chunks(member, part, info.file_size, info.compress_size):
                    self.image_bytes += len(chunk)
                    if self.image_bytes > PPTX_OCR_TOTAL_BYTES or image.tell() + len(chunk) > PPTX_OCR_IMAGE_BYTES:
                        raise DocumentReadError("ocrLimit")
                    if time.monotonic() >= image_deadline:
                        raise DocumentReadError("ocrTimeout")
                    image.write(chunk)
                image_path = finish_document_temporary(image)
                for block, text in self.ocr_reader.sections(image_path, image_deadline):
                    self.text_bytes += len(text.encode("utf-8"))
                    if self.text_bytes > DOCUMENT_TEXT_BYTES:
                        raise DocumentReadError("documentLimit")
                    locator = dict(position, block=block["block"], confidence=block["confidence"],
                                   region=block["region"], reader=PPTX_OCR_READER)
                    if PPTX_OCR_READER in FINGERPRINTED_PPTX_OCR_READERS:
                        locator["readerFingerprint"] = self.ocr_reader.reader_fingerprint
                    yield locator, text
        finally:
            self.ocr_seconds += time.monotonic() - started

    def sections(self, path, deadline):
        with self.package(path) as archive:
            for number, relation in enumerate(self.presentation(archive), 1):
                if number > PPTX_SLIDES:
                    raise DocumentReadError("documentLimit")
                if time.monotonic() >= deadline:
                    raise DocumentReadError("documentTimeout")
                try:
                    if relation is None or relation[0] != "slide" or relation[1] is None:
                        raise DocumentReadError("documentReadError")
                    part = relation[1]
                    relations = None
                    for position, text in self.paragraphs_in(archive, part, number):
                        if position["kind"] != "pptxOCR":
                            if self.ocr_reader is not None:
                                position = dict(position, reader=PPTX_OCR_READER)
                            yield position, text
                            continue
                        if self.on_issue:
                            self.on_issue("ocrProjection")
                        try:
                            if relations is None and text is not None:
                                directory, name = posixpath.split(part)
                                relations = self.relations(archive, posixpath.join(directory, "_rels", name + ".rels"), directory)
                            yield from self.picture_sections(archive, position, (relations or {}).get(text), deadline)
                        except (DocumentReadError, ArchiveLimitError) as error:
                            self.issue(error.reason)
                        except (KeyError, zipfile.BadZipFile, zlib.error, lzma.LZMAError, EOFError, NotImplementedError,
                                xml.parsers.expat.ExpatError, UnicodeError, OSError):
                            self.issue("ocrReadError")
                except (DocumentReadError, xml.parsers.expat.ExpatError, UnicodeError, zipfile.BadZipFile) as err:
                    self.issue(err.reason if isinstance(err, DocumentReadError) else "documentDamaged")
            if self.pending_error:
                raise self.pending_error


PACKAGE_DOCUMENT_READERS = {".docx": DOCXTextReader, ".odt": ODTTextReader, ".epub": EPUBTextReader, ".xlsx": XLSXTextReader, ".pptx": PPTXTextReader}
PACKAGE_DOCUMENT_ENCODINGS = {".docx": DOCX_ENCODING, ".odt": ODT_ENCODING, ".epub": EPUB_ENCODING, ".xlsx": XLSX_ENCODING, ".pptx": PPTX_ENCODING}
PACKAGE_QUERY_READERS = {"docx-v1": DOCXTextReader, "odt-v1": ODTTextReader, "epub-v1": EPUBTextReader, "xlsx-v1": XLSXTextReader, "pptx-v1": PPTXTextReader}


@contextlib.contextmanager
def open_document_temporary(suffix):
    with contextlib.ExitStack() as cleanup:
        # Die Datei muss vor Zustellung eines Abbruchs zum Aufräumen registriert sein.
        with block_signals("SIGINT", "SIGTERM", "SIGHUP", "SIGALRM"):
            if WINDOWS:
                # Ein normal geöffneter zweiter Leser teilt O_TEMPORARY nicht.
                directory = cleanup.enter_context(tempfile.TemporaryDirectory())
                temporary = cleanup.enter_context(open(os.path.join(directory, "document" + suffix), "x+b"))
            else:
                temporary = cleanup.enter_context(tempfile.NamedTemporaryFile(suffix=suffix))
        yield temporary


def finish_document_temporary(stream):
    path = stream.name
    stream.flush()
    if WINDOWS:
        # Der Dokumenthelfer lässt keine parallelen Schreiber zu. Das
        # TemporaryDirectory hält den Pfad bis zum Ende des Lesens bereit.
        stream.close()
    return path


def copy_helper_stream(source, target, limit, deadline=math.inf):
    """Externe Leser dürfen unter Windows den geprüften Pfad nicht neu öffnen."""
    if os.fstat(source.fileno()).st_size > limit:
        raise ArchiveLimitError(_tr("Quelldatei zu groß für lokale Kopie",
                                    "source too large for local copy"))
    remaining = limit
    while True:
        if time.monotonic() >= deadline:
            raise PreviewLoadLimit()
        chunk = source.read(min(1024 * 1024, remaining + 1))
        if not chunk:
            return
        remaining -= len(chunk)
        if remaining < 0:
            raise ArchiveLimitError(_tr("Quelldatei zu groß für lokale Kopie",
                                        "source too large for local copy"))
        target.write(chunk)


def copy_local_helper_source(path, target):
    with open_regular_file(path) as source:
        copy_helper_stream(source, target, DEFAULT_MAX_ARCHIVE_TOTAL_BYTES)


class PDFTextReader:
    """Ein wiederverwendeter Datenhelfer; jede Seite wird einzeln angefordert.

    stdout ist größen-/zeitbegrenzt. PDFKit-Diagnosen gehen nicht in eine
    ungelesene stderr-Pipe; definierte Fehler kommen über das Protokoll.
    """
    unavailable_reason = "documentHelperUnavailable"
    read_error_reason = "documentReadError"
    limit_reason = "documentLimit"
    timeout_reason = "documentTimeout"
    accepted_reasons = frozenset(("documentEncrypted", "documentDamaged", "documentLimit", "documentReadError"))
    if WINDOWS:
        accepted_reasons = accepted_reasons | {"documentHelperUnavailable"}

    def __init__(self, path):
        self.path = path
        self.process = None
        self.documents = 0

    def exchange(self, request, deadline):
        if time.monotonic() >= deadline:
            raise DocumentReadError(self.timeout_reason)
        if self.process is None:
            if not self.path:
                raise DocumentReadError(self.unavailable_reason)
            try:
                self.process = subprocess.Popen([self.path], stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0,
                    **HELPER_PROCESS_OPTIONS)
            except OSError:
                raise DocumentReadError(self.unavailable_reason)
        try:
            payload = json.dumps(request, ensure_ascii=True).encode("ascii") + b"\n"
            if len(payload) > 65536:
                raise DocumentReadError(self.read_error_reason)
            data = (self.windows_exchange_bytes(self.process, payload, deadline) if WINDOWS else
                    self.unix_exchange_bytes(self.process, payload, deadline))
            response = json.loads(data)
            if not has_schema_version(response, (1,)) \
                    or type(response.get("ok")) is not bool:
                raise DocumentReadError(self.read_error_reason)
            if not response["ok"]:
                reason = response.get("reason")
                if reason not in self.accepted_reasons:
                    reason = self.read_error_reason
                raise DocumentReadError(reason)
            if WINDOWS or sys.platform.startswith("linux"):
                fingerprint = response.get("readerFingerprint")
                if (not isinstance(fingerprint, str) or re.fullmatch(r"[a-f0-9]{64}", fingerprint) is None
                        or (WINDOWS and getattr(self, "reader_fingerprint", fingerprint) != fingerprint)):
                    self.close()
                    raise DocumentReadError(self.read_error_reason)
                self.reader_fingerprint = fingerprint
            return response
        except (OSError, ValueError):
            self.close()
            raise DocumentReadError(self.read_error_reason)

    def response_bytes(self, read):
        data = bytearray()
        while True:
            chunk = read()
            if not chunk:
                raise DocumentReadError(self.read_error_reason)
            data.extend(chunk)
            if len(data) > 2 * 1024 * 1024:
                raise DocumentReadError(self.limit_reason)
            if b"\n" in chunk:
                if not data.endswith(b"\n") or data.count(b"\n") != 1:
                    raise DocumentReadError(self.read_error_reason)
                return data

    def unix_exchange_bytes(self, process, payload, deadline):
        # Auch ein weggebrochener Helfer darf beim Schreiben nicht blockieren.
        os.set_blocking(process.stdin.fileno(), False)
        offset = 0
        while offset < len(payload):
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([], [process.stdin], [], remaining)[1]:
                raise DocumentReadError(self.timeout_reason)
            offset += os.write(process.stdin.fileno(), payload[offset:])
        def read():
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([process.stdout], [], [], remaining)[0]:
                raise DocumentReadError(self.timeout_reason)
            return os.read(process.stdout.fileno(), 65536)
        return self.response_bytes(read)

    def windows_exchange_bytes(self, process, payload, deadline):
        # Winsock-select kann keine Prozess-Pipes überwachen. Die Hauptschleife
        # wartet mit Frist auf eine begrenzte Antwort und beendet bei Abbruch
        # den Helfer, damit der offene Pipe-Aufruf ebenfalls zurückkehrt.
        result = queue.Queue(maxsize=1)
        def exchange():
            try:
                offset = 0
                while offset < len(payload):
                    count = process.stdin.write(payload[offset:])
                    if not count:
                        raise DocumentReadError(self.read_error_reason)
                    offset += count
                result.put(self.response_bytes(lambda: process.stdout.read(65536)))
            except (OSError, ValueError, DocumentReadError) as error:
                result.put(error)
        worker = threading.Thread(target=exchange, name="favenio-document-pipe", daemon=True)
        worker.start()
        try:
            data = result.get(timeout=max(0.0, deadline - time.monotonic()))
            if isinstance(data, Exception):
                raise data
            return data
        except queue.Empty:
            self.close()
            raise DocumentReadError(self.timeout_reason) from None
        except BaseException:
            self.close()
            raise
        finally:
            worker.join(timeout=0.2)

    def pages(self, path, deadline):
        if self.documents >= 32:
            self.close()
        self.documents += 1
        try:
            response = self.exchange(dict(operation="open", path=os.path.abspath(path)), deadline)
            count = response.get("pageCount")
            if type(count) is not int or not 0 < count <= 10000000:
                raise DocumentReadError("documentDamaged")
            total = 0
            any_text = False
            for index in range(min(count, DOCUMENT_PAGES)):
                response = self.exchange(dict(operation="page", index=index), deadline)
                text = response.get("text")
                if type(response.get("page")) is not int or response["page"] != index + 1 or not isinstance(text, str):
                    raise DocumentReadError("documentReadError")
                try:
                    size = len(text.encode("utf-8"))
                except UnicodeError:
                    raise DocumentReadError("documentReadError")
                total += size
                if size > DOCUMENT_PAGE_BYTES or total > DOCUMENT_TEXT_BYTES:
                    raise DocumentReadError("documentLimit")
                any_text |= bool(text.strip())
                yield index + 1, text
            if count > DOCUMENT_PAGES:
                raise DocumentReadError("documentLimit")
            if not any_text:
                raise DocumentReadError("documentNoText")
        finally:
            if self.process is not None:
                try:
                    self.exchange(dict(operation="close"), min(deadline, time.monotonic() + 0.1))
                except DocumentReadError:
                    self.close()

    def close(self):
        process, self.process = self.process, None
        self.documents = 0
        if hasattr(self, "reader_fingerprint"):
            del self.reader_fingerprint
        if process is None:
            return
        try:
            if process.poll() is None:
                process.terminate()
            try:
                process.wait(timeout=0.2)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=0.2)
        finally:
            process.stdin.close()
            process.stdout.close()


def validated_ocr_blocks(blocks, position):
    total = 0
    sections = []
    for index, block in enumerate(blocks, 1):
        if not isinstance(block, dict) or set(block) != {"block", "text", "confidence", "region"} \
                or type(block["block"]) is not int or block["block"] != index \
                or not isinstance(block["text"], str) or not block["text"]:
            raise DocumentReadError("ocrReadError")
        confidence, region = block["confidence"], block["region"]
        has_confidence = (confidence is None and position.get("reader") in ("windows-image-v1", "windows-pdf-ocr-v1")
                          or type(confidence) in (int, float) and math.isfinite(confidence)
                          and OCR_MINIMUM_CONFIDENCE <= confidence <= 1)
        if not has_confidence or not isinstance(region, list) or len(region) != 4 \
                or any(type(value) not in (int, float) or not math.isfinite(value) or not 0 <= value <= 1 for value in region) \
                or region[2] <= 0 or region[3] <= 0 or region[0] + region[2] > 1.000001 or region[1] + region[3] > 1.000001:
            raise DocumentReadError("ocrReadError")
        try:
            size = len(block["text"].encode("utf-8"))
        except UnicodeError:
            raise DocumentReadError("ocrReadError")
        total += size
        if size > OCR_BLOCK_BYTES or total > OCR_TEXT_BYTES:
            raise DocumentReadError("ocrLimit")
        sections.append((dict(position, block=index, confidence=confidence, region=region), block["text"]))
    return sections


class OCRTextReader(PDFTextReader):
    unavailable_reason = "ocrHelperUnavailable"
    read_error_reason = "ocrReadError"
    limit_reason = "ocrLimit"
    timeout_reason = "ocrTimeout"
    accepted_reasons = OCR_REASONS

    def sections(self, path, deadline):
        if self.documents >= 32:
            self.close()
        self.documents += 1
        try:
            response = self.exchange(dict(operation="image", path=os.path.abspath(path)), deadline)
            blocks = response.get("blocks")
            fields = {"schemaVersion", "ok", "reader", "blocks"}
            if IMAGE_OCR_READER in FINGERPRINTED_DOCUMENT_READERS:
                fields.add("readerFingerprint")
            if set(response) != fields or response["reader"] != IMAGE_OCR_READER \
                    or not isinstance(blocks, list) or len(blocks) > OCR_BLOCKS:
                raise DocumentReadError("ocrReadError")
            sections = validated_ocr_blocks(blocks, document_position_reader(dict(kind="imageOCR"), IMAGE_OCR_READER))
            if not blocks:
                raise DocumentReadError("ocrNoText")
            yield from sections
        except BaseException:
            self.close()
            raise


class PDFOCRTextReader(PDFTextReader):
    accepted_reasons = PDFTextReader.accepted_reasons | OCR_REASONS | {"pdfOCRLimit"}

    def sections(self, path, deadline):
        if self.documents >= 32:
            self.close()
        self.documents += 1
        pending = None
        def issue(reason):
            nonlocal pending
            pending = DocumentReadError(reason)
            callback = getattr(self, "on_issue", None)
            if callback is not None:
                callback(reason)
        def progress(stage, page, count):
            callback = getattr(self, "on_progress", None)
            if callback is not None:
                callback(stage, page, count)
        try:
            opened = self.exchange(dict(operation="open", path=os.path.abspath(path)), deadline)
            count = opened.get("pageCount")
            if type(count) is not int or not 0 < count <= 10000000:
                raise DocumentReadError("documentDamaged")
            if type(opened.get("pdfOCRCapability")) is not int or opened["pdfOCRCapability"] != 1:
                raise DocumentReadError("ocrHelperUnavailable")
            total = 0
            for index in range(min(count, PDF_OCR_PAGES)):
                progress("pdfText", index + 1, count)
                response = self.exchange(dict(operation="page", index=index), deadline)
                text = response.get("text")
                if type(response.get("page")) is not int or response["page"] != index + 1 or not isinstance(text, str):
                    raise DocumentReadError("documentReadError")
                if text.strip():
                    try:
                        size = len(text.encode("utf-8"))
                    except UnicodeError:
                        raise DocumentReadError("documentReadError")
                    if size > DOCUMENT_PAGE_BYTES:
                        raise DocumentReadError("documentLimit")
                    sections = [(document_position_reader(dict(kind="pdfTextPage", page=index + 1), PDF_OCR_READER), text)]
                else:
                    progress("pdfOCR", index + 1, count)
                    try:
                        response = self.exchange(dict(operation="ocrPage", index=index), deadline)
                        fields = {"schemaVersion", "ok", "reader", "page", "blocks"}
                        if PDF_OCR_READER in FINGERPRINTED_DOCUMENT_READERS:
                            fields.add("readerFingerprint")
                        if set(response) != fields or response["reader"] != PDF_OCR_READER \
                                or type(response["page"]) is not int or response["page"] != index + 1 \
                                or not isinstance(response["blocks"], list) or len(response["blocks"]) > OCR_BLOCKS:
                            raise DocumentReadError("ocrReadError")
                        sections = validated_ocr_blocks(response["blocks"], document_position_reader(dict(kind="pdfOCR", page=index + 1), PDF_OCR_READER))
                        if not sections:
                            issue("ocrNoText")
                    except DocumentReadError as error:
                        if error.reason in {"pdfOCRLimit", "ocrNoText", "ocrDamaged"}:
                            issue(error.reason)
                            continue
                        raise
                total += sum(len(text.encode("utf-8")) for _, text in sections)
                if total > DOCUMENT_TEXT_BYTES:
                    raise DocumentReadError("documentLimit")
                yield from sections
            if count > PDF_OCR_PAGES:
                issue("pdfOCRLimit")
            if pending is not None:
                raise pending
        finally:
            if self.process is not None:
                try:
                    self.exchange(dict(operation="close"), min(deadline, time.monotonic() + 0.1))
                except DocumentReadError:
                    self.close()


def document_sections(reader, path, deadline):
    if isinstance(reader, (ZIPDocumentReader, OCRTextReader, PDFOCRTextReader)):
        sections = reader.sections(path, deadline)
    else:
        sections = ((document_position_reader(dict(kind="pdfPage", page=page), PDF_READER), text)
                    for page, text in reader.pages(path, deadline))
    for position, text in sections:
        if position.get("reader") in FINGERPRINTED_DOCUMENT_READERS:
            fingerprint = getattr(reader, "reader_fingerprint", None)
            if not isinstance(fingerprint, str) or re.fullmatch(r"[a-f0-9]{64}", fingerprint) is None:
                raise DocumentReadError("documentReadError")
            position = dict(position, readerFingerprint=fingerprint)
        yield position, text


def document_line_pieces(reader, path, deadline, **options):
    base = 0
    for position, text in document_sections(reader, path, deadline):
        last = 0
        for number, raw, complete, ends_line in iter_line_pieces(
                [text.encode("utf-8")], text_encoding="utf-8", **options):
            last = number
            yield base + number, raw, complete, ends_line, dict(position, line=number)
        base += last


FINDER_ATTRIBUTES = {
    "finderTags": "com.apple.metadata:_kMDItemUserTags",
    "finderComment": "com.apple.metadata:kMDItemFinderComment",
}
MAX_FINDER_ATTRIBUTE_BYTES = 65536
MAX_FINDER_TAGS = 256
MAX_FINDER_TAG_BYTES = 1024
MAX_FINDER_COMMENT_BYTES = 32768
MAX_FINDER_SNAPSHOT_BYTES = 256 * 1024
_finder_getxattr = None


class FinderMetadataLimit(ValueError):
    pass


def finder_xattr(path, name):
    # System-Python auf macOS hat kein os.getxattr. Der native Aufruf liest
    # Attribute ohne Dateiinhalt und folgt keinem symbolischen Link.
    import ctypes
    global _finder_getxattr
    if _finder_getxattr is None:
        library = ctypes.CDLL(None, use_errno=True)
        getter = library.getxattr
        getter.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                           ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
        getter.restype = ctypes.c_ssize_t
        _finder_getxattr = getter
    arguments = os.fsencode(path), name.encode("ascii")
    size = _finder_getxattr(*arguments, None, 0, 0, 1)
    if size < 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    if size > MAX_FINDER_ATTRIBUTE_BYTES:
        raise FinderMetadataLimit(_tr("Finder-Attribut überschreitet 64 KiB",
                                      "Finder attribute exceeds 64 KiB"))
    if size == 0:
        return b""
    buffer = ctypes.create_string_buffer(size)
    count = _finder_getxattr(*arguments, buffer, size, 0, 1)
    if count < 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    if count != size:
        raise OSError(_tr("Finder-Attribut änderte sich beim Lesen",
                          "Finder attribute changed while reading"))
    return buffer.raw[:count]


def finder_plist(data):
    import plistlib
    if len(data) > MAX_FINDER_ATTRIBUTE_BYTES:
        raise FinderMetadataLimit(_tr("Finder-Attribut überschreitet 64 KiB",
                                      "Finder attribute exceeds 64 KiB"))
    if data.startswith(b"bplist"):
        if not data.startswith(b"bplist00") or len(data) < 40:
            raise ValueError(_tr("ungültiger binärer Finder-Plist",
                                 "invalid binary Finder plist"))
        offsets, references, objects, top, table = struct.unpack(">6xBBQQQ", data[-32:])
        # Ein kleiner Eingabepuffer darf keine riesige Objekttabelle allozieren.
        if objects > 1024:
            raise FinderMetadataLimit(_tr("Finder-Plist enthält zu viele Objekte",
                                          "Finder plist contains too many objects"))
        if (offsets not in (1, 2, 4, 8) or references not in (1, 2, 4, 8)
                or not 0 <= top < objects or table < 8
                or table + objects * offsets > len(data) - 32):
            raise ValueError(_tr("ungültige Finder-Plist-Tabelle",
                                 "invalid Finder plist table"))
        for index in range(objects):
            start = table + index * offsets
            if not 8 <= int.from_bytes(data[start:start + offsets], "big") < table:
                raise ValueError(_tr("ungültiger Finder-Plist-Offset",
                                     "invalid Finder plist offset"))
    try:
        return plistlib.loads(data)
    except xml.parsers.expat.ExpatError as error:
        raise ValueError(_tr("ungültiger XML-Finder-Plist",
                             "invalid XML Finder plist")) from error


def finder_tag(raw):
    if not isinstance(raw, str) or not raw or "\0" in raw:
        raise ValueError(_tr("Finder-Tag ist kein Name",
                             "Finder tag is not a valid name"))
    if len(raw.encode("utf-8")) > MAX_FINDER_TAG_BYTES:
        raise FinderMetadataLimit(_tr("Finder-Tag überschreitet 1024 UTF-8-Bytes",
                                      "Finder tag exceeds 1024 UTF-8 bytes"))
    name, color = raw, None
    if len(raw) >= 2 and raw[-2] == "\n" and raw[-1] in "01234567":
        name, color = raw[:-2], int(raw[-1])
    if not name:
        raise ValueError(_tr("Finder-Tag hat keinen Namen",
                             "Finder tag has no name"))
    return dict(name=name, color=color, raw=raw)


def parse_finder_attribute(field, data):
    if field not in FINDER_ATTRIBUTES:
        raise ValueError(_tr("unbekanntes Finder-Feld", "unknown Finder field"))
    value = finder_plist(data)
    if field == "finderComment":
        if not isinstance(value, str) or "\0" in value:
            raise ValueError(_tr("Finder-Kommentar ist kein Text",
                                 "Finder comment is not text"))
        if len(value.encode("utf-8")) > MAX_FINDER_COMMENT_BYTES:
            raise FinderMetadataLimit(_tr("Finder-Kommentar überschreitet 32 KiB",
                                          "Finder comment exceeds 32 KiB"))
        return dict(status="available", value=value)
    if not isinstance(value, list):
        raise ValueError(_tr("Finder-Tags sind keine Liste",
                             "Finder tags are not a list"))
    if len(value) > MAX_FINDER_TAGS:
        raise FinderMetadataLimit(_tr("Finder-Tags überschreiten 256 Werte",
                                      "Finder tags exceed 256 entries"))
    return dict(status="available", values=[finder_tag(raw) for raw in value])


def validate_finder_snapshot(value):
    if (not isinstance(value, dict) or set(value) != {"schemaVersion", "sourceGeneration", "fields"}
            or not has_schema_version(value, (1,))
            or not isinstance(value["fields"], dict) or not set(value["fields"]).issubset(FINDER_ATTRIBUTES)):
        raise ValueError(_tr("ungültiger Finder-Snapshot", "invalid Finder snapshot"))
    if len(json.dumps(value, ensure_ascii=False).encode("utf-8")) > MAX_FINDER_SNAPSHOT_BYTES:
        raise ValueError(_tr("Finder-Snapshot überschreitet 256 KiB",
                             "Finder snapshot exceeds 256 KiB"))
    generation = value["sourceGeneration"]
    if generation is not None:
        keys = {"device", "inode", "size", "modifiedNS", "changedNS"}
        if (not isinstance(generation, dict) or set(generation) != keys
                or any(not isinstance(raw, str) or len(raw) > 32 or re.fullmatch(r"-?[0-9]+", raw) is None
                       or str(int(raw)) != raw for raw in generation.values())
                or any(int(generation[key]) < 0 for key in ("device", "inode", "size"))):
            raise ValueError(_tr("ungültige Finder-Quellengeneration",
                                 "invalid Finder source generation"))
    unknown = {"absent", "unreadable", "invalid", "limited", "unsupported", "notApplicable", "sourceChanged"}
    for field, record in value["fields"].items():
        if not isinstance(record, dict) or not isinstance(record.get("status"), str):
            raise ValueError(_tr("ungültiges Finder-Feld", "invalid Finder field"))
        if record["status"] in unknown:
            if set(record) != {"status"}:
                raise ValueError(_tr("unbekanntes Finder-Feld enthält einen Wert",
                                     "unknown Finder field must not carry a value"))
        elif record["status"] == "available" and generation is not None:
            if field == "finderTags":
                if set(record) != {"status", "values"} or not isinstance(record["values"], list) or len(record["values"]) > MAX_FINDER_TAGS:
                    raise ValueError(_tr("ungültiger Finder-Tagbestand",
                                         "invalid Finder tag list"))
                for tag in record["values"]:
                    if (not isinstance(tag, dict) or set(tag) != {"name", "color", "raw"}
                            or (tag["color"] is not None and type(tag["color"]) is not int)
                            or finder_tag(tag["raw"]) != tag):
                        raise ValueError(_tr("Finder-Tagname/Farbe widersprechen dem Original",
                                             "Finder tag name/color conflict with raw value"))
            elif (set(record) != {"status", "value"} or not isinstance(record["value"], str)
                  or "\0" in record["value"] or len(record["value"].encode("utf-8")) > MAX_FINDER_COMMENT_BYTES):
                raise ValueError(_tr("ungültiger Finder-Kommentar", "invalid Finder comment"))
        else:
            raise ValueError(_tr("Finder-Wert ohne gültigen Status oder Quellengeneration",
                                 "Finder value missing valid status or source generation"))
    return value


def finder_generation_matches_facts(generation, size, modified):
    return ((size is None or int(generation["size"]) == size)
            and (modified is None or abs(int(generation["modifiedNS"]) / 1e9 - modified) <= math.ulp(modified)))


def read_finder_metadata(path, fields):
    fields = tuple(dict.fromkeys(fields))
    if any(field not in FINDER_ATTRIBUTES for field in fields):
        raise ValueError(_tr("unbekanntes Finder-Feld", "unknown Finder field"))
    result = dict(schemaVersion=1, sourceGeneration=None, fields={})
    if not fields:
        return result
    def unavailable(status):
        result["fields"] = {field: dict(status=status) for field in fields}
        return result
    if sys.platform != "darwin":
        return unavailable("unsupported")
    try:
        before = os.lstat(path)
    except OSError:
        return unavailable("unreadable")
    if not (stat.S_ISREG(before.st_mode) or stat.S_ISDIR(before.st_mode)):
        return unavailable("unsupported")
    generation = source_generation(status=before)
    result["sourceGeneration"] = generation
    for field in fields:
        try:
            result["fields"][field] = parse_finder_attribute(field, finder_xattr(path, FINDER_ATTRIBUTES[field]))
        except FinderMetadataLimit:
            result["fields"][field] = dict(status="limited")
        except OSError as error:
            result["fields"][field] = dict(status="absent" if error.errno == 93 else "unreadable")
        except (ValueError, TypeError, OverflowError, RecursionError, UnicodeError):
            result["fields"][field] = dict(status="invalid")
    try:
        after = os.lstat(path)
    except OSError:
        return unavailable("sourceChanged")
    if source_generation(status=after) != generation:
        return unavailable("sourceChanged")
    if len(json.dumps(result, ensure_ascii=False).encode("utf-8")) > MAX_FINDER_SNAPSHOT_BYTES:
        return unavailable("limited")
    return result


class FileProbe:
    """Eine Datei oder ein Archiv-Eintrag, der teure Fragen EINMAL beantwortet.

    Ein Lauf mit drei Kriterien (Name, Maße, Metadaten) fragt exiftool
    trotzdem nur einmal je Datei und liest den Bildkopf nur einmal. Die
    Antworten bleiben gemerkt, bis der Treffer ausgegeben ist."""

    def __init__(self, search, label, name, open_stream, chunker,
                 filesystem_path, size=None, in_archive=False,
                 modified=None, is_dir=False, relative_path=None, reuse_content_stream=False,
                 offline_facts=None):
        self.search = search
        self.label = label                    # Anzeigepfad für Warnungen
        self.name = name                      # Dateiname (nur die letzte
                                              # Komponente)
        self.open_stream = open_stream        # liefert einen frischen
                                              # lesbaren Datenstrom
        # Dokumentleser haben eigene laufende Fristen. Nur rohe Inhaltsströme
        # dürfen auch mitten in einer Datei auf die Fortsetzung warten.
        if search.quick_deadline is not None and not search.options.document_mode:
            def paused_chunks(*args, **kwargs):
                for chunk in chunker(*args, **kwargs):
                    search.check_quick_pause()
                    yield chunk
            self.chunker = paused_chunks
        else:
            self.chunker = chunker                # chunker(handle, free_bytes)
                                              # → Byte-Häppchen (Budget!)
        self.filesystem_path = filesystem_path
        self.in_archive = in_archive
        self.reuse_content_stream = reuse_content_stream
        self.is_dir = is_dir
        self.relative_path = relative_path
        self.criteria_evidence = None
        self.decoder_info = {}
        self.document_position = None
        self.document_positions = {}
        self.criteria_phase = math.inf
        self.criteria_results = {}
        self._criteria_content = None
        self.content_available = not is_dir
        self.local_content_checked = False
        self.peek_content = False
        # Archivfakten stehen schon im Katalog, lokale Fakten werden erst
        # bei Bedarf gelesen. Ein Ordner hat keine Dateigröße in diesem
        # Suchvertrag; st_size des Verzeichnisses ist nicht seine Datenmenge.
        self._facts = MISSING
        self.directory_facts = offline_facts
        self.known_offline = offline_facts is not None
        if in_archive:
            self._set_facts(size, modified, None)
        self.metadata_hit = None              # (Feld, Wert) bei Treffer
        self.metadata_hits = []               # je Begriff (Feld, Wert)
        self.dimension_bytes = 0              # so viele Bytes hat der
                                              # Maß-Leser schon gegen das
                                              # Archivbudget gezählt
        self._dimensions = MISSING
        self._metadata = MISSING
        self._finder_metadata = MISSING
        self._content_lines = MISSING
        self.preview_generation = search.preview_source_generation
        if search.options.document_mode and self.preview_generation is None and not self.known_offline:
            self.preview_generation = source_generation(filesystem_path)
        self.content_preview = (ContentPreviewCapture(self)
                                if search.options.content_preview
                                and search.preview_remaining > 0 else None)

    def local_content_allowed(self, record=True):
        if self.search.options.local_only and not self.in_archive:
            reason = "localContentNotLocal" if self.known_offline else local_content_reason(self.filesystem_path)
            if reason is not None:
                if record and not self.local_content_checked:
                    self.search.report_warning("%s: %s" % (self.label, report_reason_label(reason)),
                                               reason=reason, path=self.label)
                    self.local_content_checked = True
                return False
        return True

    @contextlib.contextmanager
    def content_stream(self):
        if not self.local_content_allowed(record=False):
            raise LocalContentError(local_content_reason(self.filesystem_path) or "localContentUnknown")
        with self.open_stream() as stream:
            if self.content_preview is not None and not self.in_archive:
                current = source_generation(descriptor=stream.fileno())
                self.content_preview.changed |= current != self.preview_generation
            try:
                yield stream
            finally:
                if self.content_preview is not None and not self.in_archive:
                    current = source_generation(descriptor=stream.fileno())
                    self.content_preview.changed |= current != self.preview_generation

    @property
    def extension(self):
        return posixpath.splitext(self.name)[1].lower()

    def facts(self):
        """(Größe, Änderungszeit, Erstellungszeit), einmal für Filter UND Ausgabe."""
        if self._facts is MISSING:
            if WINDOWS and not self.local_content_allowed():
                # Auch stat() kann einen Link zum Netz auflösen.
                facts = self.directory_facts or (None, None, None)
            elif self.search.report is None:
                facts = self.search.file_facts(self.filesystem_path)
            else:
                facts = self.search.file_facts(self.filesystem_path, onerror=lambda err:
                    self.search.omission(report_error_reason(err), self.label))
            self._set_facts(*facts)
        return self._facts

    def _set_facts(self, size, modified, created):
        """Ungültige Fakten sind unbekannt — gleichermaßen für Filter und JSON."""
        if self.is_dir or (size is not None and size < 0):
            size = None
        # PAX-Zeitfelder erlauben NaN/inf. Sie sind weder Zeitpunkte noch
        # gültige JSON-Zahlen; nur im Filter zu prüfen verlöre die Treffer
        # ohne Datumfilter später beim JSON-Parser der Apps.
        self._facts = tuple(None if isinstance(value, float) and not math.isfinite(value)
                            else value for value in (size, modified, created))

    def dimensions(self):
        """(Breite, Höhe) oder None. Erst der eingebaute Leser, dann — nur
        für Formate, die er nicht kennt — exiftool."""
        if self._dimensions is MISSING:
            if not self.local_content_allowed():
                return None
            self._dimensions = None
            with self.open_stream() as handle:
                if self.in_archive or self.search.quick_deadline is not None:
                    # Archivbudget und Quick-Pause werden vom Chunker geprüft.
                    stream = _BudgetedStream(self.chunker(handle))
                    try:
                        dims = image_dimensions(stream)
                    finally:
                        self.dimension_bytes = stream.fetched
                else:
                    # Ein normaler Bildkopf braucht häufig nur wenige Bytes.
                    dims = image_dimensions(handle)
            if dims is None and not self.in_archive \
                    and self.extension in EXIFTOOL_DIMENSION_EXTENSIONS:
                record = self.metadata() or {}
                dims = plausible_dimensions(record.get("ImageWidth"),
                                            record.get("ImageHeight"))
            self._dimensions = dims
        return self._dimensions

    def finder_metadata(self):
        if self._finder_metadata is MISSING:
            query = self.search.options.criteria_query
            fields = list(query.finder_fields) if query is not None else []
            if self.search.options.include_finder_metadata:
                fields = list(FINDER_ATTRIBUTES)
            if self.in_archive:
                self._finder_metadata = dict(schemaVersion=1, sourceGeneration=None,
                    fields={field: dict(status="notApplicable") for field in fields})
            else:
                self._finder_metadata = read_finder_metadata(self.filesystem_path, fields)
        return self._finder_metadata

    def final_finder_metadata(self):
        if self.search.options.include_finder_metadata:
            self.finder_metadata()
        if self._finder_metadata is MISSING:
            return None
        result = self._finder_metadata
        generation = result["sourceGeneration"]
        if generation is not None:
            size, modified, _ = self.facts()
            try:
                current = source_generation(status=os.lstat(self.filesystem_path))
            except OSError:
                current = None
            # Fakten können bereits einen Filter entschieden haben. Ein neuerer
            # Finder-Stand darf sie weder ersetzen noch widersprüchlich ergänzen.
            if current != generation or not finder_generation_matches_facts(generation, size, modified):
                result["fields"] = {field: dict(status="sourceChanged") for field in result["fields"]}
                result["sourceGeneration"] = None
        return result

    def metadata(self):
        """Die angeforderten exiftool-Felder als dict — oder None. Archiv-
        Einträge und Dateien ohne Medienendung fragen exiftool gar nicht."""
        if self._metadata is MISSING:
            if not self.local_content_allowed():
                return None
            self._metadata = None
            if not self.in_archive \
                    and self.extension in METADATA_EXTENSIONS:
                stream = self.search.exiftool_stream()
                if stream is not None:
                    if _windows_local_only.get():
                        with open_document_temporary(self.extension) as temporary:
                            copy_local_helper_source(self.filesystem_path, temporary)
                            self._metadata = stream.read(finish_document_temporary(temporary))
                    else:
                        self._metadata = stream.read(self.filesystem_path)
                    if self._metadata is None:
                        self.search.omission("metadataUnavailable", self.label)
                else:
                    self.search.omission("metadataUnavailable", self.label)
            else:
                self.search.omission("archiveMetadata" if self.in_archive else "metadataUnsupported", self.label)
        return self._metadata

    def content_lines(self):
        """Je Suchbegriff die Zeilennummer seines ersten Vorkommens — oder
        None, wenn auch nur ein Begriff fehlt. Bei EINEM Begriff eine Liste
        mit einem Eintrag."""
        if self._content_lines is MISSING:
            if self.search.criteria_content_matchers or self.search.options.document_mode:
                results = [self.criteria_content().resolve(matcher)
                           for matcher in self.search.matchers]
                self._content_lines = ([result[1] for result in results]
                                       if all(result[0] is True for result in results)
                                       else None)
            else:
                self._content_lines = self.search.find_content_lines(self)
        return self._content_lines

    def matching_pieces(self, normalize):
        if not self.search.options.document_mode:
            with self.content_stream() as stream:
                yield from iter_matching_pieces(self.chunker(stream, free_bytes=self.dimension_bytes),
                    normalize, self.search.options.text_encoding, self.decoder_info)
            return
        image_ocr = self.search.options.ocr and self.extension in OCR_EXTENSIONS
        if self.extension != ".pdf" and self.extension not in PACKAGE_DOCUMENT_READERS and not image_ocr:
            raise DocumentReadError("documentUnsupported")
        if self.known_offline:
            raise DocumentReadError("localContentNotLocal")
        pdf_ocr = self.search.options.pdf_ocr and self.extension == ".pdf"
        pptx_ocr = self.search.options.pptx_ocr and self.extension == ".pptx"
        seconds = PDF_OCR_SECONDS if pdf_ocr else DOCUMENT_SECONDS
        deadline = time.monotonic() + seconds
        def expired(*_):
            raise DocumentReadError("ocrTimeout" if image_ocr or pdf_ocr else "documentTimeout")
        alarm = start_deadline_alarm(deadline, expired)
        cleanup = contextlib.ExitStack()
        pieces = None
        try:
            expected = self.preview_generation
            if expected is None or source_generation(self.filesystem_path) != expected:
                raise DocumentReadError("documentSourceChanged")
            with self.content_stream() as stream:
                if not self.in_archive:
                    if source_generation(descriptor=stream.fileno()) != expected:
                        raise DocumentReadError("documentSourceChanged")
                    if os.fstat(stream.fileno()).st_size > DOCUMENT_BYTES:
                        raise DocumentReadError("documentLimit")
                if not self.in_archive and not _windows_local_only.get() and not any(
                        0xD800 <= ord(char) <= 0xDFFF for char in self.filesystem_path):
                    path = self.filesystem_path
                else:
                    with block_signals("SIGINT", "SIGTERM", "SIGHUP", "SIGALRM"):
                        temporary = cleanup.enter_context(open_document_temporary(self.extension))
                    total = 0
                    for chunk in self.chunker(stream, free_bytes=self.dimension_bytes):
                        if time.monotonic() >= deadline:
                            expired()
                        total += len(chunk)
                        if total > DOCUMENT_BYTES:
                            raise DocumentReadError("documentLimit")
                        temporary.write(chunk)
                    path = finish_document_temporary(temporary)
                package_reader = PACKAGE_DOCUMENT_READERS.get(self.extension)
                if pptx_ocr:
                    reader = PPTXTextReader(self.search.archive_budget, self.search.ocr_reader)
                    self.decoder_info["decoder"] = PPTX_OCR_ENCODING
                else:
                    reader = (self.search.ocr_reader if image_ocr else
                              package_reader(self.search.archive_budget) if package_reader else self.search.pdf_reader)
                    self.decoder_info["decoder"] = OCR_ENCODING if image_ocr else PDF_OCR_ENCODING if pdf_ocr else PACKAGE_DOCUMENT_ENCODINGS.get(self.extension, DOCUMENT_ENCODING)
                if image_ocr:
                    # Auch ein hoher Modellwert beweist nicht, dass alle Bildtexte erkannt wurden.
                    self.decoder_info["documentMissingText"] = True
                    self.search.omission("ocrProjection", self.label)
                if pdf_ocr:
                    self.decoder_info["documentMissingText"] = True
                    self.search.omission("pdfOCRProjection", self.label)
                    reader.on_progress = lambda stage, page, count: self.search.report_progress(self.label, stage=stage, page=page, pages=count)
                if package_reader or pdf_ocr:
                    def issue(reason):
                        self.decoder_info["documentMissingText"] = True
                        self.search.omission(reason, self.label)
                    reader.on_issue = issue
                pieces = document_sections(reader, path, deadline)
                base = 0
                for position, text in pieces:
                    if package_reader is None and not text.strip():
                        self.decoder_info["documentMissingText"] = True
                        self.search.omission("documentNoText", self.label)
                    last = 0
                    for number, raw, complete, canonical, uncertain in iter_matching_pieces(
                            [text.encode("utf-8")], normalize, "utf-8"):
                        if time.monotonic() >= deadline:
                            expired()
                        if source_generation(self.filesystem_path) != expected:
                            raise DocumentReadError("documentSourceChanged")
                        last = number
                        self.document_position = dict(position, line=number)
                        yield base + number, raw, complete, canonical, uncertain
                    base += last
        finally:
            stop_deadline_alarm(alarm)
            try:
                if pieces is not None:
                    pieces.close()
            finally:
                try:
                    cleanup.close()
                finally:
                    restore_deadline_alarm(alarm)

    def criteria_content(self):
        if self._criteria_content is None:
            self._criteria_content = CriteriaContentScan(self)
        return self._criteria_content

    def close(self):
        if self._criteria_content is not None:
            self._criteria_content.close()
        if self.decoder_info.get("decoder") in DOCUMENT_READERS.values() and source_generation(self.filesystem_path) != self.preview_generation:
            raise DocumentReadError("documentSourceChanged")

# Die Kriterien einer Suche. Alle müssen zutreffen; `Search` sortiert sie
# nach `cost` und bricht beim ersten Nein ab. Reihenfolge: Name (gratis) →
# Dateifakten (stat/Katalog) → Maße (0,2 ms) → Metadaten (0,75 ms) → Inhalt.
# Genau das macht
# „Winter UND ≥ 1000 px" schnell: exiftool sieht nur die Dateien, die die
# Maßprüfung überlebt haben. Der strukturierte Baum verwendet dieselben
# Kostenphasen und FileProbe-Antworten wie die bisherigen UND-Kriterien.

MAX_CRITERIA_BYTES = 64 * 1024
MAX_CRITERIA_DEPTH = 16
MAX_CRITERIA_NODES = 256
MAX_CRITERIA_LEAVES = 128
MAX_CRITERIA_VALUE_BYTES = 4096
MAX_CRITERIA_EVIDENCE_CHARS = 256


class Condition:
    """Kostenphasen und Negation gelten gleichermaßen für alle Blattfelder."""

    cost = 0

    def __init__(self, field, identifier=None, negate=False):
        self.field = field
        self.identifier = identifier
        self.negate = negate

    def evaluate(self, probe, evidence=None):
        if self.cost > getattr(probe, "criteria_phase", math.inf):
            return None
        cache = getattr(probe, "criteria_results", None)
        if cache is not None and self in cache:
            matched, item = cache[self]
        else:
            try:
                matched, value, extras = self.match(probe)
            except EXPECTED_ARCHIVE_ERRORS as err:
                probe.search.report_warning("%s: %s" % (probe.label, err), path=probe.label, error=err)
                matched, value, extras = None, "", {}
            if matched is DEFERRED:
                return None
            if matched is not None and self.negate:
                matched = not matched
            item = None
            if matched is True and self.identifier is not None:
                item = {"id": self.identifier, "field": self.field,
                        "value": json_safe_text(value[:MAX_CRITERIA_EVIDENCE_CHARS])}
                item.update(extras)
                if len(value) > MAX_CRITERIA_EVIDENCE_CHARS:
                    item["valueTruncated"] = True
                if self.negate:
                    item["negated"] = True
            if cache is not None:
                cache[self] = matched, item
        if matched is True and evidence is not None and item is not None:
            evidence.append(item)
        return matched


class TextCondition(Condition):
    def __init__(self, field, matcher, identifier=None, negate=False):
        super().__init__(field, identifier, negate)
        self.matcher = matcher

    def match(self, probe):
        if self.field == "name":
            value = probe.name
        elif self.field == "relativePath":
            value = probe.relative_path
        else:
            value = (None if probe.is_dir or probe.name is None
                     else posixpath.splitext(probe.name)[1][1:])
        if value is None:
            return None, "", {}
        return bool(self.matcher(value)), value, {}


class ContentCondition(Condition):
    cost = 3

    def __init__(self, matcher, value, identifier, negate=False):
        super().__init__("content", identifier, negate)
        self.matcher = matcher
        self.value = value

    def match(self, probe):
        scan = probe.criteria_content()
        matched, line, text, truncated = (scan.peek(self.matcher) if probe.peek_content else
                                         scan.resolve(self.matcher, allow_query_decision=True))
        extras = {"line": line} if matched is True else {}
        if matched is True and self.matcher in probe.document_positions:
            extras["documentPosition"] = probe.document_positions[self.matcher]
        if probe.decoder_info.get("decoder"):
            extras["contentEncoding"] = probe.decoder_info["decoder"]
        if truncated and not self.negate:
            extras["valueTruncated"] = True
        return matched, self.value if self.negate else (text or ""), extras

    def evaluate(self, probe, evidence=None):
        if probe.peek_content and self.matcher not in probe.criteria_content().results:
            return None
        return super().evaluate(probe, evidence)


class MetadataCondition(Condition):
    cost = 2

    def __init__(self, matcher, fields, identifier, negate=False):
        super().__init__("metadata", identifier, negate)
        self.matcher = matcher
        self.fields = fields

    def match(self, probe):
        if probe.is_dir:
            return None, "", {}
        record = probe.metadata()
        first = None
        for field in self.fields:
            raw = (record or {}).get(field)
            if raw is None:
                continue
            for value in metadata_values(raw):
                if first is None:
                    first = field, value
                if self.matcher(value):
                    return True, value, {"metadataField": field}
        if first is None:
            return None, "", {}
        return False, first[1], {"metadataField": first[0]}


class FinderCondition(Condition):
    cost = 1

    def __init__(self, field, matcher, identifier, negate=False):
        super().__init__(field, identifier, negate)
        self.matcher = matcher

    def match(self, probe):
        value = probe.finder_metadata()["fields"].get(self.field, dict(status="notRecorded"))
        if value["status"] != "available":
            reason = {"limited": "finderMetadataLimit", "notApplicable": "archiveFinderMetadata"}.get(
                value["status"], "finderMetadataUnavailable")
            if getattr(probe, "search", None) is not None:
                probe.search.omission(reason, probe.label)
            return None, "", {}
        texts = ([tag["name"] for tag in value["values"]] if self.field == "finderTags"
                 else [value["value"]])
        for text in texts:
            if self.matcher(text):
                return True, text, {}
        return False, texts[0] if texts else "", {}


class FactCondition(Condition):
    def __init__(self, field, operator, lower, upper, identifier, negate=False):
        super().__init__(field, identifier, negate)
        self.operator = operator
        self.lower = lower
        self.upper = upper
        self.cost = 1 if field in ("width", "height") else 0.5

    def match(self, probe):
        if self.field in ("width", "height"):
            dims = None if probe.is_dir else probe.dimensions()
            value = None if dims is None else dims[self.field == "height"]
        else:
            value = probe.facts()[("size", "modified", "created").index(self.field)]
        if value is None:
            return None, "", {}
        if self.operator == "atLeast":
            matched = value >= self.lower
        elif self.operator == "atMost":
            matched = value <= self.upper
        else:
            matched = self.lower <= value <= self.upper
        text = str(value)
        if self.field in ("modified", "created"):
            try:
                displayed = datetime.datetime.fromtimestamp(value, datetime.timezone.utc)
                # Mikrosekundenrundung darf einen positiven Beleg nicht
                # über die gerade noch erfüllte Sekundengrenze schieben.
                if displayed.microsecond == 0 and displayed.timestamp() > value:
                    displayed -= datetime.timedelta(microseconds=1)
                text = displayed.isoformat().replace("+00:00", "Z")
            except (ValueError, OverflowError, OSError):
                pass
        return bool(matched), text, {}


class CriteriaContentScan:
    """Ein fortsetzbarer Inhaltsdurchlauf für Baum und bisherige Begriffe.

    Ein ODER darf beim ersten bewiesenen Fund enden. Später benötigte Blätter
    setzen denselben Leser fort; es werden keine Zeilen für später gepuffert.
    """

    def __init__(self, probe):
        self.probe = probe
        matchers = list(probe.search.criteria_content_matchers)
        if probe.search.text_mode == "content":
            matchers.extend(probe.search.matchers)
        self.pending = list(dict.fromkeys(matchers))
        self.results = {}
        self.skipped = {}
        self.requested = set()
        self.warned = False
        self.finished = False
        self.reader = self.read()

    def warn_skipped(self, matcher):
        if matcher in self.skipped and not self.warned:
            self.probe.search.report_warning(
                _tr("%s: Zeile %d ist länger als %d Zeichen; dieses Inhaltskriterium "
                    "konnte nicht vollständig geprüft werden",
                    "%s: line %d is longer than %d characters; this content criterion "
                    "could not be checked completely")
                % (self.probe.label, self.skipped[matcher], MAX_LINE_CHARS),
                reason="lineTooLong", path=self.probe.label)
            self.warned = True

    def read(self):
        probe = self.probe
        try:
            normalize = any(hasattr(matcher, "canonical_matcher") for matcher in self.pending)
            pieces = probe.matching_pieces(normalize)
            try:
                for number, text, complete, canonical, uncertain in pieces:
                    for matcher in self.pending[:]:
                        matched = match_content_piece(matcher, text, complete, canonical, uncertain)
                        if matched is True:
                            if probe.document_position is not None:
                                probe.document_positions[matcher] = probe.document_position
                            if probe.content_preview is not None:
                                probe.content_preview.record(matcher, number, text, complete)
                            self.results[matcher] = (True, number,
                                text[:MAX_CRITERIA_EVIDENCE_CHARS],
                                len(text) > MAX_CRITERIA_EVIDENCE_CHARS)
                            self.pending.remove(matcher)
                        elif matched is None:
                            self.skipped.setdefault(matcher, number)
                            if matcher in self.requested:
                                self.warn_skipped(matcher)
                    yield
                    if not self.pending:
                        return
            finally:
                pieces.close()
            negative = {condition.matcher for condition in (probe.search.options.criteria_query.conditions if probe.search.options.criteria_query else [])
                        if isinstance(condition, ContentCondition) and condition.negate}
            if negative.intersection(self.pending) and probe.decoder_info.get("hadReplacement"):
                probe.search.report_warning(
                    _tr("%s: ungültige Zeichenfolgen ersetzt; Abwesenheit von Inhalt bleibt unbekannt",
                        "%s: invalid character sequences replaced; absence of content remains unknown")
                    % probe.label, reason="invalidDecoding", path=probe.label)
            for matcher in self.pending:
                self.results[matcher] = (None if matcher in self.skipped or probe.decoder_info.get("hadReplacement") or probe.decoder_info.get("documentMissingText")
                                         else False), None, None, False
        except EXPECTED_ARCHIVE_ERRORS as err:
            if isinstance(err, DocumentReadError) and err.reason == "documentUnsupported":
                probe.search.omission(err.reason, probe.label)
            elif isinstance(err, DocumentReadError) and err.reason == "documentNoText" and probe.decoder_info.get("documentMissingText"):
                probe.search.warn("%s: %s" % (probe.label, err))
            else:
                probe.search.report_warning("%s: %s" % (probe.label, err), path=probe.label, error=err)
            for matcher in self.pending:
                self.results[matcher] = None, None, None, False
        finally:
            self.finished = True

    def peek(self, matcher):
        return self.results.get(matcher, (None, None, None, False))

    def resolve(self, matcher, allow_query_decision=False):
        if not self.probe.content_available:
            return None, None, None, False
        self.requested.add(matcher)
        while matcher not in self.results and not self.finished:
            before = len(self.results)
            try:
                next(self.reader)
            except StopIteration:
                break
            if allow_query_decision and matcher not in self.results and len(self.results) > before:
                self.probe.peek_content = True
                try:
                    decided = self.probe.search.options.criteria_query.root.evaluate(self.probe)
                finally:
                    self.probe.peek_content = False
                if decided is not None:
                    return DEFERRED, None, None, False
        self.warn_skipped(matcher)
        return self.results.get(matcher, (None, None, None, False))

    def close(self):
        self.reader.close()


class CriteriaGroup:
    """Dreiwertige UND-/ODER-Verknüpfung mit Belegen nur für bewiesene Treffer."""

    def __init__(self, operator, children):
        self.operator = operator
        self.children = tuple(children)
        self.cost = min(child.cost for child in children)
        self.ordered_children = sorted(children, key=lambda child: child.cost)

    def evaluate(self, probe, evidence=None):
        cache = getattr(probe, "criteria_results", None)
        if cache is not None and self in cache:
            matched, proof = cache[self]
            if matched is True and evidence is not None:
                evidence.extend(proof)
            return matched
        unknown = False
        keep_proof = evidence is not None or cache is not None
        collected = [] if keep_proof else None
        for child in self.ordered_children:
            branch = [] if keep_proof else None
            matched = child.evaluate(probe, branch)
            if self.operator == "and" and matched is False:
                if cache is not None:
                    cache[self] = False, []
                return False
            if self.operator == "or" and matched is True:
                if cache is not None:
                    cache[self] = True, branch
                if evidence is not None:
                    evidence.extend(branch)
                return True
            unknown = unknown or matched is None
            if collected is not None and matched is True:
                collected.extend(branch)
        if unknown:
            return None
        matched = self.operator == "and"
        if cache is not None:
            cache[self] = matched, collected
        if matched and evidence is not None:
            evidence.extend(collected)
        return matched


class CriteriaQuery:
    cost = 0

    def __init__(self, root, needs_relative_path=False, conditions=()):
        self.root = root
        self.needs_relative_path = needs_relative_path
        self.conditions = list(conditions)
        self.maximum_cost = max((condition.cost for condition in conditions), default=0)
        self.content_matchers = [condition.matcher for condition in conditions
                                 if isinstance(condition, ContentCondition)]
        self.metadata_fields = list(dict.fromkeys(
            field for condition in conditions if isinstance(condition, MetadataCondition)
            for field in condition.fields))
        self.needs_dimensions = any(condition.field in ("width", "height")
                                    for condition in conditions)
        self.finder_fields = list(dict.fromkeys(condition.field for condition in conditions
                                               if isinstance(condition, FinderCondition)))

    def test(self, probe):
        evidence = []
        matched = self.root.evaluate(probe, evidence) is True
        probe.criteria_evidence = evidence if matched else None
        return matched


def parse_criteria_query(document, date_resolver=None):
    """Validiert den ganzen Baum, bevor ein Suchobjekt angefasst wird."""
    if (not isinstance(document, dict)
            or set(document) != {"schemaVersion", "root"}
            or not has_schema_version(document, (1, 2, 3))):
        raise ValueError(_tr("Kriterien brauchen schemaVersion 1/2/3 und root",
                             "criteria require schemaVersion 1/2/3 and root"))
    date_resolver = date_resolver or DateRangeResolver()
    identifiers = set()
    leaves = 0
    fields = set()
    conditions = []

    def node(value, depth):
        nonlocal leaves
        if depth > MAX_CRITERIA_DEPTH:
            raise ValueError(_tr("Kriterien überschreiten die Gruppentiefe %d",
                                 "criteria exceed maximum group depth %d")
                             % MAX_CRITERIA_DEPTH)
        if not isinstance(value, dict):
            raise ValueError(_tr("jede Bedingung/Gruppe muss ein Objekt sein",
                                 "every condition or group must be an object"))
        identifier = value.get("id")
        if (not isinstance(identifier, str)
                or re.fullmatch(r"[A-Za-z0-9_-]{1,64}", identifier) is None):
            raise ValueError(_tr("jede Bedingung/Gruppe braucht eine id aus "
                                 "1–64 Buchstaben, Ziffern, _ oder -",
                                 "every condition or group requires an id of "
                                 "1–64 letters, digits, _ or -"))
        if identifier in identifiers:
            raise ValueError(_tr("doppelte Kriterien-id: %s",
                                 "duplicate criteria id: %s") % identifier)
        identifiers.add(identifier)
        if len(identifiers) > MAX_CRITERIA_NODES:
            raise ValueError(_tr("zu viele Kriterienknoten (maximal %d)",
                                 "too many criteria nodes (maximum %d)")
                             % MAX_CRITERIA_NODES)
        if "children" in value or "op" in value:
            if (set(value) != {"id", "op", "children"}
                    or value["op"] not in ("and", "or")
                    or not isinstance(value["children"], list)
                    or not value["children"]):
                raise ValueError(_tr("Gruppe %s braucht op and/or und eine "
                                     "nicht leere children-Liste",
                                     "group %s requires op and/or and a "
                                     "non-empty children list") % identifier)
            return CriteriaGroup(value["op"],
                                 [node(child, depth + 1)
                                  for child in value["children"]])
        required = {"id", "field", "operator", "value"}
        text_fields = ("name", "extension", "relativePath", "content", "metadata")
        if document["schemaVersion"] == 3:
            text_fields += tuple(FINDER_ATTRIBUTES)
        fact_fields = ("size", "modified", "created", "width", "height")
        if (not required.issubset(value)
                or not set(value).issubset(required | {"caseSensitive", "negate", "metadataField"})
                or value["field"] not in text_fields + fact_fields
                or not (isinstance(value["value"], str)
                        or (document["schemaVersion"] >= 2 and value["field"] in ("modified", "created")
                            and isinstance(value["value"], dict)))
                or any(type(value[key]) is not bool for key in
                       ("caseSensitive", "negate") if key in value)
                or ("metadataField" in value and (value["field"] != "metadata"
                                                  or not isinstance(value["metadataField"], str)))):
            raise ValueError(_tr("ungültige Bedingung %s (Feld, Wert oder Optionen)",
                                 "invalid condition %s (field, value, or options)") % identifier)
        pattern = value["value"]
        if isinstance(pattern, str) and ("\0" in pattern or len(pattern.encode("utf-8")) > MAX_CRITERIA_VALUE_BYTES
                or (not pattern and not (value["field"] == "extension"
                                         and value["operator"] == "equals"))):
            raise ValueError(_tr("Bedingung %s: Wert ist leer, enthält NUL oder "
                                 "überschreitet %d UTF-8-Bytes",
                                 "condition %s: value is empty, contains NUL, or "
                                 "exceeds %d UTF-8 bytes")
                             % (identifier, MAX_CRITERIA_VALUE_BYTES))
        leaves += 1
        if leaves > MAX_CRITERIA_LEAVES:
            raise ValueError(_tr("zu viele Bedingungen (maximal %d)",
                                 "too many conditions (maximum %d)") % MAX_CRITERIA_LEAVES)
        field, operator = value["field"], value["operator"]
        fields.add(field)
        negate = value.get("negate", False)
        if field in fact_fields:
            if operator not in ("equals", "atLeast", "atMost") or value.get("caseSensitive", False):
                raise ValueError(_tr("Bedingung %s: ungültiger Zahlen-/Datumsoperator",
                                     "condition %s: invalid numeric/date operator") % identifier)
            try:
                if field in ("modified", "created"):
                    if isinstance(pattern, dict):
                        if pattern.get("kind") not in ("relative", "fixed"):
                            raise ValueError(_tr("Kriterien speichern nur relative oder feste Datumsbereiche",
                                                 "criteria only store relative or fixed date ranges"))
                        resolution = date_resolver.resolve(pattern, "criteria:" + identifier)
                        lower, upper = resolution["lowerEpoch"], resolution["upperEpoch"]
                    else:
                        lower, upper = file_timestamp(pattern), file_timestamp_end(pattern)
                else:
                    lower = upper = byte_size(pattern) if field == "size" else nonnegative_int(pattern)
            except (argparse.ArgumentTypeError, ValueError) as err:
                raise ValueError(_tr("Bedingung %s: %s", "condition %s: %s") % (identifier, err)) from err
            condition = FactCondition(field, operator, lower, upper, identifier, negate)
        else:
            if operator not in ("contains", "equals", "glob", "regex"):
                raise ValueError(_tr("Bedingung %s: ungültiger Textoperator",
                                     "condition %s: invalid text operator") % identifier)
            try:
                matcher = build_matcher(
                    pattern, operator == "regex", value.get("caseSensitive", False),
                    exact=operator in ("equals", "glob"),
                    literal_wildcards=operator in ("contains", "equals"))
            except (re.error, OverflowError) as err:
                raise ValueError(_tr("Bedingung %s: ungültiger regulärer Ausdruck: %s",
                                     "condition %s: invalid regular expression: %s")
                                 % (identifier, err)) from err
            if field == "content":
                condition = ContentCondition(matcher, pattern, identifier, negate)
            elif field in FINDER_ATTRIBUTES:
                condition = FinderCondition(field, matcher, identifier, negate)
            elif field == "metadata":
                try:
                    tags = ([metadata_tag(value["metadataField"])] if "metadataField" in value
                            else list(METADATA_TEXT_FIELDS))
                except argparse.ArgumentTypeError as err:
                    raise ValueError(_tr("Bedingung %s: %s", "condition %s: %s") % (identifier, err)) from err
                condition = MetadataCondition(matcher, tags, identifier, negate)
            else:
                condition = TextCondition(field, matcher, identifier, negate)
        conditions.append(condition)
        return condition

    root = node(document["root"], 1)
    query = CriteriaQuery(root, "relativePath" in fields, conditions)
    query.document = document
    return query


def read_criteria_query(text=None, filename=None, date_resolver=None):
    def unique_fields(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(_tr("doppeltes JSON-Feld: %s", "duplicate JSON field: %s") % key)
            result[key] = value
        return result

    if filename is not None:
        if filename == "-":
            stream = getattr(sys.stdin, "buffer", sys.stdin)
            raw = stream.read(MAX_CRITERIA_BYTES + 1)
        else:
            with open_regular_file(filename) as stream:
                raw = stream.read(MAX_CRITERIA_BYTES + 1)
        text = raw.decode("utf-8") if isinstance(raw, bytes) else raw
    if len(text.encode("utf-8")) > MAX_CRITERIA_BYTES:
        raise ValueError(_tr("Kriterien überschreiten %d UTF-8-Bytes",
                             "criteria exceed %d UTF-8 bytes")
                         % MAX_CRITERIA_BYTES)
    document = json.loads(text, object_pairs_hook=unique_fields)
    return parse_criteria_query(document, date_resolver)


RESULT_FILTER_RECORD_BYTES = 1024 * 1024
RESULT_FILTER_SECONDS = 20.0
RESULT_FILTER_FIELDS = frozenset(("name", "extension", "relativePath", "size",
                                  "modified", "created", "width", "height", "finderTags", "finderComment"))


def validate_result_filter(query):
    if any(condition.field not in RESULT_FILTER_FIELDS for condition in query.conditions):
        raise ValueError(_tr(
            "Ansichtsfilter erlauben nur Name, Endung, relativen Pfad, bekannte Fakten und Finder-Snapshots; Inhalt braucht einen neuen Suchlauf",
            "result filters only allow name, extension, relative path, known facts, and Finder snapshots; content requires a new search"))


class KnownResultProbe:
    """Nur übergebene Trefferwerte; dieser Probe besitzt keinen Quellenleser."""

    def __init__(self, record, root=None):
        record = unwrap_hit(record)
        if "searchRoot" in record:
            provenance = record["searchRoot"]
            if not absolute_filesystem_path(provenance):
                raise ValueError(_tr("ungültige Suchwurzel des Treffers",
                                     "invalid hit search root"))
            root = hit_filesystem_path(dict(filesystemPath=provenance, filesystemPathBytes=record['searchRootPathBytes'])) if 'searchRootPathBytes' in record else provenance
        path = hit_filesystem_path(record)
        members = record.get("archiveMembers")
        raw_members = record.get("archiveMemberBytes", [])
        self.is_dir = record.get("isDirectory")
        if (record.get("type") not in ("file", "dir", "member")
                or not isinstance(record.get("path"), str)
                or not absolute_filesystem_path(path)
                or type(self.is_dir) is not bool
                or not isinstance(members, list)
                or any(not isinstance(value, str) or "\0" in value for value in members)
                or not isinstance(raw_members, list)
                or (raw_members and len(raw_members) != len(members))
                or any(not isinstance(value, str) for value in raw_members)):
            raise ValueError(_tr("ungültige strukturierte Trefferidentität",
                                 "invalid structured hit identity"))
        if raw_members:
            try:
                decoded = [base64.b64decode(value, validate=True).decode("utf-8", "surrogateescape")
                           for value in raw_members]
            except (ValueError, UnicodeError):
                raise ValueError(_tr("ungültige rohe Archividentität",
                                     "invalid raw archive identity")) from None
            if any("\0" in value for value in decoded):
                raise ValueError(_tr("NUL in roher Archividentität",
                                     "NUL byte in raw archive identity"))
            members = decoded
        leaf = members[-1] if members else path
        self.name = (posixpath.basename(leaf.rstrip("/")) if members else
                     os.path.basename(path.rstrip(os.sep + (os.altsep or ""))))
        file_root = root is not None and not self.is_dir and os.path.normpath(path) == os.path.normpath(root)
        if members:
            self.relative_path = Exclusions.normalize_pattern(leaf)[0]
        else:
            try:
                self.relative_path = relative_filesystem_path(path, None if file_root else root)
            except ValueError:
                # Ein relativer Pfad existiert zwischen zwei Windows-Laufwerken nicht.
                self.relative_path = None
        self._facts = tuple(self.known(record, key) for key in ("size", "modified", "created"))
        self._dimensions = tuple(self.known(record, key) for key in ("width", "height"))
        self.in_archive = record["type"] == "member" or bool(members)
        self._raw_finder_metadata = record.get("finderMetadata", MISSING)
        self._finder_metadata = MISSING
        if self.is_dir:
            self._facts = (None, self._facts[1], self._facts[2])
            self._dimensions = (None, None)

    @staticmethod
    def known(record, key):
        value = record.get(key)
        if value is None:
            return None
        if key in ("size", "width", "height"):
            if type(value) is not int or not 0 <= value <= 2**63 - 1:
                raise ValueError(_tr("ungültiger bekannter Zahlenwert: ",
                                     "invalid known numeric value: ") + key)
        elif type(value) not in (int, float) or not -1e308 <= value <= 1e308:
            raise ValueError(_tr("ungültiger bekannter Zeitpunkt: ",
                                 "invalid known timestamp: ") + key)
        return value

    def facts(self):
        return self._facts

    def dimensions(self):
        return self._dimensions

    def finder_metadata(self):
        if self._finder_metadata is MISSING:
            raw = self._raw_finder_metadata
            result = (dict(schemaVersion=1, sourceGeneration=None, fields={}) if raw is MISSING
                      else validate_finder_snapshot(raw))
            generation = result["sourceGeneration"]
            if generation is not None:
                if self.in_archive:
                    raise ValueError(_tr("Archivmitglied trägt lokale Finder-Quellengeneration",
                                         "archive member carries local Finder source generation"))
                size, modified, _ = self._facts
                if not finder_generation_matches_facts(generation, size, modified):
                    raise ValueError(_tr("Finder-Quellengeneration passt nicht zu den Trefferfakten",
                                         "Finder source generation does not match hit facts"))
            self._finder_metadata = result
        return self._finder_metadata


def iter_filtered_results(stream, query, root=None, deadline=math.inf):
    validate_result_filter(query)
    def invalid_constant(value):
        raise ValueError(_tr("ungültige JSON-Konstante: ", "invalid JSON constant: ") + value)
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(_tr("doppeltes JSON-Feld: ", "duplicate JSON field: ") + key)
            result[key] = value
        return result
    while True:
        raw = stream.readline(RESULT_FILTER_RECORD_BYTES + 1)
        if time.monotonic() >= deadline:
            raise ValueError(_tr("Ansichtsfilter überschreitet sein Zeitbudget",
                                 "result filter exceeded its time budget"))
        if not raw:
            return
        if len(raw) > RESULT_FILTER_RECORD_BYTES:
            raise ValueError(_tr("Trefferrecord überschreitet 1 MiB",
                                 "hit record exceeds 1 MiB"))
        text = raw.decode("utf-8") if isinstance(raw, bytes) else raw
        record = json.loads(text, object_pairs_hook=unique, parse_constant=invalid_constant)
        if query.test(KnownResultProbe(record, root)):
            # Originalbelege und Identitäten reisen unverändert weiter.
            yield text.rstrip("\r\n")


def filter_result_file(filename, query, root=None):
    if root is not None and not absolute_filesystem_path(root):
        raise ValueError(_tr("Filterwurzel braucht einen absoluten Pfad ohne NUL",
                             "filter root requires an absolute path without NUL"))
    validate_result_filter(query)
    handlers = install_termination_handlers()
    deadline = time.monotonic() + RESULT_FILTER_SECONDS
    def expired(*_):
        # OSError wird von der allgemeinen Kriterienauswertung als Quellen-
        # Warnung behandelt; dieser gesamte Filterauftrag muss abbrechen.
        raise ValueError(_tr("Ansichtsfilter überschreitet sein Zeitbudget",
                             "result filter exceeded its time budget"))
    matched = False
    alarm = None
    try:
        alarm = start_deadline_alarm(deadline, expired)
        source = (contextlib.nullcontext(getattr(sys.stdin, "buffer", sys.stdin))
                  if filename == "-" else open_regular_file(filename))
        with source as stream:
            for text in iter_filtered_results(stream, query, root, deadline=deadline):
                write_output(text)
                matched = True
        sys.stdout.flush()
        return 0 if matched else 1
    except (OutputClosed, BrokenPipeError):
        discard_closed_output()
        return 0
    finally:
        stop_deadline_alarm(alarm)
        restore_deadline_alarm(alarm)
        restore_termination_handlers(handlers)


class NameCriterion:
    cost = 0

    def __init__(self, matchers):
        # Alle Begriffe müssen im Namen stehen (Mehrwortsuche: UND).
        self.matchers = list(matchers)
        self.root = CriteriaGroup("and", [TextCondition("name", matcher)
                                          for matcher in self.matchers])

    def test(self, probe):
        return self.root.evaluate(probe) is True


class FileFactsCriterion:
    """Drei inklusive Bereiche aus derselben Faktenabfrage, vor allen Lesern."""

    cost = 0.5

    def __init__(self, min_size=None, max_size=None, modified_from=None,
                 modified_to=None, created_from=None, created_to=None):
        self.bounds = ((min_size, max_size), (modified_from, modified_to),
                       (created_from, created_to))

    def test(self, probe):
        for value, (lower, upper) in zip(probe.facts(), self.bounds):
            if lower is None and upper is None:
                continue
            if value is None:
                probe.search.omission("factUnavailable", probe.label)
                return False
            if lower is not None and value < lower:
                return False
            if upper is not None and value > upper:
                return False
        return True


class DimensionCriterion:
    cost = 1

    def __init__(self, min_width=None, max_width=None, min_height=None,
                 max_height=None):
        self.min_width = min_width
        self.max_width = max_width
        self.min_height = min_height
        self.max_height = max_height

    def test(self, probe):
        dims = probe.dimensions()
        if dims is None:
            return False               # keine Maße = kein Bild = kein Treffer
        width, height = dims
        if self.min_width is not None and width < self.min_width:
            return False
        if self.max_width is not None and width > self.max_width:
            return False
        if self.min_height is not None and height < self.min_height:
            return False
        if self.max_height is not None and height > self.max_height:
            return False
        return True


class MetadataCriterion:
    cost = 2

    def __init__(self, matchers, fields):
        self.matchers = list(matchers)
        self.fields = list(fields)

    def test(self, probe):
        """Jeder Begriff muss in irgendeinem Wert der Felder stehen — nicht
        alle im selben Wert (Mehrwortsuche: UND über die ganze Datei). Je
        Begriff wird das erste passende (Feld, Wert) als Beleg gemerkt."""
        record = probe.metadata()
        if not record:
            return False
        hits = []
        for matcher in self.matchers:
            found = None
            for field in self.fields:
                value = record.get(field)
                if value is None:
                    continue
                for text in metadata_values(value):
                    if matcher(text):
                        found = (field, text)
                        break
                if found is not None:
                    break
            if found is None:
                return False
            hits.append(found)
        probe.metadata_hits = hits
        probe.metadata_hit = hits[0]
        return True


class ContentCriterion:
    cost = 3

    def test(self, probe):
        return probe.content_lines() is not None


class Exclusions:
    """Glob-Ausschlüsse relativ zu einer Such- oder Archivwurzel.

    Ohne Schrägstrich gilt ein Muster für jede ganze Pfadkomponente. Mit
    Schrägstrich gilt es für den ganzen relativen Pfad. Auch dessen Eltern
    werden geprüft: Ein Archiv muss seine Ordner nicht eigens auflisten,
    damit beispielsweise `cache/deep` alle Einträge darunter ausschließt.
    `fnmatchcase` hält Groß-/Kleinschreibung immer auseinander; sein `*`
    darf auch Schrägstriche überqueren. Suchoptionen wie --regex ändern
    diese eigenständige Mustersemantik nicht.

    Muster werden wie die Pfade normalisiert (`normalize_pattern()`):
    ein `./` am Anfang und ein `/` am Ende fallen weg — die Shell hängt
    bei der Tab-Vervollständigung eines Ordners den Schrägstrich an, und
    `--exclude build/` schloss bis 0.34.0 still gar nichts aus. Ob ein
    Muster den Pfad oder nur eine Komponente meint, entscheidet weiter
    das ROHE Muster: `build/` bleibt ein Pfadmuster (nur der Ordner
    `build` an der Wurzel), `build` gilt für jede Komponente. Ein
    absolutes Muster kann nie treffen, weil immer relativ zur Wurzel
    verglichen wird; `main()` lehnt es deshalb ab, ebenso ein Muster,
    von dem nach der Normalisierung nichts übrig bleibt."""

    @staticmethod
    def normalize_pattern(pattern):
        """Muster in dieselbe Form bringen wie `matches()` die Pfade:
        leere Komponenten und `.` entfallen. Liefert das normalisierte
        Muster und ob es (roh) einen Schrägstrich trug, also ein Pfad-
        statt Komponentenmuster ist."""
        parts = [part for part in pattern.split("/") if part not in ("", ".")]
        return "/".join(parts), "/" in pattern

    def __init__(self, patterns):
        self.component_patterns = []
        self.path_patterns = []
        for pattern in patterns:
            normalized, is_path = self.normalize_pattern(pattern)
            if not normalized:
                continue               # `/`, `./` oder "": nichts auszuschließen
            target = (self.path_patterns if is_path
                      else self.component_patterns)
            target.append(unicodedata.normalize("NFC", normalized))

    def __bool__(self):
        return bool(self.component_patterns or self.path_patterns)

    def matches(self, relative_path):
        if not self.component_patterns and not self.path_patterns:
            return False
        # `./` ist in TAR-Katalogen üblich. Es bezeichnet keinen Namen.
        # Nicht normpath(): Ein `..` im Archivnamen bleibt Teil des Namens,
        # und die Anzeige-/Übergabepfade selbst werden hier nie umgeschrieben.
        parts = [unicodedata.normalize("NFC", part) for part in relative_path.split("/")
                 if part not in ("", ".")]
        for part in parts:
            if any(fnmatch.fnmatchcase(part, pattern)
                   for pattern in self.component_patterns):
                return True
        if not self.path_patterns:
            return False
        prefix = []
        for part in parts:
            prefix.append(part)
            path = "/".join(prefix)
            if any(fnmatch.fnmatchcase(path, pattern)
                   for pattern in self.path_patterns):
                return True
        return False


# Neue Leser ergänzen hier definierte Gründe; Nachrichten werden nie geparst.
# Format je Grund: (Kategorie, deutscher Text, englischer Text).
REPORT_REASONS = {
    "pdfOCRProjection": (
        "intentional",
        "Textebenen bevorzugt, OCR nur für textlose PDF-Seiten; Originalabdeckung nicht garantiert",
        "Text layers preferred, OCR only for textless PDF pages; full original coverage not guaranteed",
    ),
    "pdfOCRLimit": (
        "budget",
        "Seiten- oder Renderpixelgrenze für PDF-OCR erreicht",
        "PDF OCR page or render pixel limit reached",
    ),
    "ocrProjection": (
        "intentional",
        "OCR-Text ist erkannt und kann vom Original abweichen; keine Abwesenheit bewiesen",
        "OCR text is recognized and may differ from the original; absence is not proven",
    ),
    "ocrHelperUnavailable": (
        "readError",
        "Lokaler OCR-Helfer oder Deutsch/Englisch-Erkennung fehlt",
        "Local OCR helper or German/English recognition is unavailable",
    ),
    "ocrDamaged": (
        "readError",
        "Bild für OCR nicht lesbar oder nicht unterstützt",
        "Image unreadable or unsupported for OCR",
    ),
    "ocrReadError": (
        "readError",
        "OCR-Leser oder sein begrenzter Datenvertrag fehlgeschlagen",
        "OCR reader or its bounded data contract failed",
    ),
    "ocrLimit": (
        "budget",
        "OCR-Bild-, Pixel- oder Textgrenze erreicht",
        "OCR image, pixel, or text limit reached",
    ),
    "ocrTimeout": (
        "budget",
        "Zeitgrenze für OCR erreicht",
        "OCR time limit reached",
    ),
    "ocrMultipleFrames": (
        "intentional",
        "Mehrbilddatei nicht per OCR gelesen",
        "Multi-frame image skipped by OCR",
    ),
    "ocrNoText": (
        "intentional",
        "Kein ausreichend sicherer OCR-Text erkannt",
        "No sufficiently confident OCR text recognized",
    ),
    "localContentNotLocal": (
        "intentional",
        "Inhalt noch nicht lokal lesbar",
        "Content not yet available locally",
    ),
    "localContentUnknown": (
        "readError",
        "Lokaler Inhalt / Providerzustand nicht sicher belegbar",
        "Local content or provider state could not be verified",
    ),
    "documentReaderChanged": (
        "readError",
        "Dokument-/OCR-Leser oder seine Komponenten wurden geändert; bitte neu suchen",
        "Document/OCR reader or its components changed; please search again",
    ),
    "documentUnsupported": (
        "intentional",
        "Dateityp ohne Dokumenttextleser",
        "File type without document text reader",
    ),
    "documentHelperUnavailable": (
        "readError",
        "PDF-Texthelfer fehlt oder ist nicht startbar",
        "PDF text helper missing or could not be started",
    ),
    "documentEncrypted": (
        "readError",
        "Verschlüsseltes Dokument nicht gelesen",
        "Encrypted document not read",
    ),
    "documentDamaged": (
        "readError",
        "Dokument / Textteil nicht lesbar oder beschädigt",
        "Document or text part unreadable or damaged",
    ),
    "documentNoText": (
        "readError",
        "PDF ohne extrahierbare Textebene; keine OCR",
        "PDF without extractable text layer; no OCR",
    ),
    "documentLimit": (
        "budget",
        "Dokument-Seiten-/Teil-/Text-/Materialisierungsgrenze",
        "Document page, part, text, or materialization limit reached",
    ),
    "documentTimeout": (
        "budget",
        "Dokument-Zeitgrenze",
        "Document time limit reached",
    ),
    "documentReadError": (
        "readError",
        "Dokumentleser / Textteil unvollständig",
        "Document reader or text part incomplete",
    ),
    "documentSourceChanged": (
        "readError",
        "Dokumentquelle während des Lesens geändert",
        "Document source changed while reading",
    ),
    "excludedPattern": (
        "intentional",
        "Ausschlussmuster",
        "Exclusion pattern",
    ),
    "hidden": (
        "intentional",
        "Versteckte Bereiche",
        "Hidden entries",
    ),
    "folderDepth": (
        "intentional",
        "Ordner-Tiefengrenze",
        "Folder depth limit",
    ),
    "symlinkDirectory": (
        "intentional",
        "Verzeichnislink wird nicht verfolgt",
        "Directory symlink not followed",
    ),
    "archiveDepth": (
        "intentional",
        "Archivabstieg ausgeschaltet / Tiefengrenze",
        "Archive descent disabled or depth limit reached",
    ),
    "archiveMetadata": (
        "intentional",
        "Metadatenmodus ohne Archivabstieg",
        "Metadata mode without archive descent",
    ),
    "toolUnavailable": (
        "readError",
        "Archivwerkzeug fehlt; nur Rohdatei geprüft",
        "Archive tool unavailable; only raw file checked",
    ),
    "permissionDenied": (
        "readError",
        "Keine Leseberechtigung",
        "Permission denied",
    ),
    "readError": (
        "readError",
        "Nicht vollständig lesbar",
        "Not fully readable",
    ),
    "criterionUnknown": (
        "readError",
        "Angefragte Bedingung nicht belegbar",
        "Requested criterion could not be evaluated",
    ),
    "factUnavailable": (
        "readError",
        "Angefragte Dateieigenschaft unbekannt",
        "Requested file property unavailable",
    ),
    "metadataUnsupported": (
        "intentional",
        "Dateityp ohne Metadatenleser",
        "File type without metadata reader",
    ),
    "damagedArchive": (
        "readError",
        "Beschädigtes Archiv",
        "Damaged archive",
    ),
    "notRegularFile": (
        "readError",
        "Keine reguläre Datei",
        "Not a regular file",
    ),
    "metadataUnavailable": (
        "readError",
        "Metadatenwerkzeug nicht verfügbar",
        "Metadata tool unavailable",
    ),
    "finderMetadataUnavailable": (
        "readError",
        "Finder-Eigenschaften nicht verfügbar",
        "Finder metadata unavailable",
    ),
    "finderMetadataChanged": (
        "readError",
        "Finder-Quellengeneration geändert",
        "Finder source generation changed",
    ),
    "finderMetadataLimit": (
        "budget",
        "Finder-Attribute überschreiten ihre Grenzen",
        "Finder attributes exceed their limits",
    ),
    "archiveFinderMetadata": (
        "intentional",
        "Archivmitglieder haben keine Finder-Eigenschaften",
        "Archive members have no Finder metadata",
    ),
    "invalidDecoding": (
        "readError",
        "Ungültige Zeichenfolgen / Decoder",
        "Invalid character sequences or decoder",
    ),
    "archiveBudget": (
        "budget",
        "Archivbudget",
        "Archive budget",
    ),
    "archiveMemberBytes": (
        "budget",
        "Entpackte Einzelgröße",
        "Uncompressed member size limit",
    ),
    "archiveTotalBytes": (
        "budget",
        "Entpacktes Gesamtbudget",
        "Uncompressed total budget",
    ),
    "archiveRatio": (
        "budget",
        "Kompressionsverhältnis",
        "Compression ratio limit",
    ),
    "archiveListingBytes": (
        "budget",
        "Archivkatalog-Bytegrenze",
        "Archive listing byte limit",
    ),
    "archiveMemberCount": (
        "budget",
        "Archivkatalog-Eintragsgrenze",
        "Archive entry count limit",
    ),
    "lineTooLong": (
        "budget",
        "Überlange Zeile für dieses Muster",
        "Line too long for this pattern",
    ),
}


def report_reason_label(reason):
    _, de_label, en_label = REPORT_REASONS[reason]
    return _tr(de_label, en_label)


def report_reason_info(reason):
    category, de_label, en_label = REPORT_REASONS[reason]
    return category, _tr(de_label, en_label)


MAX_REPORT_COUNT = 2 ** 53 - 1
MAX_REPORT_BYTES = 262144


class SearchReport:
    """Begrenzte Ereigniszähler, ohne Pfadmenge oder zusätzlichen Scan."""

    def __init__(self, configuration, date_resolution=None):
        def safe(value):
            if type(value) is int and abs(value) > MAX_REPORT_COUNT:
                return str(value)
            if isinstance(value, str):
                return json_safe_text(value)
            if isinstance(value, dict):
                return {key: safe(item) for key, item in value.items()}
            if isinstance(value, (list, tuple)):
                return [safe(item) for item in value]
            return value
        configuration = safe(configuration)
        raw = json.dumps(configuration, ensure_ascii=True, sort_keys=True)
        self.configuration = (configuration if len(raw) <= 65536 else
                              {"truncated": True, "jsonPrefix": raw[:32700]})
        self.run_id = str(uuid.uuid4())
        self.started = time.time()
        self.reasons = {}
        self.last_output = None
        self.date_resolution = date_resolution

    def record(self, reason, path=None):
        if reason not in REPORT_REASONS:
            raise ValueError(_tr("undefinierter Berichtsgrund: ",
                                 "undefined report reason: ") + reason)
        item = self.reasons.get(reason)
        if item is None:
            category, label = report_reason_info(reason)
            item = self.reasons[reason] = {
                "id": reason, "category": category, "label": label,
                "count": 0, "countCapped": False, "examples": []}
        if item["count"] < MAX_REPORT_COUNT:
            item["count"] += 1
        else:
            item["countCapped"] = True
        if path is not None and len(item["examples"]) < 3:
            path = str(path)
            # Beispiele sind Anzeigetexte, keine wiederherstellbare Identität.
            example = {"path": json_safe_text(path[:256]), "truncated": len(path) > 256}
            if example not in item["examples"]:
                item["examples"].append(example)

    def snapshot(self, state):
        result = {"type": "searchReport", "schemaVersion": 1,
                "runID": self.run_id, "startedAt": self.started,
                "capturedAt": time.time(), "state": state,
                "coverage": ("withinRequestedScope" if state == "finished" and
                             not self.reasons else "incomplete"),
                "counting": "events", "configuration": self.configuration,
                "reportLimits": {"reasons": len(REPORT_REASONS), "examplesPerReason": 3,
                                 "exampleCharacters": 256, "maximumCount": MAX_REPORT_COUNT,
                                 "configurationBytes": 65536, "recordBytes": MAX_REPORT_BYTES},
                "reasons": [dict(self.reasons[key], examples=[dict(example) for example in self.reasons[key]["examples"]])
                            for key in sorted(self.reasons)]}
        if self.date_resolution is not None:
            result["dateResolution"] = self.date_resolution
        # ASCII-JSON ist auch bei Steuerzeichen/astralen Zeichen die obere
        # Bytegrenze. Zusätzliche Gründe dürfen Zähler nicht aus dem Bericht drängen.
        while len(json.dumps(result, ensure_ascii=True)) > MAX_REPORT_BYTES:
            changed = False
            for item in result["reasons"]:
                for example in item["examples"]:
                    if example["path"]:
                        example["path"] = example["path"][:len(example["path"]) // 2]
                        example["truncated"] = True
                        changed = True
            if not changed:
                raise ValueError(_tr("Suchbericht-Metadaten überschreiten ihre Bytegrenze",
                                     "search report metadata exceed their byte limit"))
        return result

    def emit(self, state="running", force=False):
        now = time.monotonic()
        if not force and self.last_output is not None and now - self.last_output < 0.25:
            return
        self.last_output = now
        raw = json.dumps(self.snapshot(state), ensure_ascii=False, sort_keys=True)
        assert len(raw.encode("utf-8")) <= MAX_REPORT_BYTES
        write_output(raw, flush=True)


def report_error_reason(error):
    if isinstance(error, OSError) and error.errno in (errno.EDEADLK, errno.EAGAIN):
        return "localContentNotLocal"
    if isinstance(error, PermissionError):
        return "permissionDenied"
    if isinstance(error, (zipfile.BadZipFile, tarfile.TarError, gzip.BadGzipFile, lzma.LZMAError, zlib.error, EOFError)):
        return "damagedArchive"
    if isinstance(error, DecoderChoiceError):
        return "invalidDecoding"
    return getattr(error, "reason", "readError")


@lru_cache(maxsize=1)
def linux_statx_binding():
    class Timestamp(ctypes.Structure):
        _fields_ = [("seconds", ctypes.c_int64), ("nanos", ctypes.c_uint32), ("reserved", ctypes.c_int32)]

    class Statx(ctypes.Structure):
        _fields_ = [("mask", ctypes.c_uint32), ("blksize", ctypes.c_uint32), ("attributes", ctypes.c_uint64),
                    ("nlink", ctypes.c_uint32), ("uid", ctypes.c_uint32), ("gid", ctypes.c_uint32),
                    ("mode", ctypes.c_uint16), ("spare", ctypes.c_uint16), ("ino", ctypes.c_uint64),
                    ("size", ctypes.c_uint64), ("blocks", ctypes.c_uint64), ("attribute_mask", ctypes.c_uint64),
                    ("atime", Timestamp), ("btime", Timestamp), ("ctime", Timestamp), ("mtime", Timestamp),
                    ("rdev_major", ctypes.c_uint32), ("rdev_minor", ctypes.c_uint32),
                    ("dev_major", ctypes.c_uint32), ("dev_minor", ctypes.c_uint32), ("remaining", ctypes.c_ubyte * 112)]

    try:
        function = ctypes.CDLL(None, use_errno=True).statx
        function.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_uint, ctypes.POINTER(Statx)]
        function.restype = ctypes.c_int
    except (AttributeError, OSError):
        return None
    return function, Statx


def linux_birthtime(path, expected):
    """statx-btime gilt nur, wenn beide Abfragen dieselbe Quellengeneration sehen."""
    binding = linux_statx_binding()
    if binding is None:
        return None
    function, Statx = binding
    try:
        value = Statx()
        if function(-100, os.fsencode(path), 0, 0xfff, ctypes.byref(value)) or not value.mask & 0x800:
            return None
        if (os.makedev(value.dev_major, value.dev_minor), value.ino, value.size,
            value.mtime.seconds * 10**9 + value.mtime.nanos, value.ctime.seconds * 10**9 + value.ctime.nanos) != (
                expected.st_dev, expected.st_ino, expected.st_size, expected.st_mtime_ns, expected.st_ctime_ns):
            return None
        return value.btime.seconds + value.btime.nanos / 10**9
    except (OSError, ValueError):
        return None


def format_document_position(position: dict[str, Any]) -> str:
    kind = position["kind"]
    line = position["line"]
    if kind == "xlsxCell":
        return _tr("Blatt %s, Zelle %s, Zeile %d",
                   "Sheet %s, Cell %s, Line %d") % (position["sheet"], position["cell"], line)
    if kind == "pdfPage":
        return _tr("Seite %d Zeile %d", "Page %d Line %d") % (position["page"], line)
    if kind == "pdfTextPage":
        return _tr("PDF-Seite %d Zeile %d (Textebene)",
                   "PDF Page %d Line %d (text layer)") % (position["page"], line)
    if kind == "pdfOCR":
        return (_tr("PDF-Seite %d OCR-Bereich %d Zeile %d (erkannt, ungefähre Seitenposition)",
                    "PDF Page %d OCR region %d Line %d (recognized, approximate page position)")
                % (position["page"], position["block"], line))
    if kind == "imageOCR":
        return (_tr("OCR-Bereich %d Zeile %d (erkannt, ungefähre Bildposition)",
                    "OCR region %d Line %d (recognized, approximate image position)")
                % (position["block"], line))
    if kind == "pptxOCR":
        return (_tr("Folie %d Bild %s OCR-Bereich %d Zeile %d (erkannt, ungefähre Bildposition)",
                    "Slide %d Image %s OCR region %d Line %d (recognized, approximate image position)")
                % (position["slide"], position["objectID"], position["block"], line))
    if kind in ("docxParagraph", "odtParagraph", "epubParagraph", "pptxParagraph"):
        return _tr("%s Absatz %d Zeile %d",
                   "%s Paragraph %d Line %d") % (position["part"], position["paragraph"], line)
    raise ValueError(_tr("Unbekannte Dokumentposition: %s",
                         "Unknown document position: %s") % kind)


@dataclass(frozen=True)
class HitRecord:
    """Ein Suchbeleg mit Rohpfaden für Aktionen und getrennten Anzeigewerten."""

    path: str
    kind: str
    is_directory: bool
    line: Optional[int] = None
    size: Optional[int] = None
    filesystem_path: Optional[str] = None
    archive_members: Optional[Sequence[str]] = None
    field: Optional[str] = None
    value: Optional[str] = None
    width: Optional[int] = None
    height: Optional[int] = None
    modified: Optional[float] = None
    created: Optional[float] = None
    terms: Optional[list[dict[str, Any]]] = None
    criteria_evidence: Optional[list[dict[str, Any]]] = None
    content_encoding: Optional[str] = None
    content_preview: Optional[dict[str, Any]] = None
    document_position: Optional[dict[str, Any]] = None
    document_generation: Optional[dict[str, Any]] = None
    finder_metadata: Optional[dict[str, Any]] = None

    def json_record(self, search_root: Optional[str], path_bytes: bool) -> dict[str, Any]:
        members = list(self.archive_members or ())
        record = {"path": json_safe_text(self.path), "type": self.kind,
                  "isDirectory": self.is_directory}
        raw_filesystem_path = (self.filesystem_path
                               if self.filesystem_path is not None else self.path)
        record["filesystemPath"] = json_safe_text(raw_filesystem_path)
        record["archiveMembers"] = [json_safe_text(item)
                                    for item in members]
        if search_root is not None:
            record["searchRoot"] = json_safe_text(search_root)
        if members:
            # Die sichtbaren Namen dürfen bei ungültigem UTF-8 dasselbe
            # Ersatzzeichen tragen. Diese parallele Liste hält die echte
            # Identität auseinander und macht --extract-json verlustfrei.
            record["archiveMemberBytes"] = [archive_member_bytes(item)
                                            for item in members]
        if self.line is not None:
            record["line"] = self.line
        if self.size is not None:
            record["size"] = self.size
        if self.field is not None:
            record["field"] = self.field
            record["value"] = self.value
        if self.width is not None and self.height is not None:
            record["width"] = self.width
            record["height"] = self.height
        if self.modified is not None:
            record["modified"] = self.modified
        if self.created is not None:
            record["created"] = self.created
        if self.terms:
            record["terms"] = self.terms
        if self.content_encoding is not None:
            record["contentEncoding"] = self.content_encoding
        if self.criteria_evidence is not None:
            record["criteriaEvidence"] = self.criteria_evidence
        if self.finder_metadata is not None:
            record["finderMetadata"] = self.finder_metadata
        if self.content_preview is not None:
            record["contentPreview"] = self.content_preview
        if self.document_generation is not None:
            record["documentSourceGeneration"] = self.document_generation
        if self.document_position is not None:
            record["documentPosition"] = self.document_position
        if path_bytes:
            record["filesystemPathBytes"] = base64.b64encode(os.fsencode(raw_filesystem_path)).decode("ascii")
            if search_root is not None:
                record["searchRootPathBytes"] = base64.b64encode(os.fsencode(search_root)).decode("ascii")
            # Alte Leser sehen keinen Pfad und können keine verlustbehaftete Aktion ausführen.
            record = {"type": "hitV2", "schemaVersion": 2, "hit": record}
        return record

    def text(self) -> str:
        if self.document_position is not None:
            positions = [item["documentPosition"] for item in self.terms or ()
                         if "documentPosition" in item] or [self.document_position]
            return self.path + ":" + ", ".join(map(format_document_position, positions))
        if self.terms and self.terms[0].get("line") is not None:
            return self.path + ":" + ",".join(str(item["line"]) for item in self.terms)
        if self.terms and self.terms[0].get("field") is not None:
            return self.path + ":" + " | ".join(
                "%s: %s" % (item["field"], item["value"]) for item in self.terms)
        text = self.path + (":%d" % self.line if self.line is not None else "")
        if self.field is not None:
            text += ":%s: %s" % (self.field, self.value)
        return text


@dataclass(frozen=True)
class SearchOptions:
    content_mode: bool
    archive_depth: int
    as_json: bool
    progress: bool = False
    only: str = "both"
    include_hidden: bool = False
    max_depth: Optional[int] = None
    max_archive_member_bytes: int = DEFAULT_MAX_ARCHIVE_MEMBER_BYTES
    max_archive_total_bytes: int = DEFAULT_MAX_ARCHIVE_TOTAL_BYTES
    max_archive_ratio: float = DEFAULT_MAX_ARCHIVE_RATIO
    content_probe: Optional[ContentProbe] = None
    metadata_mode: bool = False
    metadata_fields: Optional[Sequence[str]] = None
    min_width: Optional[int] = None
    max_width: Optional[int] = None
    min_height: Optional[int] = None
    max_height: Optional[int] = None
    exiftool_path: Optional[str] = None
    exclusions: Sequence[str] = ()
    min_size: Optional[int] = None
    max_size: Optional[int] = None
    modified_from: Optional[float] = None
    modified_to: Optional[float] = None
    created_from: Optional[float] = None
    created_to: Optional[float] = None
    extra_matchers: Sequence[Callable[[str], bool]] = ()
    criteria_query: Optional[CriteriaQuery] = None
    text_encoding: str = "utf-8"
    content_preview: bool = False
    search_report: Optional[SearchReport] = None
    document_mode: bool = False
    include_finder_metadata: bool = False
    local_only: bool = False
    ocr: bool = False
    pdf_ocr: bool = False
    pptx_ocr: bool = False
    json_path_bytes: bool = False


class Search:
    """Verwaltet Traversierung, Archivbudgets, Diagnose und Ausgabe eines Suchlaufs."""

    def __init__(self, matcher: Optional[Callable[[str], bool]], content_mode: bool,
                 archive_depth: int, as_json: bool, **settings: Any):
        options = SearchOptions(content_mode, archive_depth, as_json, **settings)
        self.options = options
        self.quick_deadline = None
        self.report = options.search_report
        self.search_root = None
        pdf_reader_type = PDFOCRTextReader if options.pdf_ocr else PDFTextReader
        self.pdf_reader = pdf_reader_type(find_pdf_helper()) if options.document_mode else None
        self.ocr_reader = (OCRTextReader(find_ocr_helper())
                           if options.document_mode and (options.ocr or options.pptx_ocr) else None)
        self.preview_remaining = MAX_PREVIEW_TOTAL_BYTES
        self.preview_source_generation = None
        self.matcher = matcher                # Funktion text -> bool
        # Mehrwortsuche (--term): weitere Testfunktionen, die ZUSÄTZLICH
        # zutreffen müssen — im selben Ziel (Name, Inhalt oder Metadaten),
        # aber nicht in derselben Zeile bzw. demselben Wert.
        if matcher is None and options.extra_matchers:
            # main() macht den ersten Begriff zum Muster; ein direkter
            # Aufrufer, der nur weitere Begriffe gibt, bekäme sonst still
            # eine Suche OHNE Textkriterium.
            raise ValueError(_tr("extra_matchers ohne matcher: der erste "
                                 "Begriff gehört in matcher",
                                 "extra_matchers without matcher: pass the first "
                                 "term in matcher"))
        self.matchers = ([] if matcher is None
                         else [matcher] + list(options.extra_matchers))
        # Die Begriffe im Klartext, für die Belege in der Ausgabe; main()
        # setzt sie, Tests dürfen sie weglassen.
        self.terms = [getattr(m, "term", "") for m in self.matchers]
        self.exclusions = Exclusions(options.exclusions)
        query = options.criteria_query
        self.needs_relative_path = query is not None and query.needs_relative_path
        self.criteria_content_matchers = [] if query is None else query.content_matchers
        # Wogegen das Muster läuft: "name", "content" oder "metadata" —
        # oder None, wenn es gar kein Muster gibt. Dann filtern allein die
        # Maß-/Faktengrenzen, und die Suche hat kein Textkriterium.
        if matcher is None:
            self.text_mode = None
        elif options.content_mode or options.document_mode:
            self.text_mode = "content"
        elif options.metadata_mode:
            self.text_mode = "metadata"
        else:
            self.text_mode = "name"
        self.metadata_fields = list(options.metadata_fields or METADATA_TEXT_FIELDS)
        # Die Kriterienliste — siehe Kommentar über NameCriterion.
        criteria = []
        if query is not None:
            criteria.append(query)
        if self.text_mode == "name":
            criteria.append(NameCriterion(self.matchers))
        elif self.text_mode == "content":
            criteria.append(ContentCriterion())
        elif self.text_mode == "metadata":
            criteria.append(MetadataCriterion(self.matchers,
                                              self.metadata_fields))
        self.wants_size = options.min_size is not None or options.max_size is not None
        facts = (options.min_size, options.max_size, options.modified_from,
                 options.modified_to, options.created_from, options.created_to)
        if any(limit is not None for limit in facts):
            criteria.append(FileFactsCriterion(*facts))
        self.wants_dimensions = any(
            limit is not None
            for limit in (options.min_width, options.max_width, options.min_height, options.max_height))
        if self.wants_dimensions:
            criteria.append(DimensionCriterion(options.min_width, options.max_width,
                                               options.min_height, options.max_height))
        self.criteria = sorted(criteria, key=lambda item: item.cost)
        # Ordner können Namen und Zeitpunkte erfüllen, aber weder Datei-
        # größe noch Inhalt, Pixelmaße oder exiftool-Metadaten.
        self.directories_can_match = (self.text_mode in ("name", None)
                                      and not self.wants_dimensions
                                      and not self.wants_size)
        # exiftool: Pfad (oder None) und der erst bei Bedarf gestartete
        # Prozess. Angefordert werden nur die Felder, die dieser Lauf braucht.
        self._exiftool = MISSING
        self.exiftool_fields = []
        if self.text_mode == "metadata":
            self.exiftool_fields.extend(self.metadata_fields)
        if query is not None:
            self.exiftool_fields.extend(query.metadata_fields)
        if self.wants_dimensions or (query is not None and query.needs_dimensions):
            self.exiftool_fields.extend(["ImageWidth", "ImageHeight"])
        self.exiftool_fields = list(dict.fromkeys(self.exiftool_fields))
        self.found_any = False                # für den Exit-Code (0 vs. 1)
        # Zahl der bisher gemeldeten Treffer. search_archive() liest sie,
        # um den Rückfall auf „ganz normale Datei" auszuschließen, sobald
        # aus dem Archiv schon etwas gemeldet wurde — sonst käme dieselbe
        # Datei ein zweites Mal, jetzt als Dateitreffer.
        self.emitted = 0
        self.archive_budget = ArchiveBudget(
            options.max_archive_member_bytes,
            options.max_archive_total_bytes,
            options.max_archive_ratio,
        )
        self._last_progress = None            # Zeitstempel fürs Drosseln
                                              # (None = noch nie gemeldet;
                                              # nicht 0.0 — time.monotonic()
                                              # startet je nach Python nahe 0)


    # ---------- Ausgabe ----------

    def type_allowed(self, is_directory):
        """Filtert Treffer nach Typ (Drei-Wege-Umschalter der GUI):
        "files" nur Dateien, "dirs" nur Ordner, "both" (Default) beides."""
        if self.options.only == "files":
            return not is_directory
        if self.options.only == "dirs":
            return is_directory
        return True

    @staticmethod
    def is_hidden(name):
        """Unsichtbar = Name beginnt mit einem Punkt (.DS_Store, .git, …) —
        die auf macOS/Unix übliche Konvention, deckt den Finder-Fall ab."""
        return name.startswith(".")

    def emit(self, hit: HitRecord) -> None:
        self.found_any = True
        self.emitted += 1
        if self.options.as_json:
            text = json.dumps(hit.json_record(self.search_root, self.options.json_path_bytes), ensure_ascii=False)
        else:
            text = hit.text()
        write_output(text)

    def omission(self, reason, path=None):
        if self.report is not None:
            self.report.record(reason, path)
            self.report.emit()

    def report_warning(self, message, reason="readError", path=None, error=None):
        self.omission(report_error_reason(error) if error is not None else reason, path)
        self.warn(message)

    def warn(self, message):
        """Nicht-fatale Probleme (z. B. kaputtes Archiv, keine Leserechte)
        landen auf stderr, die Suche läuft weiter."""
        write_output("%s%s" % (_warning_prefix(), message), file=sys.stderr)

    def report_progress(self, path, stage=None, page=None, pages=None):
        """Meldet (mit --progress) laufend, welcher Ordner bzw. welches
        Archiv gerade durchsucht wird — damit GUIs zeigen können, dass
        die Suche noch lebt.

        Gedrosselt auf höchstens ~10 Meldungen pro Sekunde, damit die
        Ausgabe die Suche nicht ausbremst; die erste Meldung kommt immer.
        Mit --json als eigenes JSONL-Objekt ({"type": "progress"}) auf
        stdout — Konsumenten unterscheiden Treffer und Fortschritt am
        type-Feld. Ohne --json auf stderr, damit stdout eine reine
        Trefferliste bleibt."""
        if self.report is not None:
            self.report.emit()
        if not self.options.progress:
            return
        now = time.monotonic()
        ocr_transition = stage == "pdfOCR" and (getattr(self, "_last_progress_stage", None) != "pdfOCR"
            or getattr(self, "_last_progress_path", None) != path)
        if not ocr_transition and self._last_progress is not None and now - self._last_progress < 0.1:
            return
        self._last_progress_stage = stage
        self._last_progress_path = path
        self._last_progress = now
        if self.options.as_json:
            value = {"type": "progress", "path": json_safe_text(path)}
            if stage is not None:
                value.update(stage=stage, page=page, pages=pages)
            write_output(json.dumps(value, ensure_ascii=False), flush=True)
        else:
            detail = (_tr(" · PDF-OCR Seite %d von %d", " · PDF OCR page %d of %d") % (page, pages)
                      if stage == "pdfOCR" else "")
            write_output(_tr("… durchsuche: %s%s", "… searching: %s%s") % (path, detail), file=sys.stderr)

    # ---------- exiftool ----------

    def exiftool_stream(self):
        """Der eine exiftool-Prozess dieses Laufs — gestartet beim ersten
        Bedarf, None ohne exiftool oder ohne angeforderte Felder."""
        if self._exiftool is MISSING:
            self._exiftool = None
            if self.options.exiftool_path and self.exiftool_fields:
                try:
                    self._exiftool = ExifToolStream(self.options.exiftool_path,
                                                    self.exiftool_fields,
                                                    warn=(self.warn if self.report is None else
                                                        lambda message: self.report_warning(message, reason="metadataUnavailable")))
                except OSError as err:
                    self.report_warning(_tr("exiftool nicht startbar: %s",
                                            "could not start exiftool: %s") % err, reason="metadataUnavailable")
        return self._exiftool

    def close(self):
        """Räumt auf, was der Lauf gestartet hat (den exiftool-Prozess)."""
        if self._exiftool not in (MISSING, None):
            self._exiftool.close()
        self._exiftool = MISSING
        if self.pdf_reader is not None:
            self.pdf_reader.close()
        if self.ocr_reader is not None:
            self.ocr_reader.close()

    # ---------- Kriterien ----------

    def evaluate(self, probe, display, kind, filesystem_path=None,
                 archive_members=None):
        """Prüft alle Kriterien gegen EINE Datei bzw. EINEN Archiv-Eintrag
        und gibt bei Erfolg den Treffer aus. Das erste Nein beendet die
        Prüfung — die teuren Fragen kommen dank der Kostenreihenfolge
        zuletzt."""
        close_error = None
        try:
            query = self.options.criteria_query
            if query is None or query.maximum_cost == 0:
                for criterion in self.criteria:
                    if not criterion.test(probe):
                        return
            else:
                legacy = [criterion for criterion in self.criteria if criterion is not query]
                phases = sorted({criterion.cost for criterion in legacy}
                                | {condition.cost for condition in query.conditions})
                for phase in phases:
                    probe.criteria_phase = phase
                    partial = query.root.evaluate(probe)
                    if partial is False or (phase >= query.maximum_cost and partial is not True):
                        if partial is None:
                            self.omission("criterionUnknown", probe.label)
                        return
                    for criterion in legacy:
                        if criterion.cost == phase and not criterion.test(probe):
                            return
                probe.criteria_phase = math.inf
                if not query.test(probe):
                    return
            lines = (probe.content_lines() if self.text_mode == "content" else None)
            dims = (probe.dimensions() if self.wants_dimensions else
                    None if probe._dimensions is MISSING else probe._dimensions)
        except EXPECTED_ARCHIVE_ERRORS as err:
            self.report_warning("%s: %s" % (probe.label, err), path=probe.label, error=err)
            return
        finally:
            probe.criteria_phase = math.inf
            try:
                probe.close()
            except EXPECTED_ARCHIVE_ERRORS as err:
                self.report_warning("%s: %s" % (probe.label, err), path=probe.label, error=err)
                close_error = err
        if close_error is not None:
            return
        line = lines[0] if lines else None
        field = value = None
        if probe.metadata_hit is not None:
            field, value = probe.metadata_hit
        # Belege je Begriff — nur bei der Mehrwortsuche, sonst genügen
        # line bzw. field/value.
        terms = None
        if len(self.terms) > 1:
            if lines is not None:
                terms = [{"term": json_safe_text(term), "line": number}
                         for term, number in zip(self.terms, lines)]
                for item, matcher in zip(terms, self.matchers):
                    if matcher in probe.document_positions:
                        item["documentPosition"] = probe.document_positions[matcher]
            elif probe.metadata_hits:
                terms = [{"term": json_safe_text(term), "field": hit[0], "value": hit[1]}
                         for term, hit in zip(self.terms, probe.metadata_hits)]
            else:
                terms = [{"term": json_safe_text(term)} for term in self.terms]
        size, modified, created = probe.facts()
        finder = probe.final_finder_metadata()
        if (finder is not None
                and any(item["field"] in FINDER_ATTRIBUTES for item in probe.criteria_evidence or [])
                and any(value["status"] == "sourceChanged" for value in finder["fields"].values())):
            self.omission("finderMetadataChanged", probe.label)
            return
        preview = None
        if self.options.content_preview:
            if probe.content_preview is None:
                preview = dict(schemaVersion=1, status="budgetExceeded", snippets=[])
            else:
                preview = probe.content_preview.finish()
                count = len(json.dumps(preview, ensure_ascii=False).encode("utf-8"))
                if count > self.preview_remaining:
                    preview = dict(schemaVersion=1, status="budgetExceeded", snippets=[])
                    self.preview_remaining = 0
                else:
                    self.preview_remaining -= count
        document_position = probe.document_positions.get(self.matcher) or next(
            (item["documentPosition"] for item in probe.criteria_evidence or ()
             if "documentPosition" in item), None)
        encoding = probe.decoder_info.get("decoder")
        self.emit(HitRecord(
            display, kind, probe.is_dir, line=line, size=size,
            filesystem_path=filesystem_path, archive_members=archive_members,
            field=field, value=value, width=dims[0] if dims else None,
            height=dims[1] if dims else None, modified=modified, created=created,
            terms=terms, criteria_evidence=probe.criteria_evidence, finder_metadata=finder,
            content_encoding=encoding, content_preview=preview, document_position=document_position,
            document_generation=probe.preview_generation if encoding in DOCUMENT_READERS.values() else None,
        ))

    @staticmethod
    def file_chunks(handle, free_bytes=0):
        """Häppchen einer normalen Datei; `free_bytes` gibt es nur bei
        Archiv-Einträgen (Budget) und wird hier ignoriert."""
        # iter(callable, sentinel) ruft read() so lange auf,
        # bis es b"" liefert — das Dateiende.
        return iter(lambda: handle.read(CHUNK_SIZE), b"")

    def find_content_lines(self, probe):
        """Je Suchbegriff die Zeile seines ersten Vorkommens, oder None —
        für Dateien wie für Archiv-Einträge derselbe Weg.

        Der Vortest liest weiter, wenn der native Archiv-Zeilenfilter
        auf eine Eingabe trifft, die er nicht sicher prüfen kann. Erst ein
        positiver Vortest braucht dann einen zweiten Durchlauf."""
        # Der Maß-Leser läuft wegen der Kostenreihenfolge vor der
        # Inhaltssuche und hat den Anfang des Eintrags bereits gegen das
        # Gesamtbudget gezählt. Genau diese Bytes sind hier frei.
        head_bytes = probe.dimension_bytes
        if self.options.content_probe is None:
            with probe.content_stream() as handle:
                return self.match_content_all(
                    probe.chunker(handle, free_bytes=head_bytes),
                    self.matchers, label=probe.label, decoder_info=probe.decoder_info,
                    preview=probe.content_preview)
        probed_bytes = 0
        prefix = None

        def tally(chunks):
            """Zählt mit, wie weit der Vortest wirklich gelesen hat. Genau
            diese Bytes stehen danach schon im Gesamtbudget; er hört beim
            ersten Fund mitten im Eintrag auf."""
            nonlocal probed_bytes, prefix
            for chunk in chunks:
                probed_bytes += len(chunk)
                if prefix is not None:
                    if probed_bytes <= 4 * CHUNK_SIZE:
                        prefix.append(chunk)
                    else:
                        prefix = None
                yield chunk

        with probe.content_stream() as handle:
            chunks = tally(probe.chunker(handle, free_bytes=head_bytes))
            literal = getattr(self.matcher, "ascii_literal", None)
            if (probe.reuse_content_stream
                    and len(self.matchers) == 1 and literal is not None and literal.sufficient
                    and self.options.text_encoding == "utf-8"
                    and native_bindings.ascii_content_functions() is not None):
                prefix = []
                found = archive_literal_line(chunks, literal, self.options.content_probe)
                if found is MISSING:
                    # Ein kurzer Vortest kann die gelesenen Bytes wieder
                    # abspielen und auf demselben Entpackstrom weiterlesen.
                    if prefix is not None:
                        buffered, prefix = prefix, None
                        line = self.match_content(chain(buffered, chunks), label=probe.label,
                                                  decoder_info=probe.decoder_info,
                                                  preview=probe.content_preview)
                        return None if line is None else [line]
                else:
                    if found is None:
                        return None
                    line, raw = found
                    probe.decoder_info.update(requested="utf-8", decoder="utf-8", consumedBOMBytes=0)
                    if probe.content_preview is not None:
                        probe.content_preview.record(self.matcher, line, raw, True)
                    return [line]
            elif not self.options.content_probe.hits(chunks):
                return None
        with probe.content_stream() as handle:
            # free_bytes: genau den Anfang, den der Vortest schon gelesen und
            # dem Gesamtbudget belastet hat, nicht zweimal zählen. Liest der
            # genaue Lauf weiter, zählt der Rest wieder mit.
            return self.match_content_all(
                probe.chunker(handle,
                              free_bytes=max(probed_bytes, head_bytes)),
                self.matchers, label=probe.label, decoder_info=probe.decoder_info,
                preview=probe.content_preview)

    # ---------- Inhalts-Matching ----------

    def match_content_all(self, chunks, matchers, label=None, decoder_info=None, preview=None):
        """Sucht ALLE Begriffe im Inhalt — in EINEM Durchlauf. Liefert je
        Begriff die Zeilennummer seines ersten Vorkommens, oder None, sobald
        das Ende erreicht ist und ein Begriff fehlt. Der Durchlauf endet,
        sobald der letzte Begriff gefunden ist.

        Bei genau einem Begriff läuft `match_content()`, der schlanke Weg
        ohne Schleife über die Begriffe je Zeile (Messung in
        `tests/LINE_READER_MEASUREMENTS.md`, warum jeder Schritt je Zeile
        zählt). Dieselben Regeln für Bruchstücke wie dort: Nur der reine
        „enthält"-Test darf ein Bruchstück einer zu langen Zeile prüfen;
        für verankerte Begriffe bleibt die Zeile ungeprüft und wird EINMAL
        gemeldet."""
        if len(matchers) == 1:
            line = self.match_content(chunks, label=label, decoder_info=decoder_info, preview=preview)
            return None if line is None else [line]
        remaining = list(enumerate(matchers))
        lines = [None] * len(matchers)
        warned = None
        normalize = any(hasattr(matcher, "canonical_matcher") for matcher in matchers)
        ascii_literals = (native_bindings.AsciiContentLiterals.for_matchers(matchers)
                          if native_bindings is not None else None)
        for number, text, complete, canonical, uncertain in iter_matching_pieces(
                chunks, normalize, self.options.text_encoding, decoder_info, ascii_literals=ascii_literals):
            for index, matcher in remaining[:]:
                matched = match_content_piece(matcher, text, complete, canonical, uncertain)
                if matched is True:
                    if preview is not None:
                        preview.record(matcher, number, text, complete)
                    lines[index] = number
                    remaining.remove((index, matcher))
                    if ascii_literals is not None:
                        ascii_literals.active &= ~(1 << index)
                elif matched is None and warned != number:
                    self.report_warning(_tr("%s: Zeile %d ist länger als %d Zeichen und "
                                            "wird mit diesem Muster nicht geprüft",
                                            "%s: line %d is longer than %d characters and "
                                            "is not checked with this pattern")
                                        % (label or _tr("<Eingabe>", "<input>"), number,
                                           MAX_LINE_CHARS), reason="lineTooLong", path=label)
                    warned = number
            if not remaining:
                return lines
        return None

    def match_content(self, chunks, label=None, decoder_info=None, preview=None):
        """Sucht das Muster im Datei-Inhalt. Liefert die Zeilennummer des
        ersten Treffers oder None.

        chunks ist eine Folge von Byte-Häppchen zu je CHUNK_SIZE — bei
        Dateien von der Platte, bei Archiv-Einträgen aus dem budgetierten
        Chunker. Beim ersten Treffer steigen wir sofort aus; der Rest der
        Datei wird dann gar nicht mehr gelesen.

        Das Lesen — Dekodieren, Zeilentrennung, Überlappung, Längengrenze —
        macht `iter_line_pieces()`; hier steht nur noch, was mit jedem
        Stück passiert. Nur der reine „enthält"-Test darf ein BRUCHSTÜCK
        einer zu langen Zeile prüfen (`substring_only`, siehe
        build_matcher). Verankerte Muster (--regex mit ^/$, Glob, --exact)
        gelten für die ganze Zeile: `--regex 'A$'` traf am Abschnitts-
        statt am Zeilenende und meldete einen Treffer, den grep nicht
        sieht. Für sie bleibt die zu lange Zeile ungeprüft und wird EINMAL
        als Warnung genannt — gemeldet, statt still falsch beantwortet."""
        # Darf der Matcher ein Bruchstück sehen? Nur der reine
        # „enthält"-Test; alles andere ist verankert (siehe build_matcher).
        matcher = self.matcher
        normalize = hasattr(matcher, "canonical_matcher")
        warned = None
        for number, text, complete, canonical, uncertain in iter_matching_pieces(
                chunks, normalize, self.options.text_encoding, decoder_info,
                ascii_literal=getattr(matcher, "ascii_literal", None)):
            matched = match_content_piece(matcher, text, complete, canonical, uncertain)
            if matched is True:
                if preview is not None:
                    preview.record(matcher, number, text, complete)
                return number
            if matched is None and warned != number:
                self.report_warning(_tr("%s: Zeile %d ist länger als %d Zeichen und wird "
                                        "mit diesem Muster nicht geprüft",
                                        "%s: line %d is longer than %d characters and is "
                                        "not checked with this pattern")
                                    % (label or _tr("<Eingabe>", "<input>"), number, MAX_LINE_CHARS),
                                    reason="lineTooLong", path=label)
                warned = number
        return None

    # ---------- Dateisystem ----------

    def check_quick_pause(self):
        if self.quick_deadline is None or time.monotonic() < self.quick_deadline:
            return
        self.report.emit("paused", force=True)
        if sys.stdin is None or sys.stdin.buffer.read(1) != b"1":
            raise SystemExit(128 + signal.SIGTERM)
        self.quick_deadline = None
        self.report.emit(force=True)

    def search_path(self, root, offline_facts=None):
        """Durchsucht einen Startpfad rekursiv (Datei ODER Ordner)."""
        previous = self.search_root
        self.search_root = root if os.path.isabs(root) else os.path.abspath(root)
        try:
            with local_content_policy(self.options.local_only):
                if offline_facts is not None:
                    self.visit_file(self.search_root, offline_facts=offline_facts)
                else:
                    self._search_path(self.search_root if WINDOWS else root)
        finally:
            self.search_root = previous

    def _search_path(self, root):
        if WINDOWS and self.options.local_only:
            reason = windows_local_reason(root, allow_missing=True)
            if reason:
                self.report_warning(report_reason_label(reason), reason=reason, path=root)
                return
        if not os.path.isdir(root):
            # Auch Pipes und Geräte haben einen Namen. Nur ihr Inhalt ist
            # gesperrt; visit_file prüft das vor jedem Öffnen gesondert.
            self.visit_file(root)
            return
        local_walk = WINDOWS and self.options.local_only
        folders = self.windows_local_walk(root) if local_walk else os.walk(
            root, onerror=lambda err: self.report_warning(str(err), path=err.filename, error=err), followlinks=False)
        for folder in folders:
            if local_walk:
                dirpath, dirnames, filenames, directory_facts = folder
            else:
                dirpath, dirnames, filenames = folder
                directory_facts = {}
            self.check_quick_pause()
            self.report_progress(dirpath)
            if not self.options.include_hidden:
                # Unsichtbare Ordner gar nicht erst betreten (spart auch das
                # Durchsuchen von .git & Co.) und unsichtbare Dateien
                # überspringen. dirnames IN PLACE ändern, damit os.walk folgt.
                if self.report is not None:
                    for name in dirnames + filenames:
                        if self.is_hidden(name):
                            self.omission("hidden", os.path.join(dirpath, name))
                dirnames[:] = [d for d in dirnames if not self.is_hidden(d)]
                filenames = [f for f in filenames if not self.is_hidden(f)]
            # Der explizite Startordner ist die Wurzel und wird nicht gegen
            # seinen eigenen Namen geprüft. Seine Kinder müssen dagegen
            # schon vor Trefferausgabe und Abstieg ausgeschlossen werden.
            if self.exclusions:
                dirnames[:] = [d for d in dirnames
                               if not self.path_is_excluded(
                                   os.path.join(dirpath, d), root)]
            if self.directories_can_match:
                # Bei Namens-/Datumssuche zählen auch Ordner als Treffer. Das
                # passiert VOR dem Abschneiden unten: Ein Ordner GENAU auf der
                # Grenztiefe ist selbst noch ein erlaubter Treffer, nur sein
                # Inhalt nicht mehr (`find -maxdepth 1` listet die direkten
                # Unterordner ebenfalls).
                for dirname in dirnames:
                    self.check_quick_pause()
                    if self.type_allowed(True):
                        folder = os.path.join(dirpath, dirname)
                        # Die zulässigen Ordnerkriterien öffnen keinen Strom.
                        probe = FileProbe(self, folder, dirname, None, None,
                                          folder, is_dir=True,
                                          relative_path=self.relative_file_path(folder, root))
                        self.evaluate(probe, folder, "dir")
            # Was in `dirpath` liegt, hat die Tiefe `depth_of + 1`. Nur wenn
            # dessen Unterordner noch erlaubt wären, weiter absteigen — sonst
            # käme eine Ebene zu viel mit (`--max-depth 1` = nur direkt im
            # Startpfad, wie `find -maxdepth 1`).
            if self.options.max_depth is not None \
                    and self.depth_of(root, dirpath) + 1 >= self.options.max_depth:
                for name in dirnames:
                    self.omission("folderDepth", os.path.join(dirpath, name))
                dirnames[:] = []
            if WINDOWS and not local_walk:
                # os.walk(followlinks=False) behandelt NTFS-Junctions anders als
                # symbolische Links. Beide bleiben als Ordner sichtbar.
                dirnames[:] = [name for name in dirnames
                               if self.windows_directory_can_descend(os.path.join(dirpath, name))]
            elif not WINDOWS and self.report is not None:
                for name in dirnames:
                    folder = os.path.join(dirpath, name)
                    if os.path.islink(folder):
                        self.omission("symlinkDirectory", folder)
            for filename in filenames:
                path = os.path.join(dirpath, filename)
                self.visit_file(path, root=root, directory_facts=directory_facts.get(filename))

    def windows_local_walk(self, root):
        # os.walk fragt bereits beim Aufteilen in Ordner und Dateien is_dir()
        # mit Linkauflösung ab. Hier nur den Verzeichniseintrag selbst lesen.
        pending = [root]
        while pending:
            folder = pending.pop()
            if not self.windows_directory_can_descend(folder):
                continue
            directories, files, facts = [], [], {}
            try:
                with os.scandir(folder) as entries:
                    for entry in entries:
                        self.check_quick_pause()
                        try:
                            data = windows_entry_data(entry.path)
                        except OSError as error:
                            self.report_warning(str(error), path=entry.path, error=error)
                            continue
                        if data.dwFileAttributes & 0x10:
                            directories.append(entry.name)
                        else:
                            files.append(entry.name)
                            known = windows_offline_facts(data)
                            if known is not None:
                                facts[entry.name] = known
            except OSError as error:
                self.report_warning(str(error), path=folder, error=error)
                continue
            yield folder, directories, files, facts
            # Der Aufrufer kürzt die Liste um versteckte und ausgeschlossene
            # Ordner oder leert sie beim Erreichen der Tiefengrenze.
            pending.extend(os.path.join(folder, name) for name in reversed(directories))

    def windows_directory_can_descend(self, path):
        if self.options.local_only:
            reason = windows_local_reason(path)
            if reason:
                self.omission(reason, path)
                return False
        try:
            status = os.lstat(path)
        except OSError as error:
            self.report_warning(str(error), path=path, error=error)
            return False
        # Name-Surrogate-Tags ersetzen Pfadkomponenten, z.B. Symlinks und Junctions.
        if stat.S_ISLNK(status.st_mode) or getattr(status, "st_reparse_tag", 0) & 0x20000000:
            self.omission("symlinkDirectory", path)
            return False
        return stat.S_ISDIR(status.st_mode)

    def path_is_excluded(self, path, root=None):
        """Einzel-Startdateien gelten nur mit ihrem Namen; sonst relativ zur
        jeweiligen Suchwurzel. Diese bleibt ein Argument, kein Zustand, der
        auf den nächsten Startpfad oder auf Archive übergreifen könnte."""
        if not self.exclusions:
            return False
        relative = relative_filesystem_path(path, root)
        matched = self.exclusions.matches(relative)
        if matched:
            self.omission("excludedPattern", path)
        return matched

    def relative_file_path(self, path, root=None):
        if not self.needs_relative_path:
            return None
        return relative_filesystem_path(path, root)

    def relative_member_path(self, member_path):
        if not self.needs_relative_path:
            return None
        return Exclusions.normalize_pattern(member_path)[0]

    @staticmethod
    def depth_of(root, dirpath):
        """Wie viele Ordnerebenen liegt `dirpath` unter `root`?

        Der Startpfad selbst ist 0, ein Unterordner 1. Damit bedeutet
        `--max-depth 1` genau „nur was direkt im Startpfad liegt"."""
        relative = os.path.relpath(dirpath, root)
        if relative == os.curdir:
            return 0
        return relative.count(os.sep) + 1

    @staticmethod
    def file_facts(path, onerror=None):
        """(Größe, Änderungszeit, Erstellungszeit) einer Datei oder eines
        Ordners aus EINER stat-Abfrage; jeder Wert ist None, wenn er sich
        nicht ermitteln lässt (toter Symlink: alle drei).

        Die Erstellungszeit (`st_birthtime`) kennt macOS; ein Dateisystem
        oder System ohne sie liefert None statt eines Fehlers."""
        try:
            status = os.stat(path)
        except OSError as err:
            if onerror is not None:
                onerror(err)
            return None, None, None
        birth = getattr(status, "st_birthtime", None)
        if birth is None and sys.platform.startswith("linux"):
            birth = linux_birthtime(path, status)
        return status.st_size, status.st_mtime, birth

    def visit_file(self, path, root=None, directory_facts=None, offline_facts=None):
        self.check_quick_pause()
        if not self.options.content_preview or offline_facts is not None:
            return self._visit_file(path, root, directory_facts, offline_facts)
        previous = self.preview_source_generation
        self.preview_source_generation = source_generation(path)
        try:
            return self._visit_file(path, root, directory_facts, offline_facts)
        finally:
            self.preview_source_generation = previous

    def _visit_file(self, path, root, directory_facts, offline_facts):
        """Behandelt EINE Datei im Dateisystem: alle Kriterien gegen die
        Datei selbst, und — falls es ein Archiv ist — der Blick hinein."""
        # Vor jedem Öffnen, auch vor dem Rückfall auf rohe Archivbytes.
        if self.path_is_excluded(path, root):
            return
        name = os.path.basename(path)
        archive_kind = None if self.options.document_mode and os.path.splitext(name.lower())[1] in PACKAGE_DOCUMENT_READERS else classify_archive(name)
        if self.report is not None and archive_kind is None and name.lower().endswith(
                BSDTAR_NATIVE_EXTENSIONS + BSDTAR_ZSTD_TAR_EXTENSIONS + (ZSTD_SINGLE_EXTENSION,)):
            self.omission("archiveDepth" if self.options.archive_depth < 1 else
                          "archiveMetadata" if self.text_mode == "metadata" else
                          "toolUnavailable", path)
        # Bei einer Metadatensuche lohnt der Blick ins Archiv nicht: Ein
        # Eintrag hat keine Datei, die exiftool lesen könnte.
        # `os.path.isfile` erst als letzte Bedingung: Der Aufruf kostet
        # ein stat und läuft deshalb nur für Dateien, deren Endung
        # überhaupt ein Archiv verspricht. Er ist nötig, weil zipfile und
        # tarfile den Pfad selbst öffnen — an `open_regular_file()` vorbei.
        # Eine benannte Pipe namens `x.zip` ließ sonst den ganzen Lauf
        # hängen, sogar die reine Namenssuche.
        candidate = (archive_kind is not None and self.options.archive_depth >= 1
                     and self.text_mode != "metadata")
        # Unter Windows folgt schon isfile() einer Umleitung ins Netzwerk.
        blocked = None
        if WINDOWS and candidate and self.options.local_only:
            blocked = ("localContentNotLocal" if offline_facts is not None
                       else local_content_reason(path))
        descend = candidate and not blocked and os.path.isfile(path)
        if archive_kind is not None and not descend and not blocked:
            self.omission("archiveDepth" if self.options.archive_depth < 1 else
                          "archiveMetadata" if self.text_mode == "metadata" else
                          "notRegularFile", path)
        # Wird NICHT in das Archiv geschaut — weil --no-archives bzw.
        # --archive-depth 0 das verbietet oder weil die Endung gar kein
        # Archiv ist —, dann ist die Datei eine ganz normale Datei und
        # ihr roher Inhalt wird durchsucht. Genau das passiert auch mit
        # einer .7z ohne bsdtar; beide Fälle dürfen sich nicht
        # unterscheiden, sonst hinge es vom Zufall der installierten
        # Werkzeuge ab, ob eine Datei überhaupt angefasst wird. Bei der
        # Namenssuche zählt das Archiv selbst immer auch als Datei.
        def as_plain_file(content_available=True):
            probe = FileProbe(self, path, name,
                              open_stream=lambda: open_regular_file(path),
                              chunker=self.file_chunks,
                              filesystem_path=path,
                              relative_path=self.relative_file_path(path, root),
                              offline_facts=offline_facts)
            if offline_facts is None:
                probe.directory_facts = directory_facts
            probe.content_available = content_available
            self.evaluate(probe, path, "file")

        if (descend or blocked) and self.options.local_only:
            reason = blocked or local_content_reason(path)
            if reason is not None:
                self.report_warning(_tr("%s: %s; Archivinhalt ausgelassen",
                                        "%s: %s; archive content skipped")
                                    % (path, report_reason_label(reason)),
                                    reason=reason, path=path)
                descend = False

        if descend and self.criteria_content_matchers:
            before = self.emitted
            if self.type_allowed(False) and self.text_mode != "content":
                as_plain_file(content_available=False)
            container_matched = self.emitted > before
            opened = self.search_archive(path, None, archive_kind, path, self.options.archive_depth)
            if not opened and not container_matched and self.type_allowed(False):
                as_plain_file()
            return

        if self.type_allowed(False) \
                and (self.text_mode != "content" or not descend):
            as_plain_file()
        elif descend and self.type_allowed(False):
            # Nur hier ist die Datei bisher ÜBERSPRUNGEN worden, weil ihr
            # Inhalt aus dem Archiv kommen sollte. Ist sie keines, muss
            # sie nachträglich als normale Datei geprüft werden.
            if not self.search_archive(path, None, archive_kind, path,
                                       self.options.archive_depth):
                as_plain_file()
            return
        if descend:
            self.search_archive(path, None, archive_kind, path,
                                self.options.archive_depth)

    # ---------- Archive ----------

    def search_archive(self, fs_path, fileobj, kind, display, depth,
                       archive_path=None, archive_members=()):
        """Durchsucht ein Archiv. Entweder liegt es als Datei auf der
        Platte (fs_path) oder als Bytes im Speicher (fileobj — das ist
        der Fall bei Archiven INNERHALB von Archiven).

        display ist der Anzeige-Pfad, z. B. "ordner/paket.zip" oder
        verschachtelt "aussen.zip!/innen.zip". depth zählt runter:
        bei 0 steigen wir nicht weiter in Unter-Archive ein.

        Liefert False, wenn die Datei trotz passender Endung gar kein
        Archiv dieses Formats ist — dann muss der Aufrufer sie wie eine
        ganz normale Datei behandeln. Sonst True."""
        self.report_progress(display)
        if archive_path is None:
            archive_path = fs_path
        name = archive_leaf_name(fs_path, archive_members)
        key = archive_signature_key(kind, name)
        # Einzelkompression VORAB prüfen, nicht erst am Fehler: walk_single
        # baut den einen Eintrag allein aus dem Dateinamen und öffnet die
        # Datei bei einer reinen Namenssuche gar nicht. Eine Textdatei
        # namens `notiz.gz` lieferte deshalb den Phantom-Treffer
        # `notiz.gz!/notiz`, den `--extract` nie auflösen kann. Bei diesen
        # Formaten steht die Hülle immer am Anfang, die Prüfung ist also
        # eindeutig — anders als bei einem ISO, das sich nicht immer
        # ankündigt und dessen Rückfall deshalb erst nach dem Fehlversuch
        # entschieden wird.
        if kind in SINGLE_COMPRESSION_KINDS \
                and not announces_archive_format(
                    key, archive_head(key, fs_path, fileobj)):
            return False
        emitted_before = self.emitted
        try:
            if kind == "zip":
                with archive_source(fs_path, fileobj) as source, open_zip_archive(source) as archive:
                    self.walk_zip(archive, display, depth, archive_path,
                                  archive_members)
            elif kind == "tar":
                # tarfile erkennt die Kompression selbst ("r:*").
                with archive_source(fs_path, fileobj) as source:
                    try:
                        archive = tarfile.open(fileobj=source, mode="r:*")
                    except tarfile.ReadError:
                        archive = None
                    if archive is not None:
                        with archive:
                            self.walk_tar(archive, display, depth, archive_path, archive_members)
                    else:
                        # Kein Tar in der Hülle? Eine einzelne komprimierte Datei
                        # nur anhand der Hüllensignatur als solche behandeln.
                        envelope = tar_envelope_kind(name, archive_head("tar", fs_path, source))
                        if envelope is None:
                            raise tarfile.ReadError(_tr("Tar nicht lesbar", "tar archive unreadable"))
                        self.walk_single(envelope, fs_path, fileobj, display,
                                         depth, archive_path, archive_members)
            elif kind == "bsdtar":
                self.walk_bsdtar(fs_path, fileobj, display, depth,
                                 archive_path, archive_members)
            else:  # Einzelkompression: kind ist die Endung, z. B. ".gz"
                self.walk_single(kind, fs_path, fileobj, display, depth,
                                 archive_path, archive_members)
        except EXPECTED_ARCHIVE_ERRORS as err:
            self.check_quick_pause()
            # Die Endung versprach ein Archiv. Ob der Inhalt dasselbe
            # verspricht, entscheidet erst die Signatur — hinter demselben
            # Fehler stecken zwei sehr verschiedene Fälle:
            #
            #  - Keine Signatur: Die Endung war schlicht mehrdeutig
            #    (`.key` ist meist ein TLS-Schlüssel). Die Datei ist eine
            #    ganz normale Datei, und der Aufrufer behandelt sie wie bei
            #    `--no-archives`. Keine Warnung — das ist der Normalfall,
            #    und genau das verlangt der Vertrag: Alle Gründe, NICHT ins
            #    Archiv zu schauen, müssen dasselbe Ergebnis liefern.
            #  - Signatur vorhanden: Die Datei IST ein Archiv dieses
            #    Formats und trotzdem nicht zu öffnen, also beschädigt.
            #    Sie stattdessen als Rohbytes zu durchsuchen liefert
            #    Unsinn — ein ungepackter Eintrag eines abgeschnittenen
            #    Zips kam als ganz gewöhnlicher Dateitreffer heraus, und
            #    dass das Archiv kaputt ist, erfuhr niemand.
            #
            # Das gilt für JEDES Format, nicht nur für Zip und Tar. Bis
            # 0.34.10 kannte nur deren Öffnungsfehler diesen Rückfall;
            # eine Textdatei namens `notes.7z` oder `image.iso` fiel
            # deshalb mit Warnung aus der Suche, während dieselbe Datei
            # ohne installiertes bsdtar ganz normal durchsucht wurde. Genau
            # das darf nicht sein: Der Zufall der installierten Werkzeuge
            # darf nicht entscheiden, ob eine Datei angefasst wird.
            #
            # Hat der Lauf aus diesem Archiv schon Treffer gemeldet, ist
            # der Rückfall ausgeschlossen — sonst käme dieselbe Datei ein
            # zweites Mal, jetzt als Dateitreffer.
            if self.emitted == emitted_before \
                    and not announces_archive_format(
                        key, archive_head(key, fs_path, fileobj)):
                return False
            if isinstance(err, FORMAT_MISMATCH_ERRORS):
                self.report_warning(_tr("%s: beschädigtes Archiv: %s",
                                        "%s: damaged archive: %s") % (display, err),
                                    reason="damagedArchive", path=display)
            else:
                self.report_warning("%s: %s" % (display, err), path=display, error=err)
        return True

    @staticmethod
    def member_is_hidden(member_path):
        """Prüft jede Pfadkomponente, nicht nur den sichtbaren Blattnamen."""
        components = re.split(r"[/\\]+", member_path)
        # "." und ".." benennen ein Verzeichnis, sie sind kein versteckter
        # NAME. Ohne diese Ausnahme galt jeder Eintrag eines mit
        # `tar -cf x.tar -C ordner .` gebauten Archivs als versteckt —
        # also der übliche Weg, einen Ordnerinhalt zu tarren —, und das
        # ganze Archiv fiel ohne Meldung aus jeder Suche.
        return any(component.startswith(".") for component in components
                   if component and component not in (".", ".."))

    def visit_member(self, member_path, is_dir, open_member, display, depth,
                     archive_path, archive_members, size=None,
                     compressed_size=None, modified=None, reuse_content_stream=False):
        """Gemeinsame Logik für EINEN Archiv-Eintrag (Zip wie Tar).

        member_path: Pfad innerhalb des Archivs.
        read_bytes:  Funktion, die den Inhalt liefert (lazy — wird nur
                     aufgerufen, wenn wir den Inhalt wirklich brauchen).
        size:        entpackte Größe des Eintrags in Bytes (bei Ordnern None).
        modified:    Änderungszeit des Eintrags als Unix-Zeit, None wenn das
                     Format sie nicht nennt (bsdtar, einzeln komprimiert).
        """
        self.check_quick_pause()
        # Der Wurzeleintrag eines mit `tar -cf x.tar -C ordner .` gebauten
        # Archivs heißt "./" — das ist das Archiv selbst, kein Eintrag
        # darin. Seit "." nicht mehr als versteckter Name gilt, käme er
        # sonst als Ordnertreffer mit dem Namen "." heraus, den
        # `--extract` nicht auflösen kann (nackter KeyError, Exit 2).
        if member_path.strip("/") in ("", ".", ".."):
            return

        # Anzeige ohne Ordnersuffix; die Identität behält den echten Namen.
        displayed_member = member_path.rstrip("/") if is_dir else member_path
        full_display = display + "!/" + displayed_member
        member_chain = tuple(archive_members) + (member_path,)
        name = posixpath.basename(member_path.rstrip("/"))

        # Unsichtbare Archiv-Einträge wie im Dateisystem überspringen.
        if not self.options.include_hidden and self.member_is_hidden(member_path):
            self.omission("hidden", full_display)
            return

        # Jede Archivebene hat ihre eigene Wurzel. Direkt member_path prüfen,
        # niemals display an `!/` zerlegen: Ein echter Name darf `!` enthalten.
        if self.exclusions.matches(member_path):
            self.omission("excludedPattern", full_display)
            return

        if is_dir:
            # Archivordner nennen teils ihre Änderungszeit, nie ihre Größe.
            if self.directories_can_match and self.type_allowed(True):
                probe = FileProbe(self, full_display, name, None, None,
                                  archive_path, in_archive=True,
                                  modified=modified, is_dir=True,
                                  relative_path=self.relative_member_path(member_path))
                self.evaluate(probe, full_display, "member",
                              filesystem_path=archive_path,
                              archive_members=member_chain)
            return

        nested_kind = None if self.options.document_mode and posixpath.splitext(name.lower())[1] in PACKAGE_DOCUMENT_READERS else classify_archive(name)
        if self.report is not None and nested_kind is None and name.lower().endswith(
                BSDTAR_NATIVE_EXTENSIONS + BSDTAR_ZSTD_TAR_EXTENSIONS + (ZSTD_SINGLE_EXTENSION,)):
            self.omission("archiveDepth" if depth - 1 < 1 else "toolUnavailable", full_display)
        nested = nested_kind is not None and depth - 1 >= 1
        if nested_kind is not None and not nested:
            self.omission("archiveDepth", full_display)
        # Ein und derselbe Eintrag wird im ungünstigen Fall zweimal gelesen:
        # einmal für den Blick ins Unterarchiv und einmal als ganz normaler
        # Eintrag. Es sind beide Male dieselben Bytes, und sie dürfen das
        # Gesamtbudget des Laufs nur EINMAL belasten. `counted` merkt
        # deshalb, wie weit dieser Eintrag schon gezählt wurde; alles
        # darüber hinaus zählt wie immer voll. Ohne diese Marke verschwand
        # ein 20-Byte-Eintrag `fake.zip` bei --max-archive-total-bytes 20
        # aus der Trefferliste, sobald --archive-depth 2 den Blick ins
        # vermeintliche Unterarchiv überhaupt erlaubte — bei Tiefe 1 wurde
        # er gefunden. Genauso bei einer Maßsuche, die den Bildkopf schon
        # vor dem Rekursionsversuch gelesen hat.
        counted = [0]

        def chunker(handle, free_bytes=0, check_pause=None):
            read = 0
            for chunk in self.archive_budget.iter_chunks(
                    handle, full_display, size, compressed_size,
                    free_bytes=max(counted[0], free_bytes)):
                if check_pause is not None:
                    check_pause()
                read += len(chunk)
                counted[0] = max(counted[0], read)
                yield chunk

        def as_plain_member(open_stream=None, content_available=True):
            """Der Eintrag als ganz normaler Eintrag: sein roher Inhalt wird
            durchsucht.

            Wird in diesen Eintrag NICHT hineingeschaut — weil die
            --archive-depth aufgebraucht ist oder weil er gar kein Archiv
            ist —, dann gilt dieselbe Regel wie eine Ebene höher in
            visit_file(). Ohne das entschiede auch hier der Grund über das
            Ergebnis: ein .7z ohne bsdtar wurde durchsucht, ein .zip an der
            Tiefengrenze dagegen nicht.

            open_stream reicht einen schon entpackten Puffer durch, damit
            ein gescheiterter Blick ins Unterarchiv den Eintrag nicht ein
            zweites Mal entpacken muss."""
            probe = FileProbe(self, full_display, name,
                              open_stream=open_stream or open_member,
                              chunker=chunker,
                              filesystem_path=archive_path, size=size,
                              in_archive=True, modified=modified,
                              relative_path=self.relative_member_path(member_path),
                              reuse_content_stream=reuse_content_stream and open_stream is None)
            probe.content_available = content_available
            self.evaluate(probe, full_display, "member",
                          filesystem_path=archive_path,
                          archive_members=member_chain)

        before = self.emitted
        if self.type_allowed(False) \
                and (self.text_mode != "content" or not nested):
            as_plain_member(content_available=not (nested and self.criteria_content_matchers))
        container_matched = self.emitted > before

        if nested:
            # Archiv im Archiv: Inhalt in den Speicher holen und rekursiv
            # weitersuchen (depth sinkt um 1).
            try:
                with open_member() as handle:
                    check_pause = self.check_quick_pause if self.quick_deadline is not None else None
                    data = b"".join(chunker(handle, check_pause=check_pause))
                self.check_quick_pause()
            except EXPECTED_ARCHIVE_ERRORS as err:
                self.check_quick_pause()
                self.report_warning("%s: %s" % (full_display, err), path=full_display, error=err)
                return
            opened = self.search_archive(None, io.BytesIO(data), nested_kind,
                                         full_display, depth - 1,
                                         archive_path=archive_path,
                                         archive_members=member_chain)
            # Dieselbe Regel wie eine Ebene höher in visit_file(): Verspricht
            # die Endung ein Archiv und ist der Eintrag keines, dann ist er
            # ein ganz normaler Eintrag. Ohne das fiel ein `server.key` in
            # einem Zip ab `--archive-depth 2` ohne jede Meldung aus der
            # Inhaltssuche — bei `--archive-depth 1` wurde er gefunden.
            # Der Puffer von oben wird dabei weitergereicht: Der Eintrag ist
            # schon entpackt, ein zweites Entpacken brächte nichts.
            if not opened and self.type_allowed(False) \
                    and (self.text_mode == "content" or
                         (self.criteria_content_matchers and not container_matched)):
                as_plain_member(lambda: io.BytesIO(data))

    def walk_zip(self, archive, display, depth, archive_path,
                 archive_members):
        """Geht alle Einträge eines Zip-Archivs durch."""
        for info in archive.infolist():
            # getinfo() wählt beim Auspacken den letzten gleichnamigen
            # Eintrag. Nur dieser darf auch Suchtreffer liefern.
            if archive.getinfo(info.filename) is not info:
                continue
            self.visit_member(
                info.filename,
                info.is_dir(),
                lambda info=info: archive.open(info, "r"),
                display,
                depth,
                archive_path,
                archive_members,
                size=info.file_size,
                compressed_size=info.compress_size,
                modified=zip_member_mtime(info),
                reuse_content_stream=info.file_size >= CHUNK_SIZE,
            )

    def walk_tar(self, archive, display, depth, archive_path,
                 archive_members):
        """Geht alle Einträge eines Tar-Archivs durch.

        Anders als bei Zip wird hier KEIN compressed_size übergeben, und damit
        greift die Kompressionsverhältnis-Prüfung aus ArchiveBudget nicht: Ein
        Tar komprimiert als Ganzes, nicht pro Eintrag — eine Einzelgröße gibt
        es schlicht nicht. Gegen eine Entpack-Bombe schützen bei Tar deshalb
        allein die Byte-Budgets (Einzel- und Gesamtgrenze), die beim Lesen
        greifen. Das ist kein Versehen, sondern die Grenze des Formats."""
        # Direkt iterieren statt getmembers(): So können wir abbrechen,
        # bevor tarfile den vollständigen, unbegrenzten Katalog aufgebaut
        # hat. Erst NACH dem vollständigen, begrenzten Katalog Einträge
        # besuchen: Ein abgeschnittenes Tar darf keinen Treffer aus seinem
        # lesbaren Anfang ausgeben und danach nur eine Warnung melden.
        # Wie bei der Extraktion gewinnt der letzte gleichnamige Eintrag.
        # Der vollständige Katalog bleibt in archive erhalten: Hardlinks
        # dürfen weiterhin auf frühere Einträge zeigen.
        check_pause = self.check_quick_pause if self.quick_deadline is not None else None
        members = bounded_tar_members(archive, check_pause)
        self.check_quick_pause()
        members_by_name = {member.name: member for member in members}
        # Die Gewinner in physischer Reihenfolge lesen: Rückwärtssprünge
        # würden bei gzip den komprimierten Strom jedes Mal neu entpacken.
        for member in members:
            if members_by_name[member.name] is not member:
                continue
            def open_member(member=member):
                extracted = archive.extractfile(member)
                if extracted is None:
                    raise tarfile.TarError(_tr("Eintrag nicht lesbar", "entry not readable"))
                return extracted
            self.visit_member(member.name, member.isdir(), open_member,
                              display, depth, archive_path, archive_members,
                              size=member.size, modified=member.mtime)

    def walk_single(self, extension, fs_path, fileobj, display, depth,
                    archive_path, archive_members):
        """Behandelt eine einzeln komprimierte Datei (.gz/.bz2/.xz) wie ein
        Archiv mit genau EINEM Eintrag: dem entpackten Inhalt.

        Der Eintragsname ist der Dateiname ohne die Kompressionsendung
        („notiz.txt.gz" enthält „notiz.txt"). Dadurch greifen Namenssuche,
        Inhaltssuche, !/-Notation und Extraktion genauso wie bei Zip und
        Tar — und ein „inner.zip.gz" wird über die normale Verschachtelung
        weiter durchsucht (kostet wie jedes Archiv im Archiv eine Stufe
        --archive-depth).

        Die entpackte Größe ist bei diesen Formaten vorab nicht verlässlich
        bekannt (size=None); die Byte-Budgets greifen deshalb erst beim
        Lesen, eine Kompressionsverhältnis-Prüfung ist nicht möglich."""
        name = archive_leaf_name(fs_path, archive_members)
        member_name = single_member_name(name, extension)
        # Beim zweiten Durchlauf braucht der Entpacker einen frischen Strom.
        data = None if fileobj is None else fileobj.getvalue()

        def open_member():
            return open_single_archive(extension, fs_path, None if data is None else io.BytesIO(data))
        self.visit_member(member_name, False, open_member, display, depth,
                          archive_path, archive_members, size=None)

    def walk_bsdtar(self, fs_path, fileobj, display, depth, archive_path,
                    archive_members):
        """Durchsucht ein Format, das nur das externe bsdtar lesen kann
        (7z, ISO, tar.zst): Auflistung über `bsdtar -tf`, Inhalt je
        Eintrag als Datenstrom über `bsdtar -xOf`.

        Liegt das Archiv nur im Speicher (Archiv im Archiv), wird es in
        eine Temp-Datei geschrieben — 7z und ISO brauchen wahlfreien
        Zugriff und lassen sich nicht verlässlich von stdin lesen.

        Ordner-Erkennung: Der Typ kommt aus einer zweiten, ausführlichen
        Auflistung (`bsdtar -tvf`, siehe bsdtar_listing_entries) — 7z
        listet Ordner mit Schrägstrich am Ende, ISO ohne, und ein LEERER
        Ordner in einem ISO war deshalb bis 0.31.3 eine Datei. Nur wenn
        sich die beiden Auflistungen nicht zeilenweise decken, gilt die
        alte Heuristik: Schrägstrich am Ende oder Einträge darunter.
        Kosten: je bsdtar-Archiv zwei Prozesse (`-tf` und `-tvf`), und
        beide Auflistungen werden bis MAX_ARCHIVE_LISTING_BYTES gepuffert.
        Größen liefert die Auflistung nicht (size=None), die Byte-Budgets
        greifen beim Lesen."""
        bsdtar, _, env = external_archive_tools()
        reuse_content_stream = display.lower().endswith(".7z")
        temp_path = None
        path = fs_path
        try:
            if fileobj is not None or _windows_local_only.get():
                handle = tempfile.NamedTemporaryFile(delete=False)
                temp_path = handle.name
                with handle:
                    if fileobj is None:
                        copy_local_helper_source(fs_path, handle)
                    else:
                        handle.write(fileobj.getvalue())
                path = temp_path
            raw, errors, status = bsdtar_list(bsdtar, path, env)
            if status != 0:
                # Kein Tar in der Zstandard-Hülle eines `.tar.zst`? Dann ist
                # es eine einzeln komprimierte Datei — siehe
                # tar_envelope_kind(). Nur bei gescheiterter Auflistung,
                # nicht bei einer zu langen: Die beweist ein echtes Archiv.
                name = archive_leaf_name(fs_path, archive_members)
                if name.lower().endswith(ZSTD_SINGLE_EXTENSION):
                    envelope = tar_envelope_kind(name, archive_head(
                        ZSTD_SINGLE_EXTENSION, fs_path, fileobj))
                    if envelope is not None:
                        self.walk_single(envelope, fs_path, fileobj, display,
                                         depth, archive_path, archive_members)
                        return
                raise ArchiveReadError(
                    errors.decode("utf-8", "replace").strip()
                    or _tr("bsdtar konnte das Archiv nicht lesen",
                           "bsdtar could not read the archive"))
            # Zweite Auflistung nur für den Typ; ihr Status zählt nicht,
            # denn die Namen kommen aus der ersten. Fehlt sie oder passt
            # sie nicht zeilenweise, bleibt is_dir None (Heuristik unten).
            # Reißt allein die längere -tvf-Liste die Grenze, fällt nicht
            # das Archiv aus, sondern nur die Typbestimmung.
            listing_reason = "readError"
            try:
                verbose, _, verbose_status = bsdtar_list(bsdtar, path, env,
                                                         verbose=True)
            except ArchiveReadError as err:
                listing_reason = report_error_reason(err)
                verbose, verbose_status = None, 1
            entries = bsdtar_listing_entries(
                raw, verbose if verbose_status == 0 else None)
            dir_names = set()
            if any(is_dir is None for _, is_dir in entries):
                self.report_warning(_tr("%s: Eintragstypen nicht bestimmbar, Ordner "
                                        "werden geschätzt",
                                        "%s: entry types could not be determined, "
                                        "directories will be inferred") % display,
                                    reason=listing_reason, path=display)
                # Nur der Rückfall braucht Elternnamen. Bei bekannten
                # Typen entfällt der sonst unbenutzte vollständige Satz.
                for name, _ in entries:
                    clean = name.rstrip("/")
                    if name.endswith("/"):
                        dir_names.add(clean)
                    parts = clean.split("/")
                    for count in range(1, len(parts)):
                        dir_names.add("/".join(parts[:count]))
            seen = set()
            for name, is_dir in entries:
                clean = name.rstrip("/")
                if clean in seen:
                    continue
                seen.add(clean)
                if is_dir is None:
                    is_dir = clean in dir_names

                def open_member(member=clean):
                    proc = subprocess.Popen(
                        # `-q` beendet die Extraktion nach dem ersten
                        # passenden Eintrag. Ohne das wurden doppelte Namen
                        # aneinandergehängt und als eine Datei durchsucht.
                        [bsdtar, "-xqOf", path, "--",
                         bsdtar_escape(member)],
                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                        env=env, **HELPER_PROCESS_OPTIONS)
                    return ToolStream(proc, display + "!/" + member)
                self.visit_member(clean, is_dir, open_member,
                                  display, depth, archive_path,
                                  archive_members, size=None,
                                  reuse_content_stream=reuse_content_stream)
        finally:
            if temp_path is not None:
                try:
                    os.unlink(temp_path)
                except OSError:
                    pass


def pick_member(remaining, names):
    """Welcher Eintrag dieser Archivebene gemeint ist, und wie viele Teile
    der !/-Kette er verbraucht.

    `remaining` sind die restlichen Teile der Kette, `names` die Eintrags-
    namen des Archivs (None = nicht auflösen, der erste Teil ist der Name).
    Enthält ein Eintragsname selbst "!/", zerlegt ihn die Notation in
    mehrere Teile; gewählt wird deshalb der LÄNGSTE Anfang der Kette, der
    als Eintrag existiert. Ohne Treffer bleibt es beim ersten Teil — die
    folgende Fehlermeldung nennt dann den fehlenden Eintrag."""
    if names is None or len(remaining) == 1:
        return remaining[0], 1
    known = set(names)
    for count in range(len(remaining), 0, -1):
        candidate = "!/".join(remaining[:count])
        if candidate in known:
            return candidate, count
    return remaining[0], 1


def snapshot_position(record, local_only=False):
    """Belegt eine aktuelle Fundzeile am begrenzten Blattinhalt. Das ist
    keine Zusage über den früheren Inhalt des Suchlaufs. Matcher und
    Zeilenzählung kommen unverändert aus dem Suchkern."""
    required = {"path", "mode", "pattern", "terms", "regex", "caseSensitive",
                "exact", "literalWildcards"}
    if not isinstance(record, dict) or not required <= set(record) \
            or set(record) - required - {"encoding"} \
            or record.get("encoding", "utf-8") not in ("auto",) + tuple(TEXT_ENCODINGS) \
            or not isinstance(record["path"], str) \
            or not absolute_filesystem_path(record["path"]) \
            or record["mode"] not in ("name", "content", "metadata") \
            or not isinstance(record["pattern"], str) \
            or not isinstance(record["terms"], list) \
            or not all(isinstance(term, str) and term for term in record["terms"]) \
            or not all(type(record[key]) is bool for key in
                       ("regex", "caseSensitive", "exact", "literalWildcards")):
        raise ValueError(_tr("ungültiger Positionsauftrag", "invalid position request"))
    if local_only:
        reason = local_content_reason(record["path"])
        if reason is not None:
            raise LocalContentError(reason)
    with open_regular_file(record["path"]) as stream:
        before = source_generation(descriptor=stream.fileno())
        data = stream.read(262_145)
        after = source_generation(descriptor=stream.fileno())
    if len(data) > 262_144:
        raise ValueError(_tr("Blattinhalt überschreitet 262144 Bytes",
                             "leaf content exceeds 262144 bytes"))
    if before is None or before != after:
        raise ValueError(_tr("Blattinhalt wurde während der Prüfung verändert",
                             "leaf content changed during check"))
    result = {"sha256": hashlib.sha256(data).hexdigest(), "location": 0,
              "length": 0, "positionBinding": "unboundHit"}
    requested = record.get("encoding", "utf-8")
    info = {}
    try:
        text = "".join(decoded_text_chunks([data], requested, errors="strict", info=info))
    except UnicodeDecodeError:
        return result
    result["contentEncoding"] = info["decoder"]
    # Der Standardleser behält seine historische UTF-8-BOM im Suchtext.
    # Der Empfänger entfernt genau die Datei-BOM, kein weiteres U+FEFF.
    target_text = text[1:] if requested == "utf-8" and data.startswith(codecs.BOM_UTF8) else text
    result.update(textSHA256=hashlib.sha256(target_text.encode("utf-8")).hexdigest(),
                  textUTF16Length=len(target_text.encode("utf-16-le")) // 2,
                  consumedBOMBytes=len(data) - len(text.encode(TEXT_ENCODINGS[info["decoder"]])))
    terms = list(dict.fromkeys(([record["pattern"]] if record["pattern"] else []) + record["terms"]))
    if record["mode"] != "content" or not terms:
        return result
    if "\0" in text:
        return result
    matchers = [build_matcher(term, record["regex"], record["caseSensitive"],
                             exact=record["exact"],
                             literal_wildcards=record["literalWildcards"],
                             text_wildcards=True) for term in terms]
    search = Search(matchers[0], True, 0, False, extra_matchers=matchers[1:],
                    text_encoding=requested)
    lines = search.match_content_all(iter([data]), matchers)
    if lines is None:
        raise ValueError(_tr("Treffer passt nicht mehr zum aktuellen Blattinhalt",
                             "hit no longer matches current leaf content"))
    # Python zählt auch VT/FF/Unicode-Trenner. Fastra entfernt eine UTF-8-BOM,
    # behält aber die Zeilentrenner; deshalb direkt UTF-16-Offsets übertragen.
    pieces = text.splitlines(keepends=True)
    number = lines[0]
    prefix = "".join(pieces[:number - 1])
    line = pieces[number - 1].splitlines()[0] if pieces[number - 1].splitlines() else ""
    if requested == "utf-8" and data.startswith(codecs.BOM_UTF8):
        if prefix:
            prefix = prefix[1:]
        elif line.startswith("\ufeff"):
            line = line[1:]
    result.update(location=len(prefix.encode("utf-16-le")) // 2,
                  length=len(line.encode("utf-16-le")) // 2,
                  positionBinding="exactUTF16", line=number,
                  decoder=info["decoder"] + "; Python splitlines")
    return result


@dataclass(frozen=True)
class ArchiveLevel:
    path: str
    name: str
    kind: Optional[str]
    data: Optional[bytes] = None

    def fileobj(self):
        return None if self.data is None else io.BytesIO(self.data)

    def envelope(self, signature: str) -> Optional[str]:
        if self.data is None:
            head = archive_head(signature, self.path, None)
        else:
            head = self.data[:signature_head_bytes(signature)]
        return tar_envelope_kind(self.name, head)


class ArchiveLeafReader:
    def __init__(self, budget: ArchiveBudget, display: str, ambiguous: bool):
        self.budget = budget
        self.display = display
        self.ambiguous = ambiguous

    def read_chain(self, path: str, members: list[str]):
        level = ArchiveLevel(path, archive_leaf_name(path, ()), classify_archive(path))
        index = 0
        while index < len(members):
            result = self.read_level(level, members[index:])
            if isinstance(result, str):
                # Falsch benannte Tar-Hülle. Dieselbe Archivstufe erneut lesen.
                level = ArchiveLevel(path, level.name, result, level.data)
                continue
            member, used, data = result
            index += used
            if index == len(members):
                return member, data
            level = ArchiveLevel(path, posixpath.basename(member.rstrip("/")), classify_archive(member), data)
        raise ValueError(_tr("Archivkette ist leer", "archive chain is empty"))

    def read_level(self, level: ArchiveLevel, remaining: list[str]):
        kind = level.kind
        if kind == "zip":
            return self.read_zip(level, remaining)
        if kind == "tar":
            return self.read_tar(level, remaining)
        if kind == "bsdtar":
            return self.read_bsdtar(level, remaining)
        if kind is None:
            raise ArchiveReadError(_tr("kein unterstütztes Archiv",
                                       "not a supported archive"))
        expected = single_member_name(level.name, kind)
        member, used = pick_member(remaining, [expected] if self.ambiguous else None)
        if member != expected:
            raise KeyError(member)
        with open_single_archive(kind, level.path, level.fileobj()) as handle:
            return member, used, self.budget.read_all(handle, self.display)

    def read_zip(self, level: ArchiveLevel, remaining: list[str]):
        with archive_source(level.path, level.fileobj()) as source, open_zip_archive(source) as archive:
            member, used = pick_member(remaining, archive.namelist() if self.ambiguous else None)
            try:
                info = archive.getinfo(member)
            except KeyError:
                if member + "/" in archive.namelist():
                    raise DirectoryMemberError(member) from None
                raise
            if info.is_dir():
                raise DirectoryMemberError(member)
            with archive.open(info, "r") as handle:
                data = self.budget.read_all(handle, self.display, info.file_size, info.compress_size)
        return member, used, data

    def read_tar(self, level: ArchiveLevel, remaining: list[str]):
        with archive_source(level.path, level.fileobj()) as source:
            try:
                archive = tarfile.open(fileobj=source, mode="r:*")
            except tarfile.ReadError:
                envelope = level.envelope("tar")
                if envelope is None:
                    raise
                return envelope
            with archive:
                members = bounded_tar_members(archive)
                names = None
                if self.ambiguous:
                    names = [name for item in members
                             for name in ((item.name, item.name.rstrip("/") + "/")
                                          if item.isdir() else (item.name,))]
                member, used = pick_member(remaining, names)
                # Der TAR-Katalog speichert Verzeichnisnamen ohne abschließendes /.
                wanted = (member, member.rstrip("/"))
                info = next((item for item in reversed(members) if item.name in wanted), None)
                if info is None:
                    raise KeyError(member)
                if info.isdir():
                    raise DirectoryMemberError(member)
                handle = archive.extractfile(info)
                if handle is None:
                    raise KeyError(member)
                with handle:
                    data = self.budget.read_all(handle, self.display, info.size)
        return member, used, data

    def read_bsdtar(self, level: ArchiveLevel, remaining: list[str]):
        tool, _, env = external_archive_tools()
        temp_path = None
        path = level.path
        try:
            if level.data is not None or _windows_local_only.get():
                # bsdtar muss auch bei inneren Archiven wahlfrei lesen können.
                with tempfile.NamedTemporaryFile(delete=False) as temp:
                    temp_path = path = temp.name
                    if level.data is None:
                        copy_local_helper_source(level.path, temp)
                    else:
                        temp.write(level.data)
            return self.read_bsdtar_member(tool, path, env, level, remaining)
        finally:
            if temp_path is not None:
                try:
                    os.unlink(temp_path)
                except OSError:
                    pass

    def read_bsdtar_member(self, tool, path, env, level: ArchiveLevel, remaining: list[str]):
        def zstd_envelope():
            if level.name.lower().endswith(ZSTD_SINGLE_EXTENSION):
                return level.envelope(ZSTD_SINGLE_EXTENSION)
            return None

        names = None
        if self.ambiguous:
            raw, errors, status = bsdtar_list(tool, path, env)
            if status != 0:
                envelope = zstd_envelope()
                if envelope is not None:
                    return envelope
                raise ArchiveReadError(errors.decode("utf-8", "replace").strip()
                                       or _tr("bsdtar konnte das Archiv nicht lesen",
                                              "bsdtar could not read the archive"))
            names = [name.rstrip("/") for name in bsdtar_listing_names(raw)]
        member, used = pick_member(remaining, names)
        try:
            # -n beschränkt die Auswahl auf den Eintrag selbst.
            process = subprocess.Popen([tool, "-xqOnf", path, "--", bsdtar_escape(member)],
                                       stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, **HELPER_PROCESS_OPTIONS)
            with ToolStream(process, self.display) as handle:
                data = self.budget.read_all(handle, self.display)
        except ArchiveReadError:
            # Erst eine gescheiterte Auflistung belegt den Wechsel zur Einzelkompression.
            envelope = None if self.ambiguous else zstd_envelope()
            if envelope is None or bsdtar_list(tool, path, env)[2] == 0:
                raise
            return envelope
        # Bei null Bytes unterscheidet der Katalog leere Dateien von Ordnern.
        if not data and bsdtar_member_is_directory(tool, path, env, member):
            raise DirectoryMemberError(member)
        return member, used, data


def materialization_name(member):
    # Der zufällige Zielordner trennt Archividentitäten, auch wenn ihre
    # sichtbaren Blattnamen auf dem Dateisystem zusammenfallen.
    name = json_safe_text(posixpath.basename(member.rstrip("/")))
    if WINDOWS:
        # Backslash ist im Archiv ein Zeichen. Auf NTFS darf er weder den
        # Zielpfad umleiten noch darf ein Doppelpunkt einen Datenstrom öffnen.
        name = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", name).rstrip(" .") or "_"
        if windows_device_name(name):
            name = "_" + name
        name = name.encode("utf-16-le")[:510].decode("utf-16-le", "ignore").rstrip(" .")
    return name


def extract_result(result_path=None, filesystem_path=None, archive_members=None,
                   archive_member_bytes=None,
                   max_archive_member_bytes=DEFAULT_MAX_ARCHIVE_MEMBER_BYTES,
                   max_archive_total_bytes=DEFAULT_MAX_ARCHIVE_TOTAL_BYTES,
                   max_archive_ratio=DEFAULT_MAX_ARCHIVE_RATIO,
                   materialization_root=None, local_only=False):
    """Packt einen Suchtreffer für die Weiterverwendung aus.

    Eingabe ist ein Treffer-Pfad, wie ihn die Suche ausgibt — entweder
    ein normaler Dateipfad oder die !/-Notation für Archiv-Einträge
    (auch verschachtelt: "aussen.zip!/innen.zip!/datei.txt").

    Normale Pfade werden nur geprüft und absolut ausgegeben; Archiv-
    Einträge werden in einen frischen Temp-Ordner extrahiert. In beiden
    Fällen landet der nutzbare Datei-Pfad auf stdout (genau eine Zeile).
    Das ist der Unterbau für Öffnen/„Öffnen mit"/Drag&Drop in der GUI."""
    # Kam der Pfad in !/-Notation, ist die Zerlegung mehrdeutig: Ein
    # Eintragsname darf selbst "!/" enthalten (Test-Fixture "odd!/name.txt").
    # Dann wird unten je Archivebene gegen die Eintragsliste aufgelöst.
    ambiguous = False
    if filesystem_path is None:
        # Ein existierender Pfad gewinnt immer gegen die historische !/-Notation.
        # Damit bleibt z. B. /tmp/folder!/plain.txt eine normale Datei.
        if result_path is not None and search_path_exists(result_path, local_only):
            filesystem_path = result_path
            archive_members = []
        else:
            parts = (result_path or "").split("!/")
            filesystem_path = parts[0]
            archive_members = parts[1:]
            ambiguous = len(archive_members) > 1
    fs_path = filesystem_path
    if local_only:
        reason = local_content_reason(fs_path)
        if reason is not None:
            print("%s%s: %s" % (_error_prefix(), fs_path, report_reason_label(reason)), file=sys.stderr)
            return 2
    members = list(archive_members or [])
    if archive_member_bytes is not None:
        if len(archive_member_bytes) != len(members):
            print(_error_prefix() + _tr(
                  "archiveMemberBytes passt nicht zu archiveMembers",
                  "archiveMemberBytes does not match archiveMembers"), file=sys.stderr)
            return 2
        try:
            members = [decode_archive_member(item)
                       for item in archive_member_bytes]
        except (UnicodeEncodeError, UnicodeDecodeError, ValueError) as err:
            print("%s%s" % (_error_prefix(),
                            _tr("ungültige archiveMemberBytes: %s",
                                "invalid archiveMemberBytes: %s") % err),
                  file=sys.stderr)
            return 2
    display_path = result_path or fs_path + "".join(
        "!/" + member for member in members)
    if not search_path_exists(fs_path, local_only):
        print("%s%s" % (_error_prefix(),
                        _tr("Pfad existiert nicht: %s",
                            "path does not exist: %s") % fs_path),
              file=sys.stderr)
        return 2
    if not members:
        # Kein Archiv-Eintrag, nur eine normale Datei: nichts auszupacken.
        write_result([os.path.abspath(fs_path)])
        return 0

    budget = ArchiveBudget(max_archive_member_bytes,
                           max_archive_total_bytes,
                           max_archive_ratio)
    try:
        member, data = ArchiveLeafReader(budget, display_path, ambiguous).read_chain(fs_path, members)
    except EXPECTED_ARCHIVE_ERRORS as err:
        print("%s%s: %s" % (_error_prefix(), display_path, err),
              file=sys.stderr)
        return 2

    if materialization_root is not None:
        materialization_root = os.path.abspath(materialization_root)
        if (WINDOWS and not windows_filesystem_path(materialization_root)) or not os.path.isdir(materialization_root):
            print("%s%s" % (_error_prefix(),
                            _tr("Materialisierungsordner existiert nicht: %s",
                                "materialization directory does not exist: %s")
                            % materialization_root), file=sys.stderr)
            return 2
    out_dir = None
    try:
        out_dir = tempfile.mkdtemp(prefix="hit-", dir=materialization_root)
        out_path = os.path.join(out_dir, materialization_name(member))
        with open(out_path, "xb") as handle:
            handle.write(data)
    except BaseException as err:
        if out_dir is not None:
            shutil.rmtree(out_dir, ignore_errors=True)
        if not isinstance(err, OSError):
            raise
        print("%s%s" % (_error_prefix(),
                        _tr("Materialisierung fehlgeschlagen: %s",
                            "materialization failed: %s") % err),
              file=sys.stderr)
        return 2
    write_result([out_path])
    return 0


DUPLICATE_MAX_ITEMS = 50000
DUPLICATE_MAX_JSON_BYTES = 32 * 1024 * 1024
DUPLICATE_MAX_READ_BYTES = 64 * 1024 ** 3
DUPLICATE_MAX_SECONDS = 300


def duplicate_request(document):
    if (not isinstance(document, dict) or not {"schemaVersion", "items"} <= set(document)
            or set(document) - {"schemaVersion", "items", "limits"}
            or not has_schema_version(document, (1, 2, 3))
            or not isinstance(document["items"], list) or len(document["items"]) > DUPLICATE_MAX_ITEMS):
        raise ValueError(_tr("Dublettenauftrag braucht Schema 1/2/3 und höchstens 50000 Dateitreffer",
                             "duplicate request requires schema 1/2/3 and at most 50000 file hits"))
    limits = document.get("limits", {})
    if not isinstance(limits, dict) or set(limits) - {"maxReadBytes", "maxSeconds"}:
        raise ValueError(_tr("Unbekannte Dublettengrenzen", "Unknown duplicate check limits"))
    byte_limit = limits.get("maxReadBytes", DUPLICATE_MAX_READ_BYTES)
    seconds = limits.get("maxSeconds", DUPLICATE_MAX_SECONDS)
    if type(byte_limit) is not int or not 1 <= byte_limit <= DUPLICATE_MAX_READ_BYTES:
        raise ValueError(_tr("Lesebudget muss 1 Byte bis 64 GiB betragen",
                             "Read budget must be between 1 byte and 64 GiB"))
    if type(seconds) not in (int, float) or not math.isfinite(seconds) or not 0 < seconds <= DUPLICATE_MAX_SECONDS:
        raise ValueError(_tr("Zeitgrenze muss positiv und höchstens 300 Sekunden sein",
                             "Time limit must be positive and at most 300 seconds"))
    def path_value(value):
        if not absolute_filesystem_path(value):
            raise ValueError(_tr("Dubletten brauchen absolute Dateipfade ohne NUL",
                                 "Duplicate check requires absolute file paths without NUL"))
        value = os.path.abspath(value)
        if len(os.fsencode(value)) > 16384:
            raise ValueError(_tr("Dateipfad ist zu lang", "File path is too long"))
        return value

    def generation(value):
        fields = {"device", "inode", "size", "modifiedNS", "changedNS"}
        if not isinstance(value, dict) or set(value) != fields:
            raise ValueError(_tr("Ungültige Dateigeneration", "Invalid file generation"))
        for key, text in value.items():
            if not isinstance(text, str) or not re.fullmatch(r"-?[0-9]{1,30}" if key.endswith("NS") else r"[0-9]{1,20}", text):
                raise ValueError(_tr("Ungültiger Generationswert", "Invalid generation value"))
        return value

    items, identifiers, paths = [], set(), set()
    for item in document["items"]:
        allowed = {"id", "filesystemPath"}
        if document["schemaVersion"] >= 2:
            allowed |= {"expectedGeneration", "sourceGuard", "unavailable"}
        if document["schemaVersion"] == 3:
            allowed.add("filesystemPathBytes")
        if not isinstance(item, dict) or not {"id", "filesystemPath"} <= set(item) or set(item) - allowed:
            raise ValueError(_tr("Ungültige Dublettenobjekte; Archividentitäten werden ausschließlich vom gemeinsamen Materialisierer aufgelöst",
                                 "Invalid duplicate items; archive identities are resolved exclusively by the shared materializer"))
        identifier = item["id"]
        if not isinstance(identifier, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", identifier) or identifier in identifiers:
            raise ValueError(_tr("Ungültige/doppelte Objekt-ID", "Invalid or duplicate item ID"))
        path = path_value(hit_filesystem_path(item))
        record = dict(id=identifier, filesystemPath=path)
        if "unavailable" in item:
            value = item["unavailable"]
            if (set(item) - {"filesystemPathBytes"} != {"id", "filesystemPath", "unavailable"} or not isinstance(value, dict)
                    or set(value) != {"reason", "message"} or value["reason"] not in ("archiveError", "archiveLimit")
                    or not isinstance(value["message"], str) or not value["message"] or len(value["message"]) > 1024):
                raise ValueError(_tr("Ungültiger Materialisierungsfehler",
                                     "Invalid materialization error"))
            record["unavailable"] = value
        else:
            raw = os.fsencode(path)
            if raw in paths:
                raise ValueError(_tr("Dateipfad ist doppelt enthalten", "Duplicate file path"))
            paths.add(raw)
            if "expectedGeneration" in item:
                record["expectedGeneration"] = generation(item["expectedGeneration"])
            if "sourceGuard" in item:
                value = item["sourceGuard"]
                if not isinstance(value, dict) or (set(value) - ({"filesystemPathBytes"} if document["schemaVersion"] == 3 else set())) != {"filesystemPath", "generation"} or "expectedGeneration" not in item:
                    raise ValueError(_tr("Quellwache braucht Pfad, Generation und erwartete Inhaltsgeneration",
                                         "Source guard requires path, generation, and expected content generation"))
                record["sourceGuard"] = dict(filesystemPath=path_value(hit_filesystem_path(value)), generation=generation(value["generation"]))
        identifiers.add(identifier)
        items.append(record)
    return items, byte_limit, float(seconds)


class DuplicateFileIssue(Exception):
    def __init__(self, identifier, reason, detail=None):
        self.identifier, self.reason, self.detail = identifier, reason, detail


class DuplicateLimit(Exception):
    def __init__(self, reason):
        self.reason = reason


class DuplicateCheck:
    MESSAGES = {
        "changed": ("Quelle während der Prüfung verändert", "Source changed during check"),
        "unreadable": ("Datei nicht lesbar", "File not readable"),
        "notRegular": ("Keine reguläre Datei", "Not a regular file"),
        "localContentNotLocal": ("Inhalt nicht lokal verfügbar", "Content not locally available"),
        "localContentUnknown": ("Lokaler Zustand oder Provider nicht belegt", "Local state or provider not verified"),
        "byteLimit": ("Lesebudget erreicht", "Read budget reached"),
        "timeLimit": ("Zeitgrenze erreicht", "Time limit reached"),
        "archiveError": ("Archivmitglied nicht prüfbar", "Archive member could not be checked"),
        "archiveLimit": ("Archivbudget erreicht", "Archive budget reached"),
    }

    @classmethod
    def message_for(cls, reason):
        de_text, en_text = cls.MESSAGES[reason]
        return _tr(de_text, en_text)

    def __init__(self, document, local_only=False, event=None):
        self.items, self.byte_limit, self.seconds = duplicate_request(document)
        self.schema_version = document["schemaVersion"]
        self.local_only, self.event = local_only, event
        self.started = time.monotonic()
        self.last_event = -math.inf
        self.read_bytes = self.hashed_files = 0
        self.records, self.issues = {}, {}
        self.phase, self.done, self.total, self.current = "facts", 0, len(self.items), None

    def emit(self, force=False):
        now = time.monotonic()
        if self.event and (force or now - self.last_event >= .1):
            value = dict(type="duplicateProgress", schemaVersion=self.schema_version, phase=self.phase,
                         done=self.done, total=self.total, readBytes=self.read_bytes)
            if self.current is not None:
                value["currentID"] = self.current
            self.event(value)
            self.last_event = now

    def stage(self, phase, total):
        self.phase, self.done, self.total, self.current = phase, 0, total, None
        self.emit(True)

    def tick(self):
        if time.monotonic() - self.started > self.seconds:
            raise DuplicateLimit("timeLimit")

    def issue(self, identifier, reason, detail=None):
        value = dict(reason=reason, message=self.message_for(reason))
        if identifier is not None:
            value["id"] = identifier
        if detail:
            detail = str(detail)
            value["message"] += ": " + (detail if len(detail) <= 160 else "…" + detail[-159:])
        self.issues.setdefault(identifier or "", value)

    def available(self, identifier, path):
        self.tick()
        if self.local_only:
            reason = local_content_reason(path)
            if reason:
                raise DuplicateFileIssue(identifier, reason)

    def guard_source(self, record):
        guard = record.get("sourceGuard")
        if guard is not None:
            self.available(record["id"], guard["filesystemPath"])
            if source_generation(guard["filesystemPath"]) != guard["generation"]:
                raise DuplicateFileIssue(record["id"], "changed")

    def ensure(self, record, handle=None):
        self.guard_source(record)
        identifier, path = record["id"], record["filesystemPath"]
        self.available(identifier, path)
        if (source_generation(path) != record["generation"]
                or (handle is not None and source_generation(descriptor=handle.fileno()) != record["generation"])):
            raise DuplicateFileIssue(identifier, "changed")

    def read(self, handle, record):
        self.tick()
        try:
            chunk = handle.read(min(65536, max(1, self.byte_limit - self.read_bytes + 1)))
        except OSError as error:
            reason = "localContentNotLocal" if self.local_only and error.errno in (errno.EDEADLK, errno.EAGAIN) else "unreadable"
            raise DuplicateFileIssue(record["id"], reason, error.strerror) from error
        self.read_bytes += len(chunk)
        if self.read_bytes > self.byte_limit:
            raise DuplicateLimit("byteLimit")
        self.emit()
        return chunk

    @contextlib.contextmanager
    def opened(self, record):
        self.ensure(record)
        try:
            with open_regular_file(record["filesystemPath"]) as handle:
                self.ensure(record, handle)
                yield handle
                self.ensure(record, handle)
        except DuplicateFileIssue:
            raise
        except ArchiveReadError as error:
            raise DuplicateFileIssue(record["id"], "notRegular") from error
        except OSError as error:
            reason = "localContentNotLocal" if self.local_only and error.errno in (errno.EDEADLK, errno.EAGAIN) else "unreadable"
            raise DuplicateFileIssue(record["id"], reason, error.strerror) from error

    def digest(self, record):
        digest = hashlib.sha256()
        count = 0
        with self.opened(record) as handle:
            while True:
                chunk = self.read(handle, record)
                if not chunk:
                    break
                digest.update(chunk)
                count += len(chunk)
        if count != record["size"]:
            raise DuplicateFileIssue(record["id"], "changed")
        self.hashed_files += 1
        return digest.hexdigest()

    def equal(self, first, second):
        with self.opened(first) as left, self.opened(second) as right:
            while True:
                a, b = self.read(left, first), self.read(right, second)
                if a != b:
                    return False
                if not a:
                    return True

    def run(self):
        groups, state = [], "completed"
        try:
            self.stage("facts", len(self.items))
            by_size = collections.defaultdict(list)
            for item in self.items:
                self.current = item["id"]
                try:
                    if "unavailable" in item:
                        value = item["unavailable"]
                        raise DuplicateFileIssue(item["id"], value["reason"], value["message"])
                    self.guard_source(item)
                    self.available(item["id"], item["filesystemPath"])
                    status = os.stat(item["filesystemPath"])
                    if not stat.S_ISREG(status.st_mode) or status.st_size < 0:
                        raise DuplicateFileIssue(item["id"], "notRegular")
                    actual_generation = (source_generation(item["filesystemPath"]) if WINDOWS else
                                         source_generation(status=status))
                    if actual_generation is None:
                        raise DuplicateFileIssue(item["id"], "unreadable")
                    if (actual_generation["size"] != str(status.st_size)
                            or item.get("expectedGeneration", actual_generation) != actual_generation):
                        raise DuplicateFileIssue(item["id"], "changed")
                    symbolic = stat.S_ISLNK(os.lstat(item["filesystemPath"]).st_mode)
                    record = dict(item, size=status.st_size, generation=actual_generation,
                                  linkKind="symbolic" if symbolic else "hardlink" if status.st_nlink > 1 else "regular",
                                  linkCount=status.st_nlink)
                    self.records[item["id"]] = record
                    by_size[record["size"]].append(record)
                except DuplicateFileIssue as error:
                    self.issue(error.identifier, error.reason, error.detail)
                except OSError as error:
                    self.issue(item["id"], "unreadable", error.strerror)
                self.done += 1
                self.emit()
            candidates = [record for values in by_size.values() if len(values) > 1 for record in values]
            self.stage("hash", len(candidates))
            by_hash = collections.defaultdict(list)
            for record in candidates:
                self.current = record["id"]
                try:
                    record["digest"] = self.digest(record)
                    by_hash[(record["size"], record["digest"])].append(record)
                except DuplicateFileIssue as error:
                    self.issue(error.identifier, error.reason, error.detail)
                self.done += 1
                self.emit()
            buckets = [values for values in by_hash.values() if len(values) > 1]
            self.stage("confirm", sum(map(len, buckets)))
            for bucket in buckets:
                partitions = []
                for record in bucket:
                    self.current = record["id"]
                    matched = False
                    if record["id"] not in self.issues:
                        for partition in partitions:
                            while True:
                                representative = next((value for value in partition if value["id"] not in self.issues), None)
                                if representative is None:
                                    break
                                try:
                                    matched = self.equal(representative, record)
                                    break
                                except DuplicateFileIssue as error:
                                    self.issue(error.identifier, error.reason, error.detail)
                                    if error.identifier == record["id"]:
                                        break
                            if matched:
                                partition.append(record)
                                break
                            if record["id"] in self.issues:
                                break
                        if not matched and record["id"] not in self.issues:
                            partitions.append([record])
                    self.done += 1
                    self.emit()
                groups.extend(partition for partition in partitions if len(partition) > 1)
            self.stage("validate", len(self.records))
            for record in self.records.values():
                self.current = record["id"]
                if record["id"] not in self.issues:
                    try:
                        self.ensure(record)
                    except DuplicateFileIssue as error:
                        self.issue(error.identifier, error.reason, error.detail)
                self.done += 1
                self.emit()
        except DuplicateLimit as error:
            self.issue(None, error.reason)
            groups, state = [], "limited"
        except (SystemExit, KeyboardInterrupt):
            groups, state = [], "cancelled"
        accepted, files = [], {}
        for partition in groups:
            members = [record for record in partition if record["id"] not in self.issues]
            if len(members) < 2:
                continue
            physical = {(record["generation"]["device"], record["generation"]["inode"]) for record in members}
            accepted.append(dict(id=str(len(accepted) + 1), memberIDs=[record["id"] for record in members],
                                 sha256=members[0]["digest"], size=members[0]["size"],
                                 physicalFiles=len(physical), byteVerified=True))
            for record in members:
                files[record["id"]] = dict(sourceGeneration=record["generation"], size=record["size"],
                                           linkKind=record["linkKind"], linkCount=record["linkCount"])
                if "sourceGuard" in record:
                    files[record["id"]]["guardGeneration"] = record["sourceGuard"]["generation"]
        if self.issues and state == "completed":
            state = "partial"
        return dict(type="duplicateResult", schemaVersion=self.schema_version, state=state,
                    complete=state == "completed", checkedAt=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                    scopeCount=len(self.items), hashedFiles=self.hashed_files, readBytes=self.read_bytes,
                    groups=accepted, files=files, issueCount=len(self.issues), issues=list(self.issues.values())[:32])


def check_duplicate_file(path, local_only=False):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(_tr("Doppeltes JSON-Feld: ", "Duplicate JSON field: ") + key)
            result[key] = value
        return result

    def invalid_constant(value):
        raise ValueError(_tr("Ungültige JSON-Zahl: ", "Invalid JSON number: ") + value)

    if path == "-":
        data = sys.stdin.buffer.read(DUPLICATE_MAX_JSON_BYTES + 1)
    else:
        with open_regular_file(path) as handle:
            data = handle.read(DUPLICATE_MAX_JSON_BYTES + 1)
    if len(data) > DUPLICATE_MAX_JSON_BYTES:
        raise ValueError(_tr("Dublettenauftrag überschreitet 32 MiB",
                             "Duplicate request exceeds 32 MiB"))
    document = json.loads(data.decode("utf-8"), object_pairs_hook=unique, parse_constant=invalid_constant)
    check = DuplicateCheck(document, local_only, lambda value: write_output(json.dumps(value), flush=True))
    handlers = install_termination_handlers()
    try:
        result = check.run()
        write_output(json.dumps(result), flush=True)
        return (0 if result["groups"] else 1) if result["complete"] else 2
    except (OutputClosed, BrokenPipeError):
        discard_closed_output()
        return 0
    finally:
        restore_termination_handlers(handlers)


FOLDER_COMPARE_ENTRIES = 50_000
FOLDER_COMPARE_LEVELS = 64
FOLDER_COMPARE_PATH_BYTES = 16 * 1024 * 1024
FOLDER_COMPARE_READ_BYTES = 64 * 1024 * 1024 * 1024
FOLDER_COMPARE_SECONDS = 120.0


class FolderCompareIssue(Exception):
    MESSAGES = {
        "unsupportedType": ("Symlink oder besonderer Dateityp", "Symbolic link or special file type"),
        "notDirectory": ("Startpfad ist kein Ordner", "Root is not a directory"),
        "changed": ("Quelle während des Vergleichs verändert", "Source changed during comparison"),
        "unreadable": ("Quelle nicht lesbar", "Source could not be read"),
        "localContentNotLocal": DuplicateCheck.MESSAGES["localContentNotLocal"],
        "localContentUnknown": DuplicateCheck.MESSAGES["localContentUnknown"],
        "depthLimit": ("Ordner zu tief verschachtelt", "Directory nesting limit reached"),
        "entryLimit": ("Eintragsgrenze erreicht", "Entry limit reached"),
        "pathLimit": ("Pfadbudget erreicht", "Path budget reached"),
        "byteLimit": DuplicateCheck.MESSAGES["byteLimit"],
        "timeLimit": DuplicateCheck.MESSAGES["timeLimit"],
        "cancelled": ("Vergleich abgebrochen", "Comparison cancelled"),
    }

    def __init__(self, reason, detail=None):
        self.reason = reason
        self.message = _tr(*self.MESSAGES[reason])
        if detail:
            self.message += ": " + json_safe_text(str(detail))[:512]


class FolderCompareLimit(FolderCompareIssue):
    pass


def folder_stat_kind(info):
    if stat.S_ISLNK(info.st_mode):
        return "symlink"
    if stat.S_ISDIR(info.st_mode):
        return "directory"
    if stat.S_ISREG(info.st_mode):
        return "file"
    return "other"


def folder_windows_redirect_kind(attributes, tag):
    if not attributes & 0x400 or tag & ~0xF000 == 0x9000001A:  # CLOUD[_1…F]
        return None
    return "symlink" if tag & 0x20000000 else "other"  # Name-Surrogate


def folder_stat_stamp(info, contents=True):
    identity = (info.st_dev, info.st_ino, folder_stat_kind(info))
    if not contents:
        return identity
    # Windows liefert für fstat und lstat teils verschiedene st_ctime-Werte.
    # Dort prüft source_generation die ChangeTime am selben Handle vor und
    # nach dem Lesen. Der Pfadabgleich stützt sich auf die übrigen Fakten.
    facts = (info.st_size, info.st_mtime_ns)
    return identity + facts if WINDOWS else identity + facts + (info.st_ctime_ns,)


@dataclass(frozen=True)
class FolderCompareEntry:
    path: str
    name: str
    parent: Optional[int]
    kind: str
    info: Optional[os.stat_result]

    def record(self):
        value = {"kind": self.kind}
        if self.kind == "file":
            value["size"] = self.info.st_size
        return value


class FolderComparison:
    """Vergleicht Momentaufnahmen relativ zu den beiden geöffneten Wurzeln."""

    def __init__(self, local_only):
        self.local_only = local_only
        self.deadline = time.monotonic() + FOLDER_COMPARE_SECONDS
        self.entries = self.read_bytes = self.path_bytes = 0
        self.counts = dict.fromkeys(("equal", "different", "leftOnly", "rightOnly", "error"), 0)

    def tick(self):
        if time.monotonic() >= self.deadline:
            raise FolderCompareLimit("timeLimit")

    def inspect(self, path, name, parent):
        self.tick()
        if WINDOWS and parent is not None:
            # FindFirstFileW betrachtet den Blatteintrag selbst. lstat kann
            # unter Windows unbekannte Reparse-Tags vom System auflösen lassen.
            data = windows_entry_data(path)
            kind = folder_windows_redirect_kind(data.dwFileAttributes, data.dwReserved0)
            if kind is not None:
                return FolderCompareEntry(path, name, parent, kind, None)
        if self.local_only and WINDOWS:
            reason = local_content_reason(path)
            if reason:
                raise FolderCompareIssue(reason)
        info = (os.lstat(path) if WINDOWS else
                os.stat(name, dir_fd=parent, follow_symlinks=False))
        return FolderCompareEntry(path, name, parent, folder_stat_kind(info), info)

    @contextlib.contextmanager
    def open_entry(self, entry, contents=True):
        self.tick()
        if self.local_only and (reason := local_content_reason(entry.path)):
            raise FolderCompareIssue(reason)
        directory = entry.kind == "directory"
        if WINDOWS:
            flags = 0x00200000 | (0x02000000 if directory else 0)
            # FILE_FLAG_OPEN_REPARSE_POINT, für Ordner auch BACKUP_SEMANTICS.
            # FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES zählt als Lesezugriff
            # für den Freigabemodus. Reiner Attributzugriff sperrt keinen Austausch.
            handle = open_windows_disk_handle(entry.path, access=0x81 if directory else 0x80000000,
                                              flags=flags, share=1 if directory else 7)
            descriptor = windows_descriptor(handle)
        else:
            access = os.O_RDONLY if contents else getattr(os, "O_PATH", os.O_RDONLY)
            flags = access | os.O_NONBLOCK | os.O_NOFOLLOW
            descriptor = os.open(entry.name, flags | (os.O_DIRECTORY if directory else 0),
                                 dir_fd=entry.parent)
        try:
            if WINDOWS:
                attributes_and_tag = (ctypes.c_uint32 * 2)()
                query = windows_file_functions()[3]
                if not query(handle, 9, ctypes.byref(attributes_and_tag), ctypes.sizeof(attributes_and_tag)):
                    raise ctypes.WinError(ctypes.get_last_error())
                if folder_windows_redirect_kind(*attributes_and_tag):
                    raise FolderCompareIssue("unsupportedType")
            observed = os.fstat(descriptor)
            if folder_stat_stamp(observed, contents) != folder_stat_stamp(entry.info, contents):
                raise FolderCompareIssue("changed")
            if WINDOWS and not observed.st_ino:
                raise FolderCompareIssue("unreadable")
            generation = source_generation(descriptor=descriptor) if contents else None
            if contents and generation is None:
                raise FolderCompareIssue("unreadable")
            yield descriptor
            if contents and generation != source_generation(descriptor=descriptor):
                raise FolderCompareIssue("changed")
            self.ensure_entry(entry, contents)
        finally:
            os.close(descriptor)

    def ensure_entry(self, entry, contents=True):
        current = self.inspect(entry.path, entry.name, entry.parent)
        if (current.info is None
                or folder_stat_stamp(current.info, contents) != folder_stat_stamp(entry.info, contents)):
            raise FolderCompareIssue("changed")

    def root(self, path, stack):
        if not path or "\0" in path or (WINDOWS and not windows_filesystem_path(path)):
            raise FolderCompareIssue("unreadable", _tr("ungültiger Pfad", "invalid path"))
        # abspath würde fehlende oder umgeleitete Vorgänger von ".." verbergen.
        tail = ntpath.splitdrive(path.replace("/", "\\"))[1] if WINDOWS else path
        if ".." in tail.split(os.sep):
            raise FolderCompareIssue("unreadable", _tr("ungültiger Pfad", "invalid path"))
        full = os.path.abspath(path)
        if len(os.fsencode(full)) > 16384:
            raise FolderCompareLimit("pathLimit")
        if WINDOWS:
            full = full.replace("/", "\\")
            if full[:8].upper() == "\\\\?\\UNC\\":
                full = "\\\\" + full[8:]  # splitdrive in Python 3.9 kennt diesen Präfix noch nicht.
            drive, tail = ntpath.splitdrive(full)
            prefix = "" if drive.startswith("\\\\?\\") else "\\\\?\\"
            if prefix and drive.startswith("\\\\"):
                prefix = "\\\\?\\UNC\\"
                drive = drive[2:]
            anchor = prefix + drive + "\\"
        else:
            anchor, tail = os.sep, full
        parts = [anchor] + [part for part in tail.split(os.sep) if part]
        if any(part in (".", "..") for part in parts):
            raise FolderCompareIssue("unreadable", _tr("ungültiger Pfad", "invalid path"))
        if len(parts) > FOLDER_COMPARE_LEVELS:
            raise FolderCompareLimit("depthLimit")
        parent, current_path = None, ""
        # Eltern bleiben bis zum Ende geöffnet. POSIX greift auf jeden
        # Nachfolger relativ zum festgehaltenen Elternverzeichnis zu.
        for index, name in enumerate(parts):
            current_path = os.path.join(current_path, name)
            entry = self.inspect(current_path, name, parent)
            self.require_supported(entry)
            if entry.kind != "directory":
                raise FolderCompareIssue("notDirectory", current_path)
            parent = stack.enter_context(self.open_entry(entry, contents=index == len(parts) - 1))
        return entry, parent, len(parts)

    def list_names(self, entry, descriptor):
        names = set()
        with os.scandir(entry.path if WINDOWS else descriptor) as iterator:
            for item in iterator:
                self.tick()
                self.entries += 1
                if self.entries > FOLDER_COMPARE_ENTRIES:
                    raise FolderCompareLimit("entryLimit")
                names.add(item.name)
        return names

    def read(self, descriptor, size):
        self.tick()
        data = os.read(descriptor, size)
        self.read_bytes += len(data)
        if len(data) == size:
            return data
        # Ein kurzer Read ist auch vor EOF möglich. Erst fehlende Bytes
        # sind eine Änderung gegenüber der beim Öffnen beobachteten Größe.
        collected = bytearray(data)
        while data and len(collected) < size:
            self.tick()
            data = os.read(descriptor, size - len(collected))
            self.read_bytes += len(data)
            collected.extend(data)
        if len(collected) != size:
            raise FolderCompareIssue("changed")
        return collected

    def equal_files(self, left, right):
        if left.info.st_size != right.info.st_size:
            self.ensure_entry(left)
            self.ensure_entry(right)
            return False
        remaining = left.info.st_size
        with self.open_entry(left) as left_fd, self.open_entry(right) as right_fd:
            while remaining:
                size = min(CHUNK_SIZE, remaining, (FOLDER_COMPARE_READ_BYTES - self.read_bytes) // 2)
                if size <= 0:
                    raise FolderCompareLimit("byteLimit")
                if self.read(left_fd, size) != self.read(right_fd, size):
                    return False
                remaining -= size
        return True

    @staticmethod
    def require_supported(entry):
        if entry is not None and entry.kind not in ("file", "directory"):
            raise FolderCompareIssue("unsupportedType", entry.name)

    def compare_contents(self, left, right, relative, remaining_levels):
        if remaining_levels <= 0:
            raise FolderCompareIssue("depthLimit")
        with contextlib.ExitStack() as stack:
            sides = []
            for entry in (left, right):
                if entry is not None and entry.kind == "directory":
                    descriptor = stack.enter_context(self.open_entry(entry))
                    sides.append((entry, descriptor))
                else:
                    sides.append(None)
            self.walk(*sides, relative, remaining_levels - 1)

    def walk(self, left, right, prefix, remaining_levels):
        left_names = self.list_names(*left) if left is not None else set()
        right_names = self.list_names(*right) if right is not None else set()
        for name in sorted(left_names | right_names, key=os.fsencode):
            self.tick()
            relative = prefix + "/" + name if prefix else name
            record = {"type": "folderComparison", "schemaVersion": 1,
                      "relativePath": json_safe_text(relative), "left": None, "right": None}
            raw = os.fsencode(relative)
            self.path_bytes += len(raw)
            if self.path_bytes > FOLDER_COMPARE_PATH_BYTES:
                raise FolderCompareLimit("pathLimit")
            record["relativePathBytes"] = base64.b64encode(raw).decode("ascii")
            entries = []
            try:
                for side, directory, names in (("left", left, left_names),
                                               ("right", right, right_names)):
                    entry = None
                    if name in names:
                        folder, descriptor = directory
                        entry = self.inspect(os.path.join(folder.path, name), name, descriptor)
                        record[side] = entry.record()
                    entries.append(entry)
                record["status"] = self.compare_pair(*entries, relative, remaining_levels)
            except FolderCompareLimit:
                raise
            except (OSError, ArchiveReadError, FolderCompareIssue) as error:
                issue = self.issue(error)
                record.update(status="error", reason=issue.reason, message=issue.message)
            self.counts[record["status"]] += 1
            write_output(json.dumps(record))

    def compare_pair(self, left, right, relative, remaining_levels):
        self.require_supported(left)
        self.require_supported(right)
        if any(entry is not None and entry.kind == "directory" for entry in (left, right)):
            self.compare_contents(left, right, relative, remaining_levels)
        if left is None or right is None:
            entry = right if left is None else left
            self.ensure_entry(entry)
            return "rightOnly" if left is None else "leftOnly"
        if left.kind != right.kind:
            self.ensure_entry(left)
            self.ensure_entry(right)
            return "different"
        if left.kind == "directory" or self.equal_files(left, right):
            return "equal"
        return "different"

    @staticmethod
    def issue(error):
        if isinstance(error, FolderCompareIssue):
            return error
        if isinstance(error, LocalContentError):
            return FolderCompareIssue(error.reason)
        return FolderCompareIssue("unreadable", getattr(error, "strerror", None) or str(error))

    def run(self, paths):
        issue = None

        def expired(_signum, _frame):
            raise FolderCompareLimit("timeLimit")

        alarm = start_deadline_alarm(self.deadline, expired)
        try:
            # Nur die Vergleichswurzeln selbst behalten ihre Zeitstempel im
            # Vergleich. Metadaten von Vorfahren (z. B. /) dürfen sich ändern.
            with contextlib.ExitStack() as stack:
                roots = []
                for path, label in zip(paths, (_tr("linker Ordner", "left folder"),
                                               _tr("rechter Ordner", "right folder"))):
                    try:
                        roots.append(self.root(path, stack))
                    except (OSError, ArchiveReadError, FolderCompareIssue) as error:
                        issue = self.issue(error)
                        issue.message = "%s %r: %s" % (label, json_safe_text(path), issue.message)
                        raise issue
                (left, left_fd, left_levels), (right, right_fd, right_levels) = roots
                remaining_levels = FOLDER_COMPARE_LEVELS - max(left_levels, right_levels)
                self.walk((left, left_fd), (right, right_fd), "", remaining_levels)
        except (OSError, ArchiveReadError, FolderCompareIssue) as error:
            issue = self.issue(error)
        except KeyboardInterrupt:
            issue = FolderCompareIssue("cancelled")
        finally:
            stop_deadline_alarm(alarm)
            restore_deadline_alarm(alarm)

        complete = issue is None and not self.counts["error"]
        result = dict(type="folderComparisonSummary", schemaVersion=1, complete=complete,
                      counts=self.counts, readBytes=self.read_bytes)
        if issue is not None:
            result.update(reason=issue.reason, message=issue.message)
            write_output(_error_prefix() + issue.message, file=sys.stderr)
        write_output(json.dumps(result), flush=True)
        if not complete:
            return 2
        return int(any(self.counts[status] for status in ("leftOnly", "rightOnly", "different")))


def main(argv=None, *, filter_worker=False):
    use_locale_independent_streams()
    parser = FavenioArgumentParser(
        prog="favenio",
        description=_tr(
            "Favenio — facile invenio. Dateisuche ohne Index, "
            "auch in Archiven (zip/jar/docx/…, tar/tar.gz/…, "
            "einzelne gz/bz2/xz; mit bsdtar/zstd auch 7z, iso "
            "und zst).",
            "Favenio — facile invenio. Indexless file search, "
            "including inside archives (zip/jar/docx/…, tar/tar.gz/…, "
            "single gz/bz2/xz; with bsdtar/zstd also 7z, iso, "
            "and zst).",
        ),
        epilog=_tr(
            "Exit-Codes: 0 = Treffer gefunden, 1 = keine Treffer, "
            "2 = Fehler. Ausgabeformat für Skripte und Automatisierung: --json.",
            "Exit codes: 0 = matches found, 1 = no matches, "
            "2 = error. Output format for scripts and automation: --json.",
        ),
        add_help=False,
    )
    parser.add_argument(
        "-h", "--help", action="help", default=argparse.SUPPRESS,
        help=_tr("diese Hilfe anzeigen und beenden",
                 "show this help message and exit"),
    )
    parser.add_argument(
        "pattern", nargs="?",
        help=_tr(
            "Suchmuster: „enthält“-Text, Glob (* ? [) "
            "oder mit --regex ein regulärer Ausdruck",
            "search pattern: substring text, glob (* ? [), "
            "or a regular expression with --regex",
        ),
    )
    parser.add_argument(
        "paths", nargs="*", default=[],
        help=_tr("Startpfade (Default: aktueller Ordner)",
                 "starting paths (default: current directory)"),
    )
    criteria_input = parser.add_mutually_exclusive_group()
    criteria_input.add_argument(
        "--criteria-json", metavar="JSON",
        help=_tr(
            "zusätzlicher Kriterienbaum (Schema 1/2/3) "
            "für Textbedingungen und bekannte Fakten",
            "additional criteria tree (schema 1/2/3) "
            "for text conditions and known facts",
        ),
    )
    criteria_input.add_argument(
        "--criteria-file", metavar=_tr("DATEI", "FILE"),
        help=_tr(
            "Kriterienbaum aus UTF-8-JSON lesen; "
            "- liest stdin, maximal 64 KiB",
            "read criteria tree from UTF-8 JSON; "
            "- reads stdin, maximum 64 KiB",
        ),
    )
    parser.add_argument("--validate-bounds", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument(
        "--validate-criteria", action="store_true",
        help=_tr("nur den angegebenen Kriterienbaum prüfen; kein Suchlauf",
                 "only validate the given criteria tree; do not search"),
    )
    parser.add_argument(
        "--date-reference-time", metavar="ISO",
        help=_tr("einmaliger ausdrücklicher Laufzeitpunkt mit Z/Offset für relative Kalenderbereiche",
                 "single explicit reference timestamp with Z/offset for relative calendar ranges"),
    )
    parser.add_argument(
        "--date-ranges-json", metavar="JSON",
        help=_tr("versionierte modified/created-Kalenderbereiche (Schema 1)",
                 "versioned modified/created calendar ranges (schema 1)"),
    )
    parser.add_argument(
        "--date-resolution-json", metavar="JSON",
        help=_tr("bereits aufgelöste, vollständig gebundene Kalendergrenzen für Fortsetzung/Filterbatches",
                 "pre-resolved, fully bound calendar bounds for continuation or filter batches"),
    )
    parser.add_argument(
        "--resolve-date-range", metavar="JSON",
        help=_tr("nur einen Kalenderbereich auflösen und konkrete inklusive ISO-/Epochgrenzen ausgeben",
                 "only resolve a calendar range and output concrete inclusive ISO/epoch bounds"),
    )
    parser.add_argument(
        "--compare-folders", nargs=2, metavar=(_tr("LINKS", "LEFT"), _tr("RECHTS", "RIGHT")),
        help=_tr("zwei Ordner schreibgeschützt nach Pfad und Inhalt vergleichen (mit --json)",
                 "compare two directories by path and contents without writing (with --json)"),
    )
    parser.add_argument(
        "--duplicates-file", metavar="JSON",
        help=_tr("ausdrückliche Dublettenprüfung normaler Dateien aus versioniertem JSON; - liest stdin",
                 "explicit duplicate check of regular files from versioned JSON; - reads stdin"),
    )
    parser.add_argument(
        "--filter-results", metavar="JSONL",
        help=_tr("nur bekannte Trefferwerte einer JSONL-Liste filtern; - liest stdin, keine Quellenöffnung",
                 "filter only known hit values of a JSONL list; - reads stdin without opening sources"),
    )
    parser.add_argument(
        "--results-root", metavar=_tr("ORDNER", "DIR"),
        help=_tr("lexikalische Wurzel für relative Dateipfade beim Ansichtsfilter",
                 "lexical root for relative file paths in result filtering"),
    )
    parser.add_argument(
        "--validate-result-filter", action="store_true",
        help=_tr("Kriterien ausschließlich für bekannte Trefferwerte prüfen",
                 "validate criteria exclusively for known hit values"),
    )
    parser.add_argument(
        "--term", action="append", metavar="TEXT", default=[],
        help=_tr(
            "weiterer Suchbegriff, der ZUSÄTZLICH zutreffen "
            "muss (wiederholbar; gleiche Regeln wie PATTERN, "
            "gleiches Ziel: Name, --content oder --metadata; "
            "UND über das ganze Objekt, nicht dieselbe Zeile)",
            "additional search term that must ALSO match "
            "(repeatable; same rules as PATTERN, same target: "
            "name, --content, or --metadata; AND across the "
            "whole object, not necessarily the same line)",
        ),
    )
    parser.add_argument(
        "-c", "--content", action="store_true",
        help=_tr("im Dateiinhalt suchen statt in Dateinamen",
                 "search inside file contents instead of file names"),
    )
    parser.add_argument(
        "--quick-pause-after", type=float, metavar=_tr("SEKUNDEN", "SECONDS"),
        help=_tr("mit --search-report einmalig pausieren; ASCII 1 an stdin setzt fort",
                 "pause once with --search-report; ASCII 1 on stdin resumes"),
    )
    parser.add_argument(
        "--search-report", action="store_true",
        help=_tr("mit --json begrenzte strukturierte Suchberichte ausgeben",
                 "emit bounded structured search reports with --json"),
    )
    parser.add_argument(
        "--document-text", action="store_true",
        help=_tr(
            "logischen PDF-/DOCX-/ODT-/EPUB-/XLSX-/PPTX-Text mit Dokumentbelegen lesen (optionaler PDFKit-Helfer)",
            "read logical PDF/DOCX/ODT/EPUB/XLSX/PPTX text with document evidence (optional PDF helper)",
        ),
    )
    parser.add_argument(
        "--pdf-ocr", action="store_true",
        help=_tr("textlose PDF-Seiten im Dokumenttext begrenzt per lokalem Helfer erkennen",
                 "recognize textless PDF pages in document text with a bounded local helper"),
    )
    parser.add_argument(
        "--pptx-ocr", action="store_true",
        help=_tr("eingebettete PPTX-Bilder im Dokumenttext begrenzt lokal erkennen",
                 "recognize embedded PPTX images locally in document text within bounds"),
    )
    parser.add_argument(
        "--ocr", action="store_true",
        help=_tr("im Dokumenttextmodus zusätzlich den lokalen Helfer für Bild-OCR verwenden",
                 "also use the local image OCR helper in document text mode"),
    )
    parser.add_argument(
        "--content-preview", action="store_true",
        help=_tr("begrenzte Originalausschnitte und Hervorhebungen im JSONL-Treffer erfassen; braucht --json",
                 "capture bounded original excerpts and highlights in JSONL hits; requires --json"),
    )
    parser.add_argument(
        "-m", "--metadata", action="store_true",
        help=_tr(
            "in den Metadaten-Textfeldern suchen (Stich"
            "wörter, Titel, Beschreibung …) statt in "
            "Dateinamen; braucht exiftool",
            "search metadata text fields (keywords, title, "
            "description …) instead of file names; requires exiftool",
        ),
    )
    parser.add_argument(
        "--finder-metadata", action="store_true",
        help=_tr("Finder-Tags und -Kommentar für passende lokale Objekte erfassen; braucht --json",
                 "capture Finder tags and comments for matching local items; requires --json"),
    )
    parser.add_argument(
        "--metadata-field", action="append", metavar="TAG",
        default=[], type=metadata_tag,
        help=_tr(
            "nur dieses Metadatenfeld durchsuchen (wieder"
            "holbar; schaltet --metadata ein)",
            "search only this metadata field (repeatable; enables --metadata)",
        ),
    )
    parser.add_argument(
        "--list-metadata-fields", action="store_true",
        help=_tr("die durchsuchten Metadatenfelder ausgeben, eines je Zeile, und beenden",
                 "print the searchable metadata fields, one per line, and exit"),
    )
    parser.add_argument(
        "--min-size", type=byte_size, metavar="BYTES",
        help=_tr("Dateigröße ab dieser Bytezahl (inklusive; optional B/KiB/MiB/GiB/TiB)",
                 "minimum file size in bytes (inclusive; optional B/KiB/MiB/GiB/TiB)"),
    )
    parser.add_argument(
        "--max-size", type=byte_size, metavar="BYTES",
        help=_tr(
            "Dateigröße bis zu dieser Bytezahl (inklusive); "
            "unbekannte Größe und Ordner erfüllen den Filter nicht",
            "maximum file size in bytes (inclusive); "
            "unknown sizes and directories do not match",
        ),
    )
    parser.add_argument(
        "--modified-from", type=file_timestamp, metavar="ISO",
        help=_tr("Änderungszeit ab diesem ISO-Zeitpunkt mit Zone (inklusive)",
                 "modification time from this ISO timestamp with zone (inclusive)"),
    )
    parser.add_argument(
        "--modified-to", type=file_timestamp_end, metavar="ISO",
        help=_tr(
            "Änderungszeit bis zu diesem ISO-Zeitpunkt mit Zone "
            "(inklusive der ganzen genannten Sekunde bzw. Minute)",
            "modification time up to this ISO timestamp with zone "
            "(inclusive of the full specified second or minute)",
        ),
    )
    parser.add_argument(
        "--created-from", type=file_timestamp, metavar="ISO",
        help=_tr("Erstellungszeit ab diesem ISO-Zeitpunkt mit Zone (inklusive)",
                 "creation time from this ISO timestamp with zone (inclusive)"),
    )
    parser.add_argument(
        "--created-to", type=file_timestamp_end, metavar="ISO",
        help=_tr(
            "Erstellungszeit bis zu diesem ISO-Zeitpunkt mit Zone "
            "(inklusive der ganzen genannten Sekunde bzw. Minute); "
            "ohne bekannten Zeitpunkt kein Treffer",
            "creation time up to this ISO timestamp with zone "
            "(inclusive of the full specified second or minute); "
            "items without a known timestamp do not match",
        ),
    )
    parser.add_argument(
        "--min-width", type=positive_int, metavar="PX",
        help=_tr("nur Bilder ab dieser Breite (Pixel)",
                 "only images with at least this width (pixels)"),
    )
    parser.add_argument(
        "--max-width", type=positive_int, metavar="PX",
        help=_tr("nur Bilder bis zu dieser Breite (Pixel)",
                 "only images up to this width (pixels)"),
    )
    parser.add_argument(
        "--min-height", type=positive_int, metavar="PX",
        help=_tr("nur Bilder ab dieser Höhe (Pixel)",
                 "only images with at least this height (pixels)"),
    )
    parser.add_argument(
        "--max-height", type=positive_int, metavar="PX",
        help=_tr(
            "nur Bilder bis zu dieser Höhe (Pixel); alle "
            "vier Maßfilter gelten zusätzlich (UND) zum "
            "Muster, das dann auch fehlen darf",
            "only images up to this height (pixels); all four "
            "dimension filters apply in addition (AND) to the "
            "pattern, which may then also be omitted",
        ),
    )
    parser.add_argument(
        "-r", "--regex", action="store_true",
        help=_tr("Muster als regulären Ausdruck interpretieren",
                 "interpret pattern as a regular expression"),
    )
    parser.add_argument(
        "-s", "--case-sensitive", action="store_true",
        help=_tr("Groß-/Kleinschreibung beachten",
                 "match case-sensitively"),
    )
    parser.add_argument(
        "-e", "--exact", action="store_true",
        help=_tr(
            "Muster muss dem GANZEN Namen entsprechen statt "
            "nur enthalten zu sein (mit --regex: fullmatch; "
            "mit --content gilt es je Zeile)",
            "pattern must match the ENTIRE name instead of a "
            "substring (with --regex: fullmatch; with --content: per line)",
        ),
    )
    parser.add_argument(
        "--fuzzy-name", action="store_true",
        help=_tr("ähnliche Namen mit 1–2 Tippfehlern finden; braucht ein Namensmuster",
                 "find similar names within 1–2 edits; requires a name pattern"),
    )
    parser.add_argument(
        "--literal-wildcards", action="store_true",
        help=_tr(
            "Platzhalter im Suchmuster wörtlich suchen; "
            "ohne Wirkung mit --regex oder auf --exclude",
            "match wildcards in the search pattern literally; "
            "no effect with --regex or on --exclude",
        ),
    )
    parser.add_argument(
        "--no-archives", action="store_true",
        help=_tr("nicht in Archive hineinschauen",
                 "do not descend into archives"),
    )
    parser.add_argument(
        "--only", choices=["both", "files", "dirs"], default="both",
        help=_tr(
            "Treffer auf einen Typ begrenzen: both (Default, "
            "Dateien & Ordner), files (nur Dateien) oder "
            "dirs (nur Ordner)",
            "restrict matches by type: both (default, files & "
            "directories), files (files only), or dirs (directories only)",
        ),
    )
    parser.add_argument(
        "--hidden", action="store_true",
        help=_tr(
            "unsichtbare (Punkt-)Dateien und -Ordner "
            "mitdurchsuchen (Default: überspringen)",
            "also search hidden (dot) files and directories (default: skip)",
        ),
    )
    parser.add_argument(
        "--exclude", action="append", default=[], metavar="GLOB",
        help=_tr(
            "Dateien/Teilbäume vor dem Öffnen ausschließen "
            "(wiederholbar; Groß-/Kleinschreibung gilt); "
            "ohne / je Name, mit / relativ zur Such- oder "
            "Archivwurzel; * darf / überqueren; ein "
            "./ am Anfang und ein / am Ende zählen nicht, "
            "ein absolutes Muster ist ein Fehler",
            "exclude files/subtrees before opening (repeatable; "
            "case-sensitive); without / matches each name, with / "
            "relative to search or archive root; * may cross /; "
            "leading ./ and trailing / are ignored; an absolute "
            "pattern is an error",
        ),
    )
    parser.add_argument(
        "--max-depth", type=positive_int, default=None, metavar="N",
        help=_tr(
            "nur N Ordnerebenen tief suchen (1 = nur direkt "
            "im Startpfad, wie find -maxdepth); Default: "
            "unbegrenzt",
            "search at most N directory levels deep (1 = directly "
            "in starting path only, like find -maxdepth); default: unlimited",
        ),
    )
    parser.add_argument(
        "--archive-depth", type=parse_archive_depth, default=1, metavar="N",
        help=_tr(
            "wie tief in verschachtelte Archive schauen "
            "(0 = gar nicht, wie --no-archives; 1 = Archive, "
            "2 = Archive in Archiven, …; höchstens 100; "
            "Default: 1)",
            "how deep to descend into nested archives "
            "(0 = none, like --no-archives; 1 = archives, "
            "2 = archives inside archives, …; maximum 100; "
            "default: 1)",
        ),
    )
    parser.add_argument(
        "--max-archive-member-bytes", type=positive_int,
        default=DEFAULT_MAX_ARCHIVE_MEMBER_BYTES, metavar="BYTES",
        help=_tr("maximal gelesene entpackte Bytes pro Archivmitglied",
                 "maximum uncompressed bytes read per archive member"),
    )
    parser.add_argument(
        "--max-archive-total-bytes", type=positive_int,
        default=DEFAULT_MAX_ARCHIVE_TOTAL_BYTES, metavar="BYTES",
        help=_tr("maximal gelesene entpackte Archivbytes pro Suchlauf",
                 "maximum total uncompressed archive bytes read per search"),
    )
    parser.add_argument(
        "--max-archive-ratio", type=positive_float,
        default=DEFAULT_MAX_ARCHIVE_RATIO, metavar=_tr("FAKTOR", "FACTOR"),
        help=_tr("maximales ZIP-Kompressionsverhältnis",
                 "maximum ZIP compression ratio"),
    )
    parser.add_argument(
        "--json", action="store_true",
        help=_tr("Treffer als JSON-Zeilen ausgeben (JSONL)",
                 "output matches as JSON lines (JSONL)"),
    )
    parser.add_argument(
        "--search-roots-bytes", metavar="JSON",
        help=_tr("verlustfreie absolute Suchwurzeln als Base64-JSON-Liste",
                 "lossless absolute search roots as a Base64 JSON list"),
    )
    parser.add_argument(
        "--json-path-bytes", action="store_true",
        help=_tr(
            "versionierter JSONL-Treffertransport mit verlustfreien Pfadbytes (benötigt --json)",
            "versioned JSONL hit envelope with lossless path bytes (requires --json)",
        ),
    )
    parser.add_argument(
        "--progress", action="store_true",
        help=_tr(
            "laufend melden, wo gerade gesucht wird "
            "(mit --json als JSONL-Objekte type=progress "
            "auf stdout, sonst auf stderr)",
            "continuously report where search is currently working "
            "(with --json as JSONL type=progress objects on stdout, "
            "otherwise on stderr)",
        ),
    )
    parser.add_argument(
        "--extract", metavar=_tr("TREFFER", "HIT"),
        help=_tr(
            "statt zu suchen: einen Treffer-Pfad (ggf. mit "
            "!/-Notation) in einen Temp-Ordner auspacken "
            "und den nutzbaren Pfad ausgeben",
            "instead of searching: extract a hit path (including "
            "!/ notation) into a temporary directory and print "
            "the usable file path",
        ),
    )
    parser.add_argument(
        "--extract-json", metavar="JSON",
        help=_tr("Treffer strukturiert mit filesystemPath und archiveMembers materialisieren",
                 "materialize a structured hit with filesystemPath and archiveMembers"),
    )
    parser.add_argument(
        "--extract-root", metavar=_tr("ORDNER", "DIR"),
        help=_tr("app-eigener Temp-Root für Materialisierung",
                 "application-owned temporary root directory for materialization"),
    )
    parser.add_argument(
        "--preview-request", metavar="JSON",
        help=_tr("begrenzte weitere Fundstelle eines einzelnen belegten Treffers laden",
                 "load a bounded additional occurrence of a single evidenced hit"),
    )
    parser.add_argument(
        "--snapshot-position-json", metavar="JSON",
        help=_tr(
            "begrenzten aktuellen Blattinhalt hashen und "
            "Inhaltsfundstelle als UTF-16-Bereich belegen",
            "hash bounded current leaf content and bind "
            "content match position as a UTF-16 range",
        ),
    )
    parser.add_argument(
        "--local-only", action="store_true",
        help=_tr(
            "nur lokal vorhandene Inhalte lesen (macOS 13+, Windows), Namen/Fakten bleiben suchbar",
            "read only locally available content (macOS 13+, Windows), names/facts remain searchable",
        ),
    )
    parser.add_argument(
        "--encoding", choices=("auto",) + tuple(TEXT_ENCODINGS),
        default="utf-8",
        help=_tr("Inhaltskodierung (Standard: utf-8); auto erkennt nur UTF-8-/UTF-16-BOM",
                 "content encoding (default: utf-8); auto detects UTF-8/UTF-16 BOM only"),
    )
    parser.add_argument(
        "--version", action="version",
        version="favenio " + __version__,
        help=_tr("Versionsnummer anzeigen und beenden",
                 "show program's version number and exit"),
    )
    # Optionen mit Wert dürfen zwischen Muster und Startpfaden stehen. Das
    # klassische parse_args() trennt bei nargs="*" auf älteren Python-
    # Versionen die Positionsargumente an einer solchen Option auf.
    #
    # Python 3.9 behandelt `--` in parse_intermixed_args() jedoch nicht
    # zuverlässig als Ende der Optionen: Ein folgendes Muster wie `-entwurf`
    # wird erneut als Option gelesen. Deshalb den Trenner selbst abnehmen und
    # alles dahinter ausdrücklich an die Positionsargumente hängen.
    parse_argv = list(sys.argv[1:] if argv is None else argv)
    if "--" in parse_argv:
        separator = parse_argv.index("--")
        positional_tail = parse_argv[separator + 1:]
        args = parser.parse_intermixed_args(parse_argv[:separator])
        positionals = []
        if args.pattern is not None:
            positionals = [args.pattern] + args.paths
        positionals.extend(positional_tail)
        args.pattern = positionals[0] if positionals else None
        args.paths = positionals[1:]
    else:
        args = parser.parse_intermixed_args(parse_argv)

    try:
        if WINDOWS and args.filter_results is not None and not filter_worker and argv is None:
            return run_windows_filter_worker(parse_argv, parser)
        with local_content_policy(args.local_only):
            return run_parsed(args, parser)
    except LocalContentPolicyError as error:
        parser.error(str(error))
    except Exception as error:
        print("%s%s" % (_error_prefix(),
                        _tr("unerwarteter Fehler, Suche unvollständig: %s: %s",
                            "unexpected error, search incomplete: %s: %s")
                        % (type(error).__name__, error)), file=sys.stderr)
        traceback.print_exc(file=sys.stderr)
        return 2


def run_windows_filter_worker(argv, parser):
    # Ein Timeout in Python kann einen blockierenden Windows-Datei- oder
    # Pipezugriff nicht unterbrechen. Der Kindprozess erbt die JSONL-Ströme,
    # damit Listen weder zwischengespeichert noch vollständig gepuffert werden.
    entry = ('import runpy, sys; sys.exit(runpy.run_path(sys.argv[1])'
             '["main"](sys.argv[2:], filter_worker=True))')
    command = [sys.executable, "-I", "-B", "-c", entry, os.path.abspath(__file__), *argv]
    handlers = install_termination_handlers()
    try:
        streams = (sys.stdin, sys.stdout, sys.stderr)
        creation_flags = 0 if any(stream.isatty() for stream in streams) else subprocess.CREATE_NO_WINDOW
        with subprocess.Popen(command, stdin=sys.stdin, stdout=sys.stdout, stderr=sys.stderr,
                              creationflags=creation_flags) as process:
            try:
                return process.wait(timeout=RESULT_FILTER_SECONDS + 2)
            except subprocess.TimeoutExpired:
                parser.error(_tr("Ansichtsfilter überschreitet sein Zeitbudget",
                                 "result filter exceeded its time budget"))
            finally:
                if process.poll() is None:
                    process.kill()
    finally:
        restore_termination_handlers(handlers)


def read_cli_dates(args, parser):
    try:
        date_resolver = DateRangeResolver(args.date_reference_time, args.date_resolution_json)
        if args.date_ranges_json is not None:
            document = date_json(args.date_ranges_json)
            if (not isinstance(document, dict) or set(document) != {"schemaVersion", "ranges"}
                    or not has_schema_version(document, (1,))
                    or not isinstance(document["ranges"], dict) or not document["ranges"]
                    or not set(document["ranges"]).issubset({"modified", "created"})):
                raise ValueError(_tr("Datumsfilter brauchen schemaVersion 1 und modified/created unter ranges",
                                     "date filters require schemaVersion 1 and modified/created under ranges"))
            for field, spec in document["ranges"].items():
                if not isinstance(spec, dict) or spec.get("kind") not in ("relative", "fixed"):
                    raise ValueError(_tr("Datumsfilter speichern nur relative oder feste Bereiche",
                                         "date filters only store relative or fixed ranges"))
                if getattr(args, field + "_from") is not None or getattr(args, field + "_to") is not None:
                    raise ValueError(_tr("Kalenderbereich und rohe ISO-Grenzen desselben Felds schließen sich aus",
                                         "calendar range and raw ISO bounds for the same field are mutually exclusive"))
                entry = date_resolver.resolve(spec, field)
                setattr(args, field + "_from", entry["lowerEpoch"])
                setattr(args, field + "_to", entry["upperEpoch"])
    except (ValueError, argparse.ArgumentTypeError, OverflowError, OSError, RecursionError) as err:
        parser.error(_tr("Datumsbereich: %s", "date range: %s") % err)
    return date_resolver


def finish_cli_dates(date_resolver, parser):
    try:
        date_resolver.finish()
    except ValueError as error:
        parser.error(_tr("Datumsbereich: %s", "date range: %s") % error)


def write_criteria_validation(date_resolver):
    result = {"type": "validation", "schemaVersion": 1, "valid": True}
    if date_resolver.entries:
        result["dateResolution"] = date_resolver.snapshot()
    write_result([json.dumps(result)])
    return 0


def run_compare_folders(args, parser):
    if not args.json:
        parser.error(_tr("--compare-folders braucht --json", "--compare-folders requires --json"))
    try:
        return FolderComparison(args.local_only).run(args.compare_folders)
    except (OutputClosed, BrokenPipeError):
        discard_closed_output()
        return 0


def run_duplicate_check(args, parser):
    try:
        return check_duplicate_file(args.duplicates_file, args.local_only)
    except (ValueError, UnicodeError, OSError, ArchiveReadError, RecursionError) as error:
        parser.error(_tr("Dublettenauftrag: %s", "duplicate request: %s") % error)


def run_date_resolution(args, parser):
    date_resolver = read_cli_dates(args, parser)
    try:
        date_resolver.resolve(date_json(args.resolve_date_range), "preview")
    except (ValueError, argparse.ArgumentTypeError, OverflowError, OSError, RecursionError) as error:
        parser.error(_tr("Datumsbereich: %s", "date range: %s") % error)
    write_result([json.dumps({"type": "dateResolution", "value": date_resolver.snapshot()}, ensure_ascii=True)])
    return 0


def run_result_filter(args, parser):
    if args.criteria_json is None and args.criteria_file is None:
        parser.error(_tr("Ansichtsfilter braucht --criteria-json oder --criteria-file",
                         "result filter requires --criteria-json or --criteria-file"))
    if args.filter_results == "-" and args.criteria_file == "-":
        parser.error(_tr("Kriterien und Trefferliste können nicht zugleich stdin lesen",
                         "criteria and hit list cannot both read stdin"))
    date_resolver = read_cli_dates(args, parser)
    try:
        query = read_criteria_query(args.criteria_json, args.criteria_file, date_resolver)
        validate_result_filter(query)
        date_resolver.finish()
        if args.validate_result_filter:
            return write_criteria_validation(date_resolver)
        if date_resolver.entries:
            write_output(json.dumps({"type": "dateResolution", "value": date_resolver.snapshot()}), flush=True)
        return filter_result_file(args.filter_results, query, args.results_root)
    except (ValueError, OSError, UnicodeError, RecursionError, ArchiveReadError) as error:
        parser.error(_tr("Ansichtsfilter: %s", "result filter: %s") % error)


def run_preview_request(args, parser):
    try:
        if len(args.preview_request.encode("utf-8")) > PREVIEW_REQUEST_BYTES:
            raise ValueError(_tr("Nachladeauftrag ist größer als 128 KiB",
                                 "preview reload request exceeds 128 KiB"))
        result = load_content_preview(json.loads(args.preview_request), local_only=args.local_only)
    except (ValueError, OSError, UnicodeError, re.error, RecursionError) as error:
        parser.error(_tr("Nachladen: %s", "preview reload: %s") % error)
    if "filesystemPathBytes" in result:
        result = dict(type="hitV2", schemaVersion=2, hit=result)
    write_result([json.dumps(result, ensure_ascii=True)])
    return 0


def read_cli_criteria(args, parser, date_resolver):
    try:
        return read_criteria_query(args.criteria_json, args.criteria_file, date_resolver)
    except (ValueError, OSError, UnicodeError, RecursionError, ArchiveReadError) as error:
        parser.error(_tr("ungültige Kriterien: %s", "invalid criteria: %s") % error)


def validate_search_limits(args, parser):
    """Gemeinsam für Suchlauf und die Vorabprüfung des Filterdialogs."""
    for lower, upper in (("min_size", "max_size"), ("min_width", "max_width"),
                         ("min_height", "max_height"), ("modified_from", "modified_to"),
                         ("created_from", "created_to")):
        low, high = getattr(args, lower), getattr(args, upper)
        if low is not None and high is not None and low > high:
            parser.error(_tr("--%s ist größer als --%s", "--%s is greater than --%s")
                         % (lower.replace("_", "-"), upper.replace("_", "-")))


def run_bounds_validation(args, parser):
    date_resolver = read_cli_dates(args, parser)
    validate_search_limits(args, parser)
    finish_cli_dates(date_resolver, parser)
    return write_criteria_validation(date_resolver)


def run_criteria_validation(args, parser):
    if args.criteria_json is None and args.criteria_file is None:
        parser.error(_tr("--validate-criteria braucht --criteria-json oder --criteria-file",
                         "--validate-criteria requires --criteria-json or --criteria-file"))
    date_resolver = read_cli_dates(args, parser)
    read_cli_criteria(args, parser, date_resolver)
    finish_cli_dates(date_resolver, parser)
    return write_criteria_validation(date_resolver)


def run_snapshot_position(args, parser):
    try:
        record = json.loads(args.snapshot_position_json)
        if args.encoding != "utf-8" and isinstance(record, dict):
            if "encoding" in record and record["encoding"] != args.encoding:
                raise ValueError(_tr("widersprüchliche Textkodierung im Positionsauftrag",
                                     "conflicting text encoding in position request"))
            record["encoding"] = args.encoding
        position = snapshot_position(record, local_only=args.local_only)
    except (ValueError, OSError, ArchiveReadError, re.error, OverflowError) as error:
        parser.error(_tr("Positionsprüfung fehlgeschlagen: %s",
                         "position check failed: %s") % error)
    write_result([json.dumps(position, ensure_ascii=True, sort_keys=True)])
    return 0


def run_extraction(args, parser):
    extract_options = {
        "max_archive_member_bytes": args.max_archive_member_bytes,
        "max_archive_total_bytes": args.max_archive_total_bytes,
        "max_archive_ratio": args.max_archive_ratio,
        "materialization_root": args.extract_root,
        "local_only": args.local_only,
    }
    if args.extract is not None:
        return extract_result(args.extract, **extract_options)
    try:
        record = unwrap_hit(json.loads(args.extract_json))
        filesystem_path = hit_filesystem_path(record)
        archive_members = record.get("archiveMembers", [])
        archive_member_bytes = record.get("archiveMemberBytes")
        if not isinstance(filesystem_path, str) \
                or not isinstance(archive_members, list) \
                or not all(isinstance(item, str)
                           for item in archive_members) \
                or (archive_member_bytes is not None
                    and (not isinstance(archive_member_bytes, list)
                         or not all(isinstance(item, str)
                                    for item in archive_member_bytes))):
            raise ValueError(_tr("ungültige Feldtypen", "invalid field types"))
    except (KeyError, TypeError, ValueError) as err:
        print("%s%s" % (_error_prefix(),
                        _tr("ungültiger strukturierter Treffer: %s",
                            "invalid structured hit: %s") % err),
              file=sys.stderr)
        return 2
    return extract_result(filesystem_path=filesystem_path,
                          archive_members=archive_members,
                          archive_member_bytes=archive_member_bytes,
                          **extract_options)


def run_metadata_field_listing(args, parser):
    write_result(METADATA_TEXT_FIELDS)
    return 0


CRITERIA_ARGUMENTS = frozenset({"criteria_json", "criteria_file", "json",
                                "date_reference_time", "date_resolution_json"})
EXTRACTION_ARGUMENTS = frozenset({"extract_root", "local_only", "max_archive_member_bytes",
                                  "max_archive_total_bytes", "max_archive_ratio"})
CLI_MODES = {
    "compare_folders": (run_compare_folders, {"local_only", "json"}),
    "duplicates_file": (run_duplicate_check, {"local_only", "json"}),
    "resolve_date_range": (run_date_resolution, {"date_reference_time"}),
    "filter_results": (run_result_filter, CRITERIA_ARGUMENTS | {"results_root"}),
    "validate_result_filter": (run_result_filter, CRITERIA_ARGUMENTS),
    "preview_request": (run_preview_request, {"local_only", "json", "json_path_bytes"}),
    "validate_bounds": (run_bounds_validation, {"min_size", "max_size", "min_width", "max_width",
                                                "min_height", "max_height", "modified_from", "modified_to",
                                                "created_from", "created_to", "date_ranges_json", "date_reference_time"}),
    "validate_criteria": (run_criteria_validation, CRITERIA_ARGUMENTS | {"date_ranges_json", "local_only"}),
    "snapshot_position_json": (run_snapshot_position, {"encoding", "local_only", "json"}),
    "extract": (run_extraction, EXTRACTION_ARGUMENTS),
    "extract_json": (run_extraction, EXTRACTION_ARGUMENTS),
    "list_metadata_fields": (run_metadata_field_listing, set()),
}


def run_parsed(args, parser):
    if args.json_path_bytes and not args.json:
        parser.error(_tr("--json-path-bytes benötigt --json",
                         "--json-path-bytes requires --json"))

    # Ein ausdrücklich angegebener Standardwert bleibt wie bisher neutral.
    changed = [name for name, value in vars(args).items() if value != parser.get_default(name)]
    selected = [name for name in CLI_MODES if name in changed]
    if len(selected) > 1:
        parser.error(_tr("Betriebsarten schließen sich aus: %s",
                         "modes are mutually exclusive: %s") % ", ".join(map(cli_option, selected)))
    if selected:
        mode, = selected
        handler, allowed = CLI_MODES[mode]
        incompatible = [cli_option(name) for name in changed if name != mode and name not in allowed]
        if incompatible:
            parser.error(_tr("%s kann nicht mit %s kombiniert werden",
                             "%s cannot be combined with %s") %
                         (cli_option(mode), ", ".join(incompatible)))
        return handler(args, parser)

    if args.results_root is not None:
        parser.error(_tr("--results-root braucht --filter-results",
                         "--results-root requires --filter-results"))
    if args.extract_root is not None:
        parser.error(_tr("--extract-root braucht --extract oder --extract-json",
                         "--extract-root requires --extract or --extract-json"))
    return run_search(args, parser)


def cli_option(name):
    if name in ("pattern", "paths"):
        return name.upper()
    return "--" + name.replace("_", "-")


def run_search(args, parser):
    if args.content_preview and not args.json:
        parser.error(_tr("--content-preview braucht --json",
                         "--content-preview requires --json"))
    if args.finder_metadata and not args.json:
        parser.error(_tr("--finder-metadata braucht --json",
                         "--finder-metadata requires --json"))
    if args.quick_pause_after is not None and not (
            args.search_report and 0 <= args.quick_pause_after <= 3600):
        parser.error(_tr("--quick-pause-after braucht --search-report und 0 bis 3600 Sekunden",
                         "--quick-pause-after requires --search-report and 0 to 3600 seconds"))
    if args.search_report and not args.json:
        parser.error(_tr("--search-report braucht --json",
                         "--search-report requires --json"))
    metadata_mode = args.metadata or bool(args.metadata_field)
    if args.fuzzy_name:
        if args.regex or args.exact or args.content or args.document_text or metadata_mode:
            parser.error(_tr("--fuzzy-name braucht Namenssuche ohne --regex oder --exact",
                             "--fuzzy-name requires name search without --regex or --exact"))
        # Windows übergibt den Suchtext ausschließlich mit --term und die
        # Ordner als Bytepfade. Der erste Begriff wird unten zum Muster.
        if not args.pattern and not args.term:
            parser.error(_tr("--fuzzy-name braucht ein Namensmuster oder --term",
                             "--fuzzy-name requires a name pattern or --term"))
    date_resolver = read_cli_dates(args, parser)
    has_criteria = args.criteria_json is not None or args.criteria_file is not None
    criteria_query = read_cli_criteria(args, parser, date_resolver) if has_criteria else None
    finish_cli_dates(date_resolver, parser)

    dimension_limits = {
        "min_width": args.min_width, "max_width": args.max_width,
        "min_height": args.min_height, "max_height": args.max_height,
    }
    wants_dimensions = any(value is not None
                           for value in dimension_limits.values())
    fact_limits = {
        "min_size": args.min_size, "max_size": args.max_size,
        "modified_from": args.modified_from, "modified_to": args.modified_to,
        "created_from": args.created_from, "created_to": args.created_to,
    }
    wants_filters = wants_dimensions or any(value is not None
                                            for value in fact_limits.values())
    validate_search_limits(args, parser)
    # Dieselbe Beförderung gilt mit --term: `--content --term x ~/Docs`
    # nennt seinen Begriff über die Option, das Positionsargument ist der
    # Startpfad.
    if (args.term or (not args.fuzzy_name and (wants_filters or has_criteria))) and args.pattern \
            and search_path_exists(args.pattern, args.local_only) \
            and all(search_path_exists(path, args.local_only) for path in args.paths):
        # `favenio.py --min-width 1000 ~/Bilder`: Das erste Positions-
        # argument ist ein Pfad, kein Muster. Das gilt auch für MEHRERE
        # Ordner — vorher griff die Regel nur bei genau einem Argument,
        # und `--min-width 100 dirA dirB` las dirA still als Namensmuster:
        # Beide Ordner einzeln lieferten Treffer, zusammen kam Exit 1 und
        # keine Zeile. Befördert wird nur, wenn ALLE Positionsargumente
        # als Pfad existieren; wer nach einem Namen sucht, der zufällig
        # auch ein Pfad ist, hat dann weiterhin ein Argument, das keiner
        # ist.
        args.paths = [args.pattern] + list(args.paths)
        args.pattern = None
    if not args.pattern and not wants_filters and not args.term and not has_criteria:
        # parser.error() gibt die Usage aus und beendet mit Exit-Code 2.
        parser.error(_tr("PATTERN fehlt (oder --extract verwenden)",
                         "PATTERN is missing (or use --extract)"))

    if sum((args.content, metadata_mode, args.document_text)) > 1:
        parser.error(_tr("--content, --document-text und --metadata schließen sich aus",
                         "--content, --document-text, and --metadata are mutually exclusive"))
    # Ausschlüsse werden immer RELATIV zur Such- oder Archivwurzel
    # verglichen. Ein absolutes Muster träfe deshalb nie — lieber sofort
    # sagen als still nichts ausschließen. Ein Muster ohne Rest (`/`,
    # `./`, "") ebenso.
    for pattern in args.exclude:
        if pattern.startswith("/") or (WINDOWS and (ntpath.splitdrive(pattern)[0] or pattern.startswith("\\"))):
            parser.error(_tr("--exclude %r: Muster gelten relativ zur Such- "
                             "oder Archivwurzel, nicht absolut",
                             "--exclude %r: patterns are relative to the search "
                             "or archive root, not absolute") % pattern)
        if not Exclusions.normalize_pattern(pattern)[0]:
            parser.error(_tr("--exclude %r: leeres Muster",
                             "--exclude %r: empty pattern") % pattern)
    # Mehrwortsuche: PATTERN und jedes --term sind Begriffe, die ALLE
    # zutreffen müssen. Ohne PATTERN wird der erste --term zum Muster; ein
    # leerer Begriff ist ein Fehler (er träfe alles und sagte nichts), ein
    # doppelter zählt einmal — die Reihenfolge bleibt.
    if any(term == "" for term in args.term):
        parser.error(_tr("--term darf nicht leer sein", "--term must not be empty"))
    terms = []
    for term in ([args.pattern] if args.pattern else []) + args.term:
        if term not in terms:
            terms.append(term)
    if terms and not args.pattern:
        args.pattern = terms[0]
    if (args.exact and len(terms) > 1 and not args.content and not args.document_text
            and not metadata_mode and not args.regex):
        # Nur widersprüchliche WÖRTLICHE Namen schließen sich sicher aus.
        # Globs/Regexe können denselben ganzen Namen treffen, und ohne
        # Groß-/Kleinschreibung sind auch beide.txt und BEIDE.TXT identisch.
        literal_names = {unicodedata.normalize("NFC", term) if args.case_sensitive else unicodedata.normalize("NFC", term).lower()
                         for term in terms if args.literal_wildcards
                         or not any(char in term for char in "*?[")}
        if len(literal_names) > 1:
            parser.error(_tr("--exact mit mehreren Begriffen enthält "
                             "widersprüchliche wörtliche Namen; --exact "
                             "weglassen oder --content nutzen",
                             "--exact with multiple terms contains conflicting "
                             "literal names; omit --exact or use --content"))
    if not args.pattern and (args.content or metadata_mode or (args.document_text and not has_criteria)):
        # Ohne Muster läuft die Suche ganz ohne Textkriterium (nur die
        # Maß-/Faktengrenzen zählen). --content und --metadata sagen, WOGEGEN das
        # Muster läuft, und sind dann eine widersprüchliche Angabe. Früher
        # sprang hier ein künstliches "*" ein: Mit --regex war das ein
        # ungültiger Ausdruck (Exit 2), mit --metadata ein stiller Filter
        # auf Dateien, die überhaupt Metadaten tragen.
        parser.error(_tr("--content, --document-text und --metadata brauchen ein PATTERN (Dokumenttext auch mit Kriterien)",
                         "--content, --document-text, and --metadata require a PATTERN (document text also works with criteria)"))
    exiftool_path = find_exiftool()
    if (metadata_mode or (criteria_query is not None and criteria_query.metadata_fields)) and exiftool_path is None:
        request = (_tr("--metadata braucht", "--metadata requires")
                   if metadata_mode else
                   _tr("Metadatenkriterien brauchen", "metadata criteria require"))
        installation_hint = (_tr("z. B. `brew install exiftool`", "e.g. `brew install exiftool`")
                             if sys.platform == "darwin" else
                             _tr("ExifTool-Systempaket installieren", "install the system ExifTool package"))
        print(_error_prefix() + _tr(
              "%s exiftool, das nicht gefunden wurde (%s). Die Maßfilter kommen ohne aus.",
              "%s exiftool, which was not found (%s). Dimension filters work without it.")
              % (request, installation_hint), file=sys.stderr)
        return 2

    # argparse setzt den Default für nargs="*" nur, wenn GAR NICHTS kommt —
    # deshalb hier noch einmal absichern.
    paths = args.paths if args.paths else ["."]
    if args.search_roots_bytes is not None:
        try:
            values = json.loads(args.search_roots_bytes)
            if not isinstance(values, list) or not 1 <= len(values) <= 16:
                raise ValueError(_tr("16 absolute Bytepfade sind erlaubt",
                                     "up to 16 absolute byte paths are allowed"))
            raw_paths = [base64.b64decode(value, validate=True) for value in values]
            paths = [os.fsdecode(raw) for raw in raw_paths]
            if (any(not absolute_filesystem_path(path) or len(raw) > 4096
                    or os.fsencode(path) != raw or base64.b64encode(raw).decode("ascii") != value
                    for path, raw, value in zip(paths, raw_paths, values))
                    or len(set(raw_paths)) != len(raw_paths)):
                raise ValueError(_tr("ungültiger oder doppelter Bytepfad",
                                     "invalid or duplicate byte path"))
        except (TypeError, ValueError, UnicodeError) as error:
            parser.error("--search-roots-bytes: " + str(error))

    try:
        # Ohne Muster gibt es kein Textkriterium; Search kommt mit None aus.
        matcher = None
        extra_matchers = []
        if args.pattern:
            matchers = []
            for term in terms:
                if args.fuzzy_name:
                    try:
                        built = build_fuzzy_name_matcher(term, args.case_sensitive)
                    except ValueError as error:
                        parser.error(str(error))
                else:
                    built = build_matcher(term, args.regex, args.case_sensitive,
                                          exact=args.exact,
                                          literal_wildcards=args.literal_wildcards,
                                          text_wildcards=args.content or args.document_text or metadata_mode)
                built.term = term      # Klartext für die Belege
                matchers.append(built)
            matcher, extra_matchers = matchers[0], matchers[1:]
    except (re.error, OverflowError) as err:
        print("%s%s" % (_error_prefix(),
                        _tr("ungültiger regulärer Ausdruck: %s",
                            "invalid regular expression: %s") % err),
              file=sys.stderr)
        return 2

    # Der Vortest greift nur bei der Inhaltssuche; bei der Namenssuche gibt es
    # keine Zeilen zu zählen und damit nichts zu sparen.
    content_probe = None
    if args.content:
        content_probe = build_content_probe(terms, args.regex,
                                            args.case_sensitive,
                                            args.literal_wildcards,
                                            text_wildcards=True, text_encoding=args.encoding)

    archive_depth = 0 if args.no_archives else args.archive_depth
    report = None
    if args.search_report:
        configuration = dict(vars(args))
        configuration["term"] = terms[1:]
        configuration["paths"] = paths
        configuration["criteria"] = getattr(criteria_query, "document", None)
        configuration["effectiveArchiveDepth"] = archive_depth
        configuration["fixedLimits"] = {"lineCharacters": MAX_LINE_CHARS,
                                      "archiveListingBytes": MAX_ARCHIVE_LISTING_BYTES,
                                      "tarMembers": MAX_TAR_MEMBERS,
                                      "documentBytes": DOCUMENT_BYTES, "documentPages": DOCUMENT_PAGES,
                                      "documentTextBytes": DOCUMENT_TEXT_BYTES,
                                      "documentPageBytes": DOCUMENT_PAGE_BYTES,
                                      "documentSeconds": DOCUMENT_SECONDS,
                                      "pdfOCRPages": PDF_OCR_PAGES, "pdfOCRRenderedPages": PDF_OCR_RENDERED_PAGES,
                                      "pdfOCRDPI": PDF_OCR_DPI, "pdfOCRRenderPixels": PDF_OCR_RENDER_PIXELS,
                                      "pdfOCRTotalRenderPixels": PDF_OCR_TOTAL_RENDER_PIXELS, "pdfOCRRenderEdge": PDF_OCR_RENDER_EDGE,
                                      "pdfOCRSeconds": PDF_OCR_SECONDS,
                                      "ocrLanguages": ["de-DE", "en-US"], "ocrPixels": OCR_PIXELS,
                                      "ocrEdge": OCR_EDGE, "ocrBlocks": OCR_BLOCKS, "ocrTextBytes": OCR_TEXT_BYTES,
                                      "ocrMinimumConfidence": None if WINDOWS else OCR_MINIMUM_CONFIDENCE,
                                      "ocrMinimumTextHeight": VISION_MINIMUM_TEXT_HEIGHT,
                                      "ocrMaximumBitDepth": VISION_MAXIMUM_BIT_DEPTH, "ocrColorModels": ["RGB", "Gray"],
                                      "docxParts": DOCUMENT_PARTS, "docxParagraphs": DOCUMENT_PARAGRAPHS,
                                      "docxParagraphBytes": DOCUMENT_PARAGRAPH_BYTES,
                                      "docxXMLBytes": DOCUMENT_XML_BYTES, "docxTotalXMLBytes": DOCUMENT_TOTAL_XML_BYTES,
                                      "docxMetadataBytes": DOCUMENT_METADATA_BYTES, "docxZIPEntries": DOCUMENT_ZIP_ENTRIES,
                                      "docxCatalogBytes": DOCUMENT_CATALOG_BYTES, "docxXMLDepth": DOCUMENT_XML_DEPTH,
                                      "docxExcluded": ["comments", "deletedChanges", "fieldInstructions", "noteSeparators", "textBoxes"],
                                      "packageParts": DOCUMENT_PARTS, "packageParagraphs": DOCUMENT_PARAGRAPHS,
                                      "packageParagraphBytes": DOCUMENT_PARAGRAPH_BYTES,
                                      "packageXMLBytes": DOCUMENT_XML_BYTES, "packageTotalXMLBytes": DOCUMENT_TOTAL_XML_BYTES,
                                      "packageMetadataBytes": DOCUMENT_METADATA_BYTES, "packageZIPEntries": DOCUMENT_ZIP_ENTRIES,
                                      "packageCatalogBytes": DOCUMENT_CATALOG_BYTES, "packageXMLDepth": DOCUMENT_XML_DEPTH,
                                      "odtExcluded": ["annotations", "trackedChanges", "notes", "indexes", "drawingObjects", "headersFooters"],
                                      "epubExcluded": ["navigation", "nonLinearSpine", "head", "scripts", "styles", "hidden", "embeddedObjects"],
                                      "epubRendition": "firstPackage", "epubWhitespace": "collapseASCIIExceptPre",
                                      "xlsxSheets": DOCUMENT_PARTS, "xlsxCells": XLSX_CELLS,
                                      "xlsxSharedStrings": XLSX_SHARED_STRINGS, "xlsxSharedTextBytes": XLSX_SHARED_TEXT_BYTES,
                                      "xlsxFormulaPolicy": "storedResultsOnly", "xlsxNumberPolicy": "unformattedStoredValues",
                                      "xlsxHidden": "included", "xlsxExcluded": ["formulaText", "comments", "drawings", "charts", "phoneticGuides"],
                                      "xlsxValueKinds": list(XLSXTextReader.VALUE_KINDS),
                                      "pptxSlides": PPTX_SLIDES, "pptxNotes": 0, "pptxObjects": PPTX_OBJECTS,
                                      "pptxTableCells": PPTX_TABLE_CELLS, "pptxTableRows": PPTX_TABLE_ROWS, "pptxHidden": "included",
                                      "pptxOrder": "presentationThenShapeTreeXML",
                                      "pptxExcluded": ["notes", "masters", "layouts", "comments", "fields", "charts", "embeddedObjects", "alternateContent"] + ([] if args.pptx_ocr else ["imageOCR"]),
                                      "pptxOCRImages": PPTX_OCR_IMAGES, "pptxOCRImageBytes": PPTX_OCR_IMAGE_BYTES,
                                      "pptxOCRTotalBytes": PPTX_OCR_TOTAL_BYTES, "pptxOCRSeconds": PPTX_OCR_SECONDS}
        report = SearchReport(configuration, date_resolver.snapshot() if date_resolver.entries else None)
    search = Search(matcher, args.content, archive_depth, args.json,
                    progress=args.progress, only=args.only,
                    include_hidden=args.hidden, max_depth=args.max_depth,
                    exclusions=args.exclude,
                    max_archive_member_bytes=args.max_archive_member_bytes,
                    max_archive_total_bytes=args.max_archive_total_bytes,
                    max_archive_ratio=args.max_archive_ratio,
                    content_probe=content_probe,
                    metadata_mode=metadata_mode,
                    metadata_fields=args.metadata_field or None,
                    exiftool_path=exiftool_path, extra_matchers=extra_matchers,
                    criteria_query=criteria_query, text_encoding=args.encoding,
                    content_preview=args.content_preview, search_report=report, document_mode=args.document_text,
                    include_finder_metadata=args.finder_metadata, local_only=args.local_only, ocr=args.ocr, pdf_ocr=args.pdf_ocr, pptx_ocr=args.pptx_ocr, json_path_bytes=args.json_path_bytes,
                    **dimension_limits, **fact_limits)

    # Erst alle Startpfade prüfen, dann suchen: sonst stünden bei mehreren
    # Pfaden schon Treffer auf stdout, bevor ein späterer Pfad den Fehler
    # auslöst.
    unavailable_paths = {}
    offline_paths = {}
    for path in paths:
        if args.local_only:
            if WINDOWS:
                reason, exists, entry = windows_path_status(path)
                if reason and exists is not False:
                    facts = windows_offline_facts(entry) if entry is not None else None
                    if facts is None:
                        unavailable_paths[path] = reason
                    else:
                        offline_paths[path] = facts
                    continue
            try:
                os.stat(path)
            except OSError as error:
                if error.errno != errno.ENOENT:
                    unavailable_paths[path] = report_error_reason(error)
                    continue
        if not search_path_exists(path, args.local_only):
            print("%s%s" % (_error_prefix(),
                            _tr("Pfad existiert nicht: %s",
                                "path does not exist: %s") % path),
                  file=sys.stderr)
            return 2
    if args.quick_pause_after is not None:
        search.quick_deadline = time.monotonic() + args.quick_pause_after
    previous_handlers = install_termination_handlers()
    report_state = "failed"
    try:
        if report is not None:
            report.emit(force=True)
        for path in paths:
            if path in unavailable_paths:
                reason = unavailable_paths[path]
                search.report_warning(_tr("%s: Suchbereich unter lokaler Lesepolitik nicht zugänglich",
                                          "%s: search scope is not accessible under local-only policy") % path,
                                      reason=reason, path=path)
            elif path in offline_paths:
                search.search_path(path, offline_facts=offline_paths[path])
            else:
                search.search_path(path)
        # Innerhalb des try leeren: Steckt der letzte Treffer noch im
        # Puffer, scheiterte sonst erst das Leeren beim Interpreter-Ende —
        # mit „Exception ignored" auf stderr und Status 120.
        sys.stdout.flush()
        report_state = "finished"
    except (SystemExit, KeyboardInterrupt):
        report_state = "cancelled"
        raise
    except (OutputClosed, BrokenPipeError):
        # Der Leser hat genug (`| head -1`, auch `2>&1 | head -1`). Wie
        # grep: kein Fehler, der Status sagt weiter, ob es Treffer gab.
        # stdout und stderr zeigen ab jetzt ins Leere, damit das Leeren der
        # Restpuffer beim Interpreter-Ende nicht noch einmal scheitert.
        discard_closed_output()
        return 0 if search.found_any else 1
    except Exception as err:            # noqa: BLE001 — siehe Kommentar
        # Ein unerwarteter Fehler MUSS als Fehler enden. Python beendet
        # sich sonst mit Status 1 — genau dem Status, den der Vertrag für
        # „keine Treffer" vergibt. Ein abgebrochener Lauf war damit von
        # einem leeren Ergebnis nicht unterscheidbar: Beide Apps zeigten
        # eine halbe Trefferliste als vollständiges Ergebnis an, ohne
        # jeden Hinweis. Erwartete Lesefehler einzelner Objekte fängt
        # dagegen weiter unten `evaluate()` ab und meldet sie als Warnung.
        #
        # Der Traceback bleibt erhalten und geht nach stderr: Er ist
        # Diagnose, und stdout muss parsebar bleiben.
        print("%s%s" % (_error_prefix(),
                        _tr("unerwarteter Fehler, Suche unvollständig: %s: %s",
                            "unexpected error, search incomplete: %s: %s")
                        % (type(err).__name__, err)), file=sys.stderr)
        traceback.print_exc(file=sys.stderr)
        return 2
    finally:
        search.close()
        restore_termination_handlers(previous_handlers)
        if report is not None:
            try:
                report.emit(report_state, force=True)
            except (OutputClosed, BrokenPipeError):
                discard_closed_output()

    return 0 if search.found_any else 1


if __name__ == "__main__":
    sys.exit(main())
