**English** · [Deutsch](README.de.md)

# Favenio

Favenio is a fast file search tool for macOS, Windows and Linux. It searches
one or more folders and their subfolders. Find files and folders by name,
look up a phrase in a text file, PDF or Word document (DOCX), or track down
a photo by a keyword in its metadata. You can also search files inside
nested archives.

Search starts without an index. The first results appear while Favenio
searches the remaining folders. To save time on large collections, Favenio
runs the simplest checks first. If you want photos of at least 5 MB tagged
“Iceland”, for example, it reads metadata only from files that meet the
size requirement.
[See the benchmarks](docs/PERFORMANCE.md)

Use **FavenioQuick** to look something up in the current folder. Switch to
the **main app** to continue a search, collect results from several searches
or compare folders. Both apps support the same four search modes.

[Installation](#installation) · [First search](#your-first-search) · [Examples](#four-everyday-searches) · [User guide](docs/USER-GUIDE.md) · [CLI reference](docs/CLI-REFERENCE.md) · [Changes](CHANGELOG.md)

## Favenio · Main app

Which travel note mentioned seeing the northern lights from a lighthouse?
The main app shows an excerpt for each match. Select a file to see the
matching passage below the list. Choose **More Context** to read the lines
before and after it.

![Favenio on macOS shows eight matches for “northern lights” and highlights the matching line from “05 Night walk.md” below the list.](assets/screenshots/main-window-en.png)

## What can you search?

| Search mode | When to use it |
| --- | --- |
| **Name** | You remember part of a file or folder name. Turn on **Similar Names** to allow for typos. |
| **Content** (**Contents** on Windows) | Find a phrase in a plain text file, an error message in a log or a function name in source code. |
| **Metadata** | Find a photo by keyword, a PDF by author or a song by album. With [ExifTool](docs/CLI-REFERENCE.md#metadata-and-image-size-search), Favenio searches 21 text fields, including title, description, comment, artist and genre. |
| **Document text** | Favenio extracts text from PDF, DOCX, ODT, EPUB, XLSX and PPTX files. Find a clause on a particular PDF page or an order number in a spreadsheet cell. For images and scanned PDF pages, you can turn on local optical character recognition (OCR). |

Metadata search requires ExifTool. On a Mac, you can also search for
**Finder tags** and **Finder comments** under **Additional Criteria** without
ExifTool. Finder stores them separately from the keywords embedded in a photo.

## Your first search

1. **Choose a folder.** Open the menu next to the search field. On a Mac,
   Favenio lists the folders currently open in your Finder windows. Pick
   one to search it without navigating to it again. Press **⇧⌘O** to search
   several folders at once, such as Documents and Downloads.
2. **Choose a search mode.** If “northern lights” is part of the filename,
   choose **Name**. If it appears in the text of a note, choose **Content**.
   For a PDF or a Word document, choose **Document text**. For a keyword
   stored in a photo, choose **Metadata**.
3. **Start the search.** Enter your search term. To include files inside
   ZIP archives, turn on archive search. Then press Return.
4. **Narrow the results.** Type part of a name or path, such as `Finland`,
   in the filter above the list. Favenio filters the results instantly.
   Clear the field to see the full list again.

## FavenioQuick · Quick Search

On a Mac, FavenioQuick starts searching when you pause typing for 0.6 seconds.
Press **↓** to move to the results and **Space** to preview a file in
Quick Look. If the search is still running after five seconds, Quick pauses.
Choose **Continue** to finish the search or press **⌘↩** to take it into
the main app.

Open **More Filters** to narrow the search before it starts. Here Quick
looks for “Iceland” in names, limits files to 5 MiB and skips the folder
named “Archive”.

![FavenioQuick on macOS with filters expanded to show image dimensions, file size, dates, exclusions and additional search terms.](assets/screenshots/quick-search-en.png)

[Find the Quick Search filters on macOS, Linux and Windows](docs/USER-GUIDE.md#quick-search-by-platform)

## Four everyday searches

**Which PDFs have I edited in the last seven days?** Select **Name** and
**Files**, enter `*.pdf` and open the calendar beside **Modified** under
**More Filters**. Choose **Last 7 Calendar Days**. On a Mac, press **⌘S**
to save the search as a template. Each time you run it, the date range
moves forward to include today.

**Which invoice mentions this order number?** Choose **Document text**
and enter the number. If you only know part of it, add the supplier’s name
under **Additional terms**. Both terms must occur in the document, but they
can be on different pages. For scanned invoices, enable text recognition
for PDF pages as well.

**Which photos are large enough to print?** Search **Metadata** for
`Iceland` and set the minimum width to 3,000 pixels. Switch to **Thumbnails**
to compare the images. To see all images at least that wide, switch to
**Name**, keep the width filter and leave the search field blank.

**Where is the latest copy of a contract?** Search for `contract` in the
name. Under **Additional Criteria**, combine the extensions `pdf` and `docx`
with **OR**, then sort by modification date. Include archives if you might
have saved a copy in a ZIP file. A path like `Move.zip!/Rental contract.pdf`
tells you which archive contains it.

You can nest **AND** and **OR** conditions to combine these approaches.
Regular expressions help with patterns such as invoice numbers. For example,
`Invoice-[0-9]{4}` in regex mode matches `Invoice-2026.pdf`.

## Working with results

- **Narrow the list.** Use **More Filters** before a search to decide which
  files Favenio checks. Use **Rules…** on the results you already have.
  You can show a single file extension and clear that filter again without
  searching the folders a second time.
- **Organize the view.** Group results by folder, extension or archive.
  On a Mac, right-click the table header to choose columns or show the path
  below the name.
- **Find copies.** Pin results from several searches. **Check Duplicates**
  compares files byte by byte, even when their names differ. Nothing is
  deleted automatically. **Compare Folders** shows files that differ at the
  same relative path or are missing on one side.
- **Save results.** Export selected rows or the result list as paths, CSV
  for a spreadsheet or JSON Lines for scripts. On a Mac, choose
  **File → Record Search State…** to compare a later search with an earlier
  one and see which matches appeared or disappeared. Recordings do not
  contain copies of your files.

## Did the search cover everything?

**Limited coverage** means Favenio could only check part of the search
scope. Before you conclude that a file is missing, open **Search Report**.
It distinguishes your exclusions from problems such as missing permissions,
damaged archives and encrypted PDFs, with examples of affected paths.

Search runs locally. Reading network drives or synced folders can trigger
downloads. For iCloud Drive on APFS, macOS 13 and later support **Read
locally available content only**. You can still search the names of files
stored in the cloud. [Support and limitations in German](docs/LOCAL_CONTENT.md)

Search history is off by default.

The [feature overview in German](docs/FEATURES.md) and the
[user guide](docs/USER-GUIDE.md) cover more options, shortcuts and platform
differences.

## Installation

The examples describe version **0.77.5**.

- **macOS 12 or later, Apple Silicon**. Open the DMG from the
  [latest release](https://github.com/DanielMuellerIR/favenio/releases/latest)
  and drag both apps to Applications. The search engine uses Apple's
  `/usr/bin/python3`. OCR and cloud download protection require macOS 13.
- **Windows 11, x64 or ARM64**. The [latest release](https://github.com/DanielMuellerIR/favenio/releases/latest)
  includes installers and portable ZIP files. The executables have no
  Authenticode signature. [Installation, updates and limits in German](docs/WINDOWS.md).
- **Linux, x86-64**. The apps require GTK 4.14+, glibc 2.39+, OpenSSL 3
  and Python 3.10+. [Installing the signed package in German](docs/LINUX.md#signiertes-paket-installieren).

## On the command line

`favenio.py` requires Python 3.9+ and uses the standard library.
Searching PDF text requires the [PDF helper](docs/DOCUMENT_TEXT.md).
Embedded metadata requires ExifTool. The script reads DOCX, ODT, EPUB,
XLSX and PPTX directly. [Requirements](docs/USER-GUIDE.md#requirements)

```bash
# Search two folders for PDF files
python3 favenio.py '*.pdf' ~/Documents ~/Downloads

# Search file contents and skip folders named Archive
python3 favenio.py -c 'northern lights' --exclude Archive ~/Documents

# Require both terms in the same document
python3 favenio.py --document-text 4711 --term Northwind ~/Documents

# Find photos by keyword and minimum width
python3 favenio.py --metadata Iceland --min-width 3000 ~/Pictures

# Compare two folders and output JSON Lines
python3 favenio.py --compare-folders ~/Original ~/Copy --json
```

With `--json`, every search hit includes `path`, `type`, `isDirectory`,
`filesystemPath` and `archiveMembers`. [Output and exit codes](docs/CLI-REFERENCE.md)
also explain the distinction between files and archive entries.

[Build and tests](docs/architecture/BUILD-AND-TEST.md) · [Benchmarks](docs/PERFORMANCE.md) · [MIT license](LICENSE) · [Third-party notices](THIRD-PARTY.md)
