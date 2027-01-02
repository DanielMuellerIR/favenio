# Changelog

## 0.77.5 — 2026-12-31

- Auf dem Mac bleiben Suchordner auch bei Dateinamen wie einem einzelnen
  Punkt und zusätzlichen Filtern erhalten. Das Sortieren von Duplikaten
  wartet nicht mehr auf die Prüfung des bevorzugten Ordners.
- Gespeicherte Suchstände zeigen Abbrüche und Startfehler. Suchberichte
  nennen den ersten Suchbegriff nur einmal.
- Unter Windows bleibt die Vorschau beim Zurückkehren zur gleichen Auswahl
  erhalten. Unter Linux stimmen Filter und Gruppierung bei Dateiendungen
  überein. Nach abgebrochenem Aufräumen bleiben unvollständige Altversionen
  aus dem öffentlichen Versionsverzeichnis entfernt.

## 0.77.4 — 2026-12-30

- Favenio und FavenioQuick kürzen lange Dateinamen in der Tabelle auch bei
  hervorgehobenem Suchbegriff in der Mitte. Anfang und Dateiendung bleiben
  in derselben Zeile sichtbar. Zeilenumbrüche im Namen erscheinen als ↵.

## 0.77.3 — 2026-12-30

- Der Ordnervergleich weist Startpfade mit übergeordneten Pfadkomponenten ab.
  Die Linux-Bereinigung erhält alte Programmversionen mit offenen Schreibzugriffen.
- Mehrwortsuchen behalten die gewählten Suchordner. Wiederhergestellte Suchstände
  zeigen den ursprünglichen Bericht und weisen gekürzte Trefferlisten aus.
- Vorschauen, Sortieranzeigen und Dateiauswahl folgen dem aktiven Trefferstand.
  Temporär fehlgeschlagene Miniaturen sind beim nächsten Lauf erneut ladbar.
- Windows-CSV-Exporte enthalten wieder die UTF-8-Kennung. Die Deinstallation
  kann fehlende Befehle und eine geänderte Wiederaufnahmekopie ersetzen.

## 0.77.2 — 2026-12-29

- Quick zeigt den aktuellen Finder-Ordner und den manuell gewählten Ordner
  direkt untereinander. So bleibt der Finder-Vorschlag beim Öffnen eines
  langen Pfadmenüs auch nahe dem oberen Bildschirmrand sichtbar.

## 0.77.1 — 2026-12-29

- Der Finder bietet bei ausgewählten Ordnern den Dienst **Ordner in Favenio
  durchsuchen** an. In 0.77.0 registrierte macOS den Dienst, zeigte ihn aber
  im Menü **Dienste** nicht automatisch an.

## 0.77.0 — 2026-12-29

- Hauptfenster und Schnellsuche bieten Name, Inhalt und Archive direkt an.
  Aktive Filter sind einzeln änderbar. Seltene Optionen wie Pixelmaße
  stehen unter Weitere Filter. Das Mac-Pfadmenü fragt beim Öffnen den
  Finder neu ab und schützt manuell gewählte Suchbereiche.
- Die Trefferliste merkt sich Spalten je Suchziel. Sie bietet eine
  zweizeilige Ansicht, einen schnellen Namens- und Pfadfilter sowie eine
  versetzbare Vorschau. Die Anzeige unterscheidet leere, unvollständige
  und ältere Suchstände.
- Favoriten, Vorlagen mit wechselndem Suchordner, optionaler Verlauf,
  Rückkehr zum vorherigen Suchstand und eine temporäre Merkliste
  unterstützen wiederkehrende Suchen.
- Die Suche nach ähnlichen Namen toleriert Tippfehler. Der Ordnervergleich
  prüft relative Pfade und Dateiinhalte. Die Dublettenansicht hilft bei
  der Wahl eines Originals. Sie löscht keine Dateien.
- Die Mac-Apps ergänzen Listen und Gruppen schrittweise, schreiben Exporte
  in Paketen und geben Miniaturen bei Speicherdruck frei. Der Suchkern
  benötigt kleinere Puffer für Archivkataloge und Bildköpfe.
- [Handbuch](docs/USER-GUIDE.de.md), [CLI-Referenz](docs/CLI-REFERENCE.de.md)
  und [Messungen](docs/PERFORMANCE.md) beschreiben Bedienung und Grenzen.

## 0.76.4 — 2026-12-29

- Linux prüft Altversionen vor dem Verschieben und stellt nach einem Abbruch
  Einträge an freie ursprüngliche Pfade zurück. Änderungen während der
  Bereinigung bleiben erhalten.
- Die Windows-Deinstallation setzt das Kopieren der Wiederaufnahme-EXE
  fort, erhält fremde Registry-Werte und lässt einen nutzbaren Eintrag stehen,
  solange eine gesperrte Wiederaufnahme-EXE die Deinstallation verhindert.
- Die Windows-Dokumentsuche meldet ausgelagerten Inhalt einzeln angegebener
  Dateien als nicht lokal verfügbar.

## 0.76.3 — 2026-12-28

- Favenio und FavenioQuick verwenden unter Linux Geist für die Oberfläche
  und Geist Mono für mehrzeilige Suchfelder und Textvorschauen.
- Unter Linux werden ältere verifizierte Versionen nach einem erfolgreichen
  Start mit anschließendem Schließen bereinigt. Der lokale Rückfall bleibt verfügbar.
- Unter Windows setzen unbeaufsichtigte Updates die bestätigten Startmenü-
  und Explorer-Optionen fort. Der Start über Setup schließt eine
  unterbrochene Windows-Registrierung ab.
- Die Windows-Deinstallation hält nach einem Abbruch eine geprüfte Kopie
  für den erneuten Start aus „Installierte Apps“ bereit.
- Die lokale Suche verwendet auch bei einer einzeln angegebenen Windows-Datei
  bekannte Größe und Zeiten, ohne ihren ausgelagerten Inhalt anzufordern.
  Der Aufzeichnungspuffer berücksichtigt die UTF-8-Größe bereits beim Sammeln.
- Unter Linux wartet ein App-Neustart auf die Paketbereinigung. Die
  Bereinigung prüft Namen, Typen und bekannte Größen vor den Dateiinhalten
  und erhält geänderte oder zwischenzeitlich ersetzte Dateien.

## 0.76.2 — 2026-12-27

- Windows-Updates erkennen frühere Zustimmungen zu unveränderten
  Laufzeitbedingungen. Bei neuen Bedingungen öffnet die App das geprüfte
  Setup zur Bestätigung. Unterbrochene Installationen und Updates lassen
  sich fortsetzen. Scheitert die Löschmarkierung für den Deinstaller,
  bleibt der Eintrag unter „Installierte Apps“ für den nächsten Versuch erhalten.
- Unter Windows prüft `--local-only` auch bei der Erkennung von Suchpfaden
  und beim Entpacken zuerst die Pfadbestandteile. Größen- und Datumsfilter
  nutzen die Verzeichnisangaben zu ausgelagerten Dateien.
- Windows-Aufzeichnungen behalten die ursprünglichen Treffer nach Entf.
  Zu große Vorlagen überschreiben keine vorhandene Datei. Der Filterdialog
  bezieht die Metadatenfelder aus dem Suchkern und behält unbekannte Felder.
  Ein Rechtsklick auf eine ausgewählte Miniatur macht sie zum Ziel für
  Einzelaktionen. Archivnamen behalten Rückstriche in Trefferliste und CSV.
- Der macOS-Kriterieneditor unterscheidet doppelte JSON-Schlüssel von
  Regex-Fehlern und nennt auch bei ähnlich geschriebenen IDs die richtige Zeile.
- Linux zeigt den Zustand von Aufzeichnungen und Dublettenprüfungen in
  der Sprache der Oberfläche an.

## 0.76.1 — 2026-12-26

- Unter Windows öffnen die drei Striche rechts neben dem Suchbereich,
  Alt oder F10 das Hauptmenü. Die bisherige Menüzeile entfällt.
- Geist und Geist Mono verbessern die Lesbarkeit. Die Lupe teilt sich den
  Rahmen mit dem Suchfeld. Gruppierung und Vorschau sind bündig eingerückt.
  Im dunklen Design hebt ein Grauton ausgewählte Treffer hervor.

## 0.76.0 — 2026-12-26

- Die Windows-Schnellsuche pausiert nach fünf Sekunden am nächsten Prüfpunkt.
  Fortsetzen und Übernahme ins Hauptfenster behalten die bisherigen Treffer.
- Windows erhält eine kompaktere Trefferliste mit acht Spalten, Gruppierung,
  Miniaturen, Fundstellennavigation, Suchaufzeichnungen und Vergleich.
  Der Kriterieneditor unterstützt verschachtelte Bedingungen. Die
  Regex-Vorlagen stammen aus demselben Katalog wie auf dem Mac.
- Explorer, „Öffnen mit“, Ziehen, Vorschau und Papierkorb ergänzen die
  Dateiaktionen. Archivmitglieder werden als Kopien herausgegeben.
- Windows-Updates zeigen Versionshinweise und lassen sich zurückstellen.
  Fenster mit laufender Arbeit oder Suchergebnissen bleiben geöffnet.
- Unter Windows überspringt die lokale Suche nicht vollständig verfügbare
  Cloud-Dateien, Netzlaufwerke und unbekannte Umleitungen. Der Suchbericht
  nennt die Auslassungen.

## 0.75.0 — 2026-12-26

- Favenio für Windows 11 bringt Hauptfenster, Schnellsuche und CLI für
  x64 und ARM64. Setup und portable ZIP enthalten die Laufzeiten.
- Die Windows-Apps verwenden den gemeinsamen Suchkern für Dateinamen,
  Inhalte, Dokumente, Archive, Kriterien, Berichte und Dubletten. PDFium
  liest PDF-Text. Die optionale Texterkennung läuft lokal über Windows.
- Der eigene Kanal `windows-stable` liefert signierte Update-Informationen
  für beide Architekturen. macOS bleibt bei 0.74.1, Linux bei 0.74.0.

## 0.74.1 — 2026-12-26

- Das macOS-Disk-Image zeigt Favenio, FavenioQuick und den Programme-Ordner
  wieder gemeinsam auf dem vorgesehenen Hintergrund. Die Suche bleibt
  unverändert. Für Linux ist weiterhin 0.74.0 aktuell.

## 0.74.0 — 2026-12-26

- Hauptfenster und Schnellsuche stehen unter macOS und Linux auf Deutsch
  und Englisch zur Verfügung. Die gewählte Sprache gilt auch für Kriterien,
  Fundstellen, Dublettenprüfung, Suchberichte und Fehlermeldungen.
- Die Kommandozeile wählt die Sprache anhand der Umgebung. `FAVENIO_LANG=de`
  oder `FAVENIO_LANG=en` hat bei Apps und CLI Vorrang. Ohne passende
  Spracheinstellung verwendet Favenio Englisch.
- Die Apps erkennen Warnungen und Fehler in beiden Sprachen. JSONL-Felder,
  Berichtskennungen und Exitcodes bleiben unverändert.

## 0.73.5 — 2026-12-26

- Unter macOS übernimmt das Suchfeld beim Einsetzen auch reine RTF- und
  RTFD-Zwischenablagen als Klartext, ohne die Feldschrift oder Regex-Färbung
  zu verlieren.
- Der portable Kern gibt bei materialisierten Pfaden außerhalb von UTF-8
  ausschließlich `pathBytes` aus und meldet abgebrochene Materialisierungen
  beim Zurücksetzen oder Neustart explizit ab.
- Unter Linux behalten geladene Suchaufzeichnungen in der Schnellsuche ihren
  Stand bei geänderten Kalenderfiltern, die Bereichsübernahme unterdrückt
  Zwischenprüfungen für rohe Pfadbytes, Updates prüfen den Suchkern vor dem
  Wechsel mit einer echten Inhaltssuche, und der Linux-Container-Check führt
  Update-Tests sowie GTK-Schnellsuche-Prüfungen unter Xvfb aus.

## 0.73.4 — 2026-12-25

- Unter macOS übernimmt das Suchfeld beim Einsetzen nur den Text. ⌘V und
  ⇧⌘V behalten die Schrift des Felds und die Farben für reguläre Ausdrücke bei.
- Haupt-App und Schnellsuche unter macOS starten mit eingeschalteter
  Fundstellenvorschau und merken sich danach jeweils die letzte Einstellung.

## 0.73.3 — 2026-12-08

- Vorschau, Dublettenprüfung, Ergebnisgruppen und Exporte behandeln ungültige
  UTF-8-Bytes in Pfaden einheitlich und bewahren die rohen Pfadbytes.
- Die Linux-Schnellsuche verwirft beim Leeren auch die vorherige Sitzung.
  Nach dem Öffnen einer Suchaufzeichnung lässt sich die frühere Suche neu starten.
- Schreibfehler beim Zwischenspeichern eingebetteter Archive räumen die
  unvollständige Datei auf. Linux-Updates prüfen die nativen Python-Bindungen
  auf Vollständigkeit. Die macOS-Build-Tests prüfen die Ressource in beiden Apps.

## 0.73.2 — 2026-12-07

- Ein Schreibfehler beim Zwischenspeichern eines eingebetteten Zstandard-
  Archivs hinterlässt keine teilweise geschriebene Archivdatei.
- Die Linux-Schnellsuche verwirft nach dem Leeren verspätete Meldungen der
  vorigen Suche und startet auch mit demselben Begriff erneut. Geöffnete
  Suchaufzeichnungen zeigen keinen Bericht eines früheren Suchlaufs mehr.
- Die nativen Beschleuniger für Inhaltssuche und XLSX haben ein eigenes
  Modul. Die CLI läuft weiterhin als einzelne Python-Datei.

## 0.73.1 — 2026-11-29

- Laufende Suchen enden beim Beenden der App. Sehr lange Warnmeldungen
  bleiben im Suchstatus erkennbar.
- CSV- und JSONL-Exporte verarbeiten mehrzeilige Finder-Belege. Gültige ältere
  Suchaufzeichnungen lassen sich auch bei langen Suchpfaden öffnen.
- Linux behält auch Dateinamen mit ungültigen UTF-8-Bytes bei. Der Updater
  von Version 0.72.0 kann das neue Paket installieren.

## 0.73.0 — 2026-11-28

- Haupt-App und Schnellsuche verarbeiten Treffer, Vorschau, Vorlagen,
  Aufzeichnungen und Übergaben auf beiden Plattformen im Rust-Unterbau.
  Das Linux-Paket braucht beim Bauen und Starten kein Swift.
- GTK verwendet vorhandene Zeilenobjekte beim Aktualisieren großer Trefferlisten
  weiter. Linux richtet die Abfrage der Erstellungszeit einmal ein und verwendet
  diese Bindung für alle Treffer.

## 0.72.0 — 2026-11-28

- Bei einfachen Inhaltssuchen kann der native Matcher ZIP- und 7z-Mitglieder
  im ersten Entpackdurchlauf prüfen. Bei anderen Textblöcken läuft der
  Vortest am selben Strom weiter.
- Mehrere feste ASCII-Suchbegriffe werden blockweise geprüft. Große
  UTF-8-Arbeitsblätter in XLSX liefern Zellbelege schneller.

## 0.71.0 — 2026-11-28

- Die gebündelten Apps beschleunigen die Inhaltssuche in großen ASCII-Texten
  und ZIP-Mitgliedern. Trefferzeilen, Originalausschnitte und Python-Regex-Semantik
  bleiben erhalten. `favenio.py` lässt sich weiterhin einzeln ausführen.

## 0.70.3 — 2026-11-21

- Dokumentvorschauen arbeiten mit begrenzter Wartezeit. Ändern sich die
  OCR-Einstellungen, werden die neuen Einstellungen beim nächsten Lesen verwendet.
- Unter Linux bleiben Trefferreihenfolge und Auswahl beim Nachladen konsistent.
- Finder-Abfragen melden den tatsächlichen Fehlercode. Die Selbsttests der
  Schnellsuche prüfen auch den echten Fenster- und Vorschaubildpfad.

## 0.70.2 — 2026-11-21

- Die CLI nennt bei XLSX-Texttreffern Blatt und Zelle und beendet die Suche regulär.
- Die CLI meldet unzulässige Kombinationen von Suche und Einmalaktionen, bevor sie Dateien liest.
- macOS-Selbsttests verwenden eigene Einstellungsdomänen und Test-Bundles. Beide Produkt-Bundles prüfen Identität, Ressourcen und Update-Anbindung.
- Suchziel und Dublettendialog erklären Dokumentformate, OCR und teilweise Prüfungen deutlicher.
- Die Linux-Oberfläche behandelt eine fehlende Auswahl und verwendet getrennte Ansichten für Treffer und Fundstellen.

## 0.70.1 — 2026-11-20

- Die Vorschau lädt belegten PPTX-Folientext auch bei übersprungenen Bildern und zeigt verfügbaren Kontext bei Lesefehlern weiter an.
- Die Schnellsuche pausiert auch beim Lesen von TAR-Katalogen und beim Entpacken verschachtelter Archive. Ein Aufruf ohne Standardeingabe beendet sich an der Pause regulär als abgebrochen.
- „Alle in Favenio“ übergibt Treffer mit langen Archivnamen auch dann, wenn nur ein Teil der Auswahl in die Übergabedatei passt.

## 0.70.0 — 2026-11-19

- Originaldateien und Ordner lassen sich aus Tabelle und Miniaturen beider macOS-Apps im Finder verschieben oder kopieren. Archivtreffer werden kopiert.

## 0.69.0 — 2026-11-19

- Die macOS-Schnellsuche pausiert nach fünf Sekunden. „Fortsetzen“ durchsucht den Rest im selben Fenster. Die Statuszeile unterscheidet Pause, vollständigen Suchlauf und eingeschränkte Abdeckung.

## 0.68.1 — 2026-11-18

- Die PPTX-Suche liest Folientext weiter, wenn die OCR ein eingebettetes Bild wegen eines ZIP-Fehlers überspringt.
- Die Vorschau behält die ursprüngliche Fundstelle und meldet den Leserfehler, wenn sich der PPTX-OCR-Text nicht nachladen lässt.
- Das Aufzeichnungswerkzeug liest auch die JSON-Dateien, die die macOS-App speichert.
- Schnellsuche und Haupt-App prüfen Quick-Übergabeformate nach denselben Regeln.

## 0.68.0 — 2026-11-18

- Die zuschaltbare PPTX-Bild-OCR findet Text in eingebetteten Screenshots und kennzeichnet Folie, Bildobjekt und erkannte Region in der Vorschau.

## 0.67.0 — 2026-11-18

- Die macOS-Haupt-App öffnet und speichert Suchaufzeichnungen und kann einen neuen Lauf mit dem früheren Trefferstand vergleichen.

## 0.66.5 — 2026-11-18

- Linux: Die Sortierung „Eingangsreihenfolge“ hängt neue Treffer in der ungefilterten, ungruppierten Liste an und behält Auswahl und Vorschau bei.

## 0.66.4 — 2026-11-18

- Die Statuszeile erklärt Suchen ohne Treffer anhand des Suchberichts. Die macOS-Haupt-App bietet den Bericht direkt daneben an und kennzeichnet eine leer gefilterte Liste.

## 0.66.3 — 2026-11-09

- Linux: Ergebnisabfragen bleiben bei den Sortierungen Bildmaße, Finder-Tags und Finder-Kommentar stabil.
- Linux: Metadatenkriterien behalten beim Öffnen und Übernehmen die Auswahl „Alle Textfelder“.
- Ordnergruppen unterscheiden ursprüngliche Pfadbytes auch bei gleich dargestellten, nicht als UTF-8 lesbaren Namen.

## 0.66.2 — 2026-11-08

