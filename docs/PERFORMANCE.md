# Messungen und Reproduktionen

Diese Ergebnisse beschreiben die jeweils genannten Quellstände und
Testdaten. Die Skripte erzeugen ihre Testdaten selbst. Messungen auf
anderen Rechnern und mit anderen Dateien können abweichen.

- [Zeilenleser](../tests/LINE_READER_MEASUREMENTS.md)
- [Native Suche in 7z, ZIP, XLSX und mit mehreren Begriffen](../tests/NATIVE_FOLLOWUP_MEASUREMENTS.md)
- [Suchtransport zwischen Kern und App](../tests/RUNNER_MEASUREMENTS.md)
- [Auspacken von Archivtreffern](../tests/MATERIALIZATION_MEASUREMENTS.md)
- [Hintergrundexport](../tests/EXPORT_MEASUREMENTS.md)

## Größe der macOS-Apps ab 0.77.0

Am 2026-12-29 wurden die beiden Versionen auf demselben Apple M5 mit denselben
Abhängigkeiten und lokaler Ad-hoc-Signatur gebaut. Die Kontrollmessung von
0.77.0 enthält bereits die neuen Funktionen. Nur die Option `-dead_strip`
fehlte dabei. Sie entfernt beim Linken unbenutzte Codeabschnitte aus den
beiden Programmen und dem Steuerungshelfer.

| Stand | Favenio.app (KiB) | FavenioQuick.app (KiB) | Zusammen (MiB) |
|---|---:|---:|---:|
| 0.76.4 | 15.124 | 11.172 | 25,68 |
| 0.77.0 vor dem Entfernen unbenutzter Abschnitte | 15.800 | 11.812 | 26,96 |
| 0.77.0 | 11.540 | 9.876 | 20,91 |

Nach dem Bau liefert `du -sk Favenio.app FavenioQuick.app` die belegten
Dateisystemblöcke in KiB. Zusammen belegen die beiden Apps 4,77 MiB weniger
als 0.76.4. Temporäre Archivdateien, Testprogramme, Build-Verzeichnisse
und Installationsmedien sind in diesen Werten nicht enthalten. Andere
Dateisysteme, Signaturen und Werkzeugversionen können andere Werte ergeben.

## Trefferlisten und Export ab 0.77.0

