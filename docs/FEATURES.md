# Funktionsumfang

Die Übersicht beschreibt verfügbare Suchfunktionen und verlinkt ihre
Formatgrenzen. Die beschriebenen Fenster und Tastenkürzel beziehen sich auf
macOS. Die Anleitungen für [Linux](LINUX.md) und [Windows](WINDOWS.md)
beschreiben Bedienung und Plattformgrenzen. Geplante Arbeit steht im [Backlog](../BACKLOG.md).

## Orientierung ab 0.77.0

- **Name** sucht nach Datei- und Ordnernamen. **Ähnliche Namen** erlaubt
  bei 3 bis 7 Zeichen eine Änderung, bei 8 bis 128 Zeichen bis zu zwei.
  Vertauschte Nachbarzeichen zählen als eine Änderung. Ohne Punkt im
  Suchbegriff wird auch der Name ohne Erweiterung geprüft. Genaue Namen
  und reguläre Ausdrücke sind getrennte Sucharten.
- **Inhalt** und **In Archiven** sind direkt erreichbar. Die Suche nach
  Dokumenttext bietet die jeweiligen OCR-Optionen. Die übrigen Kriterien
  und der schnelle Pfadfilter haben unterschiedliche Aufgaben. Der
  Pfadfilter ändert nur die aktuelle Liste und lässt sich sofort leeren.
- Spalten folgen dem Suchziel. Name und Pfad lassen sich in einer Zelle
  untereinander darstellen. Die Vorschau lässt sich neben die Liste oder
  darunter verschieben. Technische Belege stehen bei der Fundstelle.
- Favoriten, Vorlagen und optionaler Suchverlauf ergänzen die Rückkehr zum
  letzten Suchstand. Die Merkliste sammelt Treffer verschiedener Suchläufe
  in der laufenden Anwendung. Über das Kontextmenü kann man im Ordner eines
  Treffers weitersuchen oder nach seiner Dateiendung filtern.