- Linux: Leertaste öffnet die Vorschau aus Liste und Miniaturen, bevor GTK die Taste verarbeitet; eine weitere Leertaste schließt die Vorschau auch bei fokussiertem Knopf.
- Kopierte Trefferpfade behalten abschließende Leerzeichen.
- Updates, Rücknahmen und Wiederherstellungen erneuern die Dateimanager-Anbindung aus dem jeweils verifizierten Paket.
- Der Nemo-Adapter meldet seine offenen Ansichten selbst, wenn Nemos allgemeine Ordnerliste leer bleibt.
- Bildvorschau und OCR erlauben den von aktuellen Glycin-Ladern benötigten virtuellen Adressraum weiterhin mit fester Grenze. Decoderfehler nennen einen verständlichen Grund statt eines internen Programmaufrufs.
- Fastra-Übergaben verwenden den bestehenden Herkunftsvertrag ohne das neue Favenio-Bytepfadfeld; nicht als UTF-8 lesbare äußere Pfade bleiben ausdrücklich gesperrt.

## 0.66.1 — 2026-11-08

- Archivmaterialisierung erhält die äußeren POSIX-Pfadbytes auch bei nicht als UTF-8 lesbaren Namen; Öffnen, Vorschau, Drag-and-drop und Dubletten verwenden weiterhin denselben Materialisierer.
- ExifTool unter Arch/CachyOS auch dann finden, wenn der Desktop den Vendor-Perl-Pfad nicht im PATH führt. Die bisherigen macOS-Fundorte bleiben erhalten.

## 0.66.0 — 2026-11-08

- Rust/GTK-Oberflächen für Haupt-App und Quick unter Linux mit gemeinsamem Swift-Unterbau für Aufzeichnungen, Dubletten, Ansichtsfilter, Fundstellen und Quellenübergaben. Keine zweite Suchlogik.
- Lokale PDF-/OCR-Adapter mit Poppler/Tesseract und Komponentenbindung; PDFKit/Vision unter macOS bleiben erhalten. Integrierte Text-/Bild-/PDF-Vorschau und logischer Office-Dokumenttext unter Linux.
- Nemo-Ortsknopf und Dolphin-Kontextaktion starten Quick im jeweiligen Ordner; Quick übergibt die vollständige Frage, Kalenderbelege und Auswahl an die Haupt-App.
- Benutzerlokale Linux-Pakete mit privater Swift-Laufzeit, signierter Updatekoordination, atomarem Versionswechsel, Wiederherstellung und Rücknahme. Die Desktop-Abnahme und die erste öffentliche Linux-Auslieferung stehen noch aus.
- Gemeinsame Lebensdauersperre verhindert die Deinstallation laufender Apps oder Updates, ohne geschützte Prozesse anderer Anwendungen abzufragen.
- Bytegenaue Suchwurzeln und versionierte portable Konfigurationen, Vorlagen, Aufzeichnungen, Dubletten- und Nachladeaufträge; ältere Formate bleiben lesbar.

## 0.65.0 — 2026-11-08

- Datenmodelle, Kriterien, Konfigurationen, Prozessleser, Materialisierung und Export als gemeinsamen Swift-Unterbau von AppKit getrennt. Dieselben Quelldateien lassen sich unter macOS und Linux verwenden; der Python-Kern bleibt die einzige Suchlogik.
- Optionaler versionierter JSONL-Transport `--json-path-bytes` erhält äußere POSIX-Dateinamen bytegenau. Gleich angezeigte ungültige UTF-8-Namen bleiben unterscheidbar; Extraktion und Ansichtsfilter übernehmen die echte Identität.
- Linux-C-Schnittstelle zum gemeinsamen Unterbau einschließlich begrenzter Ereigniszustellung und Abbruch. Die Linux-Oberflächen befinden sich noch im Aufbau.

## 0.64.1 — 2026-10-19

- Gleichzeitige Archivabrufe mit unterschiedlicher Lokalzugriffsregel teilen keinen laufenden Auftrag mehr. Der zweite Abruf meldet den Konflikt und kann nach Abschluss erneut angefordert werden.
- Die lesbare Auftragszusammenfassung nennt PDF-OCR für textlose Seiten ausdrücklich mit Ja oder Nein.

## 0.64.0 — 2026-10-18

- README-Überblick über die Neuerungen seit 0.38.5 ergänzt; PDF-OCR, Suchzielmenü, Kriterienumfang, Dublettenaufruf, Controller-/Aufzeichnungsformate, Dokumentationslinks und optionale macOS-13-Funktionen abgeglichen.
- Aktualisierte Beispiele und Screenshots für Kriterien, Dokumenttext, OCR und Fundstellenkontext; Kriterienversionen in der CLI-Hilfe berichtigt.
- Archivmitglieder mit normalen Dateien in derselben ausdrücklichen Dublettenprüfung vergleichen. Gemeinsame Materialisierungsaufträge und befristete Leases erhalten Archivketten und Rohname-Identitäten.
- Inhalts- und äußere Quellgeneration bleiben während des Vergleichs gebunden; CRC-/Archiv-/Budgetfehler erzeugen gekennzeichnete Teilprüfungen. Fortschritt und Abbruch umfassen die Archivvorbereitung.

## 0.63.0 — 2026-10-18

- Explizite Dublettenprüfung normaler Dateien in Auswahl oder gefilterter Trefferliste beider Apps: Größenfilter, vollständiger SHA-256 und Bytevergleich im Python-Kern.
- Fortschritt und Abbruch, geprüfte Quellenstände, Hardlink-/Verknüpfungshinweise und nachvollziehbare Teilprüfungen; keine automatische Löschung.

## 0.62.1 — 2026-10-18

- Das Kontextmenü im Miniaturraster bezieht sich in beiden Apps auf die angeklickte Kachel und erhält die wirksame Mehrfachauswahl.
- QuickLook erhält Fokus und Pfeilnavigation in der aktiven Trefferansicht, einschließlich des Rasters.

## 0.62.0 — 2026-10-18

- Tabelle und Miniaturraster in beiden Apps umschalten; Auswahl, Sortierung, Gruppen, QuickLook und Dateiaktionen verwenden dieselben Treffer.
- Sichtbare Bildminiaturen werden lokal im Hintergrund mit begrenzten Lese-, Pixel-, Archiv- und Cachebudgets geladen. Unlesbare oder nicht lokale Bilder erhalten klare Platzhalter; reine Miniaturkopien aus Archiven werden nach dem Decodieren entfernt.

## 0.61.0 — 2026-10-18

- Textlose PDF-Seiten lassen sich im Dokumenttextziel ausdrücklich per lokaler Vision-OCR lesen. Vorhandene Textebenen werden bevorzugt; gemischte Dokumente behalten Seite und Herkunft ohne doppelte Treffer.
- Begrenztes Rendering, Seiten-/Pixel-/Zeitbudgets, asynchroner Seitenfortschritt und Abbruch; Archiv-, Quellen- und lokale Inhaltsregeln gelten weiter. Vorschau und versionierte Transporte kennzeichnen die begrenzte Originalabdeckung.

## 0.60.0 — 2026-10-18

- Ausdrücklich zuschaltbare lokale Vision-OCR für deutsche und englische Bildtexte im Dokumenttextmodus; Datei-/Maßvorfilter, Archivbudgets und Abbruch gelten weiter.
- OCR-Belege zeigen erkannten Text, Modellwert und ungefähre Bildregionen in Vorschau und Export; fehlende Erkennung beweist keine Abwesenheit im Original.
- Beide Apps, Vorlagen, Quick, Controller und Aufzeichnungen erhalten OCR über neue Fähigkeiten und Formatversionen; frühere Formate bleiben ohne OCR nutzbar.

## 0.59.0 — 2026-10-18

- Wählbarer lokaler Lesemodus für iCloud-Platzhalter, einschließlich Archiv-/Dokumentlesern und Vorschau-Nachladen; Namen und bekannte Fakten bleiben suchbar.
- Prozessgebundene macOS-Materialisierungssperre schützt auch Zwischenordner und Leserennen; nicht lokale beziehungsweise unbekannte Inhalte erhalten Abdeckungsgründe.
- Die gemeinsame Option bleibt über beide Apps, Vorlagen, Quick, Controller und Aufzeichnungen erhalten; ältere Empfänger weisen die neue Politik vor Übernahme ab.

## 0.58.0 — 2026-10-18

- Finder-Tags und Finder-Kommentare in beiden Kriterieneditoren und im reversiblen Ansichtsfilter verwenden.
- Erfasste Finder-Eigenschaften mit Tagfarben in einer gemeinsamen Vorschau und optionalen Spalten anzeigen; zusätzliche Erfassung bleibt ausdrücklich wählbar.
- Finder-Snapshots über Quick, Vorlagen, lokale Steuerung, Aufzeichnungen sowie JSONL-/CSV-Exporte erhalten, einschließlich gemeinsamer Kalenderfragen und klarer Ablehnung durch ältere Empfänger.
- Änderungen zwischen Fakten- und Attributabfrage machen Finder-Belege unbekannt; unabhängig bewiesene Namenstreffer bleiben erhalten.
- Beim Abbruch während der Anlage eines temporären Archivdokuments bleibt keine unverwaltete Dokumentkopie zurück.
- Die Schnellsuche erhält abgelehnte Übergaben als sichtbaren Hinweis, während der eigene Suchlauf weiterläuft; neue Such- oder Aktionsfehler bleiben vorrangig.

## 0.57.1 — 2026-10-18

- Der eingefrorene Finder-Filter weist lokale Quellengenerationen auch bei Archivmitgliedern mit leerer Archivkette ab.
- Gemeinsames Swift-Datenmodell für bytegetreue Finder-Snapshots mit strikten Grenzen und Quellbindung vorbereitet; die grafische Anbindung bleibt offen.

## 0.57.0 — 2026-10-18

- CLI-Kriterien für lokale Finder-Tags und Finder-Kommentare, getrennt von Medienmetadaten, mit Farben, Quellbindung und JSONL-Belegen.
- Begrenzte native Attributabfrage ohne Spotlight/exiftool; fehlende, unlesbare oder geänderte Werte bleiben auch unter Negation unbekannt.
- Die Apps weisen das neue CLI-Kriterienschema vor Übernahme ab; grafische Finder-Kriterien, Vorschau, Spalten und App-Transporte sind noch offen.

## 0.56.0 — 2026-10-18

- Gemeinsame Kalender-/Uhrzeiteingabe und relative Datumsbereiche für beide Apps und Regelzeilen.
- Expliziter Laufzeitpunkt/IANA-Zone, Sommerzeit-/Monatsgrenzen und inklusive ISO-/Epochbelege aus dem Python-Kern. Positive Datumsbelege runden nicht über die gerade noch erfüllte Sekundengrenze.
- Feste gegenüber relativen Vorlagen; historische Aufzeichnungen und Quick-Fortsetzung bewahren ihren Bezug. Neue Formatversionen schützen alte Empfänger.

## 0.55.0 — 2026-10-18

- Beide Apps durchsuchen geordnete Listen von Dateien und Ordnern über einen gemeinsamen nativen Bereichseditor, direkt über Ablage/⇧⌘O. Fehlende Bereiche blockieren den Gesamtstart mit konkretem Pfad.
- Überlappende Bereiche werden je Wurzel vollständig ausgewertet; Apps deduplizieren erfolgreiche Treffer vor Filter, Statistik und Quicks 20er-Grenze. JSONL und Ansichtsfilter bewahren die tatsächliche Herkunft, HitIdentity bleibt unverändert.
- Vorlagenformat 3, Quick-Übergabe 3, Controller-Konfiguration 2 und Aufzeichnung 3 transportieren dieselbe Liste. Alte Einzelwurzelformate bleiben lesbar; historische Bereiche brauchen beim Öffnen keine vorhandenen Quellen. Manuelle Quick-Bereiche bleiben vor späten Finderantworten geschützt.

## 0.54.0 — 2026-10-18

- Beide Apps gruppieren Treffer nach Ordner, Endung oder äußerem Quellarchiv.
  Einklappbare Überschriften und Trefferzahlen bleiben von Dateiidentitäten,
  Auswahl, Vorschau und Drag-and-drop getrennt.
- Gruppenköpfe samt Trefferzahl bleiben auch bei horizontalem Scrollen und
  schmalen Fenstern im sichtbaren Ausschnitt. Sehr lange Archivpfade vergrößern
  das Vorschaufenster nicht; die Archivkette bleibt begrenzt und scrollbar.
- Vollständiger Export und Controller-Ergebnisse enthalten ausdrücklich auch
  eingeklappte gefilterte Treffer; Auswahlaktionen verwenden echte aufgeklappte
  Zeilen. Controller-select und -handoff klappen ihren Zieltreffer sichtbar auf.
- Quellarchiv-Finderaktion zeigt die äußere Datei ohne Auspacken; Archivkette
  und Pfadtooltip nennen getrennte Stufen. Die bisherige Finderaktion bleibt
  bei der materialisierten Datei. Klappwechsel entwerten alte Datei-/Fastra-Jobs.

## 0.53.0 — 2026-10-18

- Beide Apps filtern vorhandene Treffer reversibel nach bekannten Namen, Pfaden,
  Endungen und Fakten über denselben Python-Kriterienkern, ohne Quellen erneut
  zu öffnen. Sichtbare Menge und Quellmenge bleiben getrennt.
- Auswahl und Exporte betreffen sichtbare Treffer; Aufzeichnung und Quick-Übergabe
  bewahren den vollständigen Suchstand. Reset erhält auch laufenden Nachschub,
  während bewusst entfernte Treffer entfernt bleiben.
- Filtergenerationen, Zeit-/Recordgrenzen und eigenes Prozess-/Temp-Cleanup
  einschließlich App-Ende schützen laufende Aktionen und Originalbelege.

## 0.52.0 — 2026-10-18

- PPTX-Dokumenttext verbindet DrawingML-Textläufe in Formen und Tabellen und folgt
  der Präsentationsreihenfolge. Ausgeblendete Folien sind enthalten; Notizen,
  Master-/Layouttexte, Kommentare, Felder und Fremdobjekte sind ausgeschlossen.
- Gemeinsame Vorschau, Navigation, Kontext, Übergabe und Exporte bewahren Folie,
  gespeicherte Objekt-ID, Absatz und Tabellenzelle ohne erfundene Dateioffsets.
- Folien-/Objekt-/Absatz-/Zellgrenzen ergänzen die bestehenden Paket-, XML-, Text-,
  Zeit- und Archivbudgets. Defekte angefragte Teile bleiben unter Negation unbekannt.

## 0.51.0 — 2026-10-18

- XLSX-Dokumenttext löst Shared Strings und Inline-Textläufe an tatsächlichen
  Zellen auf und folgt der Blattreihenfolge der Arbeitsmappe. Unbenutzte Strings
  erzeugen keine Fundstellen.
- Gemeinsame Vorschau, Navigation, Kontext, Übergabe und Exporte bewahren
  Blattnamen und Zelladressen. Gespeicherte Formelergebnisse sind beschriftet;
  Formeltext wird nicht gesucht, Zahlen werden nicht nach Excel-Stilen formatiert.
- Begrenzter Stringcache, Zell-/Blatt-/XML-/Zeitdeckel und bestehende Archivbudgets
  halten große oder beschädigte Mappen abbrechbar. Fehlende Werte bleiben unbekannt.

## 0.50.0 — 2026-10-18

- Dokumenttext unterstützt ODT-Haupttext und Tabellenabsätze sowie EPUB-Kapitel
  in Spine-Lesereihenfolge. Textspans und HTML-Inline-Elemente verbinden Wörter;
  Navigation, Annotationen und technische Formattexte sind ausdrücklich abgegrenzt.
- Gemeinsame Vorschau, begrenztes Nachladen, Kontext, Übergabe und JSONL bewahren
  Absatz-/Kapitelbelege und Quellbindung. CSV ergänzt `documentChapter`.
- ZIP-/XML-/HTML-, Text-, Zeit- und Archivbudgets begrenzen die Standardbibliothek-
  Leser. Fehlende/beschädigte Teile bleiben unter Negation unbekannt; frühe
  Treffer benötigen keinen vorausgehenden Vollscan.

## 0.49.0 — 2026-10-18

- DOCX-Dokumenttext verbindet Word-Textläufe und liest Absätze, Tabellen sowie verknüpfte Kopf-/Fußzeilen und Noten mit begrenztem ZIP/XML-Leser.
- Beide Apps zeigen Teil-/Absatzbelege mit vorheriger/nächster Fundstelle und Kontext auf Anforderung; JSONL und CSV bewahren die Dokumentposition.
- Fehlende/beschädigte Textteile und Lesegrenzen bleiben nachvollziehbar und unter Negation unbekannt. Rohinhaltssuche bleibt verfügbar.

## 0.48.0 — 2026-10-18

- Dokumenttext als eigenes Suchziel in beiden Apps und der CLI: komprimierte PDF-Textebene mit Seiten- und Zeilenbelegen.
- Optionaler PDFKit-Datenhelfer, seitenweise Abrufe mit frühem Ende, begrenzte Archivmaterialisierung und definierte Gründe für Verschlüsselung, fehlende Textebene und Lesergrenzen.
- Gemeinsame Fundstellenvorschau samt Navigation/Kontext und JSONL-/CSV-Export erhalten Seitenbelege und Quellbindung.
- Natives Suchzielmenü hält die vier Modi auch in schmalen Fenstern erreichbar.

## 0.47.0 — 2026-10-18

- Suchbericht in Haupt-App und Schnellsuche: stabile Auslassungsgründe,
  Ereigniszähler und begrenzte, ausdrücklich gekürzte Pfadbeispiele.
- Absichtliche Ausschlüsse, technische Lesefehler und erreichte Budgets
  getrennt erklären; Laufkennung, Kriterien und tatsächlichen Abschlusszustand
  auf Anforderung als JSON exportieren, auch während einer Suche.
- Opt-in `--json --search-report` und lokaler Lesezugriff auf den Bericht.
  Bestehende stderr-/Exit-Verträge und frühes Leseende bleiben erhalten.

## 0.46.0 — 2026-10-17

- Weitere Fundstellen je Begriff oder positivem Inhaltskriterium mit „Vorherige“
  und „Nächste“ in der gemeinsamen Vorschau durchgehen, auch innerhalb einer Zeile.
- Mehr Kontext ausdrücklich laden: bis zu drei Zeilen davor und danach.
  Nachladen bleibt auf die ausgewählte Quelle begrenzt, mit Lese-/Zeitbudget,
  Abbruch und erneuter Prüfung von Container und Blattdatei.
- Veränderte ausgepackte Cachedateien erhalten bei erneuter Anforderung eine
  frische Kopie. Ursprüngliche Suchläufe behalten ihr frühes Leseende.

## 0.45.0 — 2026-10-16

- Beide Apps zeigen auf Wunsch begrenzte Fundzeilenausschnitte mit originaler
  Hervorhebung je Begriff oder positivem entscheidendem Inhaltskriterium.
  Der Python-Kern liefert Ausschnitte und Bereiche; ohne Vorschau bleiben
  Leser, frühes Leseende und Archivbudgets erhalten.
- Vorschauen bewahren tatsächlichen Decoder und ursprüngliche Archividentität.
  Dateigenerationen werden im Hintergrund geprüft; geänderte Quellen und
  schnelle Auswahlwechsel können keine alte Vorschau stehen lassen.
- JSONL, Aufzeichnungen und Quick-Übergabe erhalten die gedeckelten Belege.
  Ungültige Dekodierung, nicht belegbare Bereiche und Speichergrenzen werden
  sichtbar erklärt. Fastra prüft zusätzlich den gespeicherten Quellstand.
- Der Auspackcache erkennt geänderte Container und veröffentlicht keine während
  des Auspackens veraltete Kopie. Quick hält auch bei geöffneter Vorschau
  genügend Platz für die Trefferauswahl frei.

## 0.44.1 — 2026-10-16

