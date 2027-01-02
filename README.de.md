[English](README.md) · **Deutsch**

# Favenio

Favenio ist eine schnelle Dateisuche für macOS, Windows und Linux. Sie
durchsucht einen oder mehrere Ordner samt allen Unterordnern. Du kannst nach
Datei- und Ordnernamen suchen, nach einem Satz in einer Textdatei, einem PDF
oder einem Word-Dokument (DOCX) und nach Stichwörtern in den Metadaten deiner
Fotos. Auf Wunsch durchsucht Favenio auch verschachtelte Archive.

Die Suche startet ohne Index. Die ersten Treffer erscheinen, während
Favenio die übrigen Ordner durchsucht. Um auch bei großen Dateibeständen
Zeit zu sparen, prüft Favenio die einfachsten Bedingungen zuerst. Suchst du
zum Beispiel Fotos ab 5 MB mit dem Stichwort „Island“, liest Favenio nur
die Metadaten von Dateien, die groß genug sind. [Messwerte](docs/PERFORMANCE.md)

Für einen schnellen Blick in den aktuellen Ordner gibt es **FavenioQuick**.
In der **Haupt-App** kannst du eine Suche weiterverfolgen, Treffer aus
mehreren Suchen sammeln und Ordner vergleichen. Beide Apps unterstützen
dieselben vier Suchmodi.

