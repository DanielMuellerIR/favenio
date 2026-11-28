# Messungen zum portablen Rust-Unterbau

Ausgangsstand ist der Entwicklungsstand Favenio 0.72.0. Der Produktvergleich verwendet
100.000 gleich benannte leere Dateien, eine Namenssuche und den lokalen
Steuerungsvertrag der jeweils gebauten Haupt-App. Der Treiber wartet auf
Steuerbereitschaft, den ersten beobachteten Treffer und den Abschluss mit
vollständiger Trefferzahl. Er erfasst den RSS-Höchststand des App-Prozesses
unter Linux (`VmHWM`) und Stichproben im Abstand von 50 ms unter macOS.
Start- und Trefferzeit enthalten die Abfrage des Steuerungsendpunkts.
Jede angegebene Reihe verwendet frische App-Prozesse und einen warmen Dateibaum.

## Referenz 0.72.0

| Rechner und Messweg | Lauf bis 100.000 Treffer | Erster Treffer | Start | Spitze App-RSS |
| --- | ---: | ---: | ---: | ---: |
| Apple M5 Max, Python direkt | 3,37 s | 178 ms | – | – |
| Apple M5 Max, AppKit | 12,20 s | 170 ms | 404 ms | 1.995,7 MiB |
| Apple M1, Python direkt | 3,39 s | 196 ms | – | – |
| Apple M1, AppKit | 7,32 s | 284 ms | 562 ms | 256,5 MiB |
| AMD Ryzen 7 7730U, Python direkt | 20,45 s | 173 ms | – | – |
| AMD Ryzen 7 7730U, GTK unter Xvfb | 76,16 s | 246 ms | 426 ms | 1.751,9 MiB |
| AMD Ryzen 9 7945HX, Python im Ubuntu-Container, Energiesparprofil | 23,49 s | 245 ms | – | – |

Alle Werte sind Mediane aus drei Läufen. Die macOS-Messungen auf den beiden
Rechnern entstanden in verschiedenen GUI-Sitzungen. Für einen Produktvergleich
gelten die gepaarten Läufe im selben System. Der GTK-Ausgangsstand auf dem
Ryzen 9 zeigte im 100.000-Treffer-Test alle Treffer. Die Steuerung meldete
innerhalb von 120 Sekunden keinen Abschluss. Zwei kürzere Läufe mit 25.000
Treffern endeten nach 23,60 und 22,75 Sekunden.

Die macOS-Bundles der Referenz belegen als `ditto`-ZIP 2.507.432 Byte (Haupt-App)
und 2.332.902 Byte (Schnellsuche). Das Linux-Tar-Gzip belegt 27.609.084 Byte.
Der bestehende Swift-Transportbenchmark ohne GUI übernahm auf dem M5 Max
100.000 synthetische JSONL-Treffer im Median in 0,533 s bei 125,2 MiB RSS.

## Gepaarter Produktvergleich

| Rechner | Version | Start | Erster Treffer | 100.000 Treffer | Treffer pro Sekunde | Spitze App-RSS |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Ryzen 7 7730U, GTK | 0.72.0 | 440 ms | 245 ms | 77,70 s | 1.287 | 1.721,7 MiB |
| Ryzen 7 7730U, GTK | 0.73.0 | 371 ms | 249 ms | 8,60 s | 11.633 | 1.041,1 MiB |
| Apple M1, AppKit | 0.72.0 | 569 ms | 229 ms | 7,25 s | 13.794 | 271,4 MiB |
| Apple M1, AppKit | 0.73.0 | 574 ms | 269 ms | 10,39 s | 9.628 | 291,0 MiB |

Auf demselben Ryzen 7 stieg der GTK-Durchsatz um den Faktor 9,0. Der
Speicherhöchststand der App sank um 39,5 %. Die Zeit bis zum ersten Treffer
blieb in derselben Größenordnung. Dazu tragen die einmalige `statx`-Bindung,
der direkte Rust-Aufruf und die Wiederverwendung der GTK-Zeilen bei. Die
Gesamtmessung enthält diese Änderungen gemeinsam.

