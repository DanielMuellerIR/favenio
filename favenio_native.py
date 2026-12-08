"""Optionale Rust-Bindungen für ASCII-Suche und XLSX-Zellprojektion."""

import codecs
import ctypes
from functools import lru_cache
import os
import re
import struct
import sys
import xml.parsers.expat


@lru_cache(maxsize=1)
def native_content_library():
    directory = os.path.dirname(os.path.realpath(__file__))
    if sys.platform == "darwin":
        if os.path.basename(directory) == "Resources":
            directory = os.path.join(os.path.dirname(directory), "Frameworks")
        suffix = ".dylib"
    elif sys.platform == "linux":
        suffix = ".so"
    else:
        return None
    try:
        return ctypes.CDLL(os.path.join(directory, "libfavenio_content" + suffix))
    except OSError:
        return None


@lru_cache(maxsize=1)
def ascii_content_functions():
    library = native_content_library()
    try:
        contains = library.favenio_ascii_contains_v1
        lines = library.favenio_ascii_lines_v1
    except AttributeError:
        return None
    arguments = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t,
                 ctypes.c_bool, ctypes.c_size_t]
    contains.argtypes = arguments
    contains.restype = ctypes.c_bool
    lines.argtypes = arguments + [ctypes.c_size_t]
    lines.restype = ctypes.c_uint64
    raw_lines = getattr(library, "favenio_archive_ascii_lines_v1", None)
    if raw_lines is not None:
        raw_lines.argtypes = lines.argtypes
        raw_lines.restype = ctypes.c_uint64
    many = getattr(library, "favenio_ascii_many_v1", None)
    if many is not None:
        many.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_size_t,
                         ctypes.POINTER(AsciiNeedle), ctypes.POINTER(ctypes.c_uint64),
                         ctypes.c_size_t, ctypes.c_bool, ctypes.c_uint32]
        many.restype = ctypes.c_int64
    return contains, lines, many, raw_lines


class AsciiContentLiteral:
    def __init__(self, needle, case_sensitive, sufficient):
        self.needle = (needle if case_sensitive else needle.lower()).encode("ascii")
        self.fold = not case_sensitive
        self.sufficient = sufficient
        # Ein seltenes Musterbyte verringert die Zahl der Kandidaten beim
        # Vergleich ohne Beachtung der Groß-/Kleinschreibung.
        frequency = b"zqxjkvbpygfwmucldrhsnioate"
        self.anchor = min(range(len(self.needle)), key=lambda index: frequency.find(self.needle[index]))

    @classmethod
    def for_needle(cls, needle, case_sensitive, sufficient=True):
        if 0 < len(needle) <= 4096 and needle.isascii() and needle.splitlines() == [needle]:
            return cls(needle, case_sensitive, sufficient)
        return None

    def contains(self, text):
        if (len(text) < 8192 or (not self.fold and len(self.needle) == 1)
                or not text.isascii() or (functions := ascii_content_functions()) is None):
            return None
        return functions[0](text.encode("ascii"), len(text), self.needle, len(self.needle),
                            self.fold, self.anchor)

    def lines(self, text, end):
        if not text.isascii():
            return None
        return self.byte_lines(text.encode("ascii"), end)

    def byte_lines(self, block, end, raw=False):
        functions = ascii_content_functions()
        if functions is None:
            return None
        scan = functions[3] if raw else functions[1]
        if scan is None:
            return None
        result = scan(block, len(block), self.needle, len(self.needle), self.fold, self.anchor, end)
        if result == 0xffffffffffffffff:
            return None
        return result >> 32, (result & 0xffffffff) - 1


class AsciiNeedle(ctypes.Structure):
    _fields_ = [("text", ctypes.c_char_p), ("size", ctypes.c_size_t), ("anchor", ctypes.c_size_t)]


