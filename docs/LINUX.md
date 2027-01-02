# Favenio und FavenioQuick unter Linux

Die Linux-Ausgabe verwendet Rust und GTK 4 für die Oberfläche. Der
[gemeinsame Rust-Unterbau](PORTABLE_CORE.md) verarbeitet Treffer, Suchläufe,
Archivmaterialisierung, Aufzeichnungen, Dubletten und Fundstellen.
`favenio.py` führt die Suche aus.
Die Desktop-Anbindung wurde unter Cinnamon/X11 und Plasma/Wayland mit Nemo und
Dolphin geprüft, einschließlich Quick-Übergabe, Vorschau, Zwischenablage und
Drag-and-drop. Die Datei- und Archivübergabe an einen korrigierten Fastra-Linux-Empfänger ist
unter Cinnamon/X11 und Plasma/Wayland geprüft. Zur Ersteinrichtung siehe
[Signiertes Paket installieren](#signiertes-paket-installieren).

## Voraussetzungen

Ziel ist Linux x86_64 mit glibc ab 2.39, GTK ab 4.14, OpenSSL 3 und Python ab 3.10.
Für Bau und Ausführung genügen die angegebenen Rust- und Systemabhängigkeiten.
Die Anwendung benötigt weder einen Suchindex noch einen Hintergrunddienst.

Unter Linux Mint 22 sind die Laufzeitpakete:

```sh
sudo apt install libgtk-4-1 libssl3t64 python3 zenity
```

Für die optionalen Dokument-, OCR-, Metadaten- und Archivfunktionen:

```sh
sudo apt install poppler-utils tesseract-ocr tesseract-ocr-deu tesseract-ocr-eng \
  libimage-exiftool-perl libarchive-tools zstd nemo-python
```

Unter CachyOS beziehungsweise Arch Linux:

```sh
sudo pacman -S --needed gtk4 openssl python kdialog poppler tesseract \
  tesseract-data-deu tesseract-data-eng perl-image-exiftool libarchive zstd
```

Bildformate hängen zusätzlich von den installierten GdkPixbuf-Ladern ab.
Fehlende optionale Helfer werden beim betreffenden Auftrag konkret gemeldet.
Der Suchkern allein benötigt weiterhin nur die Python-Standardbibliothek.
Für die optionale Übergabe an Fastra muss dessen Linux-Ausgabe mit ihren eigenen
Abhängigkeiten separat installiert sein, insbesondere GtkSourceView 5 und
WebKitGTK 6. Der geprüfte Fastra-Reparaturstand erhält automatische Zielauswahlen
auch bei PRIMARY-Wechseln unter Wayland; abweichende ältere Empfänger können die
Übernahme während des Ladens abbrechen.

## Bauen

Auf einem Linux-x86_64-Rechner mit Docker:

```sh
linux/build-container.sh debug
linux/build-container.sh package
```

Der Paketbau erzeugt `dist/linux/favenio-<Version>.tar.gz`. Der Container fixiert
Rust und enthält GTK-Entwicklungspakete. Cargo verwendet `Cargo.lock`.
Für einen direkten Bau mit vorhandenen Werkzeugketten dient `linux/build.sh`.
Ein Entwicklungsstand startet über `.build/linux/launch`, Quick zusätzlich mit
`--quick --directory /gewünschter/ordner`. Entwicklungsstände werden nicht in
Systemordner kopiert.

## Signiertes Paket installieren

Lade `linux-update.json` und `linux-update.json.sig` aus dem
[Linux-Updatekanal](https://github.com/DanielMuellerIR/favenio/releases/tag/linux-stable).
Die im Manifest angegebene Paketadresse führt zum passenden Archiv in den
[Favenio-Releases](https://github.com/DanielMuellerIR/favenio/releases).
Paket, Manifest und Signatur müssen zusammengehören.
Der Installer wird aus einer vertrauenswürdigen Favenio-Ausgabe oder dem
geprüften Quellcheckout aufgerufen:

```sh
python3 -B linux/install.py favenio-<Version>.tar.gz linux-update.json linux-update.json.sig
```

Für den Wechsel von 0.72.0 auf das erste Rust-Paket ist der Installer aus dem
neuen Paket zu verwenden. Der alte Updater erwartet die frühere Swift-Bibliothek.
Im entpackten Auslieferungspaket liegt der Installer als `install.py`.
Er prüft Ed25519-Signatur, Version, Größe, SHA-256, Archivpfade und die enthaltene
Laufzeit, bevor er den aktiven Versionsverweis austauscht. Installation und Updates
brauchen kein sudo. Ziel ist `$XDG_DATA_HOME/favenio`, ersatzweise
`~/.local/share/favenio`. Desktop-Starter starten Haupt-App und Quick getrennt.
Vorlagen liegen außerhalb des Versionsordners unter `Favenio/search-templates.json`.

Für ein globales Tastenkürzel kannst du in den Tastatureinstellungen des
Desktops den Quick-Starter auswählen oder einen eigenen Befehl zuweisen.
Bei der Standardinstallation ist das der vollständige Pfad zu
`~/.local/share/favenio/bin/favenio-quick`. Ersetze `~` bei Bedarf durch
deinen Benutzerordner. Der Starter bleibt bei einem Versionswechsel erhalten.

## Dateimanager

Nemo zeigt bei lokalen Ordnern einen Knopf „Mit FavenioQuick hier suchen“ über dem
Ordnerinhalt. Er erhält den Ordner direkt aus der betreffenden Ansicht. Eine
markierte Datei ändert den Suchbereich nicht. `nemo-python` muss installiert sein;
der Adapter wird beim nächsten regulären Start von Nemo geladen. Zusätzlich gibt
es eine Nemo-Aktion im Kontextmenü.

Dolphin erhält „Hier mit FavenioQuick suchen“ im Ordner-Kontextmenü. Ein eigener
Werkzeugleistenknopf ist nicht Bestandteil der allgemeinen Dolphin-Erweiterungs-
schnittstelle. Die Aktion übergibt den lokalen Ordner als eigenes Argument;
Leerzeichen und nicht als UTF-8 lesbare POSIX-Namen bleiben erhalten.
Netzwerk-URIs wie `smb://` werden nicht als lokale Ordner behandelt.

Ohne übergebenen Ordner öffnet Quick zuerst die Bereichsauswahl. Die Liste
offener Nemo-Ansichten wird vom mitgelieferten Adapter über eine begrenzte,
nur lesbare D-Bus-Eigenschaft geliefert. Geschlossene Ansichten werden entfernt.
Damit erscheinen die Ordner auch bei Nemo-Versionen, deren allgemeine
`OpenLocations`-Eigenschaft leer bleibt. Ohne Adapter wird diese allgemeine
Eigenschaft abgefragt; ein fehlender Anbieter wird erklärt, ohne einen
Dateimanager zu starten.
Unter Dolphin bleibt dafür die explizite Bereichsauswahl verfügbar.

Quick sucht nach kurzer Eingabepause und zeigt höchstens 20 Treffer. „Alle in
Favenio“ öffnet dieselbe Frage mit den bereits aufgelösten Kalendergrenzen und
übernimmt die Auswahl, sobald die Treffer eintreffen. Die vollständige Suche wird
neu ausgeführt. Eine Aufzeichnung öffnet dagegen den gespeicherten Stand ohne
neue Suche.

## Suchfenster ab 0.77.0

Name, Inhalt und Archive sind in beiden Fenstern direkt zugänglich. Aktive
Filter lassen sich einzeln entfernen. Die Trefferliste kann Name und Pfad
zweizeilig darstellen und merkt sich die Spalten je Fenster und Suchart.
Das Pfadfeld grenzt die aktuelle Liste ohne neue Suche ein. Die Vorschau
lässt sich rechts oder unten anordnen. Der Trenner ändert ihre Größe.

Im Suchverlauf gibt es Favoriten und die Rückkehr zum vorherigen Stand.
Die dauerhafte Historie ist zunächst ausgeschaltet. Abgeschlossene, vollständig
sichtbare Listen mit höchstens 128 Treffern können über eine Aufzeichnung
samt Auswahl zurückkehren. Sonst führt Favenio die vorherige Suche erneut aus.
Die Merkliste sammelt bis zu 2.000 Treffer verschiedener Suchläufe im
aktuellen Fenster. Für die Trefferdaten stehen 8 MiB im Arbeitsspeicher
bereit. Die Merkliste wird unabhängig vom Suchverlauf beim Beenden verworfen.
Ausgewählte Treffer lassen sich öffnen, exportieren und auf Dubletten prüfen.

Im temporären Archivspeicher lassen sich freigebbare Vorschauen entfernen.
An andere Programme übergebene Dateien bleiben geschützt. Beim Vergleich
zweier Ordner zeigt die Liste bis zu 10.000 Unterschiede und Lesefehler.
Die Übersicht berücksichtigt den gesamten geprüften Bereich.

## Vorschau und Plattformgrenzen

Die Leertaste öffnet eine integrierte Vorschau für Text, Bilder und PDF-Seiten.
Pfeiltasten wechseln die Datei; PDF-Seiten lassen sich getrennt durchblättern.
Archivmitglieder werden durch den gemeinsamen Materialisierer bereitgestellt.
DOCX, ODT, EPUB, XLSX und PPTX zeigen begrenzten logischen Dokumenttext aus den
bereits vorhandenen gemeinsamen Lesern. Originalformatierung, Audio, Video und
weitere Formate öffnet die Standardanwendung. Dies ersetzt die gebündelten
System- und Drittanbieter-Plugins von macOS Quick Look nicht vollständig.

PDF-Text kommt unter Linux aus Poppler, OCR aus Tesseract mit Deutsch und Englisch.
Die Mac-Ausgabe behält PDFKit und Vision. Textreihenfolge und Erkennung können
abweichen. Linux-Belege enthalten deshalb eigene Leserkennungen und einen
SHA-256-Fingerabdruck von Helfern, Komponenten und Sprachdaten. Nach einer Änderung
muss für neue Fundstellen erneut gesucht werden; gespeicherte Belege bleiben
lesbar. OCR beweist weiterhin keine Abwesenheit von Text. Mehrbilddateien werden
nicht still auf ihr erstes Bild reduziert. BigTIFF wird vom Linux-OCR-Adapter
abgewiesen.

Finder-Tags/-Kommentare und die garantierte Cloud-Nachladesperre haben unter Linux
keinen gleichwertigen allgemeinen Systemvertrag. Gespeicherte Daten bleiben
vorhanden, entsprechende Suchaufträge werden mit Erklärung gesperrt. Unbekannte
Werte erfüllen auch negierte Bedingungen nicht. Ein Linux-Suchstand mit nicht als
UTF-8 lesbaren äußeren Dateinamen wird vom aktuellen AppKit-Dateiadapter abgewiesen,
damit keine Dateiaktion auf einen Ersatzzeichenpfad gerät.

Favenio und FavenioQuick verwenden Geist für die GTK-Oberfläche und Geist Mono
für mehrzeilige Suchfelder und Textvorschauen. Die Schriften werden nur im
Favenio-Prozess geladen. Herkunft und SIL Open Font License 1.1 von Geist 1.10.0
liegen im Paket unter `licenses/Geist-SOURCE.json` und `licenses/Geist-OFL.txt`.
Fensterdekoration und externe Dateidialoge folgen dem Linux-Desktop.
Die Bedienkonzepte und Suchregeln bleiben gemeinsam; AppKit-Controls werden nicht
pixelgenau nachgezeichnet.

## Updates und Rücknahme

Die Anwendung prüft höchstens täglich den GitHub-Releasekanal und meldet verfügbare
Updates. „Updates …“ startet die manuelle Prüfung; die Installation braucht eine
Bestätigung. Verifiziert wird mit demselben öffentlichen Ed25519-Herausgeberschlüssel
wie bei der Mac-Ausgabe, mit getrenntem Signaturkontext für Linux.
Der getrennte GitHub-Release `linux-stable` enthält `linux-update.json` und
`linux-update.json.sig`; Mac-Releases verschieben diesen Kanal nicht. Die
Manifestadresse verweist auf das versionsgebundene Paket im jeweiligen Release.
Der [Linux-Updatekanal](https://github.com/DanielMuellerIR/favenio/releases/tag/linux-stable)
liefert das aktuelle Manifest und seine Signatur. Die Linux-Releases ändern
weder den Mac-Appcast noch den als „Latest“ markierten Mac-Release.

Beide Apps nutzen denselben atomar gewechselten Versionsverweis. Laufende Prozesse
bleiben auf ihrer vollständig geladenen alten Version; anschließend beide Apps
schließen und neu starten. Gleichzeitige Installationen werden gesperrt. Starter und Dateimanager-Adapter
werden auch bei Updates, Rücknahmen und Wiederherstellungen aus der betreffenden
verifizierten Version erneuert. Beide Programme und der
Updatekoordinator halten eine gemeinsame Dateisperre, solange sie diese
Installation benutzen. Die Deinstallation verlangt diese Sperre exklusiv;
unbeteiligte Prozesse anderer Anwendungen werden nicht untersucht.
Ein abgebrochener Wechsel lässt sich mit dem Helfer der installierten Version
und `--recover` abschließen. `helpers/favenio-update --rollback` schaltet auf die
vorherige lokal verifizierte Version zurück. Die höchste verifizierte Version
bleibt als Untergrenze für Netzwerk-Updates erhalten. Nach einem gezeichneten
Fenster und regulärem Schließen entfernen die Apps ältere verifizierte
Versionsordner, sobald keine andere Favenio-Instanz und kein Update die
Installation nutzt. Die Dateien müssen vollständig zum bei der Installation
erfassten Inventar passen. Ältere Installationen ohne Inventar sowie Ordner
mit geänderten oder hinzugefügten Dateien bleiben erhalten. Wurde der
ursprüngliche Pfad inzwischen neu belegt, bleibt der zur Prüfung verschobene
Ordner unter `versions/.prune-*` erhalten. Nach einem Abbruch stellt der nächste
Bereinigungslauf verschobene Einträge an freie ursprüngliche Pfade zurück.
Bei Namenskonflikten bleiben beide Fassungen erhalten. Beide Apps warten beim Start auf
eine laufende Bereinigung. Aktiver Stand und lokaler Rückfallstand bleiben verfügbar.

Zum Vorbereiten eines Releases signiert `linux/sign-release.py` das Paket mit einem
lokalen Schlüssel aus einer geschützten Datei. Das Skript veröffentlicht nichts.
Ein Schlüsselwechsel wird nicht still akzeptiert.

`~/.local/share/favenio/bin/favenio-uninstall` entfernt die Installation und ihre
Dateimanager-Adapter nach Bestätigung. Laufende Apps und Updates müssen zuerst
geschlossen werden. Vorlagen und Einstellungen bleiben erhalten.

## Große Trefferlisten

Unter **Eingangsreihenfolge** hängt die laufende Suche neue Treffer an eine
ungefilterte, ungruppierte Liste an. Die bestehende Auswahl und Vorschau
bleiben bestehen. Für Spaltensortierungen, Gruppierung und Ansichtsfilter
verwendet die App die Projektion aus dem Rust-Kern. GTK verwendet bereits
angelegte Zeilenobjekte beim Umsortieren weiter.

Die folgende Referenzmessung entstand mit dem damaligen Swift-Kern am
2026-11-18 unter Linux Mint 22.2 (Ryzen 7 7730U, GTK 4.14.5, Xvfb,
GTK-Debugbuild). Je Variante zwei Namenssuchen
in 16 Ordnern mit leerem Dateiinhalt und deaktivierter Vorschau. Die
Messfenster lagen in den letzten rund 2.000 Treffern. Die erste Befüllung
bleibt bei den Aktualisierungszeiten unberücksichtigt. Die Tabelle zeigt
Maximalwerte in Millisekunden.

| Treffer | Eingangsreihenfolge | Modellprojektion inkl. Sprachgrenze | GTK-Zeilen und Auswahl | Gesamte Aktualisierung | Auswahlreaktion |
| ---: | --- | ---: | ---: | ---: | ---: |
| 10.000 | Neuaufbau | 463 | 1.636 | 2.091 | 2.795 |
| 10.000 | Anhängen | 0 | 9 | 9 | 732 |
| 50.000 | Neuaufbau | 2.324 | 3.106 | 5.363 | 6.127 |
| 50.000 | Anhängen | 0 | 9 | 9 | 923 |

Ein GTK-Timer löste alle 25 ms eine Auswahl in der eingeblendeten Liste aus.
Die Reaktionszeit enthält die Wartezeit in der Ereignisschleife und die
Verarbeitung der Auswahl. Beim Anhängen entfällt der Modellaufruf für die
Listenprojektion. Die Übertragung der Treffer aus dem Modell läuft weiter.
Die bisherige Namenssortierung lag im gleichen Aufbau bei rund 2,0 s
(10.000 Treffer, 95. Perzentil) und 5,0 s (50.000 Treffer, Maximum aus einem
Lauf) pro Listenaktualisierung.

Den Vergleich der fertigen Pakete mit 100.000 Treffern dokumentieren die
[Messungen zum Rust-Unterbau](../tests/PORTABLE_CORE_MEASUREMENTS.md).

## Prüfung

`linux/build-container.sh check` baut die GTK-App und führt
`tests/linux_core_probe.py` im selben Rust-Container aus. Der
Linux-CI-Job verwendet denselben Befehl auf Ubuntu 24.04.

`tests/linux_core_probe.py` prüft reale Suchprozesse, Byteidentitäten,
Aufzeichnungen und Nachladen am Rust-Kern.
`tests/linux_gui_probe.py` prüft das laufende GTK-Fenster über dessen lokalen
Steuerungsvertrag. `tests/linux_nemo_probe.py` prüft den tatsächlichen GTK3-Knopf
in einer privaten Anzeige. `tests/linux_interaction_probe.py` prüft Tastatureingabe und Quick-Übergabe.
`tests/linux_accessibility_probe.py` bedient Hauptfenster und Quick auf einem
privaten X11-Display über AT-SPI. `tests/linux_saved_results_probe.py` prüft
die Merkliste mit einem isolierten Dateibetrachter, dem GTK-Speicherdialog,
einem Dublettenpaar aus zwei Suchen und einem Prozessneustart. Beide Proben
erwarten den Pfad zum gebauten Favenio-Starter als erstes Argument.
`tests/linux_preview_probe.py` prüft echte Bild-/PDF-/Office-Vorschauen.
`tests/linux_fastra_probe.py` prüft die Übernahme durch einen tatsächlich laufenden
Fastra-Empfänger in einer freigegebenen Desktop-Sitzung. `tests/linux_package_probe.py` installiert zwei echte Pakete in einer privaten
XDG-Umgebung und prüft Update, Rücknahme und Deinstallation mit einem nur für
diesen Test erzeugten Schlüssel. `tests/linux_document_probe.py` verifiziert echte PDF-
und OCR-Ergebnisse mit Poppler/Tesseract. `tests/test_linux_update.py` prüft
signierte Installation, Manipulation, Rücknahme, konkurrierende Installation,
Wiederherstellung und Deinstallation. Ein Containerlauf ersetzt keine Prüfung
auf dem tatsächlichen X11- beziehungsweise Wayland-Desktop.

Die Dateimanager-Anbindung folgt den öffentlichen
[KDE-Service-Menüs](https://develop.kde.org/docs/apps/dolphin/service-menus/)
und Nemos [OpenLocations-Implementierung](https://github.com/linuxmint/nemo/blob/master/src/nemo-freedesktop-dbus.c).
