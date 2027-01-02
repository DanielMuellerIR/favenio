# Favenio benutzen

[Übersicht](../README.de.md) · [English](USER-GUIDE.md) · [CLI-Referenz](CLI-REFERENCE.de.md)

## Häufige Aufgaben

| Ziel | Vorgehen |
|---|---|
| Einen Dateinamen oder Ordner finden | **Name** wählen, einen Namensteil eingeben und Return drücken. **Ähnliche Namen** hilft bei Tippfehlern. |
| Nach einer Textstelle suchen | **Inhalt** für durchsuchbare Dateien wählen. Für PDF und Office-Dateien **Dokumenttext** wählen und Texterkennung für Scans bei Bedarf einschalten. |
| Auch ZIP-Einträge sehen | **In Archiven** einschalten. Die Schreibweise `Paket.zip!/Brief.txt` bezeichnet einen Eintrag. |
| Treffer eingrenzen | Über der Liste einen Namen oder Pfad eingeben. Leeren holt die Zeilen ohne neue Dateisuche zurück. Zusätzliche Regeln bleiben aktiv. |
| Suchfilter ändern | Einen aktiven Filter anklicken oder mit × entfernen. Unter **Weitere Filter** stehen unter anderem Pixelmaße und Ausschlüsse. |
| Mehrere Suchen zusammenführen | Treffer in die Merkliste aufnehmen. Die Liste bleibt bis zum Beenden geöffnet oder abrufbar. Darin lassen sich Dateien öffnen, exportieren und auf Dubletten prüfen. |
| Ordner abgleichen | **Ordner vergleichen** öffnen, links und rechts je einen Ordner wählen. Die Anzeige lässt sich auf Unterschiede beschränken. Beim [Vergleich](CLI-REFERENCE.de.md#ordnervergleich) werden keine Dateien verändert. |

## Quick auf den drei Systemen

**Name** und **Inhalt** kannst du in jeder Schnellsuche direkt umschalten.

| System | Archive einbeziehen | Dokumenttext und Metadaten | Pixelmaße und Ausschlüsse |
|---|---|---|---|
| macOS | **In Archiven** | Direkt neben **Inhalt** | **Weitere Filter** |
| [Linux](LINUX.md) | **Archive einbeziehen** | **Weitere Ziele** | **Weitere Suchfilter** |
| [Windows](WINDOWS.md) | **In Archiven** | **Weitere Optionen** | **Weitere Optionen → Weitere Suchfilter** |

## Schnellsuche unter macOS

**Name**, **Inhalt** und **In Archiven** stehen direkt unter dem Suchfeld.
Nach 0,6 Sekunden Eingabepause beginnt Quick selbstständig. Mit **↓** kommst du
zur Liste. **Return** öffnet die Auswahl, **Leertaste** zeigt Quick Look und
**⌘↩** übergibt die Suche an Favenio. Bei mehr Treffern wächst das Fenster.
Eine von Hand eingestellte Größe bleibt für das aktuelle Fenster erhalten.

Die Pfadauswahl fragt beim Öffnen die Finder-Fenster neu ab. Im geschlossenen
Feld steht der Ordnername, im Menü der Pfad. Ein selbst gewählter Suchbereich
bleibt beim Aktualisieren erhalten. Wählst du einen anderen Ordner, sucht
Quick dort sofort mit demselben Begriff weiter. Über das Pfadmenü lässt sich ein Ordner
als Favorit speichern. Eine Vorlage mit dem aktuellen Finder-Ordner ermittelt
den Ordner beim Laden erneut und meldet, wenn er fehlt.

Nach der Installation lässt sich der Dienst **Favenio-Schnellsuche öffnen**
unter **Systemeinstellungen → Tastatur → Tastaturkurzbefehle → Dienste**
mit einem eigenen Kürzel belegen. Markiere im Finder einen oder mehrere
Ordner und wähle **Finder → Dienste → Ordner in Favenio durchsuchen**.
Die Haupt-App übernimmt die Auswahl als Suchbereich und wartet auf deine
Eingabe. Ein Dienst kann je nach
Systemsprache auch seinen englischen Namen tragen.

## Häufige Fragen

**Weshalb fehlen Treffer?** Prüfe zuerst den Pfad, aktive Filter und den
Archivschalter. Bei einer pausierten Suche **Fortsetzen** wählen. Der
Suchbericht erklärt ausgelassene Quellen. Eine unvollständige Prüfung kann
keine Gleichheit zweier Ordner bestätigen.

**Wie komme ich zur letzten Liste zurück?** Auf dem Mac stellt **… → Zum
vorherigen Suchstand** die letzte Suche samt Auswahl und Filtern aus dem RAM
wieder her. Die Ablage ist auf 2.000 Treffer und ein Budget von 8 MiB begrenzt.
Teilstände werden gekennzeichnet. Die separat zuschaltbare Suchhistorie
speichert Suchangaben und Pfade. Sie ist anfangs ausgeschaltet und löschbar.

**Wie sammle ich Treffer aus mehreren Suchen?** Markiere die gewünschten
Zeilen und nimm sie über das Kontextmenü in die Merkliste auf. Unter Windows
geht das in der Trefferliste auch mit **Strg+D**. Starte im selben Fenster die
nächste Suche und ergänze die Liste. Auf dem Mac öffnest du sie über **…**,
unter Linux über **Merkliste** und unter Windows über **Merkliste öffnen**.
Du kannst die gesammelten Dateien auf Dubletten prüfen. Entfernen aus der
Liste lässt die Dateien unverändert. Die Merkliste bleibt im Arbeitsspeicher
dieser Sitzung. Sie fasst bis zu 2.000 Treffer mit einem Datenbudget von
8 MiB. Exportiere sie vor dem Beenden, wenn du sie behalten möchtest.

**Wo sehe ich den Speicherbedarf?** Das Aktionsmenü zeigt auf dem Mac den
Platzbedarf des temporären Archivordners. Bereits an andere Programme
übergebene Dateien bleiben geschützt. Unter **…** lassen sich Miniaturen
optional im RAM für die nächste Suche behalten. [Grenzen](THUMBNAILS.md).

**Wo ist die Vorschau?** Wähle rechts oder unten und ziehe die Trennlinie.
In kleinen Fenstern weicht die Vorschau aus oder lässt sich einklappen.
Unter macOS ab 13 können bei geeigneten lokalen Quellen auch PDF-Seiten und
erkannte Bildbereiche mit Markierungen erscheinen. Bei Archivmitgliedern
bleibt der erfasste Text verfügbar.

## Sprache

Favenio, FavenioQuick und die Kommandozeile unterstützen Deutsch und Englisch.
Unter macOS gilt für jede App die Sprache aus den Systemeinstellungen.
Unter Windows gilt die Windows-Anzeigesprache auch für die gebündelte CLI.
Unter Linux und im Unix-Terminal prüft Favenio nacheinander `LANGUAGE` (erster Eintrag),
`LC_ALL`, `LC_MESSAGES` und `LANG`. Der erste nicht leere Wert bestimmt die Sprache.
Bei einer deutschen Spracheinstellung erscheint Deutsch, sonst Englisch.
Ohne Angabe gilt Englisch.

Mit `FAVENIO_LANG=de` oder `FAVENIO_LANG=en` lässt sich die Sprache für einen
Prozess und seine Suchhelfer vorgeben. Zum Beispiel zeigt
`FAVENIO_LANG=de python3 favenio.py --help` die deutsche Hilfe.
Optionsnamen, JSON-Schlüssel, Kennungen der Berichtsgründe und Exitcodes bleiben gleich.

## Funktionen

- Dateien und Ordner mit verschachtelten UND-/ODER-Kriterien durchsuchen.
  Textkodierung, Kalenderbereiche, Finder-Tags und Finder-Kommentare wählen.
- Fundstellen mit Hervorhebung ansehen und bei gültiger Quelle weiteren
  Kontext laden.
- Dokumenttext in PDF, DOCX, ODT, EPUB, XLSX und PPTX durchsuchen. Lokale OCR
  getrennt für Bilder, textlose PDF-Seiten oder eingebettete PPTX-Bilder einschalten.
- Treffer filtern, gruppieren und in der Vorschau ansehen oder das äußere
  Archiv eines Treffers öffnen.
- Treffer als Pfadliste, CSV oder JSON Lines exportieren, bei Verfügbarkeit mit Finder-Metadaten.
- Unter macOS das Lesen auf lokal vorhandene Inhalte von iCloud Drive auf
  APFS begrenzen.
- Dateien und Archivmitglieder per Bytevergleich auf Dubletten prüfen.
  Der Suchbericht erklärt Auslassungen und Grenzen.

Die [Funktionsübersicht](FEATURES.md) beschreibt Formate und
Plattformgrenzen. Änderungen je Version stehen im [Changelog](../CHANGELOG.md).

## Voraussetzungen

- **Windows 11 (x64 oder ARM64)** mit eingebetteten Laufzeiten. Für die
  Texterkennung ist ein passendes Windows-OCR-Sprachmodell erforderlich.
- **CLI (`favenio.py`)**: Python 3.9 oder neuer, keine Zusatzpakete.
- **Apps (`Favenio.app`, `FavenioQuick.app`)**: macOS 12 (Monterey) oder
  neuer, Apple Silicon. Die Apps starten den Suchkern mit dem System-Python
  `/usr/bin/python3` aus Apples Command Line Tools; fehlen diese, bietet
  macOS die Installation automatisch an.
- **Schutz lokal vorhandener Inhalte und OCR unter macOS**: macOS 13 oder neuer.
- **Linux-Apps**: x86-64, glibc ab 2.39, GTK ab 4.14, OpenSSL 3 und Python ab
  3.10. Die [Linux-Anleitung](LINUX.md#voraussetzungen) nennt die optionalen
  Werkzeuge für Dokumenttext, Texterkennung, Metadaten und Archive.

## Installation

### Windows 11

Das [Windows-Release 0.75.0](https://github.com/DanielMuellerIR/favenio/releases/tag/v0.75.0)
enthält Setup und portable ZIP-Datei für x64 und ARM64. Die passende
Architektur steht unter **Einstellungen → System → Info → Systemtyp**.
Das Setup installiert für das aktuelle Konto und bietet Verknüpfungen im
Startmenü und im Explorer an. Für die portable Verwendung die ZIP-Datei
vollständig in einen neuen Ordner entpacken.

`Favenio.exe` öffnet die Suche, `FavenioQuick.exe` die Schnellsuche.
Die CLI läuft im Programmordner z. B. mit
`.\favenio-cli.exe --document-text "Rechnung" "$HOME\Documents"`.
**Weitere Filter** enthält Bedingungen, Archiveinstellungen und lokale
Windows-Texterkennung. Für Metadaten ist ExifTool separat erforderlich.

Die installierten Apps prüfen unter **Hilfe** auf Updates, auf Wunsch
einmal täglich. Der Kanal `windows-stable` verwendet ein signiertes
Manifest mit Größe und SHA-256 je Setup. Die EXE-Dateien haben keine
Authenticode-Signatur. Windows kann einen unbekannten Herausgeber melden.
Die [Windows-Anleitung](WINDOWS.md)
beschreibt die Änderungen seit 0.75.0, den lokalen Build, Grenzen und Lizenzen.

### macOS

`Favenio-<version>.dmg` aus dem
[aktuellen macOS-Release](https://github.com/DanielMuellerIR/favenio/releases/latest) laden, öffnen und
beide Apps nach `Programme` ziehen. Das signierte DMG ist von Apple notarisiert.

Beide Apps suchen nach signierten Updates und installieren sie nach
Bestätigung. In der Haupt-App gibt es zusätzlich **Favenio → Nach Updates suchen …**.
Bei der Update-Prüfung werden keine Hardware- oder Systemprofildaten übertragen.

### Linux

Die Linux-Apps laufen auf x86-64. Die Dateimanager-Anbindung ist mit Nemo unter
X11 und Dolphin unter Wayland geprüft. Die
[Linux-Installationsanleitung](LINUX.md#signiertes-paket-installieren)
erklärt den Download und die Installation des signierten Pakets.

### macOS-Apps aus dem Quellcode bauen

Der App-Bau nutzt Xcode und die Rust-Toolchain mit dem Ziel
`aarch64-apple-darwin`. Diese Skripte bauen, installieren oder paketieren die Apps.

```bash
./build.sh          # beide Apps im Repository bauen und selbst testen (Wrapper auf build-app.sh; ohne Argumente, Einstellungen über Umgebungsvariablen wie `FAVENIO_SIGN_ID`)
./install.sh        # bauen, notarisieren, nach /Applications installieren
./release.sh        # bauen, notarisieren, DMG bauen und notarisieren
```

Quell-Builds können nur ad hoc signiert sein und werden nie automatisch
installiert. Für Tests, die schon vor dem ersten App-Start eine Notarisierung
verlangen, dient `FAVENIO_DEFER_SELFTEST=1 ./install.sh`. Nach der Installation
beide installierten App-Binaries mit `--check-bundle` starten und auf
`BUNDLE OK` achten. Die vollständigen Integrationstests laufen aus den lokalen
[Test-Bundles](architecture/BUILD-AND-TEST.md#bauen-und-testen).
Was in `/Applications` landet, trägt ein angeheftetes
Notary-Ticket: `install.sh` notarisiert die Bundles selbst, prüft sie vor und
nach dem Kopieren (`codesign`, `spctl`, `stapler validate`) und endet mit Exit-Code 2, wenn der alte Installationsstand unverändert oder
wiederhergestellt ist. Exit 3 meldet einen unvollständigen Rollback samt
verbleibendem Zustand. Eine gültige Signatur
allein genügt nicht: Geprüft werden auch die Bundle-IDs und die übereinstimmende
Version, damit keine fremde notarisierte App unter demselben Dateinamen an die
Stelle von Favenio treten kann. Beide Apps werden als eine Transaktion
getauscht; scheitert ein Schritt, wird die Wiederherstellung beider alten
Stände versucht.
`./install.sh --dmg <pfad>` installiert stattdessen aus einem fertigen DMG,
`./install.sh --verify-only` baut, notarisiert und prüft ohne Installation.
Mit `--dmg <pfad>` prüft es nur das vorhandene Image und dessen Bundles. Auch die Bundles in
einem DMG brauchen ihr eigenes angeheftetes Ticket, damit sie offline starten;
sehr alte DMGs, die es nur am Image tragen, werden abgelehnt. Beide Skripte
prüfen außerdem, dass die Bundles auf den Produktions-Update-Feed zeigen:
`build-app.sh` nimmt für lokale End-to-End-Tests ein abweichendes
`SPARKLE_FEED_URL` an, eine damit installierte oder ausgelieferte App wird
abgelehnt.

## Schnellstart (CLI)

```bash
# Dateinamen suchen („enthält“, Groß-/Kleinschreibung egal)
./favenio.py rechnung ~/Documents

# Glob-Muster (matcht den ganzen Namen)
./favenio.py "*.sketch" ~/Projekte

# Genauer Dateiname — ohne -e ist „release.sh" ein Teilstring und findet
# auch „test-github-release.sh"
./favenio.py -e release.sh ~/git

# Nur zwei Ordnerebenen tief (wie find -maxdepth): welche Projekte haben
# ein Release-Skript?
./favenio.py -e --max-depth 2 release.sh ~/git

# Im Dateiinhalt suchen, auch innerhalb von Archiven
./favenio.py -c "Kündigungsfrist" ~/Documents

# Regulärer Ausdruck, Groß-/Kleinschreibung beachten
./favenio.py -r -s "rechnung-\d{4}" .

# Archive in Archiven durchsuchen (Tiefe 2)
./favenio.py -c geheim ~/Backups --archive-depth 2

# Archive ignorieren
./favenio.py notiz . --no-archives
```

Treffer in Archiven werden mit `!/` markiert:

```
backup.tar.gz!/sicherung/alt.txt:1
aussen.zip!/innen.zip!/tief/verstecktes.txt
```

Bei Inhaltssuche hängt `:N` die Zeilennummer des ersten Treffers an.

Kommt ein Eintragsname mehrfach in einem ZIP- oder TAR-Archiv vor
(einschließlich gzip/bzip2/xz-komprimierter TARs), verwenden Suche und
Extraktion den letzten Eintrag. Bei über `bsdtar` gelesenen Formaten,
einschließlich TAR.ZST, gilt der erste Eintrag.

## Skripte und Automatisierung

- **`--json`**: Ein Treffer pro Zeile als JSON-Objekt (JSONL), etwa
  `{"path": "...", "type": "member", "isDirectory": false, "filesystemPath": "/tmp/a.zip", "archiveMembers": ["innen.txt"], "archiveMemberBytes": ["aW5uZW4udHh0"], "line": 2}`.
  `path` bleibt die menschenlesbare Darstellung; Automation sollte die
  eindeutigen strukturierten Felder verwenden. Jeder Treffer trägt `path`,
  `type`, `isDirectory`, `filesystemPath` und `archiveMembers`. Archivtreffer
  tragen außerdem `archiveMemberBytes`: die exakte Base64-Namensidentität
  jeder Stufe. Inhaltstreffer
  zusätzlich `line`. Dateien tragen `size` (entpackte Bytes), **soweit das
  Format die Größe vorab nennt**: normale Dateien, Zip- und Tar-Einträge ja,
  einzeln komprimierte Dateien (`.gz`, `.bz2`, `.xz`) und über `bsdtar`
  gelesene Einträge (7z, ISO, `.tar.zst`) nein — dort steht die Größe erst
  nach vollständigem Entpacken fest, und die Suche endet beim ersten Treffer.
  Das Feld fehlt ebenfalls, wenn sich die Größe einer normalen Datei nicht
  ermitteln lässt (zum Beispiel bei einem toten Symlink). `size` ist also ein
  optionales Feld. Für „ist das ein Ordner?"
  `isDirectory` fragen, nicht `type`: Ein **Ordner innerhalb eines Archivs**
  kommt genau wie eine Datei als `"type": "member"` an. Metadatentreffer
  tragen zusätzlich `field` und `value`; mit Maßfilter tragen Treffer `width`
  und `height` (Pixel). Alle vier sind optional. `modified` und `created`
  sind Änderungs- und Erstellungszeit als Unix-Sekunden (Gleitkomma):
  normale Dateien und Ordner tragen beide (aus derselben `stat`-Abfrage wie
  `size`), Zip- und Tar-Einträge nur `modified` aus dem Archivkatalog,
  `bsdtar`-Einträge und einzeln komprimierte Dateien keines — beide Felder
  sind also optional.
- **Exit-Codes** wie bei grep: `0` = Treffer, `1` = keine Treffer,
  `2` = Fehler (ungültiger Regex, Pfad fehlt, und jeder unerwartete Fehler,
  der den Lauf abgebrochen hat — ein abgebrochener Lauf darf nie wie ein
  leeres Ergebnis aussehen). Ein geschlossener Leser (`| head -1`, auch
  `2>&1 | head -1`) ist kein Fehler: Der Lauf endet still mit 0 bzw. 1 wie
  bei grep.
- **Warnungen** (unlesbare Dateien, kaputte Archive) gehen nach stderr;
  die Suche läuft weiter, und stdout bleibt sauber parsebar.

```bash
./favenio.py --json -c "TODO" src/ | jq -r .path | sort -u
```

Beginnt das Suchmuster mit `-`, steht davor `--`, damit es nicht als Option
gelesen wird: `./favenio.py -- -entwurf ~/Dokumente`.

Seit 0.36.0 bietet Favenio außerdem einen lokalen Bundle-Helfer, der das sichtbare
Hauptfenster konfiguriert, Suchen startet und abbricht, begrenzte Ergebnisseiten
liest und Treffer über ihre Identität auswählt. Der versionierte JSON-Vertrag
steht unter [lokaler Suchsteuerung](LOCAL-CONTROL.md).

Einen einzelnen Treffer auswählen und im Treffermenü oder unter „Ablage“
**In Fastra zeigen** wählen. Fastra ab 1.137.0 übernimmt eine eigene
schreibgeschützte Inhaltskopie mit exakter Archividentität und Quellengeneration.
Inhaltstreffer werden vor dem UTF-16-Sprung erneut geprüft; nicht belegbare
Fundpositionen bleiben ausdrücklich ungebunden. Eine Nichtstandardkodierung
braucht Fastras Decoderfähigkeit und fehlerfreie Textbindung. Die Übergabe ist
auf 256 KiB Blattinhalt begrenzt und im selben Menü abbrechbar.
Auch reine Filtersuchen im Inhaltsmodus lassen sich übergeben; ohne Suchbegriffe
öffnet sich die Kopie am Anfang ohne belegte Fundposition.

Suchaufzeichnungen (0.38.0) können einen begrenzten gespeicherten Trefferstand ohne Suche wieder öffnen oder seine Konfiguration ausdrücklich mit neuer Laufkennung erneut suchen. Historische Dateiinhalte werden dabei nicht gespeichert. Siehe [Aufnahmebefehle](LOCAL-CONTROL.md#suchaufzeichnungen-ab-0380).

Die macOS-Haupt-App bietet **Ablage → Suchstand aufzeichnen…**,
**Suchaufzeichnung öffnen…** und **Suche erneut ausführen und vergleichen**.
Der Vergleich zeigt neu und nur früher gefundene Treffer sowie die bekannte
Abdeckung beider Läufe. [Vergleich und Grenzen](LOCAL-CONTROL.md#vergleich-in-der-macos-haupt-app)
Filteränderungen behalten den Aufnahmehinweis, bis eine neue Suche oder eine
andere Trefferliste den Stand ersetzt. Beim Laden einer Vorlage bleiben auch
die Bestätigung und ein Hinweis auf einen fehlenden Ordner neben der
Aufnahmeherkunft sichtbar.

## Optionen

Die [CLI-Referenz](CLI-REFERENCE.de.md) beschreibt alle Optionen, Suchregeln,
Archive, Dokumenttext, OCR und Metadatenfilter.

## GUI (Favenio.app)

Mit ⌘V oder ⇧⌘V setzt du in beiden macOS-Suchfeldern reinen Text ein.
Die Haupt-App färbt reguläre Ausdrücke weiterhin selbst ein.

In beiden Apps stehen die Bildmaße und die folgenden Filter hinter dem
Aufklapp-Schalter **Weitere Filter**; zugeklappt nennt er die Zahl der
gesetzten Filter. Der Zustand bleibt je App erhalten.
Die Zeilen **Größe**, **Geändert** und **Erstellt** bieten jeweils eine Von-
und Bis-Grenze. Alle Grenzen sind inklusive. Größe akzeptiert ganze Bytes ab
0, optional mit B, KiB, MiB, GiB oder TiB. Kalenderknöpfe erlauben die Wahl von
Datum, Uhrzeit und Zeitzone; rohe ISO-Eingaben bleiben verfügbar. Rohe Zeitpunkte
brauchen ISO 8601 mit `Z` oder Offset, etwa `2026-09-05T12:00:00+02:00`.
Ein rohes Datum ohne Uhrzeit/Zone ist ungültig. Leer bedeutet keine Grenze. Diese Filter
funktionieren auch ohne Suchtext und werden von Quick vollständig übergeben.
Der Python-Kern meldet ungültige Eingaben konkret in der Statuszeile.

Im Feld **Ausschließen** steht ein Muster je Zeile, zum Beispiel
`node_modules` oder `Cache/*.zip`; leer zeigt es solche Beispiele als
Platzhalter, und der ?-Knopf daneben erklärt die Regeln. Return beginnt eine neue Zeile. Leere Zeilen
werden ignoriert; Leerzeichen gehören zum Muster. Die Schnellsuche übergibt
alle Muster an die Haupt-App. Groß-/Kleinschreibung gilt unabhängig vom
Suchtext; die Musterregeln entsprechen `--exclude` weiter oben.

Beide Apps lesen Suchtreffer im Hintergrund und übernehmen begrenzte Pakete.
Stopp und Suchwechsel brechen auch einen Lauf mit vielen ausstehenden Treffern
ab. Eine JSONL-Zeile über 1 MiB beendet den Lauf mit einer konkreten Fehlermeldung.

Der Umschalter **Name / Inhalt / Metadaten / Dokumenttext** sagt, wogegen das Muster läuft;
im Metadaten-Modus grenzt ein Feldmenü auf ein Feld ein. Die Zeile
**Bildmaße** (Breite und Höhe je von/bis) filtert per UND und funktioniert auch
allein ohne Muster. In beiden Apps werden ungültige Maßfelder rot markiert;
Statuszeile und Feldhinweis nennen den Fehler. Suche und Übergabe an die
Haupt-App bleiben bis zur Korrektur gesperrt. Maßfelder starten die Suche nur
mit Return, nicht beim Verlassen des Felds. Leer heißt keine Grenze,
`1.000 px` heißt 1000. Negative Zahlen, Dezimalzahlen, Zahlenüberlauf und
von > bis werden abgelehnt. Bei der Namenssuche stehen Name und Pfad nebeneinander.
Bei der Inhaltssuche folgen dem Namen die Fundstelle und ein Textausschnitt.
Ein Rechtsklick auf die Spaltenköpfe öffnet die Spaltenauswahl. Jede Suchart
merkt sich Reihenfolge, Breite und Sichtbarkeit. Der Pfad ist relativ zum
Suchordner. Bei einem Archivmitglied steht zum Beispiel `archiv.zip!/ordner`.
Die zweizeilige Ansicht zeigt den Pfad unter dem Namen.

Aus der Trefferliste heraus:

- **Doppelklick**: Öffnet die Datei. Archiv-Einträge werden einmal in einen
  app-eigenen Temp-Ordner ausgepackt und für Vorschau, Öffnen, Finder und Ziehen
  wiederverwendet. Das Auspacken läuft im Hintergrund; die Fußzeile sagt es
  solange, ⎋ bricht ab
- **Rechtsklick**: Öffnen / **Öffnen mit…** (alle passenden Apps) /
  Im Finder zeigen / Pfad kopieren
- **In den Finder ziehen** funktioniert in beiden Apps aus der Tabelle und
  den Miniaturen. Originaldateien und Ordner verschiebt der Finder auf demselben
  Volume. Auf ein anderes Volume kopiert er sie. **Alt (⌥)** wählt Kopieren,
  **Cmd (⌘)** Verschieben. Der Finder zeigt die Aktion am Mauszeiger an.
  **⌘Z im Finder** macht sie rückgängig. Andere Ziel-Apps bestimmen selbst,
  welche Aktionen sie annehmen.
  Enthält die Auswahl einen Archivtreffer, lässt sie sich nur kopieren. Einen
  noch nicht ausgepackten Eintrag liefert Favenio beim Ablegen als Dateiversprechen.
- **Leertaste**: QuickLook-Vorschau. Der Tastaturfokus bleibt in der
  Trefferliste, mit Pfeil hoch/runter wandert die Vorschau also durch die
  Treffer
- **Weitere Begriffe**: Unter *Weitere Filter* nimmt das Feld *Weitere
  Begriffe* je Zeile einen zusätzlichen Begriff; alle müssen ebenfalls
  zutreffen (`--term`, siehe oben). Die Spalte „Fundstelle" nennt dann je
  Begriff die Zeile oder das Feld

**Suchvorlagen** (Menü *Vorlagen*): *Suche als Vorlage sichern…* (⌘S)
speichert Muster, die geordneten Suchdateien und -ordner und alle Optionen — Modus,
Metadatenfeld, Bildmaße, Größen-/Datumsgrenzen, Ausschlüsse und alle
Schalter — unter einem Namen in
`~/Library/Application Support/Favenio/search-templates.json` (versioniertes
JSON; die Optionen stehen in derselben Form wie in der URL der Schnellsuche,
geladene Vorlage, CLI-Argumente und Übergabe beschreiben also dieselbe
Suche). Ein Klick auf eine Vorlage befüllt das Fenster, ohne die Suche zu
starten. Fehlende gespeicherte Bereiche bleiben mit Pfad sichtbar und blockieren
eine neue Suche. Eine Vorlage ohne gespeicherte Bereiche behält die aktuelle Auswahl. *Vorlagen verwalten…* zeigt die Liste
zum Laden, Umbenennen und Löschen. Rohtexte bleiben wie eingegeben: Ein
ungültiger Wert ist nach dem Laden sichtbar und wird beim Suchstart
bemängelt. Die Regex-Vorlagen unter **Weitere Filter** sind davon getrennt eine
Einfügehilfe.

Die Fußzeile zählt Treffer, Datenmenge und die Anzahl der Ordner, auf die sie
sich verteilen; ab zwei markierten Zeilen auch die Größe der Auswahl. Steht ein
`≥` vor der Datenmenge, hat mindestens eine Datei keine vorab bekannte Größe
(siehe `size` im JSON-Vertrag).

### Suchbericht

Nach einer Suche ohne Treffer nennt der Status die Abdeckung oder einen Grund
für ihre Einschränkung. Im macOS-Hauptfenster steht der Suchbericht direkt
daneben. Wenn ein Ansichtsfilter alle Treffer ausblendet, meldet das Fenster dies.

„Suchbericht…“ erklärt in beiden Apps Auslassungen nach Gründen: absichtliche
Ausschlüsse, technische Lesefehler und ausgeschöpfte Budgets. Gezählt werden
Ereignisse, keine eindeutigen Dateien; pro Grund gibt es höchstens drei gekürzte
Pfadbeispiele. „Bericht exportieren…“ speichert auf Anforderung den beim Klick
festgehaltenen Stand als JSON, auch während einer laufenden Suche. Kriterien,
Grenzen und Abschlusszustand bleiben sichtbar. Warnungen, Abbruch und die
Quick-Treffergrenze sind keine vollständige Abdeckung. Der Bericht ergänzt
keinen Vollscan; [Datenvertrag und Grenzen](SEARCH_REPORT.md).

### Trefferliste verfeinern, exportieren, aufräumen

Unter Linux zeigt **Eingangsreihenfolge** Treffer in der Reihenfolge ihres
Eintreffens und hängt neue Zeilen an die ungefilterte, ungruppierte Liste an.
[Messung unter Linux](LINUX.md#große-trefferlisten)

**Tabelle / Miniaturen** schaltet dieselbe Trefferliste zwischen Zeilen und Bildraster um. Auswahl, Sortierung, Gruppen, QuickLook, Öffnen und Drag-and-drop bleiben gemeinsam. Nur sichtbare Rasterbilder werden im Hintergrund geladen; fehlende Miniaturen nennen den Grund. Miniaturen lesen unabhängig von der Suchoption ausschließlich lokale Inhalte. [Grenzen und Dateiaktionen](THUMBNAILS.md).

**Dubletten prüfen…** prüft in beiden Apps eine festgehaltene Auswahl oder alle aktuell gefilterten Treffer. Ordner bleiben ausgenommen. Archivmitglieder verwenden denselben Materialisierer wie Öffnen und Vorschau; Archivdateien bleiben getrennte ganze Dateien. Größe grenzt Kandidaten ein, danach liest der Python-Kern den vollständigen SHA-256 und bestätigt passende Inhalte byteweise. Gruppen benennen Hardlinks und symbolische Verknüpfungen ohne behauptete Speicherersparnis. Fortschritt, Abbruch, geänderte Quellen und Teilprüfungen bleiben sichtbar. Die lokale Inhaltsoption je Prüfung übernimmt zunächst die aktuelle Suchwahl. [Grenzen und Belegschema](DUPLICATES.md).

**Gruppieren** ordnet die Treffer nach Ordner, Endung oder Quellarchiv. Gruppen lassen sich ein-/aufklappen; ihre Überschriften sind keine Dateien. Der vollständige Export enthält ausdrücklich auch eingeklappte gefilterte Treffer. **Quellarchiv im Finder zeigen** führt zur äußeren Archivdatei, **Archivkette anzeigen…** erklärt die einzelnen Stufen. [Gruppierung und Archivquelle](RESULT_GROUPS.md).

Beide Apps durchsuchen über **Ablage → Suchbereiche bearbeiten…** (⇧⌘O) mehrere Dateien und Ordner in einer geordneten Liste. Überlappende Treffer erscheinen einmal; eine fehlende Wurzel blockiert den gesamten neuen Start. Vorlagen, Quick-Übergabe und Aufzeichnungen erhalten dieselbe Liste. [Suchbereiche und Migration](SEARCH_ROOTS.md).

Beide Apps begrenzen über **Regeln…** vorhandene Treffer nach bekannten Namen, Pfaden, Endungen, Fakten und erfassten Finder-Eigenschaften. **x von y Treffern** zeigt gefilterte und ursprüngliche Menge; **Zurücksetzen** stellt versteckte Zeilen ohne erneute Suche wieder her. Fehlende Fakten erfüllen auch negative Bedingungen nicht. Auswahlaktionen und Auswahl-Exporte verwenden aufgeklappte Trefferzeilen; der vollständige Export enthält alle gefilterten Treffer; Aufzeichnungen bewahren den gesamten Quellstand. Die Quick-Übergabe berücksichtigt auch ausgeblendete Treffer. Neue Suchen setzen den Ansichtsfilter zurück. Einzelheiten: [Trefferfilter](RESULT_FILTER.md).

Diese Einträge stehen im Menü **Ablage** und im Rechtsklick-Menü der
Trefferliste. Die Kürzel, die auf der Auswahl arbeiten (⌫, ⌘⌫, ⇧⌘E), gelten
nur, solange die Trefferliste den Fokus hat — im Suchfeld löscht ⌫ weiterhin
ein Zeichen. ⌘E exportiert alle gefilterten Treffer samt eingeklappter Gruppen und gilt, sobald das Hauptfenster
aktiv ist; in einem Dialog gilt es nie.

| Aktion | Kürzel | Wirkung |
| --- | --- | --- |
| Aus Trefferliste entfernen | ⌫ | Wirft Zeilen nur aus der **Anzeige**. Die Dateien bleiben unangetastet. Damit lässt sich eine große Trefferliste schrittweise auf das eindampfen, was wirklich gemeint war |
| In den Papierkorb legen | ⌘⌫ | Legt die Dateien nach Rückfrage in den Papierkorb — wie im Finder, mit demselben Geräusch, und aus dem Papierkorb zurückholbar. Einträge *in* einem Archiv werden ausgelassen und genannt: Hinter ihnen liegt keine eigene Datei |
| Alle Treffer exportieren… | ⌘E | Schreibt alle gefilterten Treffer samt eingeklappter Gruppen in eine Datei |
| Auswahl exportieren… | ⇧⌘E | Dasselbe nur für die markierten Zeilen |

Der Export verwendet den beim Aufruf gewählten Trefferstand und schreibt im
Hintergrund; die Suche bleibt bedienbar. Die Fußzeile zeigt Export und Suche
nebeneinander. Bis zum Abschluss ist kein weiterer Export möglich. Die
Ausgabedatei wird atomar ersetzt. Große Exporte werden weiterhin vollständig
im Speicher aufgebaut; die Hintergrundverarbeitung spart diesen Speicher nicht.

Der Sichern-Dialog bietet vier Formate an:

| Format | Wofür |
| --- | --- |
| Pfade, eine Zeile pro Treffer (`.txt`) | Das, was Kommandozeilenwerkzeuge erwarten: `xargs`, `while read`, `grep -f` |
| Pfade, NUL-getrennt (`.txt`) | Dieselbe Liste für `xargs -0`. Ein Dateiname darf unter macOS jedes Zeichen außer `/` und NUL enthalten — auch einen Zeilenumbruch. Nur diese Form überträgt deshalb **jeden** Namen unversehrt |
| JSON Lines (`.jsonl`) | Dieselben Objekte, die `favenio.py --json` schreibt (`path`, `type`, `isDirectory`, `filesystemPath`, `archiveMembers`, optional `size`/`line`/`modified`/`created`) — für `jq` und eigene Skripte |
| CSV (`.csv`) | Für Tabellenkalkulation; mit UTF-8-BOM, sonst liest Excel unter macOS Umlaute falsch. Zeitstempel als ISO 8601 |

In den beiden Pfadformaten steht derselbe Pfad wie bei „Pfad kopieren": bei
einer normalen Datei ihr POSIX-Pfad, bei einem Archiv-Eintrag der Pfad in
`!/`-Notation, den `favenio.py --extract` wieder versteht (ein Eintragsname,
der selbst `!/` enthält, wird gegen die Eintragsliste des Archivs aufgelöst).
Ein Archiv-Eintrag hat keinen eigenen POSIX-Pfad; ihn stillschweigend
wegzulassen wäre schlimmer, als ihn kenntlich zu machen.

```bash
# Einen NUL-getrennten Pfadexport mit gewöhnlichen Dateien durchsuchen
xargs -0 grep -l TODO < Favenio-Treffer.txt
```

Die GUI ist nur ein Frontend: Gesucht wird immer über `favenio.py`.

## Schnellsuche (FavenioQuick.app)

Spotlight-Ersatz für die Finder-Toolbar: `FavenioQuick.app` bei
gedrückter **Cmd-Taste** in die Kopfleiste eines Finder-Fensters ziehen.

- Ein Klick aufs Icon öffnet ein kleines normales App-Fenster (kein Dock-Icon)
- **Return** startet die gewählte Suche in dem Suchbereich, der neben dem Feld
  steht — voreingestellt ist der Ordner des vordersten Finder-Fensters.
  Archive sind ein zuschaltbarer Schalter und **standardmäßig aus**; für
  Treffer im Archiv **In Archiven** ankreuzen
- Direkt unter dem Suchfeld wählst du **Name**, **Inhalt**, **Metadaten**
  oder **Dokumenttext**. Der Archivschalter daneben bleibt beim Wechsel erreichbar.
- Unter **Weitere Filter** kannst du nur Dateien oder nur Ordner anzeigen.
  Dort lassen sich auch die minimale und maximale Breite und Höhe in Pixeln
  festlegen. Diese Maße funktionieren auch ohne Suchbegriff.
- Die Ergebnisspalten sind sortierbar und verschiebbar; horizontales Scrollen
  macht lange Quellpfade zugänglich
- Quick zeigt alle bisherigen Treffer. Läuft die Suche nach fünf Sekunden noch,
  pausiert sie am nächsten Leseblock oder Objekt, auch beim Lesen von TAR-Katalogen
  und Entpacken verschachtelter Archive. Ein laufender Dokumentleser oder
  Dateisystemzugriff kann länger dauern. **Fortsetzen** durchsucht den Rest im
  selben Fenster. Die Statuszeile zeigt die Pause und meldet nach Abschluss,
  ob der Suchbereich vollständig durchsucht wurde oder Bereiche ausgelassen wurden.
- **Alle in Favenio** (⌘↩) öffnet dieselbe Suche in der Haupt-App. Bisherige
  Treffer erscheinen dort sofort, bis zu 8 MiB. Bis zu 20 markierte Treffer
  haben Vorrang und bleiben markiert, soweit die Auswahldaten in die Übergabedatei
  passen. Die Haupt-App durchsucht den gesamten Bereich.
- **Esc** schließt eine offene Vorschau; bei leerem Feld beendet es die Schnellsuche

Der Suchbereich wird nie stillschweigend geraten. Solange der Finder befragt
wird, sagt das Menü das, und eine Suche wartet kurz, statt anderswo zu starten.
Lässt sich der Ordner nicht ermitteln — Automation verweigert, kein
Finder-Fenster offen, Finder antwortet nicht —, wird der Grund gezeigt und der
tatsächlich durchsuchte Ordner benannt.

Hinweis: Beim ersten Suchlauf über den Benutzerordner fragt macOS
unter Umständen nach Zugriff auf Schreibtisch und Dokumente (TCC).
Einmal erlauben genügt. Den Finder nach dem aktuellen Ordner zu fragen braucht
eine eigene Freigabe (Systemeinstellungen → Datenschutz & Sicherheit →
Automation).

Was die Apps erkennen, zeigt ohne jedes Fenster:

```bash
FavenioQuick.app/Contents/MacOS/FavenioQuick --finder-scope
```

Eine JSON-Zeile mit den erkannten Ordnern (vorderstes Fenster zuerst).
Exit-Code 0 = Ordner ermittelt, 1 = kein Finder-Fenster, 2 = Fehler
(auch verweigerter Zugriff).

## Tests

```bash
python3 -m unittest discover -s tests            # Unit-Tests (Kern)
/usr/bin/python3 -m unittest discover -s tests   # Interpreter der Apps
./build.sh                                     # bauen, Integration und Bundles prüfen
```

`build-app.sh` führt beide Integrationstests aus lokalen Test-Bundles aus und
prüft Ressourcen und Update-Anbindung in den beiden Produkt-Bundles. Release-Änderungen stehen in [CHANGELOG.md](../CHANGELOG.md).

## Datenschutz

Favenio sucht in lokalen Prozessen. Umfasst die Suche Netzlaufwerke oder
synchronisierte Ordner, können Lesezugriffe Daten vom Anbieter abrufen. Auf
unterstützten macOS- und Windows-Systemen lässt sich die Suche auf
[lokal vorhandene Inhalte](LOCAL_CONTENT.md) begrenzen. Aufzeichnungen,
Exporte und Diagnoseberichte können Pfade oder Textausschnitte enthalten.
Updateprüfungen kontaktieren die eingestellten Release-Dienste.

## Lizenz

[MIT](../LICENSE). Siehe [Drittanbieterhinweise](../THIRD-PARTY.md) und die
[Hinweise zur Windows-Ausgabe](../windows/THIRD-PARTY-NOTICES.txt).