class AsciiContentLiterals:
    def __init__(self, scan, literals):
        self.scan = scan
        self.count = len(literals)
        self.fold = literals[0].fold
        self.active = (1 << self.count) - 1
        self.literals = literals
        self.needles = None
        self.positions = None

    @classmethod
    def for_matchers(cls, matchers):
        if not 2 <= len(matchers) <= 32:
            return None
        literals = [getattr(matcher, "ascii_literal", None) for matcher in matchers]
        if (all(item is not None and item.sufficient and item.fold == literals[0].fold for item in literals)
                and (functions := ascii_content_functions()) is not None and functions[2] is not None):
            return cls(functions[2], literals)
        return None

    def lines(self, text, end):
        if not text.isascii():
            return None
        if self.needles is None:
            self.needles = (AsciiNeedle * self.count)(*(
                AsciiNeedle(item.needle, len(item.needle), item.anchor) for item in self.literals))
            self.positions = (ctypes.c_uint64 * self.count)()
        count = self.scan(text.encode("ascii"), len(text), end, self.needles,
                          self.positions, self.count, self.fold, self.active)
        if count < 0:
            return None
        return count, sorted((value >> 32, (value & 0xffffffff) - 1)
                             for value in self.positions if value)


class XlsxWorksheetBatch(ctypes.Structure):
    _fields_ = [("data", ctypes.c_void_p), ("size", ctypes.c_size_t), ("cells", ctypes.c_size_t)]


@lru_cache(maxsize=1)
def native_xlsx_functions():
    library = native_content_library()
    try:
        create = library.favenio_xlsx_sheet_new_v1
        read = library.favenio_xlsx_sheet_read_v1
        free = library.favenio_xlsx_sheet_free_v1
        expat = ctypes.CDLL("/usr/lib/libexpat.1.dylib" if sys.platform == "darwin" else "libexpat.so.1")
        expat.XML_ExpatVersion.restype = ctypes.c_char_p
        version = tuple(map(int, expat.XML_ExpatVersion().split(b"_")[-1].split(b".")))
        if version < xml.parsers.expat.version_info:
            return None
        symbols = ("ParserCreateNS", "ParserFree", "SetUserData", "SetElementHandler",
                   "SetCharacterDataHandler", "SetStartDoctypeDeclHandler", "Parse", "StopParser")
        api = (ctypes.c_void_p * len(symbols))(*(
            ctypes.cast(getattr(expat, "XML_" + name), ctypes.c_void_p) for name in symbols))
    except (AttributeError, OSError, ValueError):
        return None
    create.argtypes = [ctypes.POINTER(ctypes.c_void_p), ctypes.c_size_t, ctypes.c_size_t, ctypes.c_size_t]
    create.restype = ctypes.c_void_p
    read.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int, ctypes.c_int,
                     ctypes.POINTER(XlsxWorksheetBatch)]
    read.restype = ctypes.c_int
    free.argtypes = [ctypes.c_void_p]
    free.restype = None
    return expat, api, create, read, free


def native_xlsx_utf8(first):
    head = first.removeprefix(codecs.BOM_UTF8)
    if b"\0" in head[:4] or not head.lstrip().startswith(b"<"):
        return False
    if re.match(br"<\?xml(?:\s|\?>)", head):
        end = head.find(b"?>")
        if end < 0:
            return False
        encoding = re.search(br"\bencoding\s*=\s*['\"]([^'\"]+)", head[:end])
        return encoding is None or encoding[1].lower() == b"utf-8"
    return True


def native_xlsx_records(raw):
    layout = struct.Struct("<B4I")
    offset = 0
    while offset < len(raw):
        formula, *sizes = layout.unpack_from(raw, offset)
        offset += layout.size
        fields = []
        for size in sizes:
            if size == 0xffffffff:
                fields.append(None)
            else:
                fields.append(raw[offset:offset + size].decode("utf-8"))
                offset += size
        address, kind, value, text = fields
        yield dict(address=address, type=kind, formula=bool(formula),
                   value=None if value is None else (value,), text=None if text is None else (text,))