- Auch leere oder doppelte Kodierungsoptionen werden im alten Quick-Übergabeformat
  vor jeder Konfigurationsänderung abgewiesen.

## 0.44.0 — 2026-10-16

- Inhaltskodierung inkrementell wählen: UTF-8, BOM-Automatik, UTF-16 LE/BE,
  Windows-1252, ISO-8859-1 und Mac Roman. Der bisherige UTF-8-Standard bleibt erhalten.
- Beide Apps bieten die gemeinsame Wahl unter Weitere Filter. Inhaltskriterien,
  Vorlagen, Quick, lokale Steuerung und Aufzeichnungen erhalten denselben Wert;
  alte Empfänger verlieren neue Optionen nicht stillschweigend.
- JSONL-/CSV-Exporte bewahren den tatsächlich gelesenen Decoder. Ungültige
  Zeichenfolgen können keine Abwesenheit für negative Inhaltskriterien belegen.
- Die Fastra-Übergabe prüft Originalbyte- und Texthash sowie ursprüngliche
  UTF-16-Positionen mit derselben Decoderentscheidung aus dem Python-Kern.
  Nichtstandardkodierung braucht die entsprechende Empfängerfähigkeit.

## 0.43.0 — 2026-10-16

- Normale Namens-, Inhalts- und Metadatensuchen sowie Ausschlüsse erkennen
  kanonisch gleiche Unicode-Schreibweisen. Literal- und Glob-Muster verwenden
  NFC; reguläre Ausdrücke prüfen weiterhin den Originaltext.
- Namen, Archivnamensbytes und Fundbelege bleiben unverändert. Die Apps halten
  verschieden kodierte Archivnamen auch bei gleicher sichtbarer Schreibweise
  als getrennte Treffer mit eigener Auswahl und Materialisierung.
- Die Normalisierung arbeitet inkrementell mit begrenztem Restpuffer. Ein
  überschrittener Rest bleibt unbekannt und kann keine negative Bedingung belegen.
- Zu große Regex-Wiederholungszahlen werden als Eingabefehler mit Status 2
  statt mit einem ungefangenen Abbruch gemeldet.

## 0.42.0 — 2026-10-16

- Kriterien können Name, Pfad, Inhalt, Metadaten, Dateigröße, Zeitpunkte und
  Bildmaße innerhalb verschachtelter UND-/ODER-Gruppen kombinieren.
- Negative Inhaltsbedingungen gelten für das ganze Objekt. Fehlende Werte,
  unlesbare Inhalte und nicht vollständig geprüfte Zeilen bleiben unbekannt.
- Mehrere Inhaltsbedingungen und bisherige Inhaltsbegriffe teilen einen
  fortsetzbaren Leser. Billige Bedingungen und Filter werden zuerst geprüft;
  ein bereits bewiesener Zweig bleibt ohne zusätzliche teure Prüfungen erhalten.
- Beide Kriterieneditoren bieten passende Operatoren, Metadatenfelder und
  Wertangaben; das Startblatt hält auch die Zeilenknöpfe breiter Metadatenzeilen sichtbar. Inhaltsbelege nennen Zeilen, Metadatenbelege ihre Felder und
  bleiben beim Export und in Aufzeichnungen erhalten.

## 0.41.0 — 2026-10-16

- Die Schnellsuche bietet denselben Kriterieneditor wie das Hauptfenster und
  übergibt Gruppen, Suchoptionen und die exakte Trefferauswahl vollständig.
- Kriterienvorlagen und Kriterienaufzeichnungen verwenden Format 2; bisherige
  Dateien bleiben lesbar. Alte Haupt-Apps werden vor komplexen Übergaben erkannt.
- Größenlimits berücksichtigen vollständige Kriterienbäume. Unbekannte Versionen,
  doppelte Kriterienoptionen und zu große Daten werden ohne Abschneiden abgewiesen.

## 0.40.0 — 2026-10-16

- Im Hauptfenster können zusätzliche Kriterien für Name, Endung und relativen
  Pfad in einem nativen Editor mit verschachtelten UND-/ODER-Gruppen erstellt
  werden. `+`, `⌥+` und ein sichtbarer Gruppenknopf ergänzen Bedingungen.
- Änderungen werden nach Prüfung durch den Python-Kern übernommen; Abbrechen
  und vorübergehendes Deaktivieren erhalten den bisherigen Stand.
- Kriterien bleiben in Vorlagen, lokaler Konfiguration und bestehenden
  Aufzeichnungen erhalten; Trefferbelege überleben JSONL-Export und Wiederöffnung.
- `--validate-criteria` prüft einen Baum ohne Dateisystemsuche. Der gemeinsame
  Suchkern bleibt die einzige Instanz für Muster- und Regex-Validierung.

## 0.39.0 — 2026-10-16

- Der Suchkern unterstützt mit `--criteria-json` und `--criteria-file` einen
  versionierten Kriterienbaum für Name, Endung und relativen Pfad, mit
  verschachteltem UND/ODER und negativen Bedingungen. Unbekannte Werte werden
  auch bei Negation nicht zu Treffern.
- JSONL-Treffer einer solchen Suche nennen begrenzte Belege mit stabilen
  Bedingungskennungen. Bisherige Suchbegriffe und Filter bleiben zusätzlich
  nutzbar; der grafische Kriterieneditor folgt als eigene Ausbaustufe.

## 0.38.5 — 2026-10-13

- Nach dem Öffnen einer Suchaufzeichnung bleibt beim Laden einer Vorlage der
  Hinweis auf einen fehlenden Suchordner neben der Aufnahmeherkunft sichtbar.

## 0.38.4 — 2026-10-09

- Reine Filtersuchen lassen sich auch im Inhaltsmodus an Fastra übergeben;
  ohne Suchbegriff wird keine Fundposition behauptet.
- Aufgezeichnete Treffer behalten nach Filteränderungen ihren Herkunftshinweis,
  auch bei ungültigen Maßangaben.
- Der Aufnahmehelfer gibt nach abgespielten Aktionen die aktuelle Auswahl aus
  und weist einen zwischenzeitlich ersetzten Suchlauf ab. Eine unerreichbare
  zweite Größenprüfung der Trefferidentität entfällt.
- Die Release-Mountsperre funktioniert auch bei einem Checkout auf einem anderen
  Dateisystem und entfernt ihre eigene temporäre Sperrquelle beim Aufräumen.

## 0.38.3 — 2026-10-08

- Aufgezeichnete Suchstände zeigen laufendes Auspacken samt Escape-Abbruchhinweis.
- Eine ungültige Ergebnisübergabe aus der Schnellsuche beendet den vorherigen
  Suchlauf und entfernt dessen Treffer. Sein späterer Abschluss kann die
  Fehlermeldung nicht mehr überschreiben.

## 0.38.2 — 2026-10-08

- ZIP-Ordner behalten ihren tatsächlichen Eintragsnamen in der Trefferidentität.
  Ein Ordner `same/` und eine Datei `same` im selben Archiv bleiben dadurch
  getrennte Treffer und lassen sich eindeutig zuordnen.

## 0.38.1 — 2026-10-08

- Abweichende Übernahmekennungen in Fastra-Statusantworten werden abgewiesen.
  Die Fehlerbereinigung schließt ausschließlich die ursprünglich bestätigte
  eigene Empfängersitzung.

## 0.38.0 — 2026-10-08

- Begrenzte Suchaufzeichnungen mit Konfiguration, Treffern, Auswahl, Herkunft,
  Warnungszahl und Abschlusszustand. Wiederöffnung zeigt den gespeicherten
  Stand sichtbar ohne neue Suche; erneute Suche erhält neue Laufkennung/Zeit.
- Lokaler Aufnahme-/Wiedergabehelfer für Suchstände und bis zu 32 Auswahl-/
  Fastra-Aktionen; veraltete Kennungen und fehlende Treffer bleiben Fehler.

## 0.37.0 — 2026-10-06

- Einzelne Treffer über das Menü oder den lokalen Controller an Fastra
  übergeben: eigene schreibgeschützte Kopie, bytegenaue Archivkette,
  Quellengeneration und bestätigter Inhaltshash.
- Frische begrenzte Materialisierung unabhängig vom Vorschau-Cache;
  geänderte Quellen, fehlende Editorfähigkeit, Abbruch und unbestätigte
  Übernahmen bleiben ausdrückliche Fehlerzustände.
- Der Python-Suchkern prüft aktuelle Inhaltsbegriffe erneut und belegt
  UTF-16-Fundpositionen einschließlich BOM und anderer Zeilentrenner.
  Nicht belegbare Positionen öffnen mit sichtbarer Einschränkung am Anfang.

## 0.36.0 — 2026-10-06

- Lokale sichtbare Suchsteuerung über den Bundle-Helfer `favenio-control`:
  Konfiguration, Start, ausdrückliches Ersetzen, Abbruch, Status, begrenzte
  Ergebnisseiten und Auswahl über die exakte Trefferidentität.
- Suchläufe frieren ihre Konfiguration unter einer eigenen Kennung ein.
  Veraltete Laufzeitkennungen und Ergebnisgenerationen werden abgewiesen;
  wiederholte bestätigte Aufträge erzeugen keine zweite Suche.
- Lifecycle-Selbsttest mit echten Python-/Archivtreffern sowie deterministischen
  Prüfungen für Teilergebnisse, Warnungen, Fehler und Suchwechsel.

## 0.35.2 — 2026-10-03

- Die Schnellsuche entfernt erledigte Finder-Bereichswarnungen einschließlich Farbe und Tooltip.
- Doppelte TAR-Einträge werden weiterhin eindeutig, aber in Dateireihenfolge gelesen; komprimierte Archive vermeiden wiederholtes Entpacken.
- Die App-Übergabe erhält große Metadaten mit Schrägstrichen und lehnt überlange JSONL-Zeilen vor dem Öffnen ab.
- Release-Läufe sperren den gemeinsamen Mountpoint und hängen nur das nachweislich eigene Image aus.

## 0.35.1 — 2026-10-02

- Suche und Extraktion verwenden bei doppelten ZIP-/TAR-Eintragsnamen
  denselben letzten Eintrag, auch bei verschachtelten Archiven.
- Die Schnellsuche behält Warnungen beim Stopp nach 20 Treffern und erkennt
  den gezielten Prozessabbruch als normalen Abschluss.
- Verspätete Finder-Antworten zeigen den tatsächlich durchsuchten Ordner
  auch nach Suchende; Ergebnis- und Fehlermeldungen bleiben dabei erhalten.
- „Öffnen mit“ berücksichtigt Ordner und Dateien mit gleicher Endung getrennt.
- Quick Look verarbeitet Escape mit Zusatztasten wie die beiden App-Fenster.
- Zu lange Suchtexte werden vor der Übergabe an die Haupt-App sichtbar
  abgelehnt; die Schnellsuche bleibt geöffnet.
- Abbruchsignale während der Notarisierung stoppen den Ablauf nach der
  Aufräumung. Das Prüf-DMG wird auch bei einem Signal während des Einhängens
  wieder ausgehängt.

## 0.35.0 — 2026-10-01

- Beide READMEs zeigen aktuelle Aufnahmen der Haupt-App und der Schnellsuche
  mit Sternsuche, zusätzlichem Begriff und Archiv-Treffer.
- Inhalt und Metadaten unterstützen Sternsuche wie in fastra: `bla*blubb`
  findet beide Texte in derselben Zeile mit mindestens einem Zeichen dazwischen.
- Beide Apps bieten unter „Weitere Filter“ den Schalter „* wörtlich“ mit
  Erklärung im Tooltip; Vorlagen und App-Übergabe erhalten die Option.
  CLI: `--literal-wildcards`. Namens-Globs bleiben unverändert.
- Sternmuster verwenden schnelle Teilstring-Suchen statt Regex-Backtracking;
  der Inhaltsvortest prüft ihre festen Teile. Der bestehende begrenzte Leser
  bleibt erhalten; mehrere Sterne wirken wie ein einzelner Stern.
- Bestehende UI und Sparkle-Updatefunktion sind manuell als einwandfrei bestätigt.

## 0.34.25 — 2026-10-01

- Suchvorlagenverwaltung am laufenden Fenster geprüft: Laden ohne
  automatischen Suchstart, Umbenennen in der Zeile, Abbrechen und Bestätigen
  des Löschens sowie der leere Zustand mit deaktivierten Aktionen.
- `--extract` auf einen Ordner-Eintrag mit abschließendem Schrägstrich
  (`paket.zip!/ordner/`, `paket.tar!/ordner/`) meldet den Ordner-Eintrag mit
  Exit 2; vorher entstand im Zip eine leere Datei mit Exit 0, im Tar ein
  nackter Schlüsselfehler. Das gilt auch für Tar-Ordnernamen mit `!/`.

## 0.34.24 — 2026-09-17

- JSONL bleibt bei nicht als UTF-8 kodierten Tar-Eintragsnamen gültiges
  UTF-8; unlesbare Namensbytes erscheinen sichtbar als Ersatzzeichen und
  bleiben über eine Base64-Identität eindeutig auspackbar.
- Namen mit führendem `^` und doppelte Namen in 7z, ISO und tar.zst werden
  einzeln und wörtlich ausgelesen statt als bsdtar-Muster beziehungsweise
  zusammengehängter Inhalt.
- `--archive-depth` ist auf 100 begrenzt, bevor eine extrem tiefe
  Zip-Verschachtelung den Prozess im C-Stack abbrechen kann.
- Python-Tar-Archive werden nach 65.536 Katalogeinträgen mit Warnung
  übersprungen, statt den Arbeitsspeicher unbegrenzt mit TarInfo-Objekten zu
  füllen.
- `release.sh` baut das DMG aus einem isolierten Checkout eines sauberen
  Commits, nennt dessen Hash, prüft den Quellstand nach der Notarisierung
  erneut und überschreibt kein vorhandenes Artefakt.

## 0.34.23 — 2026-09-17

- Nicht-UTF-8-Eintragsnamen, etwa aus einem Latin-1-Tar, brechen die Suche
  unter einer UTF-8-Locale nicht mehr mit Exit 2 ab.
- Eine `.tar.zst` ohne Tar darin wird wie eine `.tar.gz` als einzeln
  komprimierte Datei durchsucht und ausgepackt.
- `favenio … | head` und `favenio … 2>&1 | head` enden still mit 0 bzw. 1
  statt mit Traceback und Status 120.
- `--extract` auf einen Ordner-Eintrag nennt den Grund — in Zip und Tar wie
  in 7z, ISO und tar.zst, wo bisher eine leere Datei (bzw. die
  aneinandergehängten Dateien darunter) mit Exit 0 entstand.
- Beide Apps: Maßfelder starten die Suche nur mit Return; Fokuswechsel oder
  Zuklappen der Filter leeren die Trefferliste nicht mehr. Die Schnellsuche
  zeigt den Fehlertext einer gescheiterten Suche vollständig im Tooltip.
- `install.sh 2>&1 | head` hängt nicht mehr mitten im Austausch oder beim
  Aushängen des DMG; `build.sh` lehnt Argumente ab.


## 0.34.22 — 2026-09-15

- Die Schnellsuche klappt Bildmaße, Größe, Datum, Ausschlüsse und weitere
  Begriffe wie die Haupt-App hinter den Schalter „Weitere Filter"; beim
  ersten Start ist er zugeklappt, der Zustand bleibt erhalten, und
  zugeklappt nennt er die Zahl gesetzter Filter. Spinner, Infozeile und
  „Alle in Favenio" stehen in derselben Zeile wie der Schalter.
- Scheitert ein Suchlauf, ohne dass der Kern selbst einen Grund nennt,
  zeigen beide Apps die erste fremde stderr-Zeile statt nur „Suche
  fehlgeschlagen (Status 69)". So heißt es jetzt, wenn `/usr/bin/python3`
  die Xcode-Lizenz anmahnt und den Kern gar nicht startet.


## 0.34.21 — 2026-09-12

- Durchsuche auch Zstandard-Dateien, denen ein gültiger Skippable Frame mit
  Metadaten vorangestellt ist.
- Akzeptiere einen App-Selbsttest nur, wenn sein Erfolgsmarker die letzte
  nichtleere Ausgabezeile ist. Der direkte Build-Sicherheitstest lädt nun alle
  Testklassen, bevor `unittest` startet.


## 0.34.20 — 2026-09-10

- `install.sh | head` zerreißt die Installation nicht mehr. Bei SIGPIPE
  läuft der Aufräum-Trap in zsh nicht mit; die Fortschrittszeile mitten im
  Austausch stand auf stdout, und Sperre samt Ablage- und
  Sicherungsordner blieben liegen — der nächste Lauf brach ab, bis jemand
  die Sperre von Hand entfernte. Dasselbe für `release.sh`, dort mit dem
  festen Mountpoint `/Volumes/Favenio`.