- Der [Ordnervergleich](CLI-REFERENCE.de.md#ordnervergleich) liest Dateien
  unter denselben relativen Pfaden. Die Dublettenprüfung findet dagegen
  auch gleichartige Inhalte an unterschiedlichen Orten. Ein angezeigter
  Größenwert für Kopien ist keine Garantie für frei werdenden SSD-Platz.

[Beispiele, Tastenkürzel und häufige Fragen](USER-GUIDE.de.md)

## 1. Kombinierbare Kriterien mit verschachtelten Gruppen

Der Kern unterstützt bereits verschachtelte Gruppen und negative Bedingungen
über `--criteria-json` / `--criteria-file`. Schema, Grenzen und Belege stehen in
[CRITERIA.md](CRITERIA.md). Beide Apps bieten denselben zuschaltbaren Zeileneditor
mit verschachtelten UND-/ODER-Gruppen und versionierten Transportwegen.

Name, Endung, relativer Pfad, Inhalt, Metadaten, Dateigröße, Zeitpunkte und
Bildmaße lassen sich in einer Suche kombinieren. Jede Gruppe verbindet
ihre Bedingungen mit UND oder ODER; Gruppen dürfen weitere Gruppen enthalten.
Negative Bedingungen unterscheiden sicher nicht erfüllte von unbekannten
oder nicht lesbaren Werten.

Die Oberfläche folgt dem Prinzip von Mail-Regeln und intelligenten Playlists:

- Eine Zeile enthält Feld, Operator und den dazu passenden Werteditor.
- `+` ergänzt eine Bedingung in der aktuellen Gruppe.
- `⌥+` ergänzt eine verschachtelte Gruppe. Ein sichtbarer Knopf
  „Gruppe hinzufügen“ bietet dieselbe Funktion.
- Der Gruppenkopf wählt „Alle Bedingungen (UND)“ oder
  „Mindestens eine Bedingung (ODER)“.
- Einrückung und Gruppengrenzen zeigen die Verknüpfung an.

Beispiel:

```text
Alle Bedingungen (UND)
  Name enthält „Rechnung“
  Mindestens eine Bedingung (ODER)
    Endung ist „pdf“
    Endung ist „docx“
  Inhalt enthält „Kundennummer“
```

PDF-Seitenbelege, DOCX-/ODT-Absatzbelege und EPUB-Kapitelbelege sowie XLSX-Zellbelege und PPTX-Folien-/Objektbelege sind umgesetzt.
Die bisherige Rohinhaltssuche bleibt erhalten.

Haupt-App und Schnellsuche verwenden denselben Kriterienbaum und Editor.
Vorlagen, Quick-Übergaben, lokale Steuerung und Aufzeichnungen transportieren
ihn verlustfrei mit ausdrücklichen Versions- und Größenprüfungen. Bisherige einfache
Suchfragen und CLI-Aufrufe bleiben nutzbar.

## 2. Unicode und Textkodierungen

Kanonisch gleichwertige Unicode-Schreibweisen sind für normale Namens-,
Inhalts- und Metadatensuche sowie Ausschlüsse umgesetzt. Originalnamen,
Archividentitäten und Fundbelege bleiben erhalten; Regex arbeitet auf dem
Originaltext. UTF-16 mit BOM-Automatik und eine begrenzte ausdrückliche
Kodierungswahl sind umgesetzt; die Editorübergabe bindet Originalbytes,
dekodierten Text und ursprüngliche UTF-16-Position. Die Fundstellenvorschau
erhält Kodierung und Originalposition. Akzententfernung, unscharfe Suche und
heuristische Kodierungsraterei sind nicht vorgesehen.

## 3. Fundstellen mit Kontext

Eine zuschaltbare Vorschau zeigt den ersten Fund mit begrenztem Umfeld und
Hervorhebung. Weitere Fundstellen und mehr Kontext werden auf
Anforderung begrenzt und abbrechbar nachgeladen. Quellenänderungen bleiben
erkennbar. Das frühe Leseende der normalen Suche bleibt erhalten.

## 4. Nachvollziehbare Suchabdeckung

Auslassungen werden nach stabilen Gründen zusammengefasst und mit begrenzten
Pfadbeispielen erklärt: etwa fehlende Rechte, beschädigte Archive oder erreichte
Budgets. Beide Apps bieten einen Suchbericht mit JSON-Export auf Anforderung;
er hält Konfiguration, Grenzen und den tatsächlichen Abschlusszustand fest.
Weitere definierte Gründe künftiger Dokumentleser können daran anschließen.
Der [Berichtsvertrag](SEARCH_REPORT.md) beschreibt Ereigniszählung und Grenzen.
Absichtliche Ausschlüsse und technische Fehler werden unterschieden.

## 5. Logischer Dokumenttext

Ein eigener Dokumenttextmodus liest PDF-Textebenen, DOCX-/ODT-Absätze und
EPUB-Kapitel in Lesereihenfolge sowie XLSX-Zellwerte und PPTX-Folien-/Tabellentext; siehe
[Dokumenttext](DOCUMENT_TEXT.md). Die unterstützten Formate liefern lesbaren Inhalt statt technischer
Containerdateien:

| Format | Textbezug |
| --- | --- |
| PDF mit Textebene | Seite |
| DOCX | Teil und Absatz, zusammengeführte Textläufe und Tabellen |
| ODT | Absätze und Tabellen |
| EPUB | Kapitel in Spine-Lesereihenfolge und Absätze |
| XLSX | Blatt und Zelle, aufgelöste gemeinsame Stringtabellen |
| PPTX | Folie, Objekt, Absatz und Tabellenzelle |

Dokumente innerhalb von Archiven sind nach denselben begrenzten Verträgen
lesbar. Optionale lokale Helfer extrahieren Daten; das Matching bleibt
im Python-Kern. Passwortschutz, fehlende Textebenen, nicht unterstützte Teile
und Extraktionsfehler werden erklärt. Die bisherigen technischen Archiv-
und Rohinhaltssuchen bleiben eigenständig nutzbar.

## 6. Trefferlisten und Archivnavigation

Reversible Ansichtsfilter auf bekannten Trefferwerten sind in beiden Apps umgesetzt;
Quellmenge, sichtbare Menge und Auswahl bleiben getrennt. [Vertrag](RESULT_FILTER.md).

- Umgesetzt: bekannte Trefferwerte reversibel filtern, mit sichtbarer Anzahl
  „angezeigt von insgesamt“ und vollständigem Zurücksetzen.
- Umgesetzt: nach Ordner, Endung oder äußerem Quellarchiv gruppieren, mit
  getrennten Überschriften, Klappzuständen und Trefferzahlen.
- Umgesetzt: „Quellarchiv im Finder zeigen“ als eigene Aktion neben der bisherigen
  Finder-Anzeige einer materialisierten Datei, mit nachvollziehbarer Archivkette.
  [Vertrag](RESULT_GROUPS.md).
- Auswahl, Dateiaktionen, Export und lokale Steuerung eindeutig auf die
  jeweils erkennbare Treffer-/Auswahlmenge beziehen.

## 7. Suchbereiche, Datumshilfen und Finder-Eigenschaften

- Mehrere geordnete Suchwurzeln in beiden Apps sind umgesetzt, einschließlich
  Überlappungen, Herkunft und Migration alter Einzelwurzelkonfigurationen;
  [Vertrag](SEARCH_ROOTS.md).
- Umgesetzt: Kalender-/Uhrzeiteingaben sowie „Heute“, „Letzte sieben Kalendertage“
  und „Dieser Monat“, mit explizitem Laufzeitpunkt, Zeitzone und überprüfbaren
  konkreten Grenzen. Vorlagen unterscheiden feste und bei jedem neuen Start
  aufgelöste Fragen; [Vertrag](DATE_RANGES.md).
- Umgesetzt: Finder-Tags und Finder-Kommentare als eigene lokale Kriterien neben
  eingebetteten Medienmetadaten, mit grafischen Kriterien und Ansichtsfilter,
  Vorschau, optionalen Spalten und versionierten App-Transporten;
  [Vertrag](FINDER_METADATA.md).

## 8. Lokal vorhandene Inhalte und Cloud-Platzhalter

Die ausdrückliche Option „Nur lokal vorhandene Inhalte lesen“ ist für iCloud
umgesetzt. Namen und bekannte Fakten von Platzhaltern bleiben nutzbar;
nicht gelesene oder unbekannte Inhalte werden erklärt. Die macOS-Sperre gilt
auch für Archiv-/Dokumentleser und Vorschau-Nachladen. Weitere Anbieter bleiben
bis zu einer zuverlässigen Prüfung offen. Eine allgemeine Offlinegarantie wird
nicht zugesagt; [Unterstützung und Grenzen](LOCAL_CONTENT.md).

## 9. OCR und Miniaturen

Lokale, ausdrücklich zuschaltbare OCR für einzelne Bilder und Screenshots ist
umgesetzt; [Vertrag](OCR.md). Textlose PDF-Seiten sind ebenfalls ausdrücklich zuschaltbar, mit begrenztem Rendering; [Vertrag](PDF_OCR.md). Vorhandene PDF-Textebenen werden
bevorzugt. In PPTX lassen sich eingebettete Bilder getrennt einschalten
(`--document-text --pptx-ocr`). [PPTX-Bild-OCR](DOCUMENT_TEXT.md#pptx-bild-ocr).
OCR-Fundstellen bleiben als erkannter Text gekennzeichnet und
unterliegen eigenen Zeit-, Seiten-, Pixel- und Textlimits.

Eine umschaltbare Miniaturansicht erleichtert in beiden Apps die Auswahl von
Bildtreffern. Sie verwendet dieselben Trefferidentitäten und Aktionen wie die
Tabelle sowie begrenzte lokale Hintergrundaufträge und Caches; [Vertrag](THUMBNAILS.md).

## 10. Explizite Dublettenprüfung

Eine auf Anforderung gestartete Prüfung gruppiert bytegleiche normale Dateien
innerhalb einer festgehaltenen Trefferliste oder Auswahl; [Vertrag](DUPLICATES.md).
Archivmitglieder werden über gemeinsame befristete Materialisierungen einbezogen; Quellwachen erhalten die Bindung während des Vergleichs.
Größe allein belegt keine Gleichheit; vollständiges Lesen gehört ausdrücklich
zu dieser Prüfung. Fortschritt, Abbruch, geänderte Quellen, Hardlinks und
Lesefehler bleiben nachvollziehbar. Keine automatische Löschung oder
Archivänderung ist vorgesehen.

## Gespeicherte Suchstände vergleichen

Die Haupt-App kann eine Suchaufzeichnung öffnen, ihre Suche erneut ausführen
und die Treffer anhand ihrer Quellidentität vergleichen. Die Ansicht zeigt
neue und nur früher gefundene Treffer sowie die bekannte Abdeckung beider Läufe.
[Ablauf und Grenzen](LOCAL-CONTROL.md#vergleich-in-der-macos-haupt-app)
