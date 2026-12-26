# Favenio für Windows 11

Das [Windows-Release](https://github.com/DanielMuellerIR/favenio/releases/tag/v0.75.0)
enthält für x64 und ARM64 je ein Setup, eine portable ZIP-Datei und die
SHA-256-Prüfsummen beider Dateien. Die Architektur steht in Windows unter
**Einstellungen → System → Info → Systemtyp**. Die Programme benötigen keine
separate Installation von Python oder .NET. Für die portable Verwendung
die ganze ZIP-Datei in einen neuen Ordner entpacken.

## Bedienung

- `Favenio.exe` öffnet das Hauptfenster. Strg+O wählt bis zu 16
  Ordner. Alternativ Ordner aus dem Explorer ins Fenster ziehen.
  Strg+F springt zum Suchbegriff, die Eingabetaste startet die Suche.
- `FavenioQuick.exe` sucht nach einer kurzen Schreibpause. **Hauptfenster**
  behält Ordner, Begriff und Treffer bei. Beide Programme akzeptieren
  Ordner als Argumente. Der [Installer](../windows/Setup/README.md)
  bietet Startmenü und Explorer-Kontextmenü für das aktuelle Konto an.
- Doppelklick oder Eingabetaste öffnet eine Datei nach Bestätigung.
  Strg+Eingabetaste zeigt die Datei oder das umgebende Archiv im Explorer.
  Entpackte Dateien sind temporäre Kopien. Änderungen vor dem Schließen
  des Suchfensters unter einem eigenen Namen speichern.
- **Weitere Filter** enthält Tiefe, Ausschlüsse, Mehrwortsuche,
  Zeichenkodierung, Texterkennung und einen Kriterieneditor.
  Weitere Gruppen lassen sich als [Kriterienbaum](CRITERIA.md) bearbeiten.
  Der Suchkern prüft den Baum vor der Übernahme.
- **Datei → Suche speichern** schreibt eine Windows-Suchvorlage mit den
  gewählten Pfaden. Geladene Vorlagen starten erst nach Bestätigung durch
  eine Suche. Ein Export enthält die sichtbaren Treffer in der aktuellen
  Reihenfolge. JSONL erhält die strukturierten Archividentitäten.
  Treffer, Fundstellen und Vorlagen können private Daten enthalten.
- Die Dublettenprüfung vergleicht bei Mehrfachauswahl die Auswahl, sonst
  alle sichtbaren Treffer. Für Archivmitglieder prüft sie zusätzlich, ob
  das äußere Archiv unverändert ist. Sie löscht keine Originale.
- Sprache nach Windows-Anzeigesprache, Deutsch für `de`, sonst Englisch.
  `FAVENIO_LANG=de` und `FAVENIO_LANG=en` gehen vor.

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

Finder-Metadaten und der macOS-Schutz für ausschließlich lokale Inhalte sind
unter Windows nicht verfügbar. Zugriffe auf Cloud-Dateien können Downloads
auslösen. Die Windows-Oberfläche bietet Fundstellenauszüge, keine
Aufzeichnungswiedergabe oder vollständige macOS-Kontextansicht. Die
Windows-Vorlagen haben ein eigenes Format. Für lange Pfade gelten die
Windows-Einstellungen und die Grenzen der aufgerufenen Anwendungen.

## Updates

Bei der installierten Ausgabe unter **Hilfe → Nach Updates suchen** oder
optional automatisch höchstens einmal täglich. Die Einstellung ist für beide
Programme gemeinsam und anfangs ausgeschaltet. Die portable Ausgabe bleibt
vom Installer getrennt. Für ein manuelles Update die neue ZIP-Datei in einen
neuen Ordner entpacken.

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
C:\build\portable\python\python.exe -I -B -X utf8 windows/Tests/test_bundle.py C:\build\portable
powershell.exe -STA -NoProfile -File windows/Tests/Test-Desktop.ps1 -Bin C:\build\portable -WorkingRoot C:\build -Language de
```

Den Desktoptest auch mit `-Language en` ausführen. Für Installation, Update,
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

## Lizenzen und Weitergabe

Die [zweisprachigen Hinweise](../windows/THIRD-PARTY-NOTICES.txt) sind im
Setup und im Programmverzeichnis enthalten. Die MIT-Lizenz von Favenio gilt
für den eigenen Code. Für die mitgelieferten Komponenten gelten zusätzlich
die folgenden Bedingungen.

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
  übernimmt auch die Lizenztexte aller mitgelieferten Abhängigkeiten.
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
