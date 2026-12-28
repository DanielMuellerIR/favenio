# Gemeinsamer Rust-Unterbau

`favenio.py` führt die Suche aus und definiert Kriterien, Treffer und die
JSONL-Ausgabe. Der Rust-Kern in `core/` verarbeitet diese Daten für Haupt-App
und Schnellsuche. GTK verwendet die Rust-Bibliothek direkt. AppKit bindet
sie statisch ein. Die Swift-Adapter verbinden sie mit Ansichten, Dateiaktionen,
Finder, Quick Look und der lokalen Mac-Steuerung.

| Rust-Modul | Vertrag |
| --- | --- |
| `hit`, `content`, `export` | Treffer, Byteidentität, Fundstellen und Quellgeneration, Sortierung, Gruppierung, Export |
| `configuration`, `criteria`, `dates` | Suchargumente, Vorlagen, Kriterien und gebundene Kalenderbelege |
| `engine`, `process`, `report` | Aufruf von Python, begrenzte Trefferpakete, Diagnosen, Laufabbruch und Berichte |
| `materialize`, `preview`, `filter`, `duplicates` | Auspacken und Datei-Leases, Nachladen, Ansichtsfilter und Dublettenaufträge |
| `control`, `recording`, `handoff`, `quick_mac` | Steuerprotokoll, historische Aufzeichnungen und Übergaben an Haupt-App oder Fastra |
| `application` | Laufsitzung, Trefferseiten und ausstehende Aktionen für GTK |

## Bibliotheksgrenze

Die Header unter `core/include/` definieren die private C-Schnittstelle für
AppKit. Ein Aufruf leiht Rust seine Eingabebytes bis zur Rückkehr. Benötigt ein
Worker die Daten länger, übernimmt Rust eine eigene Kopie. Rust besitzt jeden
Antwortpuffer und jedes undurchsichtige Handle. Die dokumentierte
Freigabefunktion gibt den jeweiligen Besitz zurück. Swift kopiert gelesene
Antworten vor der Freigabe oder hält das Handle während des Zugriffs.

Begrenzungs-, Schema- und Prozessfehler stehen in Antworten oder
Suchabschlussereignissen. Ein Nullzeiger signalisiert gemäß Header einen
abgewiesenen Eingabewert, eine fehlende Antwort oder das Ende des Stroms.
Jeder Suchlauf hat einen Verbraucher. Abbruch und Statusabfrage können
parallel dazu laufen. Das Handle wird nach dem letzten Zugriff freigegeben.
Rust begrenzt den Suchtransport auf zwei ausstehende Nutzpakete mit höchstens
256 Treffern und 1 MiB je Paket. GTK ruft höchstens 512 neue Treffer auf einmal
ab. Der Abschluss folgt auf die letzte übernommene Trefferzeile.

Ein Laufwechsel trennt die Generationen. Abbruch beendet den Python-Prozess.
Nach 500 ms kann der Kern einen Prozess, der SIGTERM ignoriert, mit SIGKILL
beenden und wartet auf dessen Ende. Auspackaufträge teilen pro Trefferidentität
und Zugriffsregel eine laufende Extraktion. Eine befristete Lease schützt die
Datei bis zum Ende der Aktion. Quell- und Blattgeneration werden geprüft, bevor
der Cache eine Datei erneut ausgibt.

## Verlustfreie POSIX-Pfadidentitäten

`--json --json-path-bytes` fordert für Treffer die versionierte Einhüllung an.

```json
{"type":"hitV2","schemaVersion":2,"hit":{"type":"file","path":"/tmp/a.txt","filesystemPath":"/tmp/a.txt","filesystemPathBytes":"L3RtcC9hLnR4dA==","archiveMembers":[],"isDirectory":false}}
```

`filesystemPathBytes` und `searchRootPathBytes` enthalten kanonisches Base64
der POSIX-Bytes. Der Anzeigepfad darf Ersatzzeichen enthalten. Linux-Dateiaktionen
und der Pfadexport verwenden die Originalbytes. AppKit weist äußere Pfadbytes
mit ungültigem UTF-8 zurück. Archivmitglieder werden über getrennte
`archiveMembers` und `archiveMemberBytes` identifiziert, einschließlich Namen
mit einem eigenen `!/` oder unterschiedlicher Unicode-Normalisierung.

Konfigurationen lesen die Formate 1–9, Aufzeichnungen 1–10, Vorlagen 1–10 und
die macOS-Quick-Dateiübergabe 1–9. Die Formatwahl berücksichtigt die tatsächlich
benutzten Funktionen. Dublettenaufträge verwenden Schema 3 und Nachladeaufträge
Schema 2, sobald Bytepfade vorkommen. `--search-roots-bytes` transportiert
höchstens 16 absolute Suchwurzeln. Finder-Snapshots bewahren ihre ursprünglichen
JSON-Tokens. PDF-/OCR-Belege binden zusätzliche Fundstellen an die
Leserkennung und den Komponentenfingerabdruck.

## Ausgangsstand 0.72.0 (4c4b2b5)

| Gemeinsame Swift-Quellen | Haupt-App und Schnellsuche | Linux |
| --- | --- | --- |
| `SearchModel`, `ContentModel`, `FinderMetadata` | Trefferliste, Vorschau, Export und Finder-Snapshots | Projektion, Byteidentitäten, Auswahl und Aufzeichnungen |
| `SearchConfiguration`, `CriteriaModel`, `DateRangeModel`, `RegexTemplates` | Suchdialog, Vorlagen, Quick-Weitergabe | Katalog, Vorlagen, Suchargumente und Konfigurationsprüfung |
| `SearchProcess`, `SearchReportModel`, `ResultFilterModel` | Suchläufe und Abbruch, Berichte, Auspacken, Quick-Datei und Filter | Suchsitzung, Ereignisabruf, Trefferseiten, Berichte, Auspacken und Filter |
| `ContentPreviewLoad`, `DuplicateModel` | Fundstellennavigation und Dublettendialog | Vorschauaufträge und Dublettenereignisse |
| `ControlModel`, `RecordingModel`, `FastraHandoffModel` | Lokale Steuerung, Aufzeichnungen und Fastra-Quellenübergabe | Dieselben Verträge hinter GTK-Steuerung und Dateiansicht |

Die AppKit-Bundles kompilierten die Swift-Dateien direkt ein. Unter Linux
lud GTK zur Laufzeit `libfavenio-shared.so` mit `libloading`. Die Bridge nahm
bis zu 1 MiB JSON-Eingabe je Auftrag an. Ihr Antwortpuffer wurde über
`favenio_model_free` freigegeben. Das Auslieferungspaket enthielt die dazugehörige
Swift-Laufzeit. Messungen und Prüfbedingungen stehen in
[Messungen zum Rust-Unterbau](../tests/PORTABLE_CORE_MEASUREMENTS.md).
