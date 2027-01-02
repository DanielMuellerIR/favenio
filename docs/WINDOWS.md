# Favenio für Windows 11

Das [aktuelle Release](https://github.com/DanielMuellerIR/favenio/releases/latest)
enthält für x64 und ARM64 je ein Setup, eine portable ZIP-Datei und die
SHA-256-Prüfsummen beider Dateien. Die Architektur steht in Windows unter
**Einstellungen → System → Info → Systemtyp**. Die Programme benötigen keine
separate Installation von Python oder .NET. Für die portable Verwendung
die ganze ZIP-Datei in einen neuen Ordner entpacken.

## Bedienung ab 0.76.0

Die folgende Beschreibung gilt ab Version 0.77.0.

Ab 0.76.1 öffnet **☰** rechts neben dem Suchbereich das Hauptmenü in beiden
Fenstern. Alt oder F10 öffnet es per Tastatur. Alt+D, Alt+S, Alt+T und
Alt+H führen direkt zu Datei, Suche, Treffer und Hilfe. In der englischen
Oberfläche sind es Alt+F, Alt+S, Alt+R und Alt+H.

| Aufgabe | Bedienung | Verhalten |
| --- | --- | --- |
| Suche starten | `Favenio.exe`, Strg+F, Eingabetaste | Der Suchbereich kann Dateien und Ordner enthalten. Strg+O wählt Ordner, Strg+Umschalt+O bearbeitet bis zu 16 Bereiche. Auch Ablegen aus dem Explorer ist möglich. |
| Schnellsuche | `FavenioQuick.exe`, Eingabetaste oder 600 ms Schreibpause | Archive sind zunächst aus. Nach fünf Sekunden pausiert der Suchkern am nächsten Prüfpunkt. „Fortsetzen“ führt denselben Prozess weiter. Strg+Eingabetaste übernimmt die Suche ins Hauptfenster und lässt sie zu Ende laufen. |
| Regex-Vorlagen | „Regex-Vorlagen“ im Hauptfenster oder im Suchmenü | Die 19 Muster mit Beispielen stammen aus demselben [Katalog](../core/src/regex_templates.json) wie auf dem Mac. Die Auswahl ersetzt den Suchtext und aktiviert Regex. |
| Bedingungen | „Weitere Filter“ oder „Zusätzliche Kriterien“ in Quick | Größe, Bildmaße, Kalendergrenzen, Tiefe, Ausschlüsse, Mehrwortsuche, Metadaten, Kodierung und OCR. Der Editor verknüpft Bedingungen mit UND, ODER und Negation. Der Kern prüft auch den [JSON-Baum](CRITERIA.md). |
| Treffer eingrenzen | Pfadfilter und „Trefferliste filtern“ | Der Ansichtsfilter verwendet bereits ermittelte Fakten. Zurücksetzen stellt Treffer ohne erneute Suche wieder her. |
| Treffer anordnen | Spaltenüberschriften, „Gruppieren“, „Miniaturen“ | Die Auswahl, Reihenfolge und Breite der Spalten richten sich nach Fenster und Suchziel. Name und Pfad lassen sich zweizeilig darstellen. Gruppen nach Ordner, Endung oder Archiv. Miniaturen laden nur sichtbare lokale Bildquellen. |
| Fundstelle lesen | Treffer wählen, Begriff auswählen, „Vorherige“, „Nächste“, „Mehr Kontext“ | Die Markierung bindet sich an den geprüften Ausschnitt. Bei geänderter Quelle ist eine neue Suche erforderlich. Die Leertaste öffnet eine eigene Kurzvorschau. |
| Dateien verwenden | Doppelklick, Eingabetaste, „Öffnen mit“, Ziehen oder „Im Explorer anzeigen“ | Dateien öffnen erst nach Bestätigung. Strg+Eingabetaste im Hauptfenster zeigt die Quelle im Explorer. Archivmitglieder werden als Kopien ausgegeben. Änderungen vor dem Schließen unter einem eigenen Namen speichern. |
| Treffer entfernen | Entf oder Strg+Entf | Entf entfernt nur Listeneinträge. Strg+Entf verlangt eine Bestätigung für den Papierkorb und ist während einer Suche gesperrt. Archivmitglieder und Laufwerkswurzeln sind ausgenommen. |
| Dubletten prüfen | Mehrere Treffer auswählen oder die ganze gefilterte Liste prüfen | Byteweiser Vergleich mit Prüfung der äußeren Archivquelle. Die Prüfung löscht keine Originale. |
| Export | „Datei“ → Treffer, Auswahl oder Suchbericht exportieren | JSONL bewahrt Quell- und Archividentitäten. CSV und Text dienen der Weiterverarbeitung. Der vollständige Export enthält auch Treffer in eingeklappten Gruppen. Berichte werden als JSON gespeichert. |

### Neue Bedienung ab 0.77.0

In beiden Fenstern sind Name, Inhalt und Archive direkt erreichbar. Aktive
Filter lassen sich einzeln bearbeiten. Der schnelle Pfadfilter wirkt auf
die vorhandene Liste. Die Vorschau kann rechts oder unten erscheinen und
zeigt für geeignete lokale Bilder und gescannte PDF-Seiten die erfassten
OCR-Bereiche. Bei normalen PDF-Textebenen und eingebetteten Präsentationsbildern
bleibt die Textmarkierung maßgeblich.

Das Suchmenü bietet Favoriten, Suchvorlagen und einen freiwilligen,
löschbaren Verlauf. Zurück kann einen abgeschlossenen Trefferstand mit
Auswahl und Ansichtsfiltern übernehmen. Die Grenzen liegen bei 2.000 Treffern
und 8 MiB. Bei größeren Ständen bleiben die Eingaben verfügbar.

Mit **Strg+D** nimmst du markierte Treffer in die Merkliste des aktuellen
Fensters auf. Sie hält bis zu 2.000 Treffer mit insgesamt 8 MiB Trefferdaten
im Arbeitsspeicher. Beim Beenden wird sie verworfen. Export und Dublettenprüfung
nutzen die Auswahl oder die ganze Liste, wenn nichts ausgewählt ist. Treffer
aus einer Aufzeichnung lassen sich exportieren. Öffnen und Dublettenprüfung
brauchen Ergebnisse einer tatsächlich ausgeführten Suche.

Der lokale Cache unterscheidet ungenutzte Vorschauen und bereits übergebene
Dateien. Aktive Lesevorgänge blockieren die Freigabe. Der Ordnervergleich
zeigt höchstens 20.000 Abweichungen und zählt den gesamten geprüften Bereich.
Ein unvollständiges Ergebnis bleibt ausdrücklich gekennzeichnet.

### Vorlage und Aufzeichnung

**Suche speichern** schreibt eine Windows-Vorlage mit den gewählten Pfaden.
Die alte Trennung der Ausschlüsse durch Semikolon bleibt beim Laden von
0.75-Vorlagen erhalten. Neu bearbeitete Ausschlüsse stehen einzeln pro Zeile.
Eine geladene Vorlage startet die Suche erst auf Anforderung. Die Grenze von
2 MiB gilt beim Öffnen und Speichern für die fertige JSON-Datei.

**Suchstand aufzeichnen** speichert bis zu 128 ungefilterte Treffer und
insgesamt höchstens 192 KiB mit Einstellungen, Suchbericht und Diagnose.
Die Aufzeichnung enthält auch Treffer, die mit Entf aus der Ansicht
entfernt wurden. Bei Überschreitung wird keine gekürzte Aufzeichnung erzeugt.
Eine Aufzeichnung kann private Pfade und Textstellen enthalten.
Beim Öffnen bleiben die Quellen
unangetastet. Dateiaktionen, Nachladen und Miniaturen sind für historische
Treffer gesperrt. **Suche erneut ausführen und vergleichen** wertet die
vollständige Quellidentität einschließlich verschachtelter Archivpfade aus.
Abweichende oder unbelegte Kalendergrenzen verhindern einen irreführenden
Vergleich. Auslassungen in einem Lauf können die Aussagekraft einschränken.

Beide Programme akzeptieren Dateien und Ordner als Argumente. Der
[Installer](../windows/Setup/README.md) bietet Startmenü und Explorer-Kontextmenü
für das aktuelle Konto an. Die Sprache folgt der Windows-Anzeigesprache,
Deutsch für `de`, sonst Englisch. `FAVENIO_LANG=de` und `FAVENIO_LANG=en` gehen vor.

Für ein eigenes Tastenkürzel kannst du die Startmenü-Verknüpfung
**Favenio Quick** im Explorer öffnen und in ihren Eigenschaften unter
**Verknüpfung → Tastenkombination** ein freies Kürzel eintragen. Im
Programm führt **Alt+←** zur vorherigen Suche zurück.

Beispiele aus dem Programmordner in PowerShell

```powershell
.\FavenioQuick.exe "$HOME\Documents"
.\favenio-cli.exe --json --content "Rechnung" "$HOME\Documents"
.\favenio-cli.exe --document-text --pdf-ocr "Rechnung" "$HOME\Documents"
```

Die CLI verwendet die gleichen Suchoptionen und Exitcodes wie
[`favenio.py`](../favenio.py). Das WPF-Frontend liest JSONL aus einem
isolierten Python-Prozess. Ein Windows-Job beendet beim Abbruch auch
dessen Helfer. Alle Suchentscheidungen liegen im gemeinsamen Python-Kern.
Die optionalen Rust-Beschleuniger der anderen Plattformen entfallen.

## Plattformgrenzen

PDFium liest die Textebene und rendert Scans. Windows erkennt den Text
lokal mit einem verfügbaren Sprachmodell des Benutzerprofils. Die Windows-API
liefert keine Konfidenzwerte. Fehlende Modelle oder nicht lesbare Seiten
erscheinen im Suchbericht. Bild-, PDF- und Folien-OCR sind einzeln zuschaltbar
und nur bei **Dokumenttext** aktiv. Für Metadaten ist ein separat installiertes
`exiftool.exe` im Suchpfad erforderlich. Windows-`tar.exe` kann je nach
libarchive-Version weitere Archivformate lesen. Zstandard benötigt `zstd.exe`.
Es werden keine Zusatzwerkzeuge während der Suche nachgeladen.

Die Option **Nur lokal vorhandene Inhalte lesen** (`--local-only`) lässt
ausgelagerte Windows-Platzhalter, Netzlaufwerke und unbekannte Umleitungen
aus. Der Suchbericht nennt die Gründe. Dateinamen können auch ohne lesbaren
Inhalt bekannt sein. Eine prozessweite Sperre gegen Zustandswechsel beim
Cloud-Anbieter gibt es unter Windows nicht. Siehe [Lokale Inhalte](LOCAL_CONTENT.md).

Windows verwendet seine eigene Titelleiste, Schriftglättung,
Systemdialoge und Tastenkürzel. Die Filter liegen in einem Dialog mit
Registerkarten. Bei schmalen Fenstern brechen die Werkzeugzeilen um. Die
Kurzvorschau zeigt Text und Dateifakten. Finder-Tags und Finder-Kommentare
sowie Quick Look stehen unter Windows nicht zur Verfügung. Für lange Pfade
gelten die Grenzen der aufgerufenen Anwendungen.

Vorlagen und Aufzeichnungen haben ein Windows-eigenes Format. Das
[Protokoll für lokale Fenstersteuerung](LOCAL-CONTROL.md) und die darüber
bestätigte Übergabe an Fastra sind unter Windows noch nicht implementiert.
Die gebündelte CLI kann unabhängig von einer sichtbaren App suchen.

## Updates

Bei der installierten Ausgabe unter **Hilfe → Nach Updates suchen** oder
optional automatisch höchstens einmal täglich. Die Einstellung ist für beide
Programme gemeinsam und anfangs ausgeschaltet. Die portable Ausgabe bleibt
vom Installer getrennt. Für ein manuelles Update die neue ZIP-Datei in einen
neuen Ordner entpacken.

Seit 0.76.0 verlinkt der Dialog die Versionshinweise. **Später** verschiebt
das automatische Angebot für diese Version um einen Tag. **Version
überspringen** blendet es bis zur nächsten Version aus. Eine manuelle
Prüfung ignoriert beide Einstellungen. Laufende Arbeit blockiert den
Installationsstart. Nur ein unverändertes Startfenster im Benutzerordner
startet nach erfolgreichem Setup neu. Andere Fenster behalten ihre Daten und
laufen bis zum Schließen mit der bisherigen Version weiter.

Ab 0.76.2 erkennt Setup die unveränderten Laufzeitbedingungen auch nach
Ergänzungen im Lizenzverzeichnis. Ist eine neue Zustimmung nötig, öffnet
die App das bereits geprüfte Setup. Abbrechen lässt die bisherige Version aktiv.

Der feste Kanal [windows-stable](https://github.com/DanielMuellerIR/favenio/releases/tag/windows-stable)
liefert `windows-update.json`. Beide Programme prüfen die P-256-Signatur
mit dem eingebetteten öffentlichen Schlüssel und bieten nur höhere Versionen
an. Die signierten Daten enthalten für jede Architektur Dateilänge und
SHA-256. Die Downloadadresse wird aus Repository, Version und Architektur
gebildet. Erst nach Zustimmung lädt die App das Setup und prüft das Paket
vor dem Start. Die erste Installation muss aus vertrauenswürdiger Quelle
stammen. **Die EXE-Dateien haben keine Authenticode-Signatur.**
Windows kann deshalb vor einem unbekannten Herausgeber warnen.

## Bauen und prüfen

Windows 11, PowerShell 7 und .NET 10 SDK mit Windows-Desktop-Unterstützung
verwenden. Der erste Build bezieht erforderliche Laufzeitpakete sowie die
beiden unten beschriebenen Archive. `-Cache` wählt den Archivcache.
Fehlende oder geänderte Prüfsummen brechen den Bau ab. Den Zielordner der
portablen Ausgabe neu wählen. Die Release-Dateien werden nicht überschrieben.

```powershell
./build-windows.ps1 -Architecture x64 -Destination C:\build\portable
./release-windows.ps1 -Architecture x64 -Destination C:\build\release
./release-windows.ps1 -Architecture arm64 -Destination C:\build\release
dotnet run --project windows/UpdateTests
dotnet run --project windows/Tests/ResultTests
C:\build\portable\python\python.exe -I -B -X utf8 windows/Tests/test_bundle.py C:\build\portable
pwsh -STA -NoProfile -File windows/Tests/Test-Desktop.ps1 -Bin C:\build\portable -WorkingRoot C:\build -Language de
```

Den Desktoptest auch mit `-Language en` ausführen. Für einen eigenen,
unsichtbaren Desktop dient `windows/Tests/Invoke-IsolatedDesktop.ps1` mit
denselben Argumenten. Ein separater WPF-Testbuild mit
`-p:VisualTest=true` unterstützt zusätzlich `-CaptureDirectory` mit einem
vorhandenen Testordner. Dieser Lauf prüft Aufzeichnung, Gruppen, Filter und
Fortsetzung mit einer großen Argumentliste. Er rendert die echten WPF-Ansichten
einschließlich zusätzlicher Raster bei 125 und 150 Prozent. Die Raster ersetzen
keinen echten Monitorwechsel. Testbuilds gehören nicht in die Auslieferung.

Für Installation, Update,
Wiederanlauf und Deinstallation den [Setup-Test](../windows/Setup/README.md)
auf einem Testkonto ohne vorhandene Installation verwenden. Die
[Windows-Kerntests](../tests/test_windows_engine.py) enthalten
plattformgebundene Fälle für NTFS, Prozess-Pipes und Systemzeitzonen.

Der Release-Verantwortliche signiert beide fertigen Setup-Dateien gemeinsam
auf macOS mit `swift tools/sign_windows_update.swift VERSION ORDNER`.
Das Werkzeug prüft den Schlüssel im lokalen Schlüsselbund gegen den in
der Anwendung hinterlegten öffentlichen Schlüssel. Die Initialisierung
`--init` ist nur für die erstmalige Einrichtung vorgesehen. Ein neuer
Schlüssel erfordert einen geplanten Vertrauenswechsel. Vor der Veröffentlichung
`dotnet run --project windows/UpdateTests -- --verify ORDNER VERSION` auf
Windows ausführen. Erst die geprüften Versionspakete veröffentlichen,
anschließend das Manifest im Windows-Kanal. Die anderen Plattformkanäle
bleiben unabhängig.

### Gegenproben für die Windows-Integration

- Quick mit vielen Ausschlüssen pausieren und fortsetzen. Nach den Kriterien
  bleibt der Eingabekanal zum selben Prozess offen. Beim Fortsetzen nur das
  Steuersignal senden. Ein zweiter Versand der Kriterien verdeckt Fehler im
  Lebenszyklus des Prozesses.
- Für OCR auch ein eingebettetes Präsentationsbild und eine Archivdatei
  verwenden. Vor dem Helferaufruf das Schreibhandle im temporären Verzeichnis
  schließen. Ein bloßes `flush()` kann beim Lesen mit `FileShare.Read` zu
  Windows-Fehler 32 führen.
- Das portable Vergleichsarchiv mit PowerShell 7 erzeugen, damit die
  Pfadtrenner mit dem Paketbau übereinstimmen. Den registrierten Deinstaller
  ebenfalls aus PowerShell 7 aufrufen und den Entfernungserfolg in der
  Registrierung prüfen. Der Kindprozess braucht die Systemmodule von Windows
  PowerShell für `Get-FileHash`.
- Den Versionswechsel auch nach Veröffentlichung der neuen aktiven Version
  unterbrechen. Bei leerem `Pending` und gesetztem `RegistrationPending`
  muss das Setup vor dem Fortsetzen der Registrierung Vorgänger, Ziel und
  Setup-Prüfsumme erneut abgleichen.

## Lizenzen und Weitergabe

Die [zweisprachigen Hinweise](../windows/THIRD-PARTY-NOTICES.txt) sind im
Setup und im Programmverzeichnis enthalten. Die MIT-Lizenz von Favenio gilt
für den eigenen Code. Für die mitgelieferten Komponenten gelten zusätzlich
die folgenden Bedingungen.

- [Geist und Geist Mono 1.10.0](../windows/App/Fonts/SOURCE.json) sind in
  der App eingebettet. Eine systemweite Schriftinstallation entfällt.
  Die [SIL Open Font License 1.1](../windows/App/Fonts/OFL.txt) liegt dem
  Programm unter `Licenses/Geist-OFL.txt` bei.
- [CPython 3.15.3](https://www.python.org/downloads/release/python-3153/)
  wird aus der offiziellen einbettbaren Distribution für AMD64 bzw. ARM64
  unverändert in `python/` entpackt. Die [PSF-Lizenz und gebündelten
  Drittanbietertexte](https://docs.python.org/3.15/license.html) einschließlich
  Copyright und Haftungsausschlüssen stehen in `python/LICENSE.txt`.
  Der [Microsoft-Laufzeitcode](https://github.com/python/cpython/blob/v3.15.3/PC/crtlicense.txt)
  unterliegt eigenen Weitergabebedingungen. Die Schutzklauseln stehen auch
  in den zweisprachigen Hinweisen. Diese Texte bei Weitergabe mitliefern.
- [PDFium Chromium 8218](https://github.com/bblanchon/pdfium-binaries/releases/tag/chromium/8218)
  wird als unveränderte DLL aus dem jeweiligen Windows-Archiv übernommen.
  Die MIT-Lizenz der Paketierung steht unter `Licenses/PDFium/LICENSE`,
  die BSD-Bedingungen des PDFium-Projekts unter
  `Licenses/PDFium/licenses/pdfium.txt`. Die [Dateiliste](../windows/pdfium.json)
  erfasst auch die Lizenztexte aller mitgelieferten Abhängigkeiten. Der
  Build gleicht ihre Vollständigkeit mit dem Archiv ab und prüft
  `Licenses/PDFium/revinfo.json` gegen die festgelegte Quellrevision.
  Das [PDFium-Baurezept](PDFIUM.md) verlinkt den Commit und die beiden
  Windows-Baujobs.
  Copyright, Bedingungen und Haftungsausschlüsse beibehalten, keine
  Unterstützung durch die Urheber behaupten. Die Hinweise nennen auch
  FreeType und die Independent JPEG Group.
- .NET und Windows Desktop enthalten ihre MIT-Lizenztexte und die Hinweise
  der Laufzeit unter `Licenses/DotNet/`. Microsoft erlaubt in der
  [Windows-SDK-Weitergabeliste](https://learn.microsoft.com/en-us/legal/windows-sdk/redist#microsoftwindowssdknetref)
  die unveränderte Weitergabe von `Microsoft.Windows.SDK.NET.dll` und
  `WinRT.Runtime.dll` innerhalb der Anwendung für die Windows-API-Aufrufe.
  Die Windows-Sprachmodelle gehören zum Betriebssystem.
- Teile von Setup, Updateprüfung und PDF-Zugriff stammen aus Poor Man’s Text.
  [Originalhinweis und WTFPL 2](../windows/Setup/LICENSE.PoorMansText.txt)
  liegen zusätzlich unter `Licenses/PoorMansText.txt`.