Auf dem Apple M1 dauerte die vollständige Suche in der Rust-Fassung 43 %
länger. Der AppKit-Adapter übernimmt die Rust-validierten Treffer als
JSON und dekodiert sie für die Swift-Ansicht. Die Zeitanteile dieses
Adapters und der AppKit-Liste wurden im Produktvergleich gemeinsam erfasst.

## Linux-Zeit für Erstellungsdaten

Das Profil einer Namenssuche mit 10.000 Treffern auf dem Ryzen 7 verbuchte
1,06 von 1,87 Sekunden in `linux_birthtime`. Der Code erzeugte je Treffer
seine `ctypes`-Strukturen und band `statx` erneut. Nach einmaliger Bindung
auf Prozessebene verkürzte sich die reine Suche über denselben Baum mit
25.000 Treffern im Median von 5,11 auf 1,17 Sekunden. Je Version wurden
drei Läufe mit wechselnder Reihenfolge durchgeführt. Auf beiden Wegen prüft
der Kern die Quellgeneration vor der Übernahme der Erstellungszeit.

## Paketgröße

| Komprimiertes Artefakt | 0.72.0 | 0.73.0 | Änderung |
| --- | ---: | ---: | ---: |
| Linux, Tar-Gzip | 27.609.084 B | 2.517.502 B | −90,9 % |
| macOS, Haupt-App als ZIP | 2.507.432 B | 5.383.668 B | +114,7 % |
| macOS, Schnellsuche als ZIP | 2.332.902 B | 3.896.157 B | +67,0 % |

Die macOS-Werte stammen aus lokal signierten ARM64-Bundles. Unter Linux
reduziert der Wegfall der Swift-Laufzeit die entpackte Größe von 83.176 auf
9.276 KiB. Der Ubuntu-Build-Container und der Linux-Mint-22.2-Testhost
hatten keinen Swift-Compiler. Paketinhalt und `ldd` der entpackten GTK-App
wiesen keine Swift-Laufzeit aus. Die entpackte App bestand ihren Start-Selbsttest.
SHA-256 des geprüften Linux-Pakets:
`a194ed1ad8a9a07c490983ef19ab4e7bc33651c92d1f5e66c82d0b7352a12250`.

## Verhaltensprüfung

- macOS: `./build.sh` mit Haupt- und Quick-Selbsttests, 233 Vertragsprüfungen
  mit einer plattformabhängigen Auslassung sowie 224 CLI-Tests. Die gebaute
  Haupt-App zeigte im Control- und Recording-Smoke echte ZIP- und Dateitreffer,
  Auswahl und Wiederöffnung. In der gebauten Schnellsuche lief eine Suche mit
  zwei sichtbaren Treffern, Zeilenauswahl und Quick Look per Leertaste.
- Linux: GTK-Steuerung und Bedienprobe unter X11 mit Auswahl, Vorschau und
  Quick-Weitergabe. Der Wechsel vom Swift-Paket zur Rust-Fassung und der
  Rücksprung wurden über den Installationsweg mit lokalen Testsignaturen geprüft.
- Die Vertragsprüfungen decken ältere Konfigurationen, Vorlagen und
  Aufzeichnungen, verschiedene Unicode-Identitäten und unter Linux ungültige
  UTF-8-Pfadbytes ab. Es gab echte Solid-7z-Auspack- und Vorschaufälle sowie
  Dokumentvorschau für PDF und DOCX. Abbruch mit sofortigem Neustart prüfte
  Laufzuordnung und verspätete Treffer.

## Reproduktion

`tests/benchmark_frontend.py --engine-only` prüft den Python-Weg. Ohne diese
Option nutzt derselbe Treiber das GTK-Launch-Skript oder ein macOS-Bundle.
Mit `--compare` laufen Referenz und Kandidat abwechselnd auf demselben Baum.
Für GTK verwendet der Vergleich eine isolierte X11-Anzeige.
