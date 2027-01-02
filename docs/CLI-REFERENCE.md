# Favenio CLI Reference

[Favenio overview](../README.md) · [Deutsch](CLI-REFERENCE.de.md)

## Options

| Option | Effect |
|---|---|
| `--criteria-json JSON` | additional versioned AND/OR criteria tree for name, extension, relative path, content, media/Finder metadata, size, dates and dimensions |
| `--criteria-file FILE` | read that criteria tree from UTF-8 JSON; `-` reads stdin; maximum 64 KiB |
| `--validate-criteria` | validate the supplied criteria tree without searching the filesystem |
| `--compare-folders LEFT RIGHT --json` | compare the two trees by relative path, type and file bytes |
| `--duplicates-file JSON` | explicitly compare regular files and prepared archive-member contents from a schema-1/2 request; bounded JSONL progress and byte-verified groups; [contract](DUPLICATES.md) |
| `--filter-results JSONL` | filter known JSONL results with the criteria tree; `-` reads stdin; no source access |
| `--results-root FOLDER` | lexical root for relative file paths in the result filter |
| `--validate-result-filter` | validate criteria restricted to known result values |
| `-c`, `--content` | search file contents instead of names |
| `--document-text` | search text in PDF, DOCX, ODT, EPUB, XLSX and PPTX, with source locations and reading limits. PDF uses a platform-specific helper. See [document text](DOCUMENT_TEXT.md). |
| `-m`, `--metadata` | search the curated metadata text fields (keywords, title, description …) instead of names; needs `exiftool` |
| `--metadata-field TAG` | restrict `--metadata` to one field from the curated list (repeatable; implies `--metadata`) |
| `--finder-metadata` | capture Finder tags and comment for matching local objects; requires `--json` |
| `--local-only` | read only locally available contents on macOS 13+ and Windows (Favenio 0.76.0 or later); names/known facts remain searchable, skipped cloud contents are explained; see [local contents](LOCAL_CONTENT.md) |
| `--ocr` | opt in to local image OCR in document text mode. Requires macOS 13+ on Mac, Tesseract on Linux or a Windows OCR language model on Windows. [Limits and evidence](OCR.md). |
| `--pdf-ocr` | opt in to bounded local OCR of textless PDF pages, preserving text layers and page origins; [limits and coverage](PDF_OCR.md) |
| `--pptx-ocr` | opt in to local OCR of embedded PPTX images, with slide and picture evidence; [limits and coverage](DOCUMENT_TEXT.md#pptx-bild-ocr) |
| `--term TEXT` | an additional search term that must ALSO match (repeatable); same rules and same target as the pattern; AND across the whole file, not the same line (see below) |
| `--list-metadata-fields` | print the curated field list, one per line, and exit |
| `--min-size BYTES`, `--max-size BYTES` | inclusive file-size bounds; whole nonnegative bytes, optionally B/KiB/MiB/GiB/TiB |
| `--modified-from ISO`, `--modified-to ISO` | inclusive modification-time bounds; ISO datetime with `Z` or explicit offset |
| `--created-from ISO`, `--created-to ISO` | inclusive creation-time bounds; ISO datetime with `Z` or explicit offset |
| `--date-ranges-json JSON` | typed fixed or relative modification/creation calendar ranges; [contract](DATE_RANGES.md) |
| `--date-reference-time ISO` | explicit per-run reference datetime with Z/offset for calendar questions |
| `--date-resolution-json JSON` | reuse fully validated concrete bounds for continuation or later filter batches |
| `--resolve-date-range JSON` | resolve and inspect calendar ISO/epoch bounds without searching |
| `--min-width PX`, `--max-width PX` | only images at least / at most this wide (pixels) |
| `--min-height PX`, `--max-height PX` | only images at least / at most this tall (pixels); all four dimension filters are ANDed with the pattern, which may then be omitted |
| `-r`, `--regex` | interpret the pattern as a regular expression |
| `-s`, `--case-sensitive` | match case-sensitively |
| `-e`, `--exact` | pattern must match the WHOLE name (with `-r`: fullmatch; with `-c` per line) |
| `--fuzzy-name` | find similar file, folder and archive-member names within a small edit distance |
| `--literal-wildcards` | search wildcard characters literally; regex and exclusions are unaffected |
| `--max-depth N` | search only N directory levels deep (1 = directly in the start path, like `find -maxdepth`) |
| `--no-archives` | do not look inside archives; they stay ordinary files (see below) |
| `--archive-depth N` | nesting depth (0 = like `--no-archives`, default 1) |
| `--max-archive-member-bytes BYTES` | maximum uncompressed bytes read per archive member |
| `--max-archive-total-bytes BYTES` | maximum uncompressed archive bytes read per search |
| `--max-archive-ratio FACTOR` | maximum ZIP compression ratio (finite and positive) |
| `--only both\|files\|dirs` | limit hits to files, directories or both (default) |
| `--hidden` | include hidden (dot) files and directories |
| `--exclude GLOB` | exclude matching files and subtrees before opening or descending (repeatable; case-sensitive; see below) |
| `--encoding NAME` | content encoding: `utf-8` (default), `auto`, `utf-16-le`, `utf-16-be`, `windows-1252`, `iso-8859-1`, `mac-roman` |
| `--content-preview` | capture bounded original excerpts and highlight ranges in JSONL; requires `--json` |
| `--preview-request JSON` | load a bounded occurrence or extra context for one preview hit; see [contract](CONTENT_PREVIEW.md) |
| `--json` | JSONL output for scripts/agents (with `size` in bytes where the format states it) |
| `--json-path-bytes` | Versioned JSONL hit envelopes with lossless POSIX path bytes; requires `--json` |
| `--search-roots-bytes JSON` | Absolute POSIX search roots as a canonical Base64 JSON list; preserves paths that are not valid UTF-8 |
| `--quick-pause-after SECONDS` | With `--search-report`, pause once at the next safe reading boundary. Write ASCII `1` to stdin to continue. EOF cancels. |
| `--search-report` | with `--json`, emit bounded structured search reports; [contract](SEARCH_REPORT.md) |
| `--progress` | report where the search currently is (JSONL objects with `--json`, stderr otherwise) |
| `--extract HIT` | extract a hit path (`!/` notation) to a temp folder and print the usable path |
| `--extract-json JSON` | extract an unambiguous structured JSON hit |
| `--snapshot-position-json JSON` | hash a bounded current text leaf and verify a UTF-16 content position; contract in local search control |
| `--extract-root FOLDER` | temp root for extraction (used by the apps, which clean it up themselves) |
| `--version` | show version |

Exclusions use whole-name glob matching (`*`, `?`, `[abc]`), independently of
the search pattern and `--regex`, `--exact` or `--case-sensitive`. Quote them
in the shell. Without `/`, a pattern matches any whole path component:
`--exclude cache` skips every directory or file named `cache`, including its
contents, but keeps `mycache` and `Cache`. With `/`, it matches the complete
path relative to each start directory: `--exclude build/generated` skips that
subtree, but keeps `other/build/generated`. `*` can cross `/`, so
`--exclude 'build/*/cache'` also skips `build/a/b/cache`. `**` has no separate
meaning. A trailing `/` (as added by shell tab completion) and a leading `./`
are ignored: `--exclude build/` still means the path pattern `build`, and a
pattern that had a `/` stays a path pattern.

Each archive, including a nested archive, starts a new relative root for
these patterns. Parent paths are checked even when the archive lists no
separate directory entry. `./` components in archive paths are ignored for
matching. The literal `!` in an entry name remains part of that name;
`--exclude 'odd!/skip.txt'` matches that relative entry path, not a transition
between archives. Each of several start paths is independent. An explicitly
selected start directory remains the search root even when its own name
matches; an explicitly selected file is checked by its basename. Patterns are
always compared relative to that root, so an absolute pattern (leading `/`)
is rejected with exit code 2 instead of silently excluding nothing.

For example, `./favenio.py --exclude cache --exclude '*.zip' invoice ~/Documents`
skips cache subtrees and never opens the excluded ZIP files, including for
raw-byte content search. Exclusions remove the matching objects from results
as well. There are no default exclusion patterns; the existing `--hidden`
setting continues to control dot files and directories separately.

`--no-archives` (and `--archive-depth 0`) means **do not look inside**, not
**skip**. The file then counts as an ordinary file, so with `-c` its raw bytes
are searched. That is exactly what happens to a `.7z` when `bsdtar` is absent —
the reason Favenio does not look inside must not change the result, otherwise
whether a file is examined at all would depend on which tools happen to be
installed. In practice a hit on the container itself only appears when the text
really is in its raw bytes, i.e. for uncompressed (stored) entries. The same
holds one level down: an archive inside an archive that the remaining
`--archive-depth` no longer opens counts as an ordinary entry as well.

The extension is only a hint. When a file cannot be opened as the format its
extension promises, its first bytes decide:

- They carry **no** archive signature — the extension was simply ambiguous
  (`.key` is far more often a TLS key than a Keynote document). The file is an
  ordinary file, with no message.
- They carry the signature — the file is a **damaged archive**, e.g. an
  interrupted download. It is skipped with a warning on stderr instead of
  being searched as raw bytes: otherwise a stored (uncompressed) entry inside
  it produced a perfectly ordinary file hit, and nobody learned that the
  archive was broken.

Exception: a `.tar.gz`, `.tar.bz2`, `.tar.xz` or `.tar.zst` that holds no tar
is read as a single compressed file.

## Search modes — and how to find only `.md` files

By default, Favenio chooses the name matching rules from the pattern.

| Input | Mode | Finds |
|---|---|---|
| `note` | "contains" (default) | anything with the text **anywhere** in the name |
| `*.md` | glob/wildcards (`* ? [`) | **only** names ending exactly in `.md` |
| `invoice-\d{4}` with `-r` | regex | any pattern (`re.search`) |

This is why the input `.md` also finds `.mdi`, `.mdx` or `readme.md` — `.md`
does occur *somewhere* in those names. **To find only real `.md` files, search
for `*.md`.** The `*` switches to glob matching, which checks the **whole**
name. (If a *directory* ends in `.md`, additionally use `--only files` or
"Files only" in the GUI.) The regex `\.md$` is exactly equivalent.

In content and metadata searches, `*` works like fastra: **at least one
character within the same line**. `bla*blubb` also finds
`before bla between blubb after`, but neither `blablubb` nor terms on
separate lines. Other characters such as `?` and `[` are literal here.
`--exact` requires the whole line or metadata value.
In both apps, **“Literal *”** under “More Filters” disables all
wildcards (CLI: `--literal-wildcards`), including additional search terms.
Repeated stars work like one star; there is no multiline `**` search.
Regex and exclusion patterns are unaffected.

Normal name, content and metadata searches compare canonically equivalent
Unicode spellings using NFC, including literal and glob patterns. For example,
`Büro` also matches `Bu` followed by a combining diaeresis and `ro`.
Exclusions use the same canonical comparison and remain case-sensitive.
Regex patterns and their targets keep their original code points. Accents
are retained; compatibility characters are not folded. Display names, archive
name bytes and evidence remain original. Distinct archive entries remain
distinct even when their names look identical.

Streaming normalization keeps at most 65,536 unresolved characters. If a
combining sequence exceeds that limit in a fragmented line, its unchecked
remainder is reported and stays unknown, including under negation. Already
proved matches still count. Line numbers and UTF-16 line ranges refer to the
original content.

Directories can match a name search and known date facts; file-size,
dimension, embedded-media metadata and content filters cannot match directories. Finder criteria can match captured folder properties.

### Similar names

```bash
favenio.py --fuzzy-name proejkt ~/Documents
```

This finds names such as `Projekt.txt`. A name may differ by one
insertion, deletion, substitution or swap of adjacent characters. Terms
with 8 to 128 characters allow up to two edits. Each term needs at least
3 characters after Unicode NFC normalization and case conversion.
The comparison covers the whole leaf name. A pattern without an extension
also compares against the stem before the final extension.

Supply a positional pattern or at least one `--term`. All terms use the same
comparison and all must match. Wildcard characters are literal. With
`--case-sensitive`, case differences count as edits. `--regex`, `--exact`, `--content`,
`--document-text` and `--metadata` are incompatible with this option.

### Text encoding

Both apps offer **More Filters → Text encoding**, using the same global content
encoding as `--encoding`. It also applies to content conditions when the main
mode is name or metadata. Names and metadata values are unaffected.

The `utf-8` default preserves existing behavior, including a BOM in search
text. `auto` removes exactly one UTF-8 or UTF-16 BOM and uses UTF-8 without a
BOM. UTF-32 BOM is reported as unsupported. Select `utf-16-le` or `utf-16-be`
for UTF-16 without a BOM. These options remove a matching file BOM; an opposite
BOM is reported and remains unknown under negation. The explicit legacy choices
`windows-1252`, `iso-8859-1` and `mac-roman` decode the selected bytes without
BOM detection. No heuristic encoding detection is performed.

Example: `favenio --content --encoding=mac-roman 'Annual report for Cologne' folder`.
Invalid byte sequences are replaced for positive searches; they cannot prove
absence for a negative content condition. Exact editor positions require strict
decoding. JSONL and CSV carry the actual decoder as `contentEncoding` when
content was read. JSONL content evidence also preserves it. A decisive name
branch does not open content just to populate this field.

Old templates and recordings without the option retain UTF-8. A different choice
uses strict format 2, so older receivers reject the new option. Quick additionally
checks the main app's encoding capability. Nondefault encoding handoffs require
Fastra's `sourceSnapshotTextEncodings` capability; original bytes, decoded text
hash and original UTF-16 selection are confirmed independently.

### In-window content preview

On macOS, **Match Preview** is on at first launch. The main app and
Quick Search each remember their last setting. When preview is on at the
start of a search, Favenio captures the first match for each term or decisive
positive content condition.
Select a result to see its original excerpt and highlighted match, including
nested archive members and selected text encodings. Quick Look remains available
with the space bar. Enabling preview for older results offers an explicit
**Search Again with Preview** button instead of restarting the search silently.

Excerpts contain context within the matching line and remain bounded: 256
codepoints each, 2048 per result, up to 32 excerpts and 8 MiB of preview objects
per search. The usual early exit and archive budgets remain unchanged; searches
without preview keep the existing reader. Missing or changed sources clear the
preview and request a new search. Invalid decoding or an unprovable range is
explained without claiming an exact highlight. JSONL export, recordings and
Quick handoff preserve the excerpts. See [the preview contract](CONTENT_PREVIEW.md).
Choose a term or positive content condition in the preview, then use **Previous**,
**Next** or **More Context**. Navigation reads only the selected source again;
it starts no global search. Context includes up to three lines before and after
the match. Each request is limited to 64 MiB of rereading, three seconds in the
reader and five seconds including archive materialization. **Cancel**,
changing the selection or disabling preview stops that request. An explicit
limit message distinguishes an incomplete read from the end of the source.

### Several terms (`--term`)

Spaces never split the pattern: `alpha beta` is one phrase. To require
several terms, add each with `--term`:

```bash
favenio.py --content alpha --term beta --term 2026 ~/Documents
```

Every term follows the same rules as the pattern (contains / glob / `-r`
regex, `-s`, `-e`) and runs against the same target (name, `--content` or
`--metadata`). The terms are ANDed **across the whole file**: for content
they may sit on different lines, for metadata in different fields. Favenio evaluates regex patterns one line at a time: a lookahead can
require several terms on the same line; use `--term` for terms on different
lines. Duplicates count once; an empty `--term` is an error;
without a pattern the first `--term` becomes the pattern, and positional
arguments that all exist as paths are start paths. Cheap first: fixed terms
are probed in one pass before any line is counted, and the exact pass stops
when the last term is found; the content is not re-read per term.

In name mode, `--exact` allows overlapping glob or regex patterns, such as
`'*.txt' --term 'report*'`. Only conflicting literal names are rejected;
case-insensitive variants of the same literal name remain valid.

Evidence per term: `--json` adds `terms` — `[{"term": "alpha", "line": 1},
{"term": "beta", "line": 3}]` for content, `[{"term": …, "field": …,
"value": …}]` for metadata — while `line`, `field` and `value` keep
describing the first term. Text output prints all lines (`path:1,3`) or all
fields (`path:Keywords: Winter | Title: Alpen`). `--term` continues to require
all terms in the same target. Mixed targets and OR are available through the
criteria tree.

## PDF, DOCX, ODT, EPUB, XLSX and PPTX document text

Choose **Document Text** in the search-target menu, or use `favenio --document-text needle folder`.
This reads the PDF text layer, including compressed streams. **Content** / `--content` continues to search raw bytes.
The macOS apps ship a local PDFKit helper. On macOS, the CLI finds it in the app
bundle, at `.build/favenio-pdf` or on PATH. `FAVENIO_PDF_HELPER` can select an
executable or disable the helper with an empty value. Linux uses
[Poppler](LINUX.md#vorschau-und-plattformgrenzen), and Windows uses
[PDFium](WINDOWS.md#plattformgrenzen).

Python keeps all matching logic. Terms can occur on different pages; content criteria can combine with name, path and facts. Page evidence survives preview, on-demand navigation, JSONL and CSV exports. The platform’s PDF reader determines text and column order. Textless pages can use the separate opt-in `--pdf-ocr` described below. Encrypted or unreadable pages, textless pages without OCR, missing helpers and limits are explicit report reasons, not fully checked negative results.

Limits: 64 MiB PDF/materialization, five seconds per document, 512 requested pages, 256 KiB UTF-8 per page and 8 MiB extracted text per document; archive budgets also apply. The reader stops once a hit is proved. See [reader, position and helper contract](DOCUMENT_TEXT.md).

DOCX needs no PDF helper. Word text runs are joined; body text, tables, linked headers/footers and footnotes/endnotes carry part/paragraph evidence. Comments, deleted changes, field instructions, note separators and text boxes are excluded; insertions and displayed field results are included. XML tags and formatting attributes are not searchable text. Raw-content archive search remains separately available.

DOCX limits: 64 MiB package, five seconds, 64 text parts, 32768 paragraphs, 256 KiB UTF-8 per paragraph and 8 MiB total text. ZIP catalog, XML and existing archive budgets have additional caps. Missing/damaged parts or reached limits remain unknown under negation. Details and evidence contract: [document text](DOCUMENT_TEXT.md).

ODT document text joins spans and reads body/table paragraphs; annotations,
tracked-change records, notes, indexes and drawing objects are excluded. EPUB
follows container/OPF/spine order, joins inline HTML text and decodes entities;
navigation and non-linear auxiliary chapters, scripts and styles are excluded.
Both use the standard library and existing package/archive limits. Chapter/paragraph
locators survive preview, navigation, handoff and exports; CSV adds `documentChapter`.
See [projection, exclusions and limits](DOCUMENT_TEXT.md).


XLSX reads actual cells in workbook sheet order. Shared strings are resolved on
reference through a bounded cache; unused strings never become cell hits. Inline
and rich text runs are joined. Formulas contribute only explicitly labelled
stored results, which may be stale; formula text is excluded and numbers remain
unformatted stored values. Hidden sheets/cells are included, comments and drawings
are excluded. The CLI's text output shows the sheet name and cell address.
Preview, navigation and exports retain sheet names, cell addresses and value
kinds. See [XLSX projection and limits](DOCUMENT_TEXT.md).


PPTX follows presentation slide relationships and joins text runs in shapes and
tables. Evidence retains the slide, stored object ID, paragraph and table cell.
Hidden slides are included. Notes, masters/layouts, comments, fields, charts,
and embedded foreign objects are excluded. XML object order is used within a slide;
no visual reading order or PowerPoint calculation is promised. Existing package
limits apply, with 64 slides, 32768 objects/paragraphs and 131072 table cells/rows.
See [PPTX projection and locators](DOCUMENT_TEXT.md).

Choose **OCR embedded PPTX images** in document text mode, or
use `--document-text --pptx-ocr`, to find text in screenshots embedded on slides.
The preview marks recognized text and identifies the slide and picture.
[PPTX image OCR](DOCUMENT_TEXT.md#pptx-bild-ocr)

### Local image OCR

Choose **Document text** and enable **Image OCR in document text** in the extra
filters, or use `--document-text --ocr`. On macOS, the Vision helper extracts German and English text from single-frame
images within the documented limits. Linux uses Tesseract and Windows uses
Windows OCR. Python applies the same matching rules to each result. OCR is off by default. Preview, JSONL and CSV label recognized
text and approximate image regions. Recognition may miss or misread text;
negative content criteria therefore remain unknown. See [OCR](OCR.md).

Scan PDFs: opt in with `--document-text --pdf-ocr`. Existing text layers take precedence; only textless pages use bounded local OCR. Page/origin evidence, limits and partial coverage are described in [PDF OCR](PDF_OCR.md). Image OCR remains a separate option.

## Folder comparison

```bash
favenio.py --compare-folders ~/Documents/reference ~/Documents/copy --json
```

This one-shot command compares two directory trees by their exact relative
paths, including hidden entries. A regular file is equal when its bytes are
equal. Different sizes are enough to establish a difference. Matching
directory paths are equal as entries, and descendants have their own rows.
Empty directories also have a row. Dates, permissions, extended attributes
and contents inside archives do not enter the comparison. Symbolic links,
Windows junctions and special files are reported as errors without reading
their targets. Root paths must be free of symbolic-link components and `..`.
On macOS and Windows, add `--local-only` for the
[local-content policy](LOCAL_CONTENT.md).

Each JSONL object with `type: "folderComparison"` and `schemaVersion: 1`
contains `relativePath` and `relativePathBytes`. Paths use `/` as the
component separator. The Base64 field retains the exact filesystem bytes
encoded with Python's `os.fsencode()`, including bytes replaced for display.
`status` is `equal`, `different`, `leftOnly`, `rightOnly`, or `error`.
`left` and `right` are null when absent or unknown and otherwise contain
`kind` (`file`, `directory`, `symlink` or `other`) and, for files,
`size` in bytes. An error row adds `reason` and a localized `message`.

The closing `folderComparisonSummary` object has `schemaVersion: 1`,
`complete`, `counts` by status, and the total `readBytes` for both
sides. An aborted run adds `reason` and `message`. Exit 0 means the
trees compared equal, 1 means a complete comparison found differences,
and 2 means an error or incomplete comparison. Treat a stream without a
summary as incomplete.

The comparison makes no file writes. Its limits are 50,000 scanned
entries across both sides, 64 directory levels including root path
components, 16 MiB of emitted relative path bytes before encoding,
64 GiB of content reads across both sides, and 120 seconds. Windows
checks elapsed time between filesystem operations. The comparison checks
for changes during individual reads and traversals. The tree as a whole
is a live view, with no filesystem snapshot.

## Structured criteria

`--criteria-json` or `--criteria-file` adds a nested AND/OR tree for name,
extension, relative path, content, media/Finder metadata, size, dates and image dimensions.
Negation does not turn unavailable values into
matches. Existing search terms and filters also have to match; each tree has
its own matching options. A tree can be used without a search pattern.
JSONL hits additionally carry bounded `criteriaEvidence` with stable condition
IDs. See [the criteria contract](CRITERIA.md) for the schema, examples,
archive-root handling and limits. In both apps, **Additional Criteria →
Edit…** opens the graphical editor: `+` adds a condition, `⌥+` adds a
nested group, and **Add Group** offers the same operation. Each group
selects AND or OR. Apply accepts changes after the core validates them; Cancel
keeps the previous settings. Existing terms and filters still apply as well.
Quick passes the complete tree and selected hits to the main app. Templates and
recordings containing criteria use format 2; older files remain readable.

## Finder tags and comments

CLI criteria schema 3 adds `finderTags` and `finderComment`, separate from
embedded media metadata. `--finder-metadata --json` captures both properties
for matching local files and folders without Spotlight or exiftool. Missing,
unreadable and changed values remain unknown under negation. Both apps offer
**Finder tag** and **Finder comment** in the criteria editor and result filter.
Under **More Filters**, **Capture Finder properties** also captures both
properties for ordinary name searches. **Finder Properties** below the list
shows captured values and tag colors; the table header context menu offers
optional tag and comment columns. Showing a column enables capture for the next
search. Selecting a hit or filtering a recorded list uses captured values.

Finder questions use criteria schema 3 and configuration format 4; Finder
templates, Quick handoffs and recordings use format 5. Captured Finder values
also require the new format when the original question only searched names.
Calendar questions and their frozen bounds remain intact when combined with
Finder fields. Older receivers are rejected before applying the new data.
See [the Finder metadata contract](FINDER_METADATA.md).

## File size and date filters

`--min-size` and `--max-size` compare file sizes in bytes. Bounds are inclusive;
`--min-size 0 --max-size 0` finds empty files with a known size. Values are whole
nonnegative numbers, optionally followed by `B`, `KiB`, `MiB`, `GiB` or `TiB`:
`'2 MiB'` means 2 × 1024² bytes. Units are case-sensitive; decimal values and
ambiguous `KB`/`MB` are rejected. Directories have no file size for these
filters; `--only dirs` together with a size bound therefore yields no hits.

`--modified-from`/`--modified-to` filter modification times, and
`--created-from`/`--created-to` filter creation times. All bounds are inclusive
instants, not whole calendar days. An upper bound includes the whole second it
names (or the whole minute when given without seconds): `--modified-to
2024-01-01T23:59:59Z` keeps a file modified at 23:59:59.7; with explicit
fractional seconds the bound is exact. Use `YYYY-MM-DDTHH:MM[:SS[.ffffff]]` with
`Z` or an explicit `±HH:MM` offset, for example `2024-01-01T00:00:00Z` or
`2024-01-01T01:00+01:00`; these two values denote the same instant. Date-only
values and times without a zone are rejected. Up to six fractional-second
digits are supported, including with the macOS system Python. A lower bound
above its upper bound is an error.

Requested facts must be known and valid. ZIP and TAR entries provide sizes
and modification times from their catalogs; they have no creation time.
Invalid catalog dates are unknown and omitted from JSON results.
Single-compressed entries and entries read through bsdtar have no size or
timestamps in the current catalog. They fail a requested fact filter, and
Favenio does not inflate them just to discover a size. Local creation time
depends on the filesystem exposing it. Date filters also apply to directories
with known timestamps. A container's size or timestamp never decides whether
its archive entries qualify: Favenio still descends into an allowed archive,
and checks each entry's own facts.

All enabled filters are ANDed with the search pattern and each other. The
pattern may be omitted when any size, date or pixel-dimension filter is set;
multiple start paths remain supported. `--content` and `--metadata` still
require a pattern. For example:

```sh
./favenio.py --min-size '2 MiB' --max-size '10 MiB' ~/Documents
./favenio.py --modified-from 2024-01-01T00:00:00Z '*.pdf' ~/Documents ~/Downloads
```

File facts are read once per object for filtering and result output. Files
rejected by these cheap checks never reach image-header, metadata or content
readers; archive traversal remains independent as described above.

Calendar controls and relative date ranges (today, the last seven calendar days, this month) share an explicit run reference and time zone. Templates distinguish fixed bounds from ranges resolved at each new start. Actual bounds are retained in reports and recordings. See [date ranges](DATE_RANGES.md).

## Metadata and image size search

`--metadata` runs the pattern against a **curated list of text fields**
(keywords, title, description, comment, artist, album …; `--list-metadata-fields`
prints it). "All metadata" is useless as a search space: in a real mix of
images, PDFs and audio the most frequent fields are ICC profile noise, and the
user-relevant text sits in about fifteen fields. The list is one constant in
`favenio.py`, meant to be changed. Reading is done by the optional
[`exiftool`](https://exiftool.org) (`brew install exiftool`) in **one** process
per search (`-stay_open`), which costs well under a millisecond per image and
about 60 ms per PDF. Only files with a media extension are handed to it. A
metadata hit reports the field and value: in text output as
`path:Keywords: Winter`, in JSON as `field` and `value`. Entries inside
archives and directories cannot satisfy a metadata search.

The four dimension filters `--min-width`, `--max-width`, `--min-height` and
`--max-height` always apply **in addition** (AND) to the pattern, whichever mode
it runs in — `--metadata Winter --min-width 1000` finds pictures tagged
"Winter" that are at least 1000 px wide. Width and height are read from the
file header (JPEG, PNG, GIF, BMP, WebP, TIFF; inside archives too) without any
dependency; only HEIC, AVIF, RAW and video fall back to `exiftool`. Files
without readable dimensions never match a dimension filter. With a dimension
filter the
pattern may be omitted (`favenio.py --min-width 3000 ~/Pictures`, and several
start paths work too); the search then runs without a text criterion, so
`--content` and `--metadata` — which say what the pattern runs against — need
one. JSON hits carry `width` and `height`. Cheap checks run first: name, then
file size and timestamps, then dimensions, metadata and content. For the
formats the built-in reader knows,
`exiftool` therefore only sees files that already passed the dimension filter. For
HEIC, AVIF, RAW and video it is asked earlier, because there the dimensions
themselves come from `exiftool` — there is no cheaper way to learn them.

## How content search reads

With `-c`, Favenio reads in chunks and stops when all requested terms have matched. For a fixed
search text (no `-r`, no wildcards) it works in two steps: a cheap check
whether the text occurs at all, and only for a real hit a second pass that
determines the line number. That is roughly **1.4× to 1.9× faster** than
checking every line of every file, inside archives as well, and produces
exactly the same hits and line numbers.

Three consequences worth knowing:

- Content is read as UTF-8 with `errors="replace"`, so hits in partly binary
  files remain possible. Other supported encodings are selected explicitly
  with `--encoding`.
- Names that are not valid UTF-8 (e.g. from a Latin-1 tar) remain distinguishable:
  text output preserves raw bytes, warnings escape them, and JSON uses U+FFFD
  in display names alongside exact Base64 `archiveMemberBytes`. The apps use
  this byte identity for selection and extraction.
- Because reading stops at the first hit, the CRC checksum of a ZIP member is
  **not** verified — Python only checks it at the end of the member. A hit is a
  find, not a statement about archive integrity. Use an archive tool if you
  need that.