[Installation](#installation) · [Erste Suche](#deine-erste-suche) · [Beispiele](#vier-suchen-aus-dem-alltag) · [Handbuch](docs/USER-GUIDE.de.md) · [CLI-Referenz](docs/CLI-REFERENCE.de.md) · [Änderungen](CHANGELOG.md)

## Favenio · Haupt-App

In welcher Reisenotiz stand etwas über das Polarlicht am Leuchtturm?
Die Haupt-App zeigt zu jedem Treffer einen Textausschnitt. Unten siehst du
die Fundstelle aus der ausgewählten Datei. Mit **Mehr Kontext** kannst du
die Zeilen davor und danach lesen.

![Favenio auf macOS. Die Inhaltssuche nach „Polarlicht“ zeigt acht Treffer und unten die markierte Zeile aus „05 Nachtwanderung.md“.](assets/screenshots/main-window.png)

## Was kannst du durchsuchen?

| Suchmodus | Wann er dir hilft |
| --- | --- |
| **Name** | Du kennst den Namen einer Datei oder eines Ordners nur zum Teil. Mit **Ähnliche Namen** findest du auch Treffer, wenn du dich vertippt hast. |
| **Inhalt** | Du suchst eine Formulierung in einer Textdatei, eine Fehlermeldung in einem Protokoll oder einen Funktionsnamen im Quellcode. |
| **Metadaten** | Du suchst ein Foto nach einem Stichwort, ein PDF nach dem Autor oder einen Musiktitel nach dem Album. Mit [ExifTool](docs/CLI-REFERENCE.de.md#metadaten--und-bildmaßsuche) durchsucht Favenio 21 Textfelder, darunter Titel, Beschreibung, Kommentar, Künstler und Genre. |
| **Dokumenttext** | Favenio liest den Text aus PDF, DOCX, ODT, EPUB, XLSX und PPTX. So findest du eine Vertragsklausel auf einer PDF-Seite oder eine Bestellnummer in einer Tabellenzelle. Für Bilder und gescannte PDF-Seiten kannst du die lokale Texterkennung (OCR) einschalten. |

Für die Metadatensuche brauchst du das Zusatzprogramm ExifTool. Auf dem
Mac kannst du unter **Zusätzliche Kriterien** auch ohne ExifTool nach
**Finder-Tags** und **Finder-Kommentaren** suchen. Der Finder speichert
sie getrennt von den Stichwörtern, die in einem Foto eingebettet sind.

## Deine erste Suche

1. **Ordner wählen.** Öffne das Menü neben dem Suchfeld. Auf dem Mac
   bietet Favenio dort die Ordner an, die gerade in deinen Finder-Fenstern
   geöffnet sind. So kannst du direkt im gewünschten Ordner suchen, ohne
   dich erneut durch die Ordnerstruktur zu klicken. Mit **⇧⌘O** kannst du
   mehrere Ordner gemeinsam durchsuchen, etwa „Dokumente“ und „Downloads“.
2. **Suchmodus wählen.** Steht „Polarlicht“ im Dateinamen, wähle **Name**.
   Steht es im Text einer Notiz, wähle **Inhalt**. Für ein PDF oder eine
   Word-Datei wählst du **Dokumenttext**, für ein Foto mit dem Stichwort
   „Polarlicht“ **Metadaten**.
3. **Suche starten.** Gib deinen Suchbegriff ein. Wenn du auch Dateien in
   ZIP-Archiven finden möchtest, schalte die Archivsuche ein. Drücke dann
   die Eingabetaste.
4. **Treffer eingrenzen.** Gib über der Liste einen Teil des Namens oder Pfads
   ein, etwa `Finnland`. Favenio filtert die vorhandenen Treffer sofort.
   Löschst du den Filtertext, siehst du wieder die ganze Liste.

## FavenioQuick · Schnellsuche

Auf dem Mac startet FavenioQuick nach einer Eingabepause von 0,6 Sekunden.
Mit **↓** wechselst du in die Liste, mit der **Leertaste** siehst du die
ausgewählte Datei in Quick Look. Läuft die Suche nach fünf Sekunden noch,
pausiert Quick. **Fortsetzen** sucht bis zum Ende. Mit **⌘↩** übernimmst du
die Suche in die Haupt-App.

Unter **Weitere Filter** kannst du die Suche schon vor dem Start eingrenzen.
Hier sucht Quick nach „Island“ im Namen, berücksichtigt Dateien bis 5 MiB
und lässt den Ordner „Archiv“ aus.

![FavenioQuick auf macOS mit aufgeklappten Filtern für Bildmaße, Größe, Zeiträume, Ausschlüsse und weitere Suchbegriffe.](assets/screenshots/quick-search.png)

[So findest du die Filter in Quick auf macOS, Linux und Windows](docs/USER-GUIDE.de.md#quick-auf-den-drei-systemen)

## Vier Suchen aus dem Alltag

**Welche PDFs habe ich in den letzten sieben Tagen bearbeitet?** Wähle
**Name** und **Dateien**, gib `*.pdf` ein und öffne unter **Weitere Filter**
den Kalender neben **Geändert**. Wähle **Letzte sieben Kalendertage**. Auf dem Mac
kannst du die Suche mit **⌘S** als Vorlage speichern. Bei jedem neuen
Suchlauf zählt Favenio vom aktuellen Tag aus zurück.

**In welcher Rechnung steht die Bestellnummer?** Wähle **Dokumenttext**
und suche nach der Nummer. Wenn du sie nur teilweise kennst, ergänze unter
**Weitere Begriffe** den Lieferantennamen. Die beiden Angaben dürfen auf
verschiedenen Seiten stehen. Für eingescannte Rechnungen schalte zusätzlich
die Texterkennung für PDF-Seiten ein.

**Welche Fotos eignen sich für den Druck?** Suche unter **Metadaten** nach
`Island` und setze die Mindestbreite auf 3.000 Pixel. Wechsle zu
**Miniaturen**, um die Motive zu vergleichen. Wenn du alle Bilder ab dieser
Breite sehen möchtest, reicht im Modus **Name** die Breite allein. Das
Suchfeld kann leer bleiben.

**Wo liegt die letzte Fassung eines Vertrags?** Suche nach `Vertrag` im
Namen. Kombiniere unter **Zusätzliche Kriterien** die Endungen `pdf` und
`docx` mit **ODER** und sortiere die Treffer nach Änderungsdatum. Schalte
die Archivsuche ein, wenn auch alte ZIP-Dateien infrage kommen. Ein Pfad
wie `Umzug.zip!/Mietvertrag.pdf` zeigt dir, in welchem Archiv die Datei liegt.

Mit **UND** und **ODER** kannst du solche Bedingungen auch verschachteln.
Bei wiederkehrenden Mustern wie Rechnungsnummern helfen reguläre Ausdrücke.
Mit `Rechnung-[0-9]{4}` im Regex-Modus findest du zum Beispiel
`Rechnung-2026.pdf`.

## Mit den Treffern weiterarbeiten

- **Die Liste eingrenzen.** Mit **Weitere Filter** legst du vor der Suche
  fest, welche Dateien Favenio prüft. **Regeln…** arbeitet dagegen mit den
  vorhandenen Treffern. Du kannst zum Beispiel nur eine Dateiendung anzeigen
  und den Filter wieder entfernen, ohne die Ordner neu zu durchsuchen.
- **Überblick behalten.** Gruppiere Treffer nach Ordner, Endung oder Archiv.
  Auf dem Mac kannst du per Rechtsklick auf den Tabellenkopf Spalten wählen
  oder den Pfad unter dem Namen einblenden.
- **Kopien finden.** Sammle Dateien aus mehreren Suchen in der **Merkliste**.
  **Dubletten prüfen** vergleicht den Inhalt Byte für Byte, auch bei
  unterschiedlichen Dateinamen. Es wird nichts automatisch gelöscht.
  Der **Ordnervergleich** zeigt, welche Dateien am gleichen relativen Pfad
  voneinander abweichen oder auf einer Seite fehlen.
- **Ergebnisse sichern.** Exportiere die Auswahl oder die Trefferliste als
  Pfadliste, CSV für eine Tabellenkalkulation oder JSON Lines für Skripte.
  Auf dem Mac kannst du mit **Ablage → Suchstand aufzeichnen…** auch einen
  Stand festhalten und später vergleichen, welche Treffer hinzugekommen
  oder weggefallen sind. Die Aufzeichnung enthält keine Kopien der Dateien.

## Wie vollständig war die Suche?

Bei **Abdeckung eingeschränkt** konnte Favenio einen Teil der Suche nicht
abschließen. Öffne den **Suchbericht**, bevor du aus einer leeren Liste
schließt, dass eine Datei fehlt. Er unterscheidet deine Ausschlüsse von
Problemen wie fehlenden Leserechten, beschädigten Archiven oder
verschlüsselten PDFs und zeigt Beispiele für betroffene Pfade.

Die Suche läuft lokal. Bei Netzlaufwerken und synchronisierten Ordnern kann
das Lesen einen Download auslösen. Für iCloud Drive auf APFS gibt es ab
macOS 13 **Nur lokal vorhandene Inhalte lesen**. Auch bei ausgelagerten
Dateien kannst du weiterhin nach Namen suchen. [Unterstützung und Grenzen](docs/LOCAL_CONTENT.md)

Die Suchhistorie ist anfangs ausgeschaltet.

Die [Funktionsübersicht](docs/FEATURES.md) und das [Handbuch](docs/USER-GUIDE.de.md)
beschreiben weitere Optionen, Tastenkürzel und Unterschiede zwischen den
Betriebssystemen.

## Installation

Die Beispiele beschreiben Version **0.77.5**.

- **macOS 12 oder neuer, Apple Silicon**. Öffne das DMG aus dem
  [aktuellen Release](https://github.com/DanielMuellerIR/favenio/releases/latest)
  und ziehe beide Apps nach Programme. Der Suchkern nutzt Apples
  `/usr/bin/python3`. OCR und der Schutz vor Cloud-Downloads benötigen macOS 13.
- **Windows 11, x64 oder ARM64**. Das [aktuelle Release](https://github.com/DanielMuellerIR/favenio/releases/latest)
  enthält Setup und portable ZIP-Dateien. Die EXE-Dateien haben keine
  Authenticode-Signatur. [Installation, Updates und Grenzen](docs/WINDOWS.md).
- **Linux, x86-64**. Die Apps benötigen GTK ab 4.14, glibc ab 2.39,
  OpenSSL 3 und Python ab 3.10. [Signiertes Paket installieren](docs/LINUX.md#signiertes-paket-installieren).

## Im Terminal

`favenio.py` benötigt Python ab 3.9 und verwendet die Standardbibliothek.
Für PDF-Text brauchst du zusätzlich den [PDF-Helfer](docs/DOCUMENT_TEXT.md),
für eingebettete Metadaten ExifTool. DOCX, ODT, EPUB, XLSX und PPTX liest
das Skript selbst. [Voraussetzungen](docs/USER-GUIDE.de.md#voraussetzungen)

```bash
# In zwei Ordnern nach PDF-Dateien suchen
python3 favenio.py '*.pdf' ~/Documents ~/Downloads

# Text suchen und Ordner namens Archiv auslassen
python3 favenio.py -c Polarlicht --exclude Archiv ~/Documents

# Beide Begriffe müssen im selben Dokument stehen
python3 favenio.py --document-text 4711 --term Nordwind ~/Documents

# Fotos nach Stichwort und Mindestbreite auswählen
python3 favenio.py --metadata Island --min-width 3000 ~/Pictures

# Zwei Ordner vergleichen und das Ergebnis als JSON Lines ausgeben
python3 favenio.py --compare-folders ~/Original ~/Kopie --json
```

Mit `--json` enthält jeder Suchtreffer `path`, `type`, `isDirectory`,
`filesystemPath` und `archiveMembers`. [Ausgabe und Exitcodes](docs/CLI-REFERENCE.de.md)
erklären auch den Unterschied zwischen Dateien und Archiveinträgen.

[Bauen und testen](docs/architecture/BUILD-AND-TEST.md) · [Messwerte](docs/PERFORMANCE.md) · [MIT-Lizenz](LICENSE) · [Drittanbieter](THIRD-PARTY.md)