- Liegt am Installationsziel eine gleichnamige Datei statt eines Bundles,
  meldet `install.sh` jetzt Exit 2 („Stand unverändert") statt Exit 3
  („Rollback unvollständig").
- Die Ad-hoc-Kennung `-` gilt nicht mehr als Developer-ID: Der Lauf
  scheitert vor dem Bauen statt nach einem verbrauchten Notary-Vorgang.
- Der Sparkle-Signierschlüssel liegt im Appcast-Workflow nur noch in der
  Umgebung des signierenden Schritts, nicht in der jedes Schritts.


## 0.34.19 — 2026-09-10

- Ein geladenes Regex-Muster steht sofort gefärbt im Suchfeld, nicht erst
  nach dem nächsten Tastendruck.
- Eine Vorlage zu laden verliert die zuletzt eingetroffenen Treffer der
  noch laufenden Suche nicht mehr.
- Meldungen in der Fußzeile setzen jetzt auch den Tooltip; bisher blieb
  dort die vorherige Kennzahlenzeile stehen.


## 0.34.18 — 2026-09-10

- Das Metadatenfeld einer Vorlage oder Übergabe wirkt nur noch im
  Metadaten-Modus. Zusammen mit „Name" hätte es die Suche stillschweigend
  auf Metadaten umgestellt, zusammen mit „Inhalt" wäre sie mit einem
  Fehler geendet; sichtbar war das bisher nicht, weil die Oberfläche das
  Feld außerhalb des Modus nicht mitgibt.
- Die Filteransicht ordnet Größen- und Datumsfelder nach ihrer Gruppe
  statt paarweise nach Position; eine ungerade Zahl von Einträgen hätte
  beide Fenster beim Aufbau beendet.


## 0.34.17 — 2026-09-10

- In der Schnellsuche lösen ⇧⎋ und ⌥⎋ nicht mehr denselben Abbruch aus
  wie ⎋; dasselbe gilt für die Leertaste mit Zusatztaste. Die Haupt-App
  hielt das schon so.
- Rechtsklick-Menü, Zellbau der Trefferliste, das Schließen der Vorschau
  und die Auswertung der Zusatztasten stehen jetzt einmal in der
  gemeinsamen Basis statt zweimal in beiden Fenstern. Kein sichtbarer
  Unterschied — aber eine Korrektur wirkt künftig in beiden Apps.


## 0.34.16 — 2026-09-10

- Vorschau, Öffnen oder „Im Finder zeigen" auf einer großen Auswahl von
  Archiv-Einträgen startet nicht mehr Dutzende Kernprozesse auf einmal.
  Höchstens vier Einträge werden gleichzeitig ausgepackt. Ohne diesen
  Deckel bremste das Auspacken eine parallel laufende Suche aus: Ihr
  erster Treffer kam nach 5,19 s statt 0,02 s.


## 0.34.15 — 2026-09-10

- Derselbe Archiv-Eintrag wird nicht mehr zweimal ausgepackt, wenn er in
  zwei Trefferfassungen vorliegt — etwa einmal aus einer Namenssuche und
  einmal aus einer Inhaltssuche mit Zeilennummer. Zwischenspeicher und
  Aufträge des Auspackens gehen jetzt über die Trefferidentität statt
  über den ganzen Trefferwert.


## 0.34.14 — 2026-09-10

- Eine Kompressionshülle ohne Tar darin wird als einzeln komprimierte
  Datei gelesen statt als beschädigtes Archiv gemeldet.
  `gzip -c notiz.txt > notiz.tar.gz` ist ein gültiges gzip ohne Tar; die
  Suche fand den Inhalt bisher nur, wenn die Datei `notiz.gz` hieß. Gilt
  für `.tar.gz`, `.tar.bz2` und `.tar.xz`, in Suche und `--extract`
  gleichermaßen. Echte tar.gz-Archive und wirklich beschädigte Hüllen
  verhalten sich unverändert.


## 0.34.13 — 2026-09-10

- In der Haupt-App startet erst Return die Suche, wie ihr Suchfeld es
  verspricht. Bisher schickte NSSearchField die Suche von selbst, rund
  0,45 s nach jeder Tipppause: Jeder dieser Läufe leerte die sichtbare
  Trefferliste und startete für zwei Zeichen einen neuen Kernprozess,
  bei eingeschalteter Archivsuche mit vollem Archivabstieg.


## 0.34.12 — 2026-09-10

- Das Rechtsklick-Menü über einer großen Auswahl lässt das Fenster nicht
  mehr stehen. „Öffnen mit" bildet die Schnittmenge der Anwendungen jetzt
  je Endung statt je Treffer; eine Endung, gegen die schon geschnitten
  wurde, kann nichts mehr wegnehmen. Gemessen über 100 000 gleichartige
  Treffer: 0,08 s statt 11,9 s, dieselben 31 Anwendungen.


## 0.34.11 — 2026-09-10

- Eine Datei, deren Endung ein Archiv verspricht, die aber keines ist,
  wird jetzt für JEDES Format als ganz normale Datei durchsucht — bisher
  nur für Zip und Tar. Eine Textdatei namens `notes.7z`, `image.iso`,
  `blob.zst` oder `notiz.gz` fiel mit Warnung aus der Suche, während
  dieselbe Datei ohne installiertes bsdtar/zstd ganz normal gefunden
  wurde. Eine reine Namenssuche zeigte für `notiz.gz` obendrein den
  Phantom-Eintrag `notiz.gz!/notiz`, den `--extract` nie auflösen kann.
  Echte, aber beschädigte Archive werden weiterhin gemeldet und
  übersprungen; das entscheidet die Signatur des jeweiligen Formats.


## 0.34.10 — 2026-09-10

- Die Vorschau der Schnellsuche zu schließen beendet nicht mehr die ganze
  App. Der Controller ist auch Delegat des Quick-Look-Panels, und dessen
  `orderOut` kommt als `windowWillClose` an; die Fensterprüfung fehlte.
  Betroffen waren die Leertaste ein zweites Mal, ⎋, das Vorschaufenster
  selbst — und der nächste Tastendruck im Suchfeld, weil eine neue Suche
  die Vorschau schließt. Selbsttest und Quelltextwache halten es fest.

## 0.34.9 — 2026-09-09

- Ein Vorlagenfehler steht jetzt neben dem Zustand der Suche statt in ihm.
  Ein abgelehnter Vorlagenname überschreibt den Fehler der letzten Suche
  nicht mehr, und das anschließend erfolgreiche Sichern löscht nur die
  eigene Meldung. Eine laufende Suche bleibt in der Fußzeile sichtbar.
  Der Headless-Selbsttest prüft beide Abläufe.

## 0.34.8 — 2026-09-08

- Die Testwache für begrenztes Lesen von Ergebnisübergaben prüft den
  Haupt-Controller und erlaubt das Lesen kleiner Fixtures im Selbsttest.
  Das Such- und Vorlagenverhalten bleibt gegenüber 0.34.7 unverändert.

## 0.34.7 — 2026-09-08

- Nach einem leeren Vorlagennamen entfernt erfolgreiches Speichern die
  vorherige Fehlermeldung. Echte Suchfehler bleiben erhalten. Der
  Headless-Selbsttest prüft beide Fälle und unveränderte Vorlagendaten
  nach einem abgelehnten Namen.

## 0.34.6 — 2026-09-08

- Abbruchmeldungen alter Dateiaktionen überschreiben nach einem Listen-
  oder Vorlagenwechsel nicht mehr den Status der neuen Suche. Ein
  ausdrücklicher Abbruch per Escape wird weiterhin gemeldet.

- Suchstart und beide Ergebnisübergaben setzen Treffer, Auswahl,
  Deduplikation und Statistiken über denselben Pfad zurück. Das Laden
  einer Suchvorlage behält die bisherige Trefferliste.

- CSV-Exporte verwenden einen Datumsformatter je Export statt je Zeitfeld.
  JSONL gibt temporäre Foundation-Objekte nach jeder Zeile frei; dadurch
  sinkt der Spitzenspeicher großer Exporte erheblich.

- Die Schnellsuche verwirft beim Doppelklick außerhalb der Zeilen eine alte
  Kontextmenüzeile und verwendet die aktuelle Auswahl wie die Haupt-App.
- Die Trefferlisten unterscheiden Objekte anhand von Dateisystempfad und
  Archivstufen. Ein Name mit `!/` kollidiert nicht mehr mit einem
  verschachtelten Archivtreffer: Beide bleiben sichtbar, einzeln ausgewählt
  und einzeln aus der Liste entfernbar.
- Cacheprüfung und Auftragswahl beim Auspacken laufen unter einem gemeinsamen
  Lock. Ein gerade fertig werdender Auftrag kann keine zweite Extraktion
  desselben Archivtreffers mehr auslösen. Bereits verfügbare Dateien werden
  weiterhin sofort zurückgegeben; deren Callback darf den Manager erneut
  abfragen.

## 0.34.5 — 2026-09-08

- Ein Abbruch des Auspackens gilt bis zur Zustellung des Ergebnisses an die
  Oberfläche. Bereits fertige, aber noch nicht zugestellte Anforderungen
  öffnen nach Abbruch keine Datei mehr. Auch nach dem Aufräumen werden
  gelöschte Dateien nicht mehr als bereit gemeldet.
- Die Schnellsuche bricht beim Wechsel der Trefferliste auch ausstehende
  Dateiaktionen ab. Gemeinsame Anforderungen behalten ihre eigene
  Abbruchentscheidung; ein anderer Anforderer kann dieselbe Datei nutzen.
- Beim Wechsel von einer noch ladenden Archivvorschau zu einer sofort
  verfügbaren Datei verschwindet der bisherige Ladehinweis.
- Die Tests übersetzen die Swift-Proben einmal je Testprozess und prüfen
  ihre Callback-Threads sowie die Aufräumung ihrer Unterprozesse ausdrücklich.

## 0.34.4 — 2026-09-08

- `--exact` mit weiteren Namensbegriffen erlaubt sich überschneidende
  Glob-/Regex-Muster und gleichwertige Schreibweisen. Nur widersprüchliche
  wörtliche Namen werden vor der Suche abgelehnt.
- Eine benannte Pipe als direkter Startpfad erscheint wie beim Durchsuchen
  ihres Elternordners als Namenstreffer. Inhalt und Maße werden weiterhin
  ohne blockierendes Öffnen übersprungen.
- `--max-archive-ratio` verlangt einen endlichen positiven Wert; NaN und
  Infinity können den Vergleich nicht mehr unwirksam machen.
- Die Ordnerheuristik für bsdtar-Kataloge wird nur noch aufgebaut, wenn
  Eintragstypen fehlen. Reine Katalogtests laufen auch ohne installiertes
  bsdtar; sechs Zeilenlesertests brauchen keine temporären Ordner mehr.

## 0.34.3 — 2026-09-08

- Zeitfilter lesen eine bis sechs Nachkommastellen auch mit dem
  macOS-System-Python. Inklusive Sekunden- und Minutengrenzen erhalten
  außerdem die letzten Zeitwerte vor der nächsten Grenze, auch bei
  Dateisystemen mit feinerer Auflösung als Mikrosekunden.
- Ungültige Archivzeiten bleiben unbekannt: ZIP-Kalenderdaten werden nicht
  mehr still normalisiert, und nicht endliche PAX-Zeiten gelangen nicht
  mehr als ungültige Zahlen in die JSONL-Ausgabe. Filter und Ausgabe
  verwenden dieselben bereinigten Dateifakten.
- Installationstests teilen ihre Vorbereitung ohne elf Fälle doppelt
  auszuführen. Eine identische Feed-Wache entfällt; Testvariablen werden
  unabhängig von der aufrufenden Shell gesetzt.

## 0.34.2 — 2026-09-07

- Beide Apps erhalten Leerzeichen, Tabulatoren und Zeilenumbrüche am Ende
  ausgepackter Dateinamen. Öffnen, Vorschau und der Materialisierungs-Cache
  verwenden damit den tatsächlichen Pfad; fehlende Dateien werden als Fehler
  statt als bereit gemeldet.

## 0.34.1 — 2026-09-06

Nacht-Code-Review vom 2026-09-06 abgearbeitet (29 Funde; siehe Commit).

- Haupt-App: Das Fenster „Vorlagen verwalten" zeigte keine Vorlagen, und
  Laden/Umbenennen/Löschen blieben grau — die Tabelle hing an falsch
  benannten Delegate-Methoden, die AppKit nie rief. Der Selbsttest füllt
  das Fenster jetzt und prüft Zeilen und Knöpfe.
- Haupt-App: Eine von Hand bearbeitete Vorlagendatei mit Leerzeichen,
  Umlaut oder `%` in den Optionen beendete die App beim Start
  (`percentEncodedQuery`). Solche Optionen werden jetzt gelesen; nur ein
  `#` ist ein genannter Fehler, und ein JSON-Syntaxfehler nennt seinen
  Grund. Ist die Datei nicht lesbar (etwa eine neuere Formatversion),
  wird nicht gesichert — vorher ersetzte die eine neue Vorlage alle
  Vorlagen der neueren Fassung.
- Beide Apps: Ein gelöschter oder umbenannter Suchordner ist ein
  genannter Fehler. Ohne Muster (reine Maß-/Faktensuche, seit 0.34.0
  auch jede Begriffssuche) las der Kern den Ordnerpfad sonst als
  Namensmuster und suchte still im Arbeitsverzeichnis der App.
- Kern: `--exclude build/` (Schrägstrich aus der Tab-Vervollständigung)
  und `--exclude ./cache` schlossen still nichts aus; beide gelten jetzt.
  Ein absolutes Muster ist ein Fehler (Exit 2), weil immer relativ zur
  Wurzel verglichen wird. `--exact` mit mehreren Begriffen im Namensmodus
  ist ebenfalls Exit 2 statt still „keine Treffer".
- Kern: `--modified-to`/`--created-to` schließen die ganze genannte
  Sekunde (ohne Sekunden: Minute) ein; eine Datei mit Änderungszeit
  23:59:59,7 fiel aus `…T23:59:59Z` heraus, obwohl die Grenze inklusive ist.
- Haupt-App: Der Exporttext in der Fußzeile verschwindet mit dem nächsten
  Suchstart statt die ganze Sitzung zu bleiben; Vorlage sichern nimmt nur
  den eigenen Fehler zurück, nicht den der letzten Suche; ⎋ bricht das
  Auspacken auch aus dem Suchfeld ab; eine neue Suche, Übergabe oder
  Vorlage bricht Vorschau/Öffnen der alten Liste ab; eine Filteränderung
  zeigt die schon empfangenen Treffer noch; eine Vorlage mit unbekanntem
  Metadatenfeld sagt, dass „Alle Textfelder" gilt; der Selbsttest löscht
  den gespeicherten Aufklappzustand der Filter nicht mehr.
- Schnellsuche: Endmeldung und Vorlagen-Tooltip nennen die weiteren
  Begriffe; der Hinweis „Packe Archivtreffer aus…" fehlte nach einer
  abgebrochenen Vorschau einmal.
- Aufgeräumt: `searchArguments`-Adapter, `pixelLimits`-Getter,
  `FileProbe.content_line()` und `ContentProbe.needle` ohne Aufrufer
  entfernt; `Search` lehnt weitere Begriffe ohne erstes Muster ab.

## 0.34.0 — 2026-09-06

- Mehrwortsuche: `--term TEXT` (wiederholbar) nennt weitere Begriffe, die
  ZUSÄTZLICH zum Muster zutreffen müssen — gleiche Regeln (Glob, Regex,
  Groß/klein, Genau) und gleiches Ziel (Name, `--content`, `--metadata`).
  Verknüpft wird mit UND über die ganze Datei: Im Inhalt dürfen die
  Begriffe auf verschiedenen Zeilen stehen, in den Metadaten in
  verschiedenen Feldern. `--json` trägt je Begriff einen Beleg (`terms`:
  Zeile bzw. Feld und Wert); `line`/`field`/`value` nennen weiter den
  ersten Begriff. Die Textausgabe zeigt alle Zeilen (`pfad:1,3`) bzw.
  Felder. Feste Begriffe werden in einem Durchlauf vorgeprüft, der genaue
  Lauf endet beim letzten gefundenen Begriff; der Inhalt wird nicht je
  Begriff neu gelesen. Das Muster selbst bleibt unverändert eine Phrase.
- Beide Apps: Unter „Weitere Filter" nimmt das Feld „Weitere Begriffe" je
  Zeile einen Begriff; er erreicht Argumente, Übergabe-URL (`term`) und
  Suchvorlagen. Die Spalte „Fundstelle" nennt je Begriff die Zeile oder das
  Feld. Ohne Muster im Suchfeld tragen die Begriffe die Suche allein.

## 0.33.0 — 2026-09-06

- Haupt-App: Menü **Vorlagen** mit benannten Suchvorlagen. „Suche als
  Vorlage sichern…" (⌘S) speichert Muster, den gewählten Suchordner und
  alle Optionen — Modus, Metadatenfeld, Bildmaße, Größen-/Datumsgrenzen,
  Ausschlüsse, Regex/Groß-klein/Genau/Archive/Unsichtbare/Typ — unter
  `~/Library/Application Support/Favenio/search-templates.json`
  (versioniertes JSON, Optionen in der Form der Quick-URL). Ein Klick auf
  eine Vorlage befüllt die Oberfläche, ohne die Suche zu starten; fehlt
  ihr Ordner, steht das mit Pfad in der Fußzeile, der aktuelle Ordner
  bleibt. „Vorlagen verwalten…" öffnet die Liste zum Laden, Umbenennen und
  Löschen. Rohtexte bleiben erhalten: Ein ungültiger Wert ist nach dem
  Laden sichtbar und wird wie bei Handeingabe beim Start bemängelt.
  Die Regex-Vorlagen bleiben als getrennte Einfügehilfe fürs Suchfeld.

## 0.32.1 — 2026-09-05

- Kern: Das Lesen der Inhaltssuche — UTF-8-Dekodierung, Zeilentrennung,
  Überlappung, Längengrenze — steht jetzt im eigenen Generator
  `iter_line_pieces()`; `match_content()` entscheidet nur noch je Stück.
  Verhaltensneutral: `tests/test_line_reader.py` lässt eine Kopie der alten
  Fassung gegen die neue laufen. Kurze Zeilen kosten rund 10 % mehr Zeit
  (0,19 s statt 0,17 s auf 64 MiB), Speicher und lange Zeilen unverändert —
  `tests/LINE_READER_MEASUREMENTS.md`.

## 0.32.0 — 2026-09-05

- Beide Apps packen Archivtreffer für Öffnen, „Öffnen mit", „Im Finder
  zeigen" und Quick Look im Hintergrund aus. Bis 0.31.4 lief der Python-Kern
  dabei synchron auf dem Main-Thread; das Fenster fror so lange ein, wie das
  Auspacken dauerte (gemessen am 2026-09-05: 0,16 s bei 128 MiB aus einem
  gespeicherten Zip, 0,15 s bei einem Zip im Zip, 4,6 s bei 128 MiB aus einem
  7z — `tests/MATERIALIZATION_MEASUREMENTS.md`). Jetzt bleibt die größte
  Main-Verzögerung bei rund 2,5 ms. Solange zeigt die Fußzeile bzw.
  Infozeile „Packe Archivtreffer aus… (⎋ bricht ab)"; ⎋ bricht ab und
  beendet den Kern.
- Öffnen arbeitet mit der Auswahl vom Klick, Quick Look zeigt nur die zuletzt
  angeforderte Auswahl; gleichzeitige Anforderungen desselben Treffers teilen
  eine Extraktion und dieselbe Datei. Scheitert das Auspacken, nennt die
  Meldung den Grund des Kerns (beschädigtes Archiv, überschrittenes Budget,
  nicht startbarer Kern) statt nur „Konnte nicht auspacken".
- Drag-and-drop aus der Haupt-App: Ein noch nicht ausgepackter Archiv-Eintrag
  wird als Dateiversprechen gezogen und erst beim Ablegen im Finder
  ausgepackt. Normale Dateien und schon ausgepackte Einträge gehen wie
  bisher als Datei-URL.

## 0.31.4 — 2026-09-05

- Ein leerer Ordner in einem ISO ist wieder ein Ordner: Der Eintragstyp der
  bsdtar-Formate (7z, ISO, tar.zst) kommt aus einer zweiten, ausführlichen
  Auflistung (`bsdtar -tvf`) statt aus der Heuristik „Schrägstrich am Ende
  oder Einträge darunter". `--only dirs` findet ihn, `--only files` nicht
  mehr; JSONL-`isDirectory` und `--extract` sehen denselben Typ.

## 0.31.3 — 2026-09-05

- Haupt-App: Auch die Zeile **Bildmaße** liegt hinter dem Aufklapp-Schalter
  „Weitere Filter"; gesetzte Maßfelder zählen im zugeklappten Titel mit.

## 0.31.2 — 2026-09-05

- Haupt-App: Die Felder für Größe, Änderungs- und Erstellungsdatum sowie die
  Ausschlussmuster sind hinter dem Aufklapp-Schalter „Weitere Filter"
  verborgen. Der Zustand bleibt über Neustarts erhalten; zugeklappt nennt
  der Schalter die Zahl der gesetzten Filter, und eine Übergabe aus der
  Schnellsuche mit solchen Filtern klappt ihn von selbst auf.
- Beide Apps: Größe/Geändert/Erstellt stehen in einer linken Spalte mit
  fester Feldbreite, das Ausschlussfeld daneben in einer rechten Spalte mit
  vier Zeilen. Das Ausschlussfeld zeigt leer ein Beispiel als Platzhalter;
  ein ?-Knopf öffnet die Erklärung der Musterregeln.

## 0.31.1 — 2026-09-05

- Trefferexporte serialisieren und schreiben im Hintergrund. Ein einzelner
  Exportjob hält die gewählte Trefferliste als unveränderlichen Stand; weitere
  Exporte bleiben bis zum Abschluss gesperrt. Export- und Suchstatus werden
  gemeinsam angezeigt, ohne dass ein später Exportabschluss eine neue Suche
  überschreibt. Formate und atomarer Dateiaustausch bleiben unverändert.
- Bei 100.000 Treffern sank die Main-Thread-Verzögerung des CSV-Exports im
  Median von 16,57 s auf 2,88 ms, bei JSONL von 271 auf 0,98 ms. Die gesamte
  Exportdauer wird dadurch nicht kürzer; JSONL benötigt weiterhin rund
  514 MiB Spitzenspeicher. Messaufbau und Ergebnisse: `tests/EXPORT_MEASUREMENTS.md`.

## Prüfungen vom 2026-09-05 nach 0.31.0

- Der Signaltest beendet und sammelt seinen Shell-Prozess auch nach einem
  Timeout ein. Ein erzwungener Timeout mit echtem Prozess prüft die Bereinigung.
  Der Runner-Abbruchtest wartet auf zwei belegte Transportplätze und beweist
  damit die volle Warteschlange vor dem Abbruch.
- Eine erzeugbare ISO-Fixture bestätigt den noch offenen Typfehler leerer
  Ordner. Folgeaufträge für Materialisierung, Zeilenleser, Suchvorlagen und
  Mehrwortsuche sind mit getrennten Abnahmen in `FOLLOWUPS.md` beschrieben.

## 0.31.0 — 2026-09-05

- Beide Apps bieten Von/Bis-Felder für Dateigröße, Änderung und Erstellung.
  Ein gemeinsamer Feldkatalog steuert UI, CLI, URL-Übergabe und Status; nur
  der Python-Kern validiert Einheiten und Zeitpunkte. Auch reine Faktenfilter
  starten die Suche und lassen sich von Quick an die Haupt-App übergeben.

- Dateigrößen- und Datumsfilter ergänzen die Kriterienliste vor Bildkopf-,
  Metadaten- und Inhaltslesen. Alle Grenzen sind inklusive; Bytes unterstützen
  B/KiB/MiB/GiB/TiB, ISO-Zeitpunkte verlangen eine ausdrückliche Zone.
  Dateifakten werden für Filter und Trefferausgabe einmal gelesen.
- Datumsfilter berücksichtigen auch Ordner. Unbekannte Archivfakten werden
  nicht als null behandelt und nicht durch vollständiges Entpacken ergänzt.
  Die Fakten des Containers beschneiden den Archivabstieg nicht.
- CLI-Validierungsfehler tragen das gemeinsame Fehlerpräfix, damit beide Apps
  den konkreten Grund statt nur Status 2 anzeigen können.

## 0.30.0 — 2026-09-05

- Beide Apps bieten ein mehrzeiliges Ausschlussfeld. CLI-Optionen und Quick-
  Übergabe werden aus derselben Suchkonfiguration erzeugt; ungültige Pixeltexte
  bleiben bei der Übergabe sichtbar und verhindern weiterhin den Suchstart.

- Wiederholtes `--exclude` lässt passende Dateien und Teilbäume vor Öffnen
  und Abstieg aus. Glob-Muster unterscheiden Groß-/Kleinschreibung: ohne `/`
  gelten sie je ganzem Namen, mit `/` relativ zur jeweiligen Such- oder
  Archivwurzel. Auch implizite Archivordner und verschachtelte Archive
  beachten die Ausschlüsse; es gibt keine voreingestellten Muster.

## 0.29.3 — 2026-09-05

- Beide Apps verwenden denselben abbrechbaren Suchprozess-Runner. JSONL wird
  im Hintergrund geparst; höchstens zwei Pakete mit je 256 Treffern und 1 MiB
  stehen zur Übernahme bereit. Einzelne JSONL-Zeilen über 1 MiB brechen mit
  konkreter Fehlermeldung ab.
- Bei 100.000 künstlichen Treffern sank der Spitzenspeicher des GUI-Transports
  im Median von 339 auf 69 MiB und die maximale Main-Thread-Verzögerung von
  78 auf 2 ms. Die Gesamtdauer stieg von 0,399 auf 0,438 s; gegenüber dem
  alten Quick-Transport sank sie von 0,540 auf 0,438 s. Messaufbau und Grenzen:
  `tests/RUNNER_MEASUREMENTS.md`.

## 0.29.2 — 2026-09-05

- Beide Apps markieren ungültige Pixelmaße und widersprüchliche Von/Bis-Grenzen
  rot mit konkreter Fehlermeldung. Suche und Übergabe starten erst nach der
  Korrektur; eine leere Grenze bleibt erlaubt.
- Beide Bundle-Selbsttests prüfen die Maßfelder und blockierte Suchstarts.

## 0.29.1 — 2026-09-05

Drei Funde des Nacht-Reviews vom 2026-09-05.

- **Die Haupt-App nimmt keine Startargumente `--query`/`--results-file`
  mehr an.** Diese Übergabe aus Quick-Versionen vor 2026-08-15 kannte keine
  Suchwurzel; die neue Pfadspalte zeigte solche Treffer relativ zum
  Benutzerordner statt zum durchsuchten Ordner, und Return suchte ab dem
  Benutzerordner weiter. Nötig war der Weg nie: `install.sh` und das DMG
  liefern beide Bundles nur mit derselben Version aus. Die Schnellsuche
  übergibt weiter über das URL-Schema und `--handoff-url`.
- **Der Test der Release-Wache lief in einer fremden Shell falsch.** Er
  übernahm die ganze Umgebung; ein dort gesetztes `SPARKLE_FEED_URL` löste
  den Abbruch aus, den der Test der Build-Nummer zuschrieb. Beide
  Sparkle-Variablen werden jetzt vorher entfernt.
- **Derselbe Test konnte einen echten Release-Lauf starten.** Sein leeres
  `NOTARY_PROFILE` war keine Bremse: `notarize_require_credentials` liest
  dann das clone-lokale Git-Profil, und zsh liest `~/.zshenv` auch für
  Skripte — exportiert die Datei die Variable, war der leere Wert vor der
  ersten Zeile von `release.sh` überschrieben. Der Test stellt jetzt
  Attrappen für `git`, `security` und `xcrun` vor den PATH; eine
  Gegenprobe belegt, dass der Lauf ohne Wache an den Zugangsdaten endet.

## 0.29.0 — 2026-09-04

Trefferliste der Haupt-App nach Daniels Rückmeldung vom 2026-09-04.

- **Spalten „Änderungsdatum" und „Erstellungsdatum".** Der Kern gibt beide
  Zeiten als `modified`/`created` (Unix-Zeit) im JSONL mit: Dateien und
  Ordner aus derselben `stat`-Abfrage wie die Größe, Zip- und Tar-Einträge
  ihre Änderungszeit aus dem Archivkatalog. Wie in Doppeldecker wählt jede
  Datumsspalte ihre Schreibweise nach der eigenen Breite — von `04.09.26`
  über `04.09.26, 14:03` und `04.09.2026, 14:03` bis
  `4. September 2026 um 14:03`; beim Ziehen der Spalte wechselt sie.
  JSONL- und CSV-Export führen die Zeiten mit (CSV als ISO 8601).
- **Die Pfadspalte zeigt nur noch den Ordner, relativ zum Suchordner.**
  Vorher stand dort der absolute Pfad samt Dateinamen, der links schon
  steht — bei einem tiefen Suchordner passte davon nichts Unterscheidendes
  ins Fenster. Gekürzt wird jetzt am Anfang, nicht in der Mitte; das Ende
  ist der Teil, der die Treffer unterscheidet. Auch in der Schnellsuche.
- **Spalten ohne Gesamtlimit.** Die Summe der Spalten darf breiter sein
  als das Fenster; der Rest läuft über den waagerechten Balken. Bis 0.28.3
  ließ sich der Pfad nur breiter ziehen, wenn man vorher andere Spalten
  zusammenquetschte. Reihenfolge jetzt Name, Größe, Pfad, Typ,
  Änderungsdatum, Erstellungsdatum, Fundstelle, Maße; Breiten und
  Reihenfolge überleben den Neustart.
- **Schnellsuche: die Trefferzeile steht neben den Maßfeldern** statt in
  einer eigenen Zeile — eine Zeile mehr für Treffer.

## 0.28.3 — 2026-09-04

Aus dem nächtlichen Code-Review vom 2026-09-04.

- **Beschädigte Archive werden gemeldet statt als Rohbytes durchsucht.**
  Ein abgebrochener Download `sicherung.zip` ließ sich nicht öffnen, und
  Favenio behandelte ihn daraufhin wie jede andere Datei: Ein unkomprimiert
  darin abgelegter Eintrag ergab einen ganz gewöhnlichen Dateitreffer, und
  dass das Archiv kaputt ist, stand nirgends. Jetzt entscheiden die ersten
  Bytes: Trägt die Datei die Signatur ihres Formats, ist sie ein
  beschädigtes Archiv und wird mit einer Warnung übersprungen. Ohne
  Signatur war die Endung nur mehrdeutig — ein `server.key` bleibt wie
  bisher eine ganz normale, durchsuchbare Datei, ohne Meldung.
- **Ein Archiv-Eintrag kostet das Entpackbudget nur noch einmal.** Wer
  `--max-archive-total-bytes` eng setzte, verlor Treffer, sobald
  `--archive-depth 2` erlaubt war: Ein Eintrag, der wie ein Archiv heißt,
  wurde zweimal gelesen — einmal für den Blick hinein, einmal als normaler
  Eintrag — und zählte deshalb doppelt. Dieselbe Datei war bei Tiefe 1
  findbar und ab Tiefe 2 nicht mehr. Bei einer Suche nach Bildmaßen fraß
  der doppelt gezählte Bildkopf still Budget, das den folgenden Einträgen
  fehlte.
- **`release.sh` lehnt einen geerbten Update-Feed sofort ab.** Bisher fiel
  ein gesetztes `SPARKLE_FEED_URL` erst der Prüfung im fertigen DMG auf —
  also nach Bauen, Signieren und Notarisieren bei Apple. Jetzt bricht der
  Lauf vor dem ersten Schritt ab, so wie `install.sh` es schon tat.

## 0.28.2 — 2026-09-03

Aus der CodeQA-Kampagne, Schnellsuche.

- **⎋ im Freigabedialog beendete die ganze Schnellsuche.** Der
  Tastaturmonitor prüfte nur, ob das Suchfeld leer ist, nicht, aus welchem
  Fenster die Taste kommt — und ein lokaler Monitor feuert auch, während ein
  Hinweisdialog läuft. Beim allerersten Start schloss ⎋ den Hinweis zur
  Finder-Freigabe also nicht, sondern die App. Jetzt gilt dieselbe Wache wie
  in der Haupt-App: Die Taste muss aus dem Suchfenster kommen, und das muss
  das Tastaturfenster sein.
- **Pfeiltasten blättern die Vorschau durch die Trefferliste.** Die
  Leertaste machte das Quick-Look-Panel zum Tastaturfenster, die Pfeiltasten
  gingen dorthin. Der Fix der Haupt-App vom 2026-09-02 gilt jetzt auch hier:
  Das Panel wird nur nach vorn geholt, ↑/↓ und ⎋ leitet es weiter. ⎋
  schließt zuerst die Vorschau; erst ein leeres Suchfeld beendet die App.
- **Übergabe nennt Regex und Groß/klein ausdrücklich.** Die Schnellsuche
  hat beide Schalter nicht und sucht immer ohne sie; die Haupt-App schaltet
  sie beim Fortsetzen aus, damit die übergebenen Treffer zur weiteren Suche
  passen. Das stand bisher nur als fehlender Wert in der URL.
- **Intern: ein Unterbau für beide Trefferlisten.** Vorschau, „Öffnen mit",
  „Im Finder zeigen", „Pfad kopieren" und die Auswahl-Helfer standen mit
  123 Zeilen wörtlich gleich in beiden Apps und liefen bereits auseinander
  (siehe die beiden Punkte oben). Sie stehen jetzt einmal in
  `HitListController` (`common/FavenioCore.swift`), von dem beide
  Controller erben. Verhalten unverändert.
- **Intern: jede Trefferzeile wird nur noch einmal geparst.** Vorher liefen
  zwei Parser hintereinander über dieselben Bytes, in der Haupt-App auf dem
  Main-Thread. Gemessen mit `swiftc -O` über 100 000 Zeilen: 0,493 s
  vorher, 0,289 s jetzt.

## 0.28.1 — 2026-09-03

Aus der CodeQA-Kampagne, Haupt-App.

- **Absturz beim Entfernen vieler Treffer.** `applyHitsToTable` verkleinert
  die Trefferliste, BEVOR `reloadData()` läuft — dazwischen sortiert und
  deselektiert es noch, und NSTableView hält solange die alte Zeilenzahl.
  Fragte AppKit in diesem Moment eine Zelle jenseits des Endes an, endete die
  App mit „Index out of range". Die Schnellsuche hatte diese Prüfung an
  derselben Stelle immer.
- **Absturz der offenen Vorschau nach ⌫ oder ⌘⌫.** Das Quick-Look-Panel fragt
  seinen alten Index auch dann noch ab, wenn die Liste inzwischen kürzer ist.
- **Kein Neusortieren bei jedem Nachschub.** Der Flush läuft alle 0,15 s und
  sortierte jedes Mal die ganze Liste neu; der Aufwand wuchs über den Lauf
  hinweg quadratisch. Frischer Nachschub wird jetzt eingemischt. Gemessen über
  einen ganzen Lauf mit 50 000 Treffern in Blöcken von 500 und dem echten
  Namensvergleicher: 1,02 s vorher, 0,62 s jetzt, Ergebnis identisch.
- **Doppelklick in den leeren Bereich öffnet die markierte Datei.** Vorher
  blieb der gemerkte Rechtsklick stehen: Zeile 2 markiert, auf Zeile 7
  rechtsgeklickt, das Menü mit ⎋ geschlossen, dann unter die letzte Zeile
  doppelgeklickt — geöffnet wurde Datei 7. Das Rechtsklick-Menü behält seinen
  Klickort und geht dafür jetzt einen eigenen Weg.

## 0.28.0 — 2026-09-03

Aus der CodeQA-Kampagne, gemeinsame Swift-Schicht.

- **Sortieren nach der Spalte „Typ" ließ die App einfrieren.**
  `UTType(filenameExtension:)` samt `localizedDescription` ist eine
  Datenbankabfrage (gemessen 11,65 µs), und der Vergleicher ruft sie zweimal
  je Vergleich. Ein Sortierlauf über 100 000 Treffer kostete damit 46,6 s auf
  dem Main-Thread — und sortiert wird während des Streamens mehrmals pro
  Sekunde. Ein Zwischenspeicher mit einem Eintrag je Endung bringt das auf
  1,2 s bei identischen Ergebnissen (gemessen mit `swiftc -O`).
- **Der CSV-Export entschärft Formel-Präfixe.** Beginnt ein Zellwert mit `=`,
  `+`, `-`, `@` oder einem Tabulator, wertet Excel ihn als Formel — auch in
  Anführungszeichen. Unter macOS darf ein Dateiname jedes Zeichen außer `/`
  und NUL enthalten: Eine Datei `=cmd|'/c calc'!A1.txt` in einem Downloads-
  oder Freigabeordner landete beim Export in der ersten Spalte und bot Excel
  eine DDE-Ausführung an. Dass Excel das Ziel ist, stand im Export schon
  vorher — er schreibt eine BOM genau dafür.
- **Der Typ eines Treffers wird nicht mehr geraten.** Fehlte `isDirectory` in
  einer JSONL-Zeile, schloss der Parser aus `type` — und ein ORDNER im Archiv
  kommt als `member` an, sah damit aus wie eine Datei und erzeugte beim
  Doppelklick wieder eine leere Datei. Der Vertrag verbietet dieses Raten
  ausdrücklich; solche Zeilen werden jetzt verworfen. Beide Erzeuger
  schreiben das Feld immer.
- **Kein Kern aus dem Arbeitsverzeichnis in einem App-Bundle.** Fehlte das
  gebündelte `favenio.py`, fiel die Suche auf `./favenio.py` zurück: Eine
  notarisierte App mit Automations- und Festplatten-Freigaben hätte damit
  fremdes Python mit ihren Rechten ausgeführt. Der Rückfall gilt jetzt nur
  noch für einen nackten Testbinär.
- **Der Testhelfer maskiert Steuerzeichen.** Ein Dateiname mit Tabulator ließ
  die erzeugte Swift-Datei nicht mehr übersetzen („unprintable ASCII
  character") — genau solche Namen gehören aber in die Testfälle.

## 0.27.4 — 2026-09-03

Aus der CodeQA-Kampagne, Bereich Release und Appcast.

- **`release.sh` räumt bei SIGTERM auf.** Gemessen mit zsh 5.9: Ein
  `trap … EXIT` läuft bei Ctrl-C und bei geschlossenem Terminal mit, bei
  SIGTERM nicht. Hier wiegt das schwerer als bei der Installation, weil der
  Mountpoint ein FESTER Pfad ist: Ein liegengebliebenes `/Volumes/Favenio`
  lässt jeden weiteren Release-Lauf absichtlich abbrechen, bis jemand von
  Hand auswirft.
- **Ein Release prüft die Bundles jetzt so streng wie eine Installation.** Die
  Prüfung im fertigen DMG kannte nur Signatur und angeheftetes Ticket und ließ
  `spctl` weg. Beide Wege rufen jetzt dieselbe Funktion aus `notarize-lib.sh`.
- **Das Appcast-Tor lässt kein Temp-Verzeichnis liegen.** Die Feed-Prüfung
  kehrt an mehreren Stellen mit einem Fehler zurück und legte je Aufruf ein
  `mktemp`-Verzeichnis an. Im CI-Läufer harmlos, in den lokalen Tests dieses
  Blocks nicht: Dort hatten sich Hunderte angesammelt.
- **Die Testmodule laufen aus jedem Arbeitsverzeichnis.** Siebzehn
  Lesezugriffe gingen gegen das aktuelle Verzeichnis statt gegen das Repo; aus
  einem anderen Ordner gestartet brachen die Tests ab, statt zu prüfen.
- **Eine Wache prüft Verhalten statt einen Namen.** Die Absicherung der
  Flächensortierung bestätigte mit `assertIn("MAX_IMAGE_EDGE", …)` nur sich
  selbst und suchte zusätzlich eine Zeichenkette, die nie im Code stand. Jetzt
  wird der Wert der Konstante geprüft.

## 0.27.3 — 2026-09-03

Aus der CodeQA-Kampagne, Bereich Installation und Notarisierung.

- **`install.sh` lehnt geerbte Sparkle-Testvariablen ab.** `SPARKLE_FEED_URL`
  hätte die installierte App dauerhaft auf einen fremden Update-Feed
  gerichtet, `FAVENIO_SPARKLE_TEST_VERSION` ihr eine gefälschte Build-Nummer
  gegeben, mit der sie sich sofort selbst ein „Update" anbietet — die
  Gleichheitsprüfung vergleicht nur die beiden Bundles gegeneinander und wäre
  durchgegangen. Geprüft wird jetzt VOR dem Bauen; die nachgelagerte
  Feed-Prüfung griff erst nach der Notarisierung und hätte einen
  Notary-Vorgang verbraucht.
- **SIGTERM räumt jetzt auf.** Gemessen mit zsh 5.9: Ein `trap … EXIT` läuft
  bei Ctrl-C und bei geschlossenem Terminal mit, bei SIGTERM aber nicht —
  dann blieben das eingehängte DMG und die Installationssperre liegen. Der
  Austausch selbst war nie betroffen, er hat eigene, feinere Handler.
- **Exit 2 hält seine Zusage.** Exit 2 verspricht „installierter Stand
  unverändert". Nach dem Austausch stimmte das nicht mehr: `install.sh | head`
  beendet die letzten Ausgabezeilen mit SIGPIPE, und der Lauf meldete
  fälschlich, nichts geändert zu haben.
- **`notarize_apps` lässt keine Bundle-Kopien mehr liegen.** Die Funktion legt
  rund 40 MB Kopien plus ein Zip in einem `mktemp`-Verzeichnis an; ein
  scheiterndes `ditto` beendete das Skript unter errexit sofort, und das
  Verzeichnis blieb — bei jedem Versuch aufs Neue.
- **Die drei Bundle-Prüfungen haben nur noch einen Ort.** Signatur,
  Gatekeeper-Urteil und angeheftetes Ticket standen in `install.sh` ein
  zweites Mal ausgeschrieben; jetzt ruft es dieselbe Funktion aus
  `notarize-lib.sh`, die auch nach dem Austausch prüft. Sie nennt beim
  Scheitern, welche der drei Prüfungen es war.
- **Die Testsuite hinterlässt keine Temp-Ordner mehr.** Die `hdiutil`-Attrappe
  leerte den Mountpoint bei `detach` nicht, und das bewusst konservative
  `rmdir` in `cleanup()` scheiterte daran. Auf einem Entwicklungsrechner
  hatten sich so 684 Ordner mit Attrappen-Bundles angesammelt.

## 0.27.2 — 2026-09-03

Aus der CodeQA-Kampagne: ein abgebrochener oder unvollständiger Suchlauf war
für beide Apps von einem leeren Ergebnis nicht zu unterscheiden. Zwei
Ursachen, beide behoben.

- **Ein Absturz sah aus wie „keine Treffer".** Python beendet sich bei jeder
  unbehandelten Ausnahme mit Status 1 — genau dem Status, den der Vertrag für
  „keine Treffer" vergibt, und beide Apps lassen 0 und 1 als normal durch. Ein
  Fehler mitten im Lauf kam dort deshalb als vollständige, nur eben kürzere
  Trefferliste an. `main()` fängt einen unerwarteten Fehler jetzt ab, nennt ihn
  auf stderr und endet mit 2. Erwartete Lesefehler einzelner Objekte bleiben
  eine Warnung, und die Suche läuft weiter.
- **Beide Apps warfen den Grund weg.** stderr des Kerns hing auf `nullDevice`.
  Ein fehlendes exiftool, ein ungültiger regulärer Ausdruck und ein gelöschter
  Startordner kamen alle als „Suche fehlgeschlagen." an; die Schnellsuche riet
  sogar zu einer Neuinstallation, die nichts half. Jetzt steht der Satz des
  Kerns in der Fußzeile („Suche fehlgeschlagen: --metadata braucht exiftool,
  das nicht gefunden wurde …").
- **Übersprungene Objekte sind sichtbar.** Musste ein Lauf ein kaputtes Archiv
  oder einen gesperrten Ordner auslassen, sah er genauso vollständig aus wie
  einer, der alles gelesen hat. Die Fußzeile nennt die Zahl jetzt („· 3
  Objekte übersprungen").
- **Drei Fallen dabei, alle mit einer Wache belegt.** stderr wird nebenläufig
  geleert — mit 900 übersprungenen Objekten läuft der Selbsttest ohne das
  nicht zu Ende, weil eine volle Pipe den Kern anhält. Gezählt wird beim
  Durchlaufen, sonst wäre die Zahl auf ein gedeckeltes Textstück beschränkt.
  Und die Schreibseite wird vor dem Lesen geschlossen, weil `availableData`
  sonst unbegrenzt wartet, wenn der Prozess gar nicht erst startete.
- **Sechs Vertragswachen liefen auf keinem Rechner ohne Xcode-Werkzeuge.** Die
  Absicherung der Metadaten- und Maßsuche aus 0.26.0 stand versehentlich in
  einer Klasse mit `@skipUnless(swiftc)`, obwohl sie nur Quelltext liest; die
  Suite meldete trotzdem `OK`. Ohne `swiftc` werden jetzt 7 statt 13 Tests
  übersprungen. Die Wachen lesen ihre Dateien außerdem gegen das Repo statt
  gegen das Arbeitsverzeichnis — aus einem anderen Ordner gestartet brachen
  sie vorher schon beim Import ab.

## 0.27.1 — 2026-09-03

Aus dem Nachlese-Durchgang des Reviews vom 2026-09-03. Vier der sechs Funde
sind Regressionen aus 0.27.0 vom selben Tag — der Durchgang liest die frisch
geänderten Zeilen noch einmal, gerade weil sie neu sind.

- **`.key`-Dateien fielen aus der Inhaltssuche.** Mit den iWork-Endungen kam
  `.key` in die Zip-Liste — auf einem Server ist das aber fast immer ein
  TLS-Schlüssel. Die Datei wurde als Archiv geöffnet, das Öffnen scheiterte,
  und sie war weg (Exit 1 plus „File is not a zip file"), während
  `--no-archives` sie fand. Die Endung ist jetzt ein Hinweis, keine Zusage:
  Lässt sich die Datei nicht als das versprochene Format öffnen, ist sie eine
  ganz normale Datei — genau wie bei `--no-archives` und `--archive-depth 0`.
  Betrifft ebenso `.pages`, `.numbers` und eine beschädigte `.docx`.
- **Dieselbe Datei war je nach Archivtiefe mal findbar, mal nicht.** Ein
  `server.key` in einem Zip wurde bei `--archive-depth 1` gefunden, ab Tiefe 2
  nicht mehr — dort galt er als Archiv. `visit_member()` kennt den Rückfall
  jetzt genauso wie `visit_file()`.
- **Eine benannte Pipe mit Archiv-Endung ließ den Lauf hängen.** Die
  FIFO-Sperre aus 0.27.0 sitzt in `visit_file()`; `zipfile` und `tarfile`
  öffnen den Pfad aber selbst. Eine Pipe namens `x.zip` blockierte deshalb
  weiterhin — sogar die reine Namenssuche, die vorher nie betroffen war. In
  ein Archiv wird jetzt nur geschaut, wenn der Pfad eine reguläre Datei ist.
- **Verankerte Muster trafen am Abschnitts- statt am Zeilenende.** Die
  Begrenzung langer Zeilen aus 0.27.0 prüft das Muster gegen ein Bruchstück.
  Für den reinen „enthält"-Test ist das exakt, für `--regex`, Glob-Muster und
  `--exact` nicht: `--regex 'A$'` meldete auf einer 9-MiB-Zeile einen
  Treffer, den `grep` nicht sieht. Bruchstücke sieht jetzt nur noch der
  „enthält"-Test; für die anderen bleibt eine zu lange Zeile ungeprüft und
  wird als Warnung genannt.
- **Zeilennummern nach einem einzelnen `\r`.** Ein `\r` wartet im Puffer,
  weil ein folgendes `\n` daraus ein CRLF machen könnte. Der
  Abschnittswechsel warf es samt seiner fertigen Zeile weg, und jede folgende
  Zeilennummer war um eins zu klein. Betraf Dateien, die mit einzelnen `\r`
  trennen (klassisches Mac-Format).
- **Der Wurzeleintrag `./` erschien als Ordnertreffer.** Seit `.` nicht mehr
  als versteckter Name gilt, lieferte ein mit `tar -C ordner .` gebautes
  Archiv einen Treffer namens `.` — das Archiv selbst, kein Eintrag darin.
  `--extract` endete darauf mit einem nackten `KeyError`.
- **`--metadata-field` nimmt nur noch Felder der kuratierten Liste.** Die
  Zeichenregel aus 0.27.0 ließ `execute`, `charset`, `p`, `b`, `w`, `if`,
  `ver` und `TagsFromFile` durch — allesamt echte exiftool-Optionen. Schon
  `--metadata-field execute` zerlegte jede Anfrage in zwei Kommandos und
  lieferte für JEDE Datei „keine Treffer". Statt einer Zeichenregel gilt
  jetzt eine Positivliste: die Felder aus `--list-metadata-fields`, in
  beliebiger Schreibweise. Das ist enger als zuvor; Gruppenschreibweisen wie
  `XMP-dc:Subject` gehen nicht mehr.

## 0.27.0 — 2026-09-03

Aus dem projektweiten Code-Review vom 2026-09-03, Bereich Suchkern. Vier der
Fehler beendeten den Suchlauf oder ließen ihn hängen; weil Python bei einer
unbehandelten Ausnahme mit Status 1 endet — genau dem Status für „keine
Treffer" —, sah das in beiden Apps wie ein vollständiges, leeres Ergebnis aus.
Neu suchbar sind die iWork-Formate; eine CLI-Form kommt dazu.

- **Archive mit `./`-Präfix waren komplett unsichtbar.** `tar -cf x.tar -C
  ordner .` — der übliche Weg, einen Ordnerinhalt zu tarren — legt jeden
  Eintrag als `./name` ab. Die Komponente `.` galt als versteckter Name,
  deshalb fiel das ganze Archiv ohne Meldung aus jeder Suche. `.` und `..`
  benennen ein Verzeichnis und sind kein versteckter Name; echte Punktnamen
  bleiben wie bisher hinter `--hidden`.
- **Abgeschnittene WebP-Datei beendete den ganzen Lauf.** Ein halber Download
  ließ den VP8L-Zweig des Maß-Lesers mit `bits[1]` ins Leere greifen; der
  `IndexError` wurde nicht gefangen. Ein abgeschnittener VP8X-Kopf las aus
  leeren Slices still 1×1 Pixel und erzeugte damit Falschtreffer. Beide Zweige
  prüfen jetzt die Kopflänge.
- **Zip mit falschem UTF-8-Flag beendete den ganzen Lauf.** Windows-Packer
  setzen gelegentlich das Flag, obwohl die Eintragsnamen CP932-/Latin-1-Bytes
  tragen; `zipfile` wirft dann schon beim Öffnen. `UnicodeDecodeError` gehört
  jetzt zu den erwarteten Archivfehlern: Warnung auf stderr, Suche läuft weiter.
- **Eine benannte Pipe ließ die Suche hängen.** `open()` auf eine FIFO ohne
  Schreiber wartet unbegrenzt — `--content` und jeder Maßfilter standen still,
  ohne Fehler und ohne Ergebnis. Gelesen wird jetzt nur, was nachweislich eine
  reguläre Datei ist; alles andere wird gemeldet und übersprungen. Die
  Namenssuche zeigt eine Pipe weiterhin an, sie öffnet die Datei ja nicht.
- **exiftool überlebte jeden Suchabbruch.** Beide Apps brechen mit
  `terminate()` ab, die Schnellsuche bei jedem Tastendruck; bei SIGTERM lief
  das `finally` nicht, und der `-stay_open`-Prozess blieb als Waise stehen (auf
  einem Entwicklungsrechner zwei Stück seit 18 Stunden). SIGTERM und SIGHUP
  enden jetzt geordnet. Zusätzlich schließt `close()` beide Pipes — auch auf
  dem Fehlerpfad.
- **Ein Feldname konnte exiftool-Optionen einschleusen.** Die Argumentdatei von
  `-stay_open` ist zeilenweise; ein Zeilenumbruch in `--metadata-field` schob
  beliebige weitere exiftool-Optionen ein, über `-p` mit einem Perl-Ausdruck
  bis hin zu einem Shell-Aufruf. Erlaubt sind jetzt nur Buchstaben, Ziffern,
  `-`, `_` und `:`; alles andere endet mit Exit 2. Die Haupt-App war nie
  betroffen, sie prüft gegen ihre Feldliste.
- **Wegbrechendes exiftool wird gemeldet.** Starb der Prozess mitten im Lauf,
  lieferte er für jede weitere Datei stillschweigend nichts — der Lauf endete
  mit „keine Treffer" und war von einer wirklich leeren Suche nicht zu
  unterscheiden.
- **Pfade mit `#` oder führendem Leerzeichen fielen aus `--metadata`.**
  exiftool liest eine solche Zeile als Kommentar bzw. schneidet den Leerraum
  ab. Jeder relative Pfad bekommt jetzt `./` davor; Leerraum am Zeilenende
  geht über einen eigenen Prozess.
- **Zeilen ohne Umbruch sprengten den Speicher.** Minifiziertes JSON, ein
  Base64-Block oder eine mysqldump-Zeile haben über hunderte Megabyte keinen
  Umbruch; `match_content()` pufferte die Datei vollständig. Gemessen auf
  144 MB Text: 488 MB Spitzenspeicher gegenüber 18 MB bei derselben Datenmenge
  MIT Umbrüchen. Geprüft wird jetzt abschnittsweise mit 64 Ki Zeichen
  Überlappung, damit ein Treffer an der Schnittstelle erhalten bleibt: 58 MB
  statt 488 MB, Ergebnisse unverändert, Laufzeit leicht besser.
- **Die bsdtar-Namensliste hatte keine Grenze.** `ArchiveBudget` zählt nur
  Eintrags-Inhalte. Bei 7z, ISO und tar.zst liegt der Namenskatalog
  komprimiert im Archiv: 307 KB Archiv mit 200 000 Einträgen ergaben 182 MB
  Spitzenspeicher. Über 32 MiB Auflistung wird das Archiv jetzt mit Meldung
  übersprungen (58 MB). `--extract` wertet dabei denselben Status aus wie die
  Suche, statt bei einem unlesbaren Archiv einen fehlenden Eintrag zu melden.
- **iWork-Dokumente werden durchsucht.** `.pages`, `.numbers` und `.key` sind
  Zip-Container wie `.docx` — auf einem Mac die häufigsten überhaupt. Der Text
  wurde in der `.docx` gefunden, in der `.pages` daneben nicht, und der Lauf
  meldete das als Erfolg.
- **Mehrere Startpfade bei reiner Maßsuche.** `--min-width 100 dirA dirB` las
  `dirA` still als Namensmuster: Beide Ordner einzeln lieferten Treffer,
  zusammen kam Exit 1 und keine Zeile. Befördert wird jetzt, wenn alle
  Positionsargumente als Pfad existieren.
- **Aufräumen in den Tests.** `--extract` legt seinen Ordner bewusst im
  Temp-Verzeichnis an und räumt ihn nicht auf; die Testsuite hinterließ deshalb
  je Lauf über zwanzig `hit-*`-Ordner im Benutzer-Temp-Verzeichnis. Jetzt
  landen sie in einem Ordner, der mit dem Test verschwindet.

## 0.26.1 — 2026-09-02

Korrekturen aus dem Code-Review vom 2026-09-02 (neun Funde) zur Metadaten- und
Bildmaßsuche aus 0.26.0. Der JSON-Vertrag bleibt unverändert; eine
CLI-Kombination verhält sich neu (siehe letzter Punkt).

- **Maß-Leser hält die Entpackgrenzen ein.** Der Bildkopf eines
  Archiv-Eintrags lief am Budget vorbei: Eine Maßsuche fand ihn auch bei
  `--max-archive-total-bytes 1`. Er läuft jetzt über denselben budgetierten
  Chunker wie die Inhaltssuche. Der schon gezählte Anfang belastet einen
  folgenden Inhaltsdurchlauf nicht ein zweites Mal.
- **Suche nur nach Maßen ohne künstliches Muster.** Fehlte das Muster, sprang
  ein `*` ein. Unter `--regex` war das ein ungültiger Ausdruck und beendete
  den Lauf mit Exit 2; unter `--metadata` filterte es still auf Dateien, die
  überhaupt Metadaten tragen, sodass ein ungetaggtes Bild trotz passender
  Maße fehlte. Ohne Muster läuft die Suche jetzt ganz ohne Textkriterium.
- **Übergabe einer reinen Maßsuche an die Haupt-App.** „Alle in Favenio" und
  ⌘↩ in der Schnellsuche brachen bei leerem Suchfeld ab, obwohl die Suche mit
  gesetztem Maßfilter läuft; die Haupt-App beendete die Fortsetzung ebenso.
  Alle drei Wege — Knopf, Tastaturmonitor und `continueSearch` — binden die
  Übergabe jetzt an dieselbe Bedingung wie den Suchstart. Gemessen an 33
  passenden Bildern: vorher blieb es bei den 20 übergebenen Treffern, jetzt
  sucht die Haupt-App bis 33 weiter.
- **Endmeldung einer reinen Maßsuche.** Ohne Suchbegriff schrieb die
  Schnellsuche „20 Treffer für „"." mit leeren Anführungszeichen; jetzt nennt
  der Satz den Maßfilter („1 Treffer (H ≥ 800).").
- **exiftool-Pfade vollständig übergeben.** Ein Dateiname mit Zeilenumbruch
  fiel ohne Meldung aus der Trefferliste (die Argumentdatei ist zeilenweise);
  er geht jetzt über einen eigenen exiftool-Aufruf. Ein relativer Startpfad
  wie `-bilder` galt exiftool als Option und lieferte falsche Ergebnisse.
- **`--extract` liest die bsdtar-Auflistung wie die Suche.** Beide gehen jetzt
  durch dieselbe Funktion. Ein 7z-Eintrag mit maskiertem Steuerzeichen und
  `!/` im Namen wurde gefunden, ließ sich aber nicht mehr materialisieren.
- **Flächensortierung ohne Überlauf.** Ein präparierter Bildkopf mit
  0xffffffff je Kante beendete die Haupt-App beim Sortieren der Maß-Spalte.
  Der Kern lehnt unplausible Kopfmaße jetzt ab, und die Sortierung deckelt die
  Multiplikation zusätzlich.
- **Pixelfelder mit klarer Syntax.** Die Oberflächen strichen aus der Eingabe
  alle Nicht-Ziffern: Aus „-1" wurde 1, aus „10.5" wurde 105. Erlaubt ist
  jetzt eine positive Ganzzahl, wahlweise in Dreierblöcken gruppiert und mit
  „px"; alles andere setzt keine Grenze.
- **`--content` und `--metadata` brauchen ein Muster.** Beide sagen, wogegen
  das Muster läuft. Ohne Muster sind sie eine widersprüchliche Angabe und
  enden mit Exit 2 statt still falsch zu antworten. Die reine Maßsuche
  (`favenio.py --min-width 3000 ~/Pictures`) bleibt unverändert.

## 0.26.0 — 2026-09-02

Metadaten- und Bildmaßsuche — im Kern, in der Haupt-App und in der
Schnellsuche. Der bisherige JSON-Pflichtsatz bleibt unverändert.

- **Suche nach Pixelmaßen.** `--min-width`, `--max-width`, `--min-height`
  und `--max-height` filtern Bilder nach Breite und Höhe. Die Maße kommen aus
  dem Dateikopf (JPEG, PNG, GIF, BMP, WebP, TIFF, auch in Archiven) ohne
  Abhängigkeit — 0,2 ms je Datei, über 30 370 reale Bilder ohne Abweichung
  gegen exiftool geprüft. HEIC, AVIF, RAW und Video fallen auf exiftool
  zurück. Die Filter gelten immer per UND zum Muster, das dann auch fehlen
  darf: `favenio.py --min-width 3000 ~/Pictures`.
- **Suche in Metadaten.** `--metadata` prüft das Muster gegen eine kuratierte
  Liste von Textfeldern (Stichwörter, Titel, Beschreibung, Kommentar, Künstler,
  Album …; `--list-metadata-fields` zeigt sie, `--metadata-field` grenzt auf
  eines ein). Gelesen wird über das optionale exiftool in EINEM Prozess je
  Suchlauf; ohne exiftool sagt der Kern, was fehlt. Treffer nennen Feld und
  Wert, in JSON als `field` und `value`.
- **Kriterien mit Kostenreihenfolge.** Name, dann Maße, dann Metadaten, dann
  Inhalt — exiftool sieht nur Dateien, die den Maßfilter bestanden haben.
  „Winter UND mindestens 1000 px breit" bleibt damit schnell. Der Kern ist so
  geschnitten, dass mehrere UND-verknüpfte Begriffe später dazukommen können.
- **Oberflächen.** Umschalter **Name | Inhalt | Metadaten** statt der
  Checkbox „Inhalt", in der Haupt-App dazu ein Feldmenü; eine Maßzeile mit
  Breite und Höhe je von/bis in beiden Apps. Neue Spalten **Fundstelle**
  (Zeilennummer oder „Keywords: Winter") und **Maße**; JSONL- und CSV-Export
  tragen die neuen Felder mit. Die Schnellsuche übergibt Modus und Maße an die
  Haupt-App.

## 0.25.1 — 2026-09-02

Korrekturen aus dem Code-Review vom 2026-09-02 (neun Funde) und der sichtbaren
Abnahme der Quick-Look-Vorschau. Suchsemantik und JSON-Vertrag sind unverändert.

- **Kürzel gelten nicht mehr in Dialogen.** Solange der Sichern-Dialog des
  Exports oder eine Rückfrage offen war, hielt die App die Trefferliste weiter
  für fokussiert: ⌫ im Dateinamenfeld entfernte Treffer, die Leertaste öffnete
  die Vorschau, ⌘⌫ konnte einen zweiten Papierkorb-Dialog starten. Tastatur-
  monitor und Menüprüfung verlangen jetzt, dass das Hauptfenster das
  Tastaturfenster ist und das Ereignis aus ihm kommt.
- **Papierkorb räumt vollständig auf.** Nach dem Verschieben eines Ordners
  blieben Treffer unter ihm stehen, und ein noch laufender Suchlauf konnte
  Einträge eines verschobenen Archivs erneut einfügen. Der Lauf merkt sich
  jetzt, was im Papierkorb liegt (Datei genau, Ordner mit allem darunter), und
  prüft Liste, vorgemerkte und neu eintreffende Treffer dagegen.
- **Auswahl überlebt Neuladen nur noch pfadbasiert.** Nach dem Entfernen einer
  Zeile oder einer Übergabe aus der Schnellsuche konnte die alte Zeilennummer
  auf einen anderen Treffer wandern und die Vorschau beim alten bleiben.
- **`--extract` versteht Eintragsnamen mit `!/`.** Der Pfad-Export schreibt
  nur die `!/`-Notation; ein Eintrag wie `odd!/name.txt` wurde darin als zwei
  Archivebenen gelesen. Jetzt wird je Ebene gegen die Eintragsliste aufgelöst,
  der längste passende Anfang gewinnt.
- **Kennzahlen stürzen bei absurden Archivgrößen nicht ab.** Mehrere einzeln
  darstellbare, zusammen aber zu große deklarierte Größen beendeten die App;
  die Summe sättigt jetzt und gilt als Untergrenze (`≥`).
- **Quick Look lässt sich blättern, egal wer die Tastatur hat.** Das
  Vorschaufenster wird nur nach vorn geholt; wird es trotzdem Tastaturfenster
  (am Fenster gemessen: nach der Leertaste ist es das), leitet die App wie der
  Finder Pfeil hoch/runter an die Trefferliste weiter, und ⎋ schließt. Der
  frühere Fokus-Rückholer verlor das Rennen (Auswahl grau, Pfeiltasten
  wirkungslos).
- **Installation:** Ein Ctrl-C, das den `mkdir`-Prozess des Sperr- oder
  Ablageordners selbst traf, ließ die eigene Sperre als fremd erscheinen und
  liegen. `mkdir` läuft dort jetzt gegen HUP/INT/TERM abgeschirmt, die Shell
  merkt sich das Signal weiterhin.
- **„Öffnen mit" bei großer Auswahl:** Anwendungen werden je Dateiendung nur
  einmal bei LaunchServices erfragt statt je Treffer.
- README: Das NUL-Export-Beispiel nutzte `xargs -a`, das BSD-`xargs` von macOS
  nicht kennt; jetzt per Umleitung von stdin.

## 0.25.0 — 2026-09-01

Vier neue Werkzeuge in der Haupt-App, alle auf der Trefferliste. Der Python-Kern
ist unverändert; die Suchsemantik und der JSON-Vertrag bleiben, wie sie waren.

- **In den Papierkorb legen (⌘⌫).** Die ausgewählten Dateien landen nach
  Rückfrage im Papierkorb — mit dem Papierkorb-Geräusch des Finders und aus dem
  Papierkorb zurückholbar. Die ganze Auswahl geht in EINEM
  `NSWorkspace.recycle`-Aufruf weg, nicht Datei für Datei; das ist derselbe Weg,
  den auch der Finder nimmt, und deshalb bei tausenden Dateien nicht langsamer.
  Einträge *in* einem Archiv werden ausgelassen und im Dialog genannt: Hinter
  ihnen liegt keine eigene Datei, sondern nur die ausgepackte Temp-Kopie.
  Zeigen mehrere Treffer auf dieselbe Datei, wird sie einmal gelöscht.
- **Aus Trefferliste entfernen (⌫).** Wirft Zeilen nur aus der Anzeige; die
  Dateien bleiben unangetastet. Damit lässt sich eine große Trefferliste
  schrittweise auf das eindampfen, was wirklich gemeint war. Entfernte Pfade
  bleiben in `seenPaths` — ein noch laufender Suchlauf fügt sie nicht wieder
  ein.
- **Treffer exportieren (⌘E für alle, ⇧⌘E für die Auswahl).** Vier Formate:
  Pfade zeilenweise, Pfade NUL-getrennt für `xargs -0` (ein Dateiname darf unter
  macOS jedes Zeichen außer `/` und NUL enthalten, auch einen Zeilenumbruch),
  JSON Lines im Format von `favenio.py --json` und CSV mit UTF-8-BOM für die
  Tabellenkalkulation.
- **Kennzahlen in der Fußzeile.** Neben der Trefferzahl jetzt auch die
  Datenmenge und die Anzahl der Ordner, auf die sich die Treffer verteilen; ab
  zwei markierten Zeilen zusätzlich die Größe der Auswahl. Ein `≥` vor der
  Datenmenge heißt, dass mindestens eine Datei keine vorab bekannte Größe hat.
  Die Zahlen werden beim Streamen fortgeschrieben statt bei jedem Nachschub neu
  aufsummiert.
- **QuickLook lässt sich jetzt durchblättern.** Die Leertaste öffnet die
  Vorschau und gibt den Tastaturfokus sofort ans Hauptfenster zurück. Vorher
  gingen Pfeil hoch/runter an das Vorschaufenster, und man musste erst das
  Favenio-Fenster anklicken, um mit den Pfeiltasten durch die Bilder zu gehen.

Alle drei Listen-Aktionen stehen sichtbar im neuen Menü **Ablage** und im
Rechtsklick-Menü der Trefferliste, jeweils mit ihrem Kürzel daneben. Die Kürzel
gelten nur, solange die Trefferliste den Fokus hat: Im Suchfeld löscht ⌫
weiterhin ein Zeichen und ⌘⌫ bis zum Zeilenanfang. Der Selbsttest der App legt
dafür eine echte Datei in den Papierkorb, prüft sie dort und räumt sie wieder
weg.

## 0.24.3 — 2026-08-21

Aus der Code-Review vom 2026-08-21:

- Ein Abbruchsignal während der Installation wird nicht mehr verworfen. Die
  kurzen kritischen Abschnitte (Sperrerwerb, Anlegen von Ablage- und
  Sicherungsordner) schoben `HUP`, `INT` und `TERM` bisher mit `trap ''`
  beiseite — die Installation lief danach trotz Abbruchwunsch weiter und
  konnte beide Apps ersetzen. Jetzt merkt sich ein Handler das Signal, und
  sobald der Besitz von Sperre und Ordnern feststeht, läuft der passende
  Abbruch mit Exit 2 und unverändertem Altstand. Die drei `trap`-Zeilen stehen
  bewusst ausgeschrieben statt in einer Hilfsfunktion: Unter `localtraps` gilt
  ein in einer Funktion gesetzter Trap nur bis zu deren Rückkehr, das Signal
  ging so komplett verloren (an zsh nachgemessen).
- „Öffnen mit" bietet nur noch Anwendungen an, die JEDEN öffnenbaren Treffer
  der Auswahl öffnen können. Das Untermenü richtete sich nach dem ersten
  Treffer, während der Klick anschließend sämtliche Dateien derselben
  Mehrfachauswahl an diese eine Anwendung übergab. Ist die Schnittmenge leer,
  erklärt der Eintrag das und bleibt grau.
- Die Meldung über ausgelassene Treffer nennt beide Gründe. Stand ein
  Archivordner in der Auswahl, blieb ein echter Auspackfehler eines weiteren
  Treffers unsichtbar; jetzt zählt die Meldung beide Gruppen und nennt den
  ersten betroffenen Pfad.
- Zwei doppelte Schreibpfade entfernt: `populateHitContextMenu` leert das Menü
  nicht mehr selbst (das tun die Controller ohnehin unmittelbar davor), und
  `controlTextDidChange` schreibt die Infozeile im Leerfall nicht ein zweites
  Mal — `clearHits()` hat sie bereits gesetzt.

## 0.24.2 — 2026-08-20

Aus der zweiten Code-Review vom 2026-08-20:

- Dateiaktionen in einer Mehrfachauswahl beziehen sich jetzt alle auf dieselben
  Treffer. Ein Rechtsklick auf einen Ordner im Archiv legt nicht mehr das ganze
  Menü lahm, wenn daneben öffenbare Dateien ausgewählt sind; umgekehrt melden
  „Öffnen mit" und „Im Finder zeigen" ausgelassene Ordner statt sie
  kommentarlos zu überspringen.
- Die Schnellsuche löscht beim ersten neuen Tastendruck auch die alte Infozeile,
  einen alten Suchbereichshinweis und eine offene Quick-Look-Vorschau. ⌘↩
  übergibt die neue Anfrage jetzt auch vor dem ersten Treffer sofort an die
  Haupt-App, die die Suche dort vollständig fortsetzt.
- Kontextmenü und Vorschau benutzen in beiden Apps dieselbe gemeinsame
  Zeilen- und Materialisierungslogik. Die Selbsttests prüfen die grauen
  Menüeinträge an einem echten `NSMenu`, statt sich auf Quelltext-Kommentare
  und Einrückung zu verlassen.
- Abbruchsignale während der Installation können weder eigene versteckte
  Zwischenordner noch eine fremde Installationssperre hinterlassen. Bleibt ein
  Ablageordner wider Erwarten stehen, nennt die Warnung jetzt seinen Pfad.
- Die JSONL-Dokumentation nennt auch normale Dateien, deren Größe sich nicht
  ermitteln lässt: Der Treffer bleibt erhalten, aber das optionale Feld `size`
  fehlt beispielsweise bei einem toten Symlink.

## 0.24.1 — 2026-08-20

Aus der Code-Review vom 2026-08-20:

- Die Schnellsuche wirft die alten Treffer jetzt sofort weg, sobald sich der
  Suchtext ändert. Zwischen Tastendruck und dem Start der neuen Suche liegen
  0,6 Sekunden; in diesem Fenster übergab ⌘↩ oder der Knopf „Alle in Favenio"
  der Haupt-App die Treffer der VORIGEN Anfrage unter dem bereits neuen
  Suchtext — und deren Pfade unterdrückten dort anschließend richtige Treffer.
- Für einen **Ordner innerhalb eines Archivs** ist jetzt auch „Öffnen mit"
  ausgegraut. Trägt der Ordnername eine Endung wie `daten.txt`, bot das
  Untermenü bisher passende Apps an, die auf Klick kommentarlos nichts taten.
  Beim Nachsehen in der laufenden App stand der Eintrag zunächst weiter schwarz
  zwischen drei grauen Dateiaktionen: AppKit hält ein Obermenü mit Untermenü
  aktiv, auch wenn darin nur ein deaktivierter Hinweis steht. Das Untermenü
  wird deshalb nur noch angehängt, wenn es wirklich etwas zu öffnen gibt.
- Die Leertaste öffnet die Vorschau nur noch, wenn es wirklich eine Datei zu
  zeigen gibt. Im Kontextmenü war die Vorschau für einen Ordner im Archiv
  schon ausgegraut, über die Tastatur ging trotzdem ein leeres
  Quick-Look-Fenster auf; stattdessen erscheint jetzt derselbe Hinweis.
- `install.sh` legt Ablage- und Sicherungsordner einzeln an. Trug einer der
  beiden Pfade denselben Namen wie ein liegen gebliebener Ordner eines anderen
  Laufs, entstand der jeweils andere trotzdem — und das Aufräumen löschte
  danach den FREMDEN Ordner samt nicht zurückgeholtem alten Stand, obwohl der
  Lauf mit Exit 2 „nichts geändert" zusagt.
- Ein Abbruch (Ctrl-C, HUP, TERM) unmittelbar nach dem Sperren des Zielordners
  nimmt die Sperre jetzt wieder ab. Vorher blieb sie liegen, und jede weitere
  Installation meldete „es läuft bereits eine Favenio-Installation".
- Dokumentation: `size` im JSONL ist ein optionales Feld. Es steht nur dort,
  wo das Format die entpackte Größe vorab nennt — nicht bei einzeln
  komprimierten Dateien (`.gz`, `.bz2`, `.xz`) und nicht bei Einträgen, die
  über `bsdtar` gelesen werden (7z, ISO, `.tar.zst`). Beide READMEs
  versprachen es bisher für jede Datei.

## 0.24.0 — 2026-08-19

- **Verhaltensänderung:** Die Regel aus 0.23.0 gilt jetzt auch INNERHALB von
  Archiven. Ein Archiv im Archiv, das die verbleibende `--archive-depth` nicht
  mehr öffnet, zählt als ganz normaler Eintrag, und `--content` durchsucht
  seine Rohbytes. Bisher entschied hier weiter der Grund über das Ergebnis:
  Ein `.7z`-Eintrag ohne `bsdtar` wurde durchsucht, ein `.zip`-Eintrag an der
  Tiefengrenze dagegen kommentarlos übersprungen. Gefunden in der
  CodeQA-Kampagne vom 2026-08-19.

## 0.23.0 — 2026-08-19

- **Verhaltensänderung:** `--no-archives` und `--archive-depth 0` heißen jetzt
  „nicht hineinschauen" statt „auslassen". Ein Archiv zählt dann als ganz
  normale Datei, `--content` durchsucht also seine Rohbytes — genau wie bei
  einer `.7z` ohne `bsdtar`. Vorher wurde eine Archivdatei bei `--content`
  kommentarlos übersprungen, wenn das Hineinschauen verboten war, aber
  durchsucht, wenn nur das Werkzeug fehlte. Der Grund darf das Ergebnis nicht
  ändern, sonst hängt es vom Zufall der installierten Werkzeuge ab, ob eine
  Datei überhaupt angefasst wird. Praktisch entsteht ein Treffer auf dem
  Behälter nur, wenn der Text wirklich roh darin steht (unkomprimiert
  abgelegte Einträge; `.xz` legt sehr kurze Eingaben ebenfalls fast
  unverändert ab).

## 0.22.1 — 2026-08-19

Aus der CodeQA-Kampagne vom 2026-08-19:

- `--archive-depth` lehnt negative Werte jetzt mit einer Fehlermeldung ab.
  Bisher lief `--archive-depth -1` stillschweigend wie `0` und unterschlug
  damit alle Archivtreffer — ein Tippfehler blieb unbemerkt. `0` bleibt
  ausdrücklich erlaubt und wirkt wie `--no-archives`.
- `./install.sh --help` zeigt wieder den vollständigen Kopftext. Die Hilfe
  schnitt an einer fest eingetragenen Zeilennummer ab; als der Kopf um die
  Erklärung von Exit 3 wuchs, fiel der Hinweis auf die maschinenlesbare
  Erfolgszeile stillschweigend heraus. Die Hilfe endet jetzt an der ersten
  Nicht-Kommentarzeile.
- `release.sh` hängt das Arbeits-Image wieder unter `/Volumes/Favenio` ein.
  Ein Zwischenstand nutzte einen eigenen Mountpoint im Arbeitsverzeichnis —
  der Finder führt ein Volume aber unter dem Ordnernamen seines Mountpoints
  und nicht unter seinem Volume-Namen, sodass das Layout-Skript die Platte
  `Favenio` nicht mehr fand und der Standardlauf in Schritt 3 abbrach. Die
  Absicherungen des Zwischenstands bleiben: Ein fremdes Volume gleichen
  Namens bricht den Lauf ab, und ausgehängt wird nur ein eigener Attach.
- Die Infozeile der Schnellsuche behält keinen veralteten Tooltip mehr. Farbe
  und Umbruch wurden zurückgesetzt, der Tooltip nicht — die Erklärung einer
  längst erledigten Bereichswarnung hing dadurch weiter an einer harmlosen
  Zeile wie „12 Treffer — Suche läuft…". Alle vier Eigenschaften setzt jetzt
  eine einzige Stelle.
- Für einen **Ordner innerhalb eines Archivs** graut das Kontextmenü beider
  Apps jetzt Vorschau, Öffnen und „Im Finder zeigen" aus und nennt den Grund.
  Hinter einem solchen Treffer steht keine Datei; seit dem Fix vom 2026-08-17
  wird dafür bewusst nichts mehr ausgepackt — die Menüeinträge sahen aber
  weiterhin bedienbar aus und taten auf Klick kommentarlos nichts.
  „Pfad kopieren" bleibt nutzbar.

## 0.22.0 — 2026-08-16

- **Schnellsuche:** Das normale, minimierbare App-Fenster ersetzt das stets
  schwebende Panel. Suchfeld und Ordnerbereich teilen die obere Zeile
  gleichmäßig.
- **Trefferliste:** Die Namensspalte beginnt bei 65 Prozent, beide Spalten sind
  per Kopfzeile sortierbar und der verschiebbare Trenner sowie horizontales
  Scrollen machen lange Quellpfade zugänglich.
- **Treffertyp:** Die Schnellsuche kann Dateien und Ordner, nur Dateien oder nur
  Ordner finden; die Auswahl bleibt bei der Übergabe an Favenio erhalten.
- Die Erklärung der Grenze von 20 Schnellsuche-Treffern steht im Tooltip von
  „Alle in Favenio“ statt in einer eigenen Statuszeile.

## 0.21.2 — 2026-08-16

Korrekturen aus dem Nacht-Review vom 2026-08-16:

- Suchmuster mit führendem `-` funktionieren hinter dem üblichen Trenner `--`
  jetzt auch mit dem macOS-System-Python 3.9 und damit in beiden Apps.
- Die Frontends unterscheiden regulären Exit 1 („keine Treffer") von einem
  Signalabbruch mit derselben Nummer; der Headless-Selbsttest beendet dafür
  einen echten Probeprozess per SIGHUP.
- FavenioQuick verwirft Finder-Antworten einer früheren Aktivierung und startet
  eine vorgemerkte aktuelle Abfrage, sobald die alte beendet ist.
- `install.sh` garantiert bei Exit 2 wieder den unveränderten installierten
  Stand. Scheitert der Rollback selbst, meldet Exit 3 den Ausnahmezustand und
  stderr nennt die verbleibenden Pfade.
- Die Architekturregel zur Finder-Abfrage nennt die zwingende Ausnahme vom
  Sechs-Sekunden-Notaus, solange der TCC-Freigabedialog offen ist.

## 0.21.1 — 2026-08-15

Korrekturen aus einer Code-Review-Triage; jeder Punkt mit Repro und
Regressionstest.

- **Archivbudget:** Der zweite Lesedurchlauf über ein Treffer-Mitglied war
  komplett von `--max-archive-total-bytes` befreit. Bei `--exact` und einer
  sehr langen Zeile liest der genaue Lauf weiter als der Vortest — damit ließ
  sich das Gesamtbudget um Größenordnungen umgehen. Freigestellt bleibt jetzt
  nur, was der Vortest wirklich gelesen hat.
- **`--max-depth`:** Ordner genau auf der Grenztiefe fehlten. `--max-depth 1
  --only dirs` fand gar nichts, obwohl `find -maxdepth 1` die direkten
  Unterordner listet.
- **Inhalts-Vortest und griechisches Sigma:** „Σ" wird am Wortende zu „ς",
  sonst zu „σ". Weil der Vortest Häppchen sieht und der genaue Lauf ganze
  Zeilen, verschluckte er an der Häppchengrenze einen echten Treffer.
- **`.tar.zst` ohne bsdtar:** Die Datei fiel in den Zweig für einzelne
  `.zst`-Dateien, und der entpackte Tar-Strom erschien als ein Mitglied
  `a.tar`. Ohne das nötige Werkzeug bleibt sie jetzt eine normale Datei.
- **Eintragsnamen aus bsdtar-Archiven:** `bsdtar -tf` maskiert Steuerzeichen
  und Backslashes. Betroffene Einträge (7z, ISO, tar.zst) trugen deshalb einen
  falschen Pfad und ließen sich weder durchsuchen noch extrahieren.
- **Schnellsuche:** Wartet sie auf den Finder-Ordner, blieb die Trefferliste
  der vorigen Suche stehen; ⌘↩ übergab der Haupt-App dann alte Treffer unter
  neuem Suchtext. Außerdem überschrieb der Trefferzähler eine Warnung zum
  unbestätigten Suchbereich — nach dem Stopp bei 20 Treffern dauerhaft.
- **`install.sh`:** prüft jetzt auch die Produktidentität (Bundle-IDs und
  gleiche Version beider Apps), tauscht beide Bundles als eine Transaktion mit
  Rückholung des alten Stands und endet bei jedem Fehler wirklich mit Exit 2
  statt mit dem Status des ausgelösten Werkzeugs.
- **Angeheftetes Notary-Ticket ist Pflicht:** Bisher installierte
  `./install.sh --dmg <pfad>` auch Bundles ohne eigenes Ticket und meldete das
  nur als Hinweis — gedacht als Rücksicht auf sehr alte DMGs, bei denen das
  Ticket am Image hängt. Nach `/Applications` kommen jetzt ausnahmslos
  notarisierte und gestapelte Bundles; solche DMGs werden abgelehnt.
- **Update-Feed wird geprüft:** `install.sh` und `release.sh` reichten die
  Umgebung unverändert an `build-app.sh` weiter. Ein geerbtes
  `SPARKLE_FEED_URL` — gedacht für lokale Sparkle-Tests — richtete eine
  installierte oder ausgelieferte App dauerhaft auf einen fremden
  Update-Feed. Beide Skripte prüfen die erzeugten Info.plists jetzt gegen die
  Produktions-URL und brechen bei jeder Abweichung ab.
- **Appcast-Workflow:** Vor dem Signieren des Feeds wurde vom Release-DMG nur
  „genau zwei Apps mit gleicher Version" geprüft. Jetzt zählen Signatur,
  Gatekeeper-Urteil, angeheftetes Ticket, die Bundle-IDs, der
  Update-Schlüssel und die Übereinstimmung mit dem Release-Tag; der
  anschließende Selbsttest prüft die Feed-Signatur gegen den öffentlichen
  Schlüssel aus den Bundles statt gegen den privaten, mit dem gerade
  signiert wurde.
- **Appcast-Workflow, zweite Runde:** Die Bundle-IDs wurden nur gezählt — zwei
  vertauschte Bundles kamen damit durch, obwohl danach jede App das jeweils
  andere Programm aktualisiert hätte. Die erwartete ID kommt jetzt aus dem
  Dateinamen. Zusätzlich geprüft werden `SUFeedURL` gegen die Produktions-URL,
  `SURequireSignedFeed` und die Übereinstimmung von `CFBundleVersion` mit der
  Kurzversion — Letzteres fängt ein versehentlich mit
  `FAVENIO_SPARKLE_TEST_VERSION` gebautes Artefakt ab.
- **Erstinstallation nach einem Fehler:** Beim Zurückrollen wurden nur Bundles
  angefasst, für die es einen gesicherten alten Stand gab. Lag noch nichts in
  `/Applications`, blieben beide neuen Bundles trotz Exit 2 liegen. Der Lauf
  merkt sich jetzt, was er eingesetzt hat, und räumt es beim Zurückrollen weg.
- **`install.sh` prüft auch die Build-Nummer:** Verglichen wurde nur
  `CFBundleShortVersionString`, obwohl Sparkle nach `CFBundleVersion`
  entscheidet. Beide Werte müssen jetzt vorhanden sein und zwischen den
  Bundles übereinstimmen.
- **Schnellsuche, später Finder-Hinweis:** Meldet sich der Finder erst,
  während die Suche schon im Ersatzordner läuft, stand der Hinweis „Suche
  läuft in X — Finder-Ordner ist Y" nur bis zum ersten Trefferpaket in der
  Info-Zeile. Er wird jetzt gemerkt und bleibt bis zum Ende des Suchlaufs
  sichtbar.
- **Zurückrollen der Installation, geprüft statt geraten:** Ein schon
  eingesetztes Bundle wurde mit `rm -rf` ohne Statusprüfung weggeräumt. Weil
  `install.sh` die Installationsfunktion in einer `||`-Liste aufruft, greift
  `set -e` innerhalb der Funktion nicht — ein misslungenes oder halb
  gelungenes Löschen blieb unbemerkt, und Exit 2 konnte trotz der Zusage
  „nichts installiert" ein neues oder zerpflücktes Bundle hinterlassen.
  Weggeräumt wird jetzt per geprüftem `mv`; scheitert das, sagt der Lauf es
  und schreibt den alten Stand nicht blind darüber.
- **Zwei Installationen gleichzeitig:** Der Austausch läuft jetzt unter einer
  Sperre pro Zielordner, und das Zurückrollen löscht nicht mehr allein anhand
  des Bundle-Namens. Hatte ein paralleler Lauf den Zielpfad inzwischen
  ersetzt, nahm der erste Lauf beim Zurückrollen dessen frisches Bundle mit.
  Die beim Einsetzen gemerkte Kennung des Verzeichniseintrags (Gerät und
  Inode) erkennt das jetzt und lässt ein fremdes Bundle stehen.
- **Abbruch während der Installation:** `INT`, `TERM` und `HUP` konnten den
  Zweibundle-Tausch bisher zwischen den Apps beenden. Die Sperre verschwand,
  aber neue und alte Bundles sowie Ablage- und Sicherungsordner blieben als
  halber Stand zurück. Die Transaktion fängt diese Signale jetzt selbst ab,
  holt beide alten Bundles zurück und schützt den Rollback vor einem zweiten
  Abbruchsignal. Reale Signaltests decken `SIGINT` und `SIGTERM` ab.
- **Release-Herausgeber wird erzwungen:** Gültige Signatur und Notarisierung
  allein beweisen nicht, dass ein Bundle von Favenios Entwickler-Team stammt.
  Der lokale Release und das Appcast-Tor verlangen jetzt eine außerhalb des
  Repos konfigurierte Team-ID und prüfen beide Apps mit einer `codesign`-
  Anforderung gegen genau dieses Team, bevor ein DMG ausgeliefert oder für
  Sparkle signiert wird. Die bisher optionale Installationsprüfung erreicht
  `codesign` nun ebenfalls wirklich: Ihre lokale zsh-Variable `path` hatte
  unbemerkt den gleichnamigen Suchpfad der Shell überschrieben.
- **Release-DMG vor dem Mounten geprüft:** Das Appcast-Tor validierte Ticket
  und Gatekeeper-Urteil bisher erst, nachdem `hdiutil` das heruntergeladene
  Release-DMG bereits eingehängt hatte. Die Container-Prüfung ist jetzt ein
  eigener getesteter Schritt vor dem Mounten; erst danach werden die beiden
  enthaltenen Apps geprüft und für Sparkle signiert.
- **Freie Reihenfolge der CLI-Optionen:** Beim macOS-System-Python brach ein
  Aufruf wie `--content X --archive-depth 2 PFAD` mit Exit 2 ab, weil eine
  Option mit Wert zwischen Muster und Startpfad stand. Optionen und
  Positionsargumente lassen sich jetzt wie bei üblichen CLI-Werkzeugen
  mischen.
- **Lokale und CI-Builds:** Der Ad-hoc-Fallback aktivierte Hardened Runtime,
  obwohl App und Sparkle-Framework ohne Developer-ID keine gemeinsame Team-ID
  haben. macOS verweigerte deshalb beim Headless-Test das Laden von Sparkle.
  Ad-hoc-Builds bleiben jetzt bewusst ohne Hardened Runtime; Release-Builds
  mit Developer-ID behalten sie. Außerdem schreibt `plutil` eine abweichende
  `SPARKLE_FEED_URL` sicher in beide Plists, sodass gültige URLs mit `&` das
  XML nicht mehr beschädigen.
- **Schnellsuche, vollständiger Fallback:** Scheiterte das registrierte
  URL-Schema, startete Quick die Haupt-App nur mit Suchtext und Trefferdatei.
  Suchwurzel, Inhalt, Archive, Unsichtbare und „Genauer Name" gingen verloren,
  die fortgesetzte Suche passte nicht mehr zu den schon gezeigten Treffern.
  Der direkte App-Start übergibt jetzt denselben strukturierten Datensatz wie
  der URL-Weg. Außerdem werden alte Finder-Ordner vor jeder neuen Abfrage aus
  dem Cache entfernt, damit Timeout oder verweigerte Automation nicht im
  Ordner der vorigen Aktivierung suchen.
- **Offener Finder-Freigabedialog:** Trotz der Zusage, die wartende
  macOS-Automationsfreigabe nicht abzubrechen, beendete der gemeinsame
  Finder-Unterprozess sie nach 180 Sekunden. Der Sechs-Sekunden-Notaus gilt
  jetzt nur bei bereits entschiedenem Zugriff; ein offener Systemdialog hat
  kein künstliches Zeitlimit mehr.
- **Unerwarteter Suchprozess-Abbruch:** Haupt-App und Schnellsuche behandelten
  nur Exit 2 als Fehler. Ein Signalabbruch oder jeder andere unerwartete Status
  erschien deshalb als normaler Abschluss mit Treffern oder „keine Treffer".
  Beide Frontends verwenden jetzt gemeinsam den CLI-Vertrag: Nur 0 und 1 sind
  normale Enden.
- **Schnellsuche, Statuszeile nach dem Ende:** Der gemerkte Hinweis war ein
  fertig formulierter Satz im Präsens. `finish()` und der Stopp bei 20
  Treffern beenden die Suche aber, bevor sie die Zeile neu setzen — die
  fertige Suche meldete deshalb weiter „Suche läuft in …". Und „Return sucht
  dort" stimmte nicht mehr, sobald der Suchbereich selbst gewählt worden war.
  Gemerkt werden jetzt nur die beiden Pfade; der Satz entsteht aus dem
  aktuellen Zustand.

## 0.21.0 — 2026-07-29

- Neue Archivformate über externe Werkzeuge, sauber erkannt und rein optional:
  Mit dem System-`bsdtar` (in macOS enthalten) liest Favenio jetzt auch
  **7z**-Archive und **ISO**-Abbilder; ist zusätzlich ein `zstd`-Programm
  installiert (z. B. über Homebrew, wird automatisch gefunden — auch ohne
  Homebrew im PATH), kommen **tar.zst** und einzelne **.zst**-Dateien dazu.
  Fehlen die Werkzeuge, bleiben diese Dateien einfach normale Dateien.
- Namenssuche, Inhaltssuche mit Zeilennummer, `!/`-Notation, Verschachtelung
  und Extraktion funktionieren in den neuen Formaten wie bei Zip und Tar;
  die Byte-Budgets greifen beim Lesen.
- Glob-Zeichen in Eintragsnamen werden beim bsdtar-Zugriff entschärft: ein
  Eintrag `a*.txt` liefert exakt diesen Eintrag, nicht zusätzlich `abc.txt`.

## 0.20.0 — 2026-07-29

- Einzeln komprimierte Dateien (**gz**, **bz2**, **xz** — ohne die weiterhin
  als Tar behandelten `.tar.gz` & Co.) werden als Archive mit genau einem
  Eintrag durchsucht: `notiz.txt.gz` enthält `notiz.txt`. Damit greifen
  Namenssuche, Inhaltssuche mit Zeilennummer, `!/`-Notation, Verschachtelung
  (`inner.zip.gz` genauso wie `log.gz` in einem Zip) und `--extract` —
  ausschließlich mit der Python-Standardbibliothek.
- Kaputte oder abgeschnittene Kompressionsströme erzeugen eine Warnung auf
  stderr, die Suche läuft weiter. Die entpackte Größe ist bei diesen Formaten
  vorab unbekannt; die Byte-Budgets greifen deshalb beim Lesen.

## 0.19.0 — 2026-07-28

- Die Inhaltssuche ist deutlich schneller, ohne dass sich ein Ergebnis ändert.
  Bei festem Suchtext (ohne `--regex`, ohne Platzhalter) prüft ein billiger
  Vortest zuerst, ob der Text überhaupt vorkommt; die Zeilennummer wird erst
  bei einem echten Treffer in einem zweiten Durchlauf bestimmt. Gemessen mit dem
  System-Python auf 72,8 MB Text (2877 Dateien), Bestwert aus drei Läufen,
  Trefferlisten in allen Fällen identisch:

  | Fall | vorher | jetzt |
  | --- | --- | --- |
  | kein Treffer | 0,653 s | 0,339 s |
  | 219 Treffer | 0,601 s | 0,423 s |
  | Muster mit Umlaut | 0,684 s | 0,370 s |
  | `--case-sensitive`, 156 Treffer | 0,519 s | 0,274 s |
  | dieselben Daten in einem 22-MB-Zip | 0,649 s | 0,354 s |
  | `--regex` (kein Vortest möglich) | 0,806 s | 0,802 s |

- Der Vortest gilt auch für Archiv-Einträge. Dort wird ein Treffer-Eintrag
  zweimal entpackt; gegen das Gesamtbudget des Suchlaufs zählt er trotzdem nur
  einmal, damit ein Treffer nicht teurer ist als ein Nicht-Treffer. Die
  Einzelgrenze pro Eintrag bleibt in beiden Durchläufen aktiv.
- Entschieden: Die CRC-Prüfsumme eines ZIP-Eintrags wird nach einem frühen
  Inhaltstreffer nicht geprüft. Python prüft sie erst am Eintragsende, und
  vollständiges Durchlesen nur zur Prüfsumme würde den Abbruch beim ersten
  Treffer aufheben. Ein Treffer ist ein Fund, keine Integritätszusage.

## 0.18.0 — 2026-07-25

- Die drei Skripte sind jetzt jedes für sich vollständig: `build-app.sh` baut,
  `install.sh` baut + notarisiert + installiert nach `/Applications`,
  `release.sh` baut + notarisiert + packt und notarisiert das DMG. Eine
  Installation braucht damit kein vorheriges Release mehr.
- Die Notarisierung der Bundles ist ein gemeinsamer Weg (`notarize-lib.sh`,
  wird eingebunden, nicht ausgeführt): beide Apps zusammen in einem Zip zu Apple
  — `notarytool` nimmt kein nacktes `.app` — und anschließend einzeln gestapelt.
  Dadurch tragen auch aus dem DMG herausgezogene Apps ihr Ticket und starten
  ohne Netz.

- Neu `--exact` (`-e`): Das Muster muss dem ganzen Namen entsprechen. Ohne die
  Option ist ein Muster ohne Platzhalter ein Teilstring — `release.sh` fand
  deshalb auch `test-github-release.sh`. Mit `--regex` wird aus `search` ein
  `fullmatch`; Glob-Muster matchen ohnehin den ganzen Namen. Beide Apps haben
  dafür den Schalter „Genauer Name", die Schnellsuche gibt ihn an die Haupt-App
  weiter.
- Neu `--max-depth N`: nur N Ordnerebenen tief suchen, deckungsgleich mit
  `find -maxdepth`. Für „welche Projekte haben ein Release-Skript" fiel die
  Laufzeit über `~/git` damit von 0,31 s auf 0,07 s.
- Die Finder-Abfrage nutzt `URL of` statt `as alias` und `front Finder window`
  statt `front window`. Gemessen mit 13 offenen Fenstern, Median aus sieben
  Läufen: 185 ms vorher, 147 ms jetzt, davon 34 ms reiner Prozessstart. Die
  Fensterliste kostet gegenüber der Einzelabfrage nur rund 2 ms; `front Finder
  window` überspringt Info- und Hilfsfenster.
- Vor der Abfrage klärt `AEDeterminePermissionToAutomateTarget` ohne Event und
  ohne Dialog, ob die Automation erlaubt ist. Verbotene Automation wird damit
  sofort erkannt statt aus einem hängenden Unterprozess erschlossen; der Not-Aus
  sinkt von 12 s auf 6 s. Steht der Freigabedialog offen, wird gewartet statt
  abgebrochen — und das auch so gemeldet.
- Der Suchbereich der Schnellsuche zeigt den Pfad statt nur des Ordnernamens,
  und der Button „Alle in Favenio" nennt sein Tastenkürzel.

## 0.17.0 — 2026-07-25

- Die Finder-Ordner werden in einer einzigen Apple-Event-Abfrage geholt statt
  Fenster für Fenster. Gemessen mit 13 offenen Finder-Fenstern: 11,6 s vorher,
  0,19 s jetzt. Die alte Schleife lief regelmäßig in den 12-s-Not-Aus — die
  Schnellsuche startete dann kommentarlos im Benutzerordner statt im Ordner des
  vordersten Finder-Fensters.
- Scheitert die Finder-Abfrage trotzdem, wird der Grund gemeldet statt still auf
  den Benutzerordner zurückzufallen: verweigerte Automation, kein offenes
  Fenster oder Zeitüberschreitung. Bei verweigerter Automation nennt ein
  einmaliger Hinweis den Weg zur Freigabe.
- Die Schnellsuche startet keine Suche mehr im Ersatzordner, solange der
  Finder-Ordner noch aussteht: Das Bereichsmenü zeigt „Finder-Ordner wird
  ermittelt…", die Suche wartet höchstens zwei Sekunden und nennt danach
  sichtbar den tatsächlich durchsuchten Ordner.
- Ein selbst gewählter Suchbereich bleibt wählbar, auch wenn sein Finder-Fenster
  inzwischen geschlossen wurde.
- Neu: `--finder-scope` in beiden Apps — eine headless JSON-Diagnose, die aus
  dem echten App-Bundle heraus zeigt, welche Finder-Ordner erkannt werden.
- Neu: `install.sh` als drittes Skript neben `build-app.sh` und `release.sh`.
  Es installiert ein Release-DMG nach `/Applications`, aber nur mit angeheftetem
  Notary-Ticket und Gatekeeper-Akzeptanz, prüft beide Bundles vor und nach dem
  Kopieren und tauscht erst nach vollständigem Kopiervorgang. `--verify-only`
  prüft ohne zu installieren.

## 0.16.0 — 2026-07-22

- Archivmitglieder werden für Inhaltssuchen gestreamt und durch konfigurierbare
  Einzel-, Gesamt- und Kompressionsgrenzen geschützt.
- Verschlüsselte oder nicht unterstützte ZIP-Mitglieder erzeugen kontrollierte
  Warnungen; Extraktion endet ohne Traceback mit Exit-Code 2.
- Hidden-Komponenten in ZIP-/Tar-Pfaden werden vollständig berücksichtigt.
- JSONL überträgt Dateisystempfad und Archivkette strukturiert; normale Pfade
  mit `!/` bleiben dadurch in den Apps eindeutig.
- GUI-Suchläufe besitzen getrennte Prozessgenerationen und Puffer. Späte Daten
  eines abgebrochenen Laufs können keine neue Suche mehr beenden oder mischen.
- Materialisierte Archivtreffer werden pro App-Lauf wiederverwendet und beim
  Beenden aus einem app-eigenen Temp-Root entfernt.
- Quick-Handoffs werden atomar mit Besitzer- und Größenprüfung geschrieben,
  begrenzt gestreamt gelesen und nach jedem Verbrauch gelöscht.
- Swift-Streaming liefert Treffer nur noch per Callback statt sie zusätzlich
  als zweite Treffer- und JSONL-Kopie im Speicher zu sammeln; der wirkungslose
  Python-Fehlerzustand wurde entfernt.
- Der Sortier-Comparator ist auch absteigend bei Gleichständen strikt.
- `build-app.sh` baut und testet ausschließlich im Repository. Nur das fertig
  signierte, gestapelte und von Gatekeeper akzeptierte Release-DMG ist für eine
  bewusste Installation vorgesehen.