Die [Exportmessung](../tests/EXPORT_MEASUREMENTS.md#paketexport-2026-12-29)
vergleicht vier Formate bei 100.000 Treffern. Der Spitzenwert des
CSV-Testprozesses sank im Median aus drei Durchläufen von 288,55 auf
69,52 MiB. Die Zeit stieg dabei von 0,556 auf 0,594 Sekunden.

Der folgende Test fügt 100.000 Treffer in 40 Paketen ein und vergleicht die
Gruppen sowie die Zuordnung zwischen sichtbaren Zeilen und Treffern mit
dem wiederholten vollständigen Neuaufbau.

```sh
PYTHONPATH=tests python3 -B -m unittest test_result_grouping.ResultGroupingTests.test_streamed_groups_match_full_projection
```

Bei zwei Läufen auf einem Apple M5 am 2026-12-29 dauerte das Fortschreiben
0,069 und 0,071 Sekunden. Der vollständige Neuaufbau nach jedem Paket
benötigte 1,326 und 1,495 Sekunden. Diese Zeiten messen die Gruppierung.
Dateisuche und Darstellung des Fensters sind darin nicht enthalten.

## Suchdurchsatz und Spitzenspeicher der CLI

Im Projektordner mit dem gewünschten Python ausführen. Die Messdaten werden
in einem temporären Verzeichnis erzeugt und anschließend entfernt.

```sh
python3 -B tests/benchmark_search.py --repetitions 5
/usr/bin/python3 -B tests/benchmark_search.py --repetitions 5
```

`--json` gibt auch die einzelnen Messwerte aus. Mit `--engine PFAD` lässt
sich eine andere Favenio-CLI-Datei prüfen. `--scratch ORDNER` wählt das
Volume für die temporären Testdaten. Die Speicherwerte stehen unter macOS
und Linux zur Verfügung.

| Suchfall | Eingabe | Erwartete Treffer |
| --- | --- | ---: |
| Dateinamen | 12.000 Dateien in 12 Ordnern | 1.500 |
| Dateiinhalte | 64 Textdateien zu je 1 MiB | 32 |
| ZIP-Inhalte | 2.048 Textmitglieder zu je 8 KiB | 256 |
| TAR.GZ-Inhalte | 2.048 Textmitglieder zu je 8 KiB | 256 |

Die Inhaltstreffer stehen jeweils in der letzten Zeile. Jeder Lauf startet
einen eigenen Suchprozess und prüft Exitcode, Diagnosen, Trefferanzahl,
Pfade, Typen und Zeilen. Die Laufzeit umfasst Interpreterstart, Suche und
JSONL-Ausgabe. Der Durchsatz berechnet sich aus Testmenge und
Medianlaufzeit. Für die Archive zählt die unkomprimierte Datenmenge. Als
Spitzenspeicher zählt der höchste gemeldete RSS des Suchprozesses aus
allen Wiederholungen. Die Testdaten sind beim ersten Lauf bereits erzeugt.
Die Ergebnisse hängen unter anderem vom Dateisystem-Cache und der
Systemlast ab.

Am 2026-12-29 lief der Benchmark auf einem Apple M5 Max mit jeweils
fünf Wiederholungen pro Suchfall und Interpreter. Alle 40 Suchläufe
lieferten die erwarteten Treffer.

| Suchfall | Durchsatz Python 3.9.6 | Durchsatz Python 3.15.3 | Spitzenspeicher 3.9.6 | Spitzenspeicher 3.15.3 |
| --- | ---: | ---: | ---: | ---: |
| Dateinamen | 30.721,7 Dateien/s | 44.212,8 Dateien/s | 51,5 MiB | 63,5 MiB |
| Dateiinhalte | 51,5 MiB/s | 155,8 MiB/s | 53,3 MiB | 62,8 MiB |
| ZIP-Inhalte | 31,3 MiB/s | 60,6 MiB/s | 52,2 MiB | 63,6 MiB |
| TAR.GZ-Inhalte | 14,1 MiB/s | 58,2 MiB/s | 52,3 MiB | 64,1 MiB |

## Archivsuche mit TAR und 7z

Am 2026-09-05 verglich `tools/archive-search-benchmark.py` den Kern
`e04db963779ca4d048d9b00e73880f4ee8977a8c` mit zwei Varianten.
Die TAR-Variante ersetzte den vollständigen Katalog durch Iteration über das
mit `r:*` geöffnete Archiv. Die 7z-Variante übersprang bei bsdtar-Lesewegen
den Inhaltsvortest. Beide Änderungen liefen nur in temporären Kernkopien.

Gemessen wurde auf macOS mit System-Python 3.9.6 und System-bsdtar bei warmem
Cache. Die 43 Fälle umfassten Namens- und Inhaltssuche mit frühen, späten
und fehlenden Treffern, Archivbudgets und ein abgeschnittenes TAR. Pro Fall
lief jede Variante in drei frischen Prozessen in wechselnder Reihenfolge.
Zeit ab `main()` bis zum ersten Treffer und bis zum Ende enthält keinen
Interpreterstart. `ru_maxrss` misst Python und beendete Kinder getrennt.
Der Vergleich prüft Treffer, Zeilennummern, stderr und Exitcodes.

| Fall | Messgröße | Bisher, Median ms | Experiment, Median ms |
| --- | --- | ---: | ---: |
| TAR, 3000 × 4 KiB, früher Inhalt | Erster Treffer | 42,85 | 1,67 |
| TAR, 3000 × 4 KiB, früher Inhalt | Gesamte Suche | 80,25 | 81,66 |
| TAR.GZ, 3000 × 4 KiB, früher Inhalt | Erster Treffer | 55,79 | 1,72 |
| TAR.GZ, 200 × 256 KiB, kein Inhaltstreffer | Gesamte Suche | 61,51 | 47,34 |
| 7z, 4 KiB, früher Inhalt | Gesamte Suche | 12,71 | 9,12 |
| 7z, 1 MiB, später Inhalt | Gesamte Suche | 16,04 | 12,07 |
| 7z, 16 MiB, kein Inhaltstreffer | Gesamte Suche | 20,38 | 54,65 |

42 Fälle lieferten gleiche Ergebnisse. Beim abgeschnittenen TAR meldete die
bisherige Suche keinen Treffer und endete mit Status 1. Der Iterator gab
`first.txt:1` und eine zusätzliche Warnung aus und endete mit Status 0.
Im frühen TAR-Fall betrug das Python-Speichermaximum in beiden Varianten
18.595.840 Byte. `tarfile` behält Eintragsobjekte weiterhin im Speicher.
Das Entfernen des 7z-Vortests verlangsamte den negativen 16-MiB-Lauf um den
Faktor 2,68. Beide Änderungen wurden verworfen.

Auf macOS im Repository-Root ausführen. Das Skript schreibt Einzelwerte und
Medianwerte in ein temporäres Verzeichnis und nennt den Pfad auf stderr.

```sh
benchmark_source=$(mktemp /tmp/favenio-benchmark.XXXXXX)
git show e04db963779ca4d048d9b00e73880f4ee8977a8c:favenio.py > "$benchmark_source"
/usr/bin/python3 tools/archive-search-benchmark.py --source "$benchmark_source"
```

## Speicher für Archivkataloge und Bildköpfe

Am 2026-12-29 wurde die Pufferung vor und nach der Änderung mit dem
macOS-System-Python und synthetischen Testdaten verglichen.
`tracemalloc.get_traced_memory()` maß die neu zugewiesenen Python-Objekte
des einzelnen Aufrufs bei zuvor erzeugten Eingaben. Die Bildprobe zählte
angeforderte Bytes eines ungepufferten Teststroms.

| Eingabe und Aufruf | Bisher | Danach |
| --- | ---: | ---: |
| `bsdtar_list`, Helfer schreibt 24 MiB | 48,05 MiB Spitze | 25,32 MiB Spitze |
| `bsdtar_listing_entries`, 50.000 zur Typzeile passende Namen mit je rund 300 Bytes | 53,97 MiB Spitze | 19,69 MiB Spitze |
| `bounded_tar_members`, TAR mit 65.536 leeren Einträgen | 27,84 MiB Spitze | 27,29 MiB Spitze |
| `FileProbe.dimensions`, 4.096 PNG-Köpfe aus je 64 KiB | 268.435.456 gelesene Bytes | 122.880 gelesene Bytes |

Für die Katalogprobe werden die lesbare und die ausführliche Liste als
Bytefolgen mit einem Eintrag pro Zeile erzeugt. Die ausführliche Zeile
beginnt mit `d` für jedes dritte Element und sonst mit `-`. Für die
Bildprobe genügt ein PNG-Kopf mit gültiger Signatur, IHDR und zwei
32-Bit-Maßen. Den Rest des Stroms füllen Nullen. Gepufferte
Dateisystemzugriffe können mehr Bytes lesen als der Teststrom.

Die Puffer gehören zum jeweiligen Aufruf. Der Dokumenttextleser
streamt Abschnitte und teilt einen Durchlauf zwischen den Suchkriterien.
Suchaufträge laufen in separaten Prozessen. Eine Wiederverwendung
zwischen Aufträgen würde Arbeitsspeicher in einem länger laufenden
Prozess und erneute Prüfungen von Quellgeneration, Helfer und lokaler Lesepolitik erfordern.

## SIGTERM beim Installationsaustausch

Die Rollback-Probe schlug am 2026-09-03 unter hoher Last zweimal fehl. Nach
sieben erfolgreichen Wiederholungen bestanden am 2026-09-05 zehn weitere.
Seit einer separaten Korrektur beendet und sammelt der Test den gestarteten
Prozess auch bei einem `communicate()`-Timeout. Die frühere Ursache blieb
ungeklärt.

Am 2026-10-06 prüfte `tools/measure-sigterm.py` mit Python 3.9.6 und
temporären Bundle-Attrappen. Test und Installationshelfer entsprechen
den Dateien in Release 0.38.3 (`2285350`). Bei vorhandener Last bestanden
20 von 20 Läufen (Median 0,295 s), mit vier zusätzlichen befristeten
CPU-Prozessen weitere 20 von 20 (Median 0,351 s).
Vor SIGTERM lag die Bereitschaftsdatei vor und die Shell lief. Jeder Lauf
endete mit Status 2, stellte beide alten Bundles wieder her und hinterließ
keine Transaktionsreste. Die Messung reproduzierte den Fehler nicht.
Installer und Zeitgrenzen wurden dafür nicht geändert.

Auf macOS im genannten Release-Checkout ausführen. Das Skript verwendet
temporäre Bundles.

```sh
/usr/bin/python3 tools/measure-sigterm.py --repetitions 20 --workers 4 --output /tmp/favenio-sigterm.json
```

## Leerer Ordner im ISO-Abbild

Auf dem alten Stand `e498064` lieferte die Suche für den leeren Ordner
`empty` in `empty.iso` einen Dateitreffer. Die Ordnersuche fand nichts.
Seit 0.31.4 verwendet der Kern die Typangabe von `bsdtar -tvf`.
Mit `/usr/bin/python3 tools/reproduce-empty-iso.py` lassen sich unter macOS
mit `hdiutil` und `bsdtar` beide Suchmodi prüfen. Exit 0 bedeutet
korrekte Ordnerklassifikation, Exit 1 den früheren Fehler und Exit 2 eine
gescheiterte Probe. `--source` nimmt alternativ den Kern des früheren Stands.

## Sternmuster in der Inhaltssuche

Am 2026-10-01 verglich ein einfacher Matcher-Lauf mit Python 3.9.6 am Stand
`5d7c30c` (Release 0.35.0) das Sternmuster `a*z` auf 64 KiB aus dem Zeichen `a` mit einem
äquivalenten ungebundenen regulären Ausdruck. Die Suche blieb in beiden Fällen
ohne Treffer. Der Median aus drei Läufen betrug rund 30 µs mit geordneten
Teilstrings und 13,28 s mit naivem Regex-Backtracking. Einzelne CLI-Proben
mit etwa 32,8 MB ergaben 0,026 s ohne Treffer und 0,271 s bei einem Treffer
in der letzten Zeile, jeweils rund 14,4 MiB Spitzenspeicher. Die Messung
gilt für diese Eingaben. Die Sternsuche bleibt auf eine Zeile begrenzt.

Der Matcher-Vergleich lässt sich mit `favenio.py` aus dem genannten Stand
reproduzieren. Den importierten `build_matcher` mit dem Textmuster `a*z`
und `text_wildcards=True` aufrufen, dann dasselbe Ziel mit dem regulären
Ausdruck `a.+z` und `use_regex=True` prüfen. Für die Zeitmessung den Matcher
vorab erstellen und je drei Aufrufe mit `time.perf_counter()` messen.

## Parallele Inhaltssuche

Ein früher Versuch mit `--jobs` verglich serielle und parallele Suche mit
System-Python 3.9.6 auf einem 174-MB-Korpus. Bei ungecachten Dateien lag das
Tempo bei etwa dem 1,9-Fachen, bei 3.000 kleinen Dateien im warmen Cache
bei 0,68 des seriellen Laufs. In diesem Datenpfad gab nur `read()` die
Python-Interpreter-Sperre frei. Dekodieren, Zeilentrennung und Matcher liefen
unter der Sperre. Die gemessenen Vorteile rechtfertigten Pool, Sperren und
Auftragsverwaltung nicht. Die Änderungen sind in der Git-Historie um
`v0.15.0` nachvollziehbar.
