# Using Favenio

[Overview](../README.md) · [Deutsch](USER-GUIDE.de.md) · [CLI reference](CLI-REFERENCE.md)

## Common tasks

| Goal | Steps |
|---|---|
| Find a file or folder | Select **Name**, enter part of its name and press Return. Use similar names to allow typos. |
| Find a passage | Select **Content** for searchable files. Choose **Document Text** for PDF and Office files and enable OCR for scans if needed. |
| Include ZIP entries | Enable **In Archives**. A path such as `Package.zip!/Letter.txt` identifies an entry. |
| Narrow the list | Type a name or path above the results. Clearing it restores the rows without a new search. Other rules remain active. |
| Change filters | Click an active filter to edit it or × to remove it. **More Filters** includes pixel dimensions and exclusions. |
| Collect results from several searches | Pin selected hits. The list stays available until you quit. You can open, export and check the pinned files for duplicates. |
| Compare folders | Open **Compare Folders** and choose a left and a right folder. You can restrict the view to differences. The [comparison](CLI-REFERENCE.md#folder-comparison) leaves both folders unchanged. |

## Quick Search by platform

Every Quick Search window lets you switch directly between name and content searches.

| System | Include archives | Document text and metadata | Pixel dimensions and exclusions |
|---|---|---|---|
| macOS | **In Archives** | Next to **Content** | **More Filters** |
| [Linux](LINUX.md) | **Search Archives** | **More Targets** | **More Search Filters** |
| [Windows](WINDOWS.md) | **In archives** | **More options** | **More options → More search filters** |

## Quick Search on macOS

**Name**, **Content** and **In Archives** are directly below the search field.
Quick Search starts after a 0.6-second pause. Press **↓** to move to the
results, **Return** to open the selection, **Space** for Quick Look and
**⌘↩** to continue in Favenio. The window grows as results arrive. Resizing
by hand keeps your chosen size for the current window.

Opening the scope menu refreshes the Finder windows. The closed control shows
the folder name and the menu shows the path. Refreshing preserves a manually
chosen scope. Choosing another folder immediately repeats the search there
with the same query. Save a favorite in the scope menu. A template using the current
Finder folder resolves it when loaded and reports a missing folder.

Once installed, you can assign a shortcut to **Open Favenio Quick Search**
under **System Settings → Keyboard → Keyboard Shortcuts → Services**.
Select one or more folders in Finder and choose **Finder → Services →
Search Folders in Favenio**. The main app uses your selection as the search
scope and waits for you to start a search.
Service labels may follow the system language.

## Frequently asked questions

**Why are results missing?** Check the path, active filters and archive switch
first. Choose **Resume** for a paused search. The search report explains
skipped sources. An incomplete comparison cannot confirm that two folders match.

**Can I return to my last results?** On Mac, **… → Back to Previous Search**
restores the previous search, selection and filters from memory. It keeps
up to 2,000 hits within an 8 MiB budget and labels partial results. The
optional search history stores queries and paths. It is off by default and
can be cleared.

**How do I collect results from multiple searches?** Select the rows and use
the context menu to pin them. On Windows you can also press **Ctrl+D** in
the results list. Run the next search in the same window and add more rows.
On Mac, choose **… → Open Pinned Hits**. On Linux, click **Saved Results**.
On Windows, choose **Open marked results**. You can check the collected files
for duplicates. Removing entries leaves the files untouched. The list stays
in memory for this session and holds up to 2,000 results within an 8 MiB
data budget. Export it before quitting to keep a copy.

**Where can I see disk use?** The Mac actions menu shows the space used by
temporary archive files. Files already handed to other apps stay protected.
Use **…** to keep thumbnails in memory between searches if desired.
[Limits](THUMBNAILS.md).

**Where is the preview?** Choose the right or bottom position and drag the
divider. In small windows the preview can move or collapse. On macOS 13 or
later, suitable local PDFs and images can show highlighted regions. Archive
members retain their captured text.

## Language

Favenio, FavenioQuick and the command line support English and German.
On macOS, each app follows its language setting in System Settings.
On Windows the apps and bundled CLI follow the Windows display language.
On Linux and in Unix terminals, Favenio checks `LANGUAGE` (first entry),
`LC_ALL`, `LC_MESSAGES` and `LANG` in that order. The first nonempty value
selects German for a German locale and English otherwise. English is the default.

Set `FAVENIO_LANG=en` or `FAVENIO_LANG=de` to override the language for a
process and its search helpers. For example, `FAVENIO_LANG=en python3 favenio.py --help`
shows English help. Option names, JSON keys, reason IDs and exit codes stay the same.

## Features

- Search with nested AND/OR criteria across files and folders. Choose explicit
  encodings, calendar ranges, Finder tags and Finder comments.
- Inspect matching passages with highlighting and request more context while
  the source is still valid.
- Search document text in PDF, DOCX, ODT, EPUB, XLSX and PPTX. Enable local
  OCR separately for images, textless PDF pages or images embedded in PPTX.
- Filter, group and preview results, or open the outer archive of a result.
- Export results as paths, CSV or JSON Lines, including Finder metadata when available.
- On macOS, restrict content reads to files already available locally on
  iCloud Drive with APFS.
- Check files and archive members for duplicates by comparing their bytes.
  A search report explains omissions and limits.

See the [feature overview](FEATURES.md) for format and platform limits.
Release changes are listed in the [changelog](../CHANGELOG.md).

## Requirements

- **Windows 11 (x64 or ARM64)** with bundled runtimes. Text recognition
  requires a matching Windows OCR language model.
- **CLI (`favenio.py`)**: Python 3.9 or newer, no third-party packages.
- **Apps (`Favenio.app`, `FavenioQuick.app`)**: macOS 12 (Monterey) or newer,
  Apple Silicon. The apps run the search core with the system
  `/usr/bin/python3` from Apple's Command Line Tools; macOS offers to install
  those automatically if they are missing.
- **macOS local-content protection and OCR**: macOS 13 or newer.
- **Linux apps**: x86-64, glibc 2.39+, GTK 4.14+, OpenSSL 3 and Python 3.10+.
  The [Linux guide](LINUX.md#voraussetzungen) lists optional tools for
  document text, OCR, metadata and archives.

## Installation

### Windows 11

The [Windows 0.75.0 release](https://github.com/DanielMuellerIR/favenio/releases/tag/v0.75.0)
provides an installer and a portable ZIP for x64 and ARM64. Check
**Settings → System → About → System type** to choose your architecture.
Setup installs for the current account and offers Start menu and Explorer
shortcuts. For portable use, extract the entire ZIP into a new folder.

Run `Favenio.exe` for the main window or `FavenioQuick.exe` for Quick Search.
From the program folder, try
`.\favenio-cli.exe --document-text "invoice" "$HOME\Documents"`.
**More filters** includes criteria, archive settings and local Windows OCR.
Metadata search requires a separate installation of ExifTool.

Installed apps can check for updates from **Help** or automatically once
a day if enabled. The `windows-stable` channel uses a signed manifest with
the size and SHA-256 of each installer. The executables have no Authenticode
signature. Windows may show an unknown publisher warning.
The [Windows guide (German)](WINDOWS.md)
covers changes since 0.75.0, local builds, limitations and licenses.

### macOS

Download `Favenio-<version>.dmg` from the
[latest macOS release](https://github.com/DanielMuellerIR/favenio/releases/latest), open it and
drag both apps into `Applications`. Apple notarizes the signed DMG.

Both apps check for signed updates and install them after confirmation. The
main app also has **Favenio → Check for Updates…**.
Update checks send no hardware or system profile.

### Linux

The Linux apps run on x86-64. The file-manager integration has been tested
with Nemo on X11 and Dolphin on Wayland. The
[Linux installation guide](LINUX.md#signiertes-paket-installieren)
explains where to get the signed package and how to install it.

### Build the macOS apps from source

The app build uses Xcode and a Rust toolchain with the `aarch64-apple-darwin`
target. Use these scripts to build, install or package the apps.

```bash
./build.sh          # build and self-test both apps in the repository (wrapper for build-app.sh; no arguments, settings via environment variables such as `FAVENIO_SIGN_ID`)
./install.sh        # build, notarize, install into /Applications
./release.sh        # build, notarize, build and notarize the DMG (no install)
```

Source builds may be ad-hoc signed and are never installed automatically.
For tests that require notarization before any app starts, use
`FAVENIO_DEFER_SELFTEST=1 ./install.sh`. After installation, run each installed
app binary with `--check-bundle` and look for `BUNDLE OK`. The full integration
tests run from the local [test bundles](architecture/BUILD-AND-TEST.md#bauen-und-testen).
Whatever lands in `/Applications` carries a stapled notarization ticket:
`install.sh` notarizes the bundles itself, verifies them before and after
copying (`codesign`, `spctl`, `stapler validate`), and exits with code 2 when the previous installation is unchanged or restored.
Exit 3 means rollback itself was incomplete and reports the remaining state. A valid signature alone is not
enough: the bundle identifiers and matching versions are checked as well, so a
foreign notarized app cannot take Favenio's place under the same file name.
Both apps are swapped as a single transaction; failure triggers restoration
of both previous bundles. `./install.sh --dmg <path>` installs from a
finished DMG instead; `./install.sh --verify-only` builds, notarizes and checks without installing.
Combined with `--dmg <path>`, it only checks the supplied image and its bundles. Both
bundles inside a DMG need their own stapled ticket as well, so they start
offline; very old DMGs that carry the ticket only on the image are rejected.
Both scripts also check that the bundles point at the production update feed:
`build-app.sh` accepts a different `SPARKLE_FEED_URL` for local end-to-end
tests, but an app installed or shipped with a foreign feed is refused.

## Quick start (CLI)

```bash
# Search file names ("contains", case-insensitive)
./favenio.py invoice ~/Documents

# Glob pattern (matches the whole name)
./favenio.py "*.sketch" ~/Projects

# Exact file name — without -e, "release.sh" is a substring and also
# matches "test-github-release.sh"
./favenio.py -e release.sh ~/git

# Only two directory levels deep (like find -maxdepth): which projects
# have a release script?
./favenio.py -e --max-depth 2 release.sh ~/git

# Search file contents, including inside archives
./favenio.py -c "notice period" ~/Documents

# Regular expression, case-sensitive
./favenio.py -r -s "invoice-\d{4}" .

# Search archives inside archives (depth 2)
./favenio.py -c secret ~/Backups --archive-depth 2

# Ignore archives
./favenio.py note . --no-archives
```

Hits inside archives are marked with `!/`:

```
backup.tar.gz!/save/old.txt:1
outer.zip!/inner.zip!/deep/hidden.txt
```

For content search, `:N` appends the line number of the first match.

If an entry name occurs more than once in a ZIP or TAR archive (including
gzip/bzip2/xz-compressed TARs), search and extraction use its last occurrence.
Formats read through `bsdtar`, including TAR.ZST, use the first occurrence.

## Scripting and automation

- **`--json`**: one hit per line as a JSON object (JSONL), e.g.
  `{"path": "...", "type": "member", "isDirectory": false, "filesystemPath": "/tmp/a.zip", "archiveMembers": ["inside.txt"], "archiveMemberBytes": ["aW5zaWRlLnR4dA=="], "line": 2}`.
  `path` remains the human-readable representation; automation should use the
  unambiguous structured fields. Every hit carries `path`, `type`,
  `isDirectory`, `filesystemPath` and `archiveMembers`. Archive hits additionally
  carry `archiveMemberBytes`, the exact Base64 name identity at each level;
  content hits also
  `line`. Files carry `size` (uncompressed bytes) **as far as the format
  states it up front**: plain files, ZIP and TAR entries do, single compressed
  files (`.gz`, `.bz2`, `.xz`) and entries read through `bsdtar` (7z, ISO,
  `.tar.zst`) do not — their size is only known after full decompression, and
  the search stops at the first hit. It is also absent when the size of a plain
  file cannot be determined (for example, a broken symlink). So treat `size`
  as optional. Ask
  `isDirectory`, not `type`: a **folder inside an archive** arrives as
  `"type": "member"` just like a file does. Metadata hits add `field` and
  `value`; with a dimension filter, hits add `width` and `height` (pixels). All
  four are optional. `modified` and `created` are the modification and
  creation time as Unix seconds (float): plain files and folders carry
  both (from the same `stat` call as `size`), ZIP and TAR entries only
  `modified` from the archive catalogue, `bsdtar` entries and single
  compressed files neither — so treat both as optional.
- **Exit codes** as with grep: `0` = hits, `1` = no hits,
  `2` = error (invalid regex, missing path, and any unexpected error that
  cut the run short — an aborted run must never look like an empty result).
  A closed reader (`| head -1`, also `2>&1 | head -1`) is not an error: the
  run ends quietly with 0 or 1, as grep does.
- **Warnings** (unreadable files, broken archives) go to stderr;
  the search continues and stdout stays cleanly parseable.

```bash
./favenio.py --json -c "TODO" src/ | jq -r .path | sort -u
```

If the search pattern begins with `-`, put `--` before it so it cannot be
mistaken for an option: `./favenio.py -- -draft ~/Documents`.

Since 0.36.0 Favenio also provides a local bundle helper to configure and run the
visible main window, cancel searches, read bounded result pages and select
hits by identity. See [local search control](LOCAL-CONTROL.md) for the
versioned JSON contract.

Select a single result and choose **Show in Fastra** from the result menu
or File menu. Fastra 1.137.0 or later receives an independent read-only copy,
the exact archive member identity and the source generation. Content hits
are checked again before UTF-16 navigation; positions that cannot be verified
remain explicitly unbound. Nondefault choices require Fastra’s explicit decoder
capability and strict text binding. Handoffs are limited to 256 KiB
of leaf content and can be cancelled from the same menu.
Filter-only searches also support handoff in content mode; without search terms,
the copy opens at the beginning without a verified hit position.

Search recordings (0.38.0) can reopen a bounded saved result list without searching, or explicitly rerun its configuration with a new run ID. Recorded states do not preserve historical file contents. See [recording commands](LOCAL-CONTROL.md#suchaufzeichnungen-ab-0380).

The macOS main app offers **File → Record Search State…**, **Open Search
Recording…**, and **Re-run Search and Compare**. The comparison shows
newly found results, results found only in the earlier run, and what is known
about each run's coverage. [Comparison and limits](LOCAL-CONTROL.md#vergleich-in-der-macos-haupt-app)
Changing filters keeps the recorded-state label until a new search or result list
replaces that state. Loading a template also keeps its confirmation and any
missing-folder warning visible beside the recorded-state label.

## Options

See the [CLI reference](CLI-REFERENCE.md) for all options, matching rules,
archive handling, document text, OCR and metadata filters.

## GUI (Favenio.app)

Both macOS search fields paste plain text with ⌘V or ⇧⌘V.
The main app still highlights regular expressions as you type.

In both apps the image dimensions and the following filters sit behind
the **More Filters** disclosure; collapsed, it names how
many of them are set. The state persists per app.
The **Size**, **Modified** and **Created** rows each provide lower and upper
bounds. All bounds are inclusive. Size accepts whole bytes from 0, optionally
with B, KiB, MiB, GiB or TiB. Calendar buttons accept dates, times and a time zone;
raw ISO input remains available. Raw timestamps require ISO 8601 with `Z` or an
offset, such as `2026-09-05T12:00:00+02:00`; a raw date without a time/zone is
invalid. Empty fields mean no bound. These filters also work without search
text and are passed on by Quick Search. Invalid inputs receive a specific
error from the Python engine in the status line.

The **Exclude** field accepts one pattern per line, such as `node_modules`
or `Cache/*.zip`; while empty it shows such examples as a placeholder, and
the ? button next to it explains the rules. Return starts a new line. Empty lines are ignored; spaces
remain part of the pattern. Quick Search passes all patterns to the main app.
Matching is case-sensitive independently of the search text; see the
`--exclude` rules above.

Both apps read search results in the background and receive bounded batches.
Stop and search changes cancel runs even while result delivery is backed up.
A JSONL record exceeding 1 MiB ends the run with a specific error message.

The **Name / Content / Metadata / Document text** switch selects the search target.
in metadata mode a field menu narrows it to one field. The **Image size** row
(width and height, each from/to) filters with AND and works on its own without
a pattern. In both apps, invalid pixel fields turn red and show a concrete
error in the status line and field tooltip. Search and transfer to the main
app stay blocked until corrected. Pixel fields start a search only on Return,
not when focus leaves them. Empty fields mean no limit; `1.000 px`
means 1000. Negative, decimal and overflowing numbers, and from > to, are
rejected. Name searches put the name and path side by side. Content searches
show the match location and an excerpt next to the name. Right-click a
column heading to choose columns. Each search mode remembers their order,
width and visibility. Paths are relative to the search folder. For example,
`archive.zip!/folder` identifies a folder inside an archive. The two-line
view puts the path below the name.

- **Double-click**: opens the file. Archive members are extracted once into an
  app-owned temporary folder and reused by preview, open, reveal and drag.
  Extraction runs in the background; the footer says so meanwhile, and
  Escape cancels it
- **Right-click**: Open / **Open With…** (all matching apps) /
  Show in Finder / Copy path
- **Drag to Finder** from the table or thumbnail grid in either app. Finder
  normally moves original files and folders on the same volume and copies them
  to another volume. Hold **Option (⌥)** to copy or **Command (⌘)** to move.
  Finder shows the drop operation at the pointer and handles **⌘Z** after
  the drop. Other apps choose which operations they accept.
  A selection containing an archive member supports copying only. Favenio
  extracts an uncached entry when Finder accepts its file promise.
- **Space**: QuickLook preview. Keyboard focus stays in the result list, so
  Up/Down walks the preview through the hits
- **More terms**: under *More Filters*, the field *Additional terms* takes
  one additional term per line; all must also match (`--term`, see above).
  The "Match" column then lists every term's line or field

**Search templates** (menu *Templates*): *Save Search as Template…* (⌘S)
stores the pattern, the ordered search files and folders and every option — mode,
metadata field, image size, size/date bounds, exclusions and all checkboxes —
under a name in `~/Library/Application Support/Favenio/search-templates.json`
(versioned JSON; the options use the same encoding as the quick-search URL,
so a loaded template, the CLI arguments and the handoff describe the same
search). Picking a template fills in the window without starting a search;
missing saved roots remain visible with their paths and block a new search.
A template with no saved roots keeps the current scope. *Manage Templates…* lists the templates for loading,
renaming and deleting. Raw texts are kept as typed: an invalid value is
visible after loading and is reported when you start the search. The regex
templates under **More Filters** are a separate insertion helper.

The footer counts hits, their total size and how many folders they are spread
across; from two selected rows on, also the size of the selection. A `≥` in
front of the total size means at least one file has no size known up front
(see `size` in the JSON contract).

### Search report

After a search with zero hits, the status explains whether the requested scope
was searched or gives a reason for limited coverage. The macOS main window
puts the report beside this message and identifies when a view filter hides all hits.

“Search Report…” in both apps explains omissions by reason: intentional exclusions,
technical read failures and exhausted budgets. Counts represent events, not unique
files; each reason keeps at most three shortened path examples. “Export Report…”
saves the snapshot captured when clicked as JSON, including during a running search.
It includes criteria, limits and the observed completion state. Warnings, cancellation
and Quick’s hit limit never imply complete coverage. Reporting adds no full scan;
see [the contract and limits](SEARCH_REPORT.md).

### Refine, export and clean up the result list

On Linux, **Arrival Order** shows results as they arrive and appends new
rows to an unfiltered, ungrouped list. [Linux list performance](LINUX.md#große-trefferlisten)

**Table / Thumbnails** switches the same result list between rows and a thumbnail grid. Selection, sorting, groups, QuickLook, opening and drag-and-drop remain shared. Only visible raster images are loaded in the background; unavailable images show a reason. Thumbnails always read local content only, independently of the search setting. See [thumbnail limits and actions](THUMBNAILS.md).

**Check Duplicates…** checks a frozen selection or all currently filtered results in either app. Folders are excluded. Archive members share the existing materializer with opening and preview; archive containers remain separate whole files. Size narrows candidates, then the Python core reads the full SHA-256 and confirms matching bytes. Groups name hardlinks and symbolic links without claiming saved space. Progress, cancellation, changed sources and incomplete checks remain visible. The per-check local-content option follows the current search initially. [Limits and proof schema](DUPLICATES.md).

**Group** groups results by folder, extension or outer source archive. Groups can be collapsed and expanded; their headers are not files. Full export explicitly includes collapsed filtered results. **Reveal Source Archive in Finder** reveals the outer archive, and **Show Archive Chain…** shows each archive stage. See [grouping and archive sources](RESULT_GROUPS.md).

Both apps search an ordered list of files and folders through **File → Edit Search Scopes…** (⇧⌘O). Overlapping successful hits appear once; a missing root blocks the whole new search. Templates, Quick handoff and recordings retain the same list. See [search roots and migration](SEARCH_ROOTS.md).

Both apps offer **Filter Hit List → Edit…** to narrow existing results by known name, path, extension, facts and captured Finder properties. **x of y matches** shows filtered and original counts; **Reset** restores hidden rows without rescanning. Missing facts do not satisfy negated conditions. Selection actions and selection exports use expanded hit rows; full export includes all filtered hits; recordings retain the whole source list. Quick handoff includes hidden results. A new search resets this view filter. See [result filtering](RESULT_FILTER.md).

These entries live in the **File** menu and in the result list's
context menu. The shortcuts that act on the selection (⌫, ⌘⌫, ⇧⌘E) only apply
while the result list has focus — in the search field, ⌫ still deletes a
character. ⌘E exports all filtered hits, including collapsed groups, and works whenever the main window is
active; it never applies inside a dialog.

| Action | Shortcut | Effect |
| --- | --- | --- |
| Remove from result list | ⌫ | Drops rows from the **display** only. The files are left alone. This is how a large result list is narrowed down step by step to what was actually meant |
| Move to Trash | ⌘⌫ | After confirmation, moves the files to the Trash — like Finder, with the same sound, and recoverable from the Trash. Entries *inside* an archive are skipped and named: there is no file of their own behind them |
| Export all hits… | ⌘E | Writes all filtered hits, including collapsed groups, to a file |
| Export selection… | ⇧⌘E | The same for the selected rows only |

Export uses the result snapshot selected when invoked and writes in the
background, keeping search responsive. The footer shows export and search
status together. Only one export can run at a time. The output file is
replaced atomically. Large exports are still assembled entirely in memory;
background processing does not reduce that memory requirement.

The save dialog offers four formats:

| Format | For |
| --- | --- |
| Paths, one line per hit (`.txt`) | What command line tools expect: `xargs`, `while read`, `grep -f` |
| Paths, NUL-separated (`.txt`) | The same list for `xargs -0`. On macOS a filename may contain any character except `/` and NUL — including a newline. Only this form carries **every** name intact |
| JSON Lines (`.jsonl`) | The same objects `favenio.py --json` writes (`path`, `type`, `isDirectory`, `filesystemPath`, `archiveMembers`, optional `size`/`line`/`modified`/`created`) — for `jq` and your own scripts |
| CSV (`.csv`) | For spreadsheets; with a UTF-8 BOM, otherwise Excel on macOS misreads non-ASCII names. Timestamps as ISO 8601 |

Both path formats carry the same path as “Copy path”: for a plain file its
POSIX path, for an archive entry the `!/` notation that `favenio.py --extract`
reads back (an entry name that itself contains `!/` is resolved against the
archive's member list). An archive entry has no POSIX path of its own;
dropping it silently would be worse than marking it.

```bash
# Grep a NUL-separated paths export containing ordinary files
xargs -0 grep -l TODO < Favenio-Hits.txt
```

The GUI is only a frontend: searching always happens through `favenio.py`.

## Quick search (FavenioQuick.app)

A Spotlight alternative for the Finder toolbar: drag `FavenioQuick.app` into
the header of a Finder window while holding **Cmd**.

- One click on the icon opens a small regular app window (no Dock icon)
- **Return** starts the selected search in the search scope shown next to the
  field — by default the folder of the frontmost Finder window. Archives are
  an optional switch and are **off** by default; tick **In Archives** to search
  inside them
- Choose **Name**, **Content**, **Metadata** or **Document text** directly
  below the search field. The archive switch stays beside these choices.
- Open **More Filters** to limit results to files or folders. You can also
  set minimum and maximum width and height in pixels here. These filters
  work even with an empty search field.
- The result columns are sortable and resizable; horizontal scrolling exposes
  long source paths
- Quick shows all hits found so far. After five seconds it pauses at the next
  read block or item, including while reading TAR catalogs and unpacking nested
  archives. A document reader or filesystem call already in progress can
  take longer. Click **Continue** to finish the same search in
  Quick. The status shows when the search is paused and whether the completed
  search covered the requested scope or skipped items.
- **All in Favenio** (Cmd-Return) opens the same search in the main app.
  Results found so far appear immediately, up to 8 MiB. Up to 20 selected
  hits take priority and stay selected if their selection data fits. The main app
  searches the entire scope.
- **Esc** closes an open preview; with an empty field it quits the quick search

The search scope is never guessed silently. While the Finder is being asked,
the menu says so and a search waits briefly instead of starting somewhere else.
If the folder cannot be determined — automation denied, no Finder window open,
Finder not responding — the reason is shown, and the folder actually being
searched is named.

Note: On the first search across your home folder, macOS may ask for access
to Desktop and Documents (TCC). Allowing it once is enough. Asking the Finder
for the current folder needs a separate permission (Settings → Privacy &
Security → Automation).

To see what the apps detect, without any window:

```bash
FavenioQuick.app/Contents/MacOS/FavenioQuick --finder-scope
```

One JSON line with the detected folders (frontmost first). Exit code 0 =
folders found, 1 = no Finder window, 2 = error (including denied access).

## Tests

```bash
python3 -m unittest discover -s tests            # unit tests (core)
/usr/bin/python3 -m unittest discover -s tests   # app runtime interpreter
./build.sh                                     # build, integration and bundle checks
```

`build-app.sh` runs both integration tests from local test bundles and checks
the resources and updater in the two product bundles. See [CHANGELOG.md](../CHANGELOG.md)
for release changes.

## Privacy

Favenio searches through local processes. If your search includes network drives
or cloud-synced folders, opening content can fetch data from the provider. Use
[local-content protection](LOCAL_CONTENT.md) on supported macOS and Windows
systems when you want to avoid fetching online-only content. Saved searches,
exports and diagnostic reports can contain paths or excerpts. Update checks
contact the configured release services.

## License

[MIT](../LICENSE). See [third-party notices](../THIRD-PARTY.md) and the
[Windows distribution notices](../windows/THIRD-PARTY-NOTICES.txt).
