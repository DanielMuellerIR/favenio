# Favenio-CLI-Referenz

[Favenio-Übersicht](../README.de.md) · [English](CLI-REFERENCE.md)

## Optionen

| Option | Wirkung |
|---|---|
| `--criteria-json JSON` | zusätzlicher versionierter UND-/ODER-Kriterienbaum für Name, Endung, relativen Pfad, Inhalt, Medien-/Finder-Metadaten, Größe, Datum und Bildmaße |
| `--criteria-file DATEI` | denselben Kriterienbaum aus UTF-8-JSON lesen; `-` liest stdin; maximal 64 KiB |
| `--validate-criteria` | nur den angegebenen Kriterienbaum prüfen, ohne Dateisystemsuche |
| `--compare-folders LINKS RECHTS --json` | zwei Teilbäume nach relativem Pfad, Typ und Dateibytes vergleichen |
| `--duplicates-file JSON` | reguläre Dateien und bereitgestellte Archivmitglieder eines Schema-1/2-Auftrags ausdrücklich vergleichen; begrenzter JSONL-Fortschritt und bytegeprüfte Gruppen; [Vertrag](DUPLICATES.md) |
| `--filter-results JSONL` | vorhandene JSONL-Treffer mit dem Kriterienbaum filtern; `-` liest stdin, keine Quellenöffnung |
| `--results-root ORDNER` | rein lexikalische Wurzel für relative Dateipfade im Trefferfilter |
| `--validate-result-filter` | Kriterien ausschließlich für bekannte Trefferwerte prüfen |
| `-c`, `--content` | im Dateiinhalt suchen statt in Namen |
| `--document-text` | Text in PDF, DOCX, ODT, EPUB, XLSX und PPTX suchen. Die Suche erfasst Fundpositionen und hält Lesegrenzen ein. Für PDF wird ein plattformspezifischer Helfer verwendet. [Dokumenttext](DOCUMENT_TEXT.md). |
| `-m`, `--metadata` | in den kuratierten Metadaten-Textfeldern suchen (Stichwörter, Titel, Beschreibung …) statt in Namen; braucht `exiftool` |
| `--metadata-field TAG` | `--metadata` auf ein Feld der kuratierten Liste eingrenzen (wiederholbar; schaltet `--metadata` ein) |
| `--finder-metadata` | Finder-Tags und -Kommentar für passende lokale Objekte erfassen; braucht `--json` |
| `--local-only` | nur lokal vorhandene Inhalte lesen (macOS 13+, Windows ab Favenio 0.76.0); Namen/bekannte Fakten bleiben suchbar, ausgelassene Cloudinhalte werden erklärt; siehe [lokale Inhalte](LOCAL_CONTENT.md) |
| `--ocr` | lokale Texterkennung für Bilder im Dokumenttextmodus zuschalten. Erfordert macOS ab 13, Tesseract unter Linux oder ein Windows-OCR-Sprachmodell unter Windows. [Grenzen und Belege](OCR.md). |
| `--pdf-ocr` | textlose PDF-Seiten ausdrücklich begrenzt per lokaler OCR lesen; Textebenen bevorzugen, Seitenherkunft erhalten; [Grenzen und Abdeckung](PDF_OCR.md) |
| `--pptx-ocr` | eingebettete PPTX-Bilder ausdrücklich per lokaler OCR lesen, mit Folien- und Bildbeleg; [Grenzen und Abdeckung](DOCUMENT_TEXT.md#pptx-bild-ocr) |
| `--term TEXT` | weiterer Suchbegriff, der ZUSÄTZLICH zutreffen muss (wiederholbar); gleiche Regeln und gleiches Ziel wie das Muster; UND über die ganze Datei, nicht dieselbe Zeile (siehe unten) |
| `--list-metadata-fields` | die kuratierte Feldliste ausgeben, eine je Zeile, und beenden |
| `--min-size BYTES`, `--max-size BYTES` | inklusive Dateigrößengrenzen; ganze nichtnegative Bytezahl, optional B/KiB/MiB/GiB/TiB |
| `--modified-from ISO`, `--modified-to ISO` | inklusive Grenzen der Änderungszeit; ISO-Zeitpunkt mit `Z` oder ausdrücklichem Offset |
| `--created-from ISO`, `--created-to ISO` | inklusive Grenzen der Erstellungszeit; ISO-Zeitpunkt mit `Z` oder ausdrücklichem Offset |
| `--date-ranges-json JSON` | typisierte feste oder relative Kalenderbereiche für Geändert/Erstellt; [Vertrag](DATE_RANGES.md) |
| `--date-reference-time ISO` | ausdrücklicher einmaliger Laufzeitpunkt mit Z/Offset für Kalenderfragen |
| `--date-resolution-json JSON` | vollständig geprüfte konkrete Grenzen für Fortsetzung oder weitere Filterbatches übernehmen |
| `--resolve-date-range JSON` | Kalenderbereich ohne Suche prüfen und konkrete ISO-/Epochgrenzen anzeigen |
| `--min-width PX`, `--max-width PX` | nur Bilder ab / bis zu dieser Breite (Pixel) |
| `--min-height PX`, `--max-height PX` | nur Bilder ab / bis zu dieser Höhe (Pixel); alle vier Maßfilter gelten per UND zusätzlich zum Muster, das dann auch fehlen darf |
| `-r`, `--regex` | Muster als regulären Ausdruck interpretieren |
| `-s`, `--case-sensitive` | Groß-/Kleinschreibung beachten |
| `-e`, `--exact` | Muster muss dem GANZEN Namen entsprechen (mit `-r`: fullmatch; mit `-c` je Zeile) |
| `--fuzzy-name` | ähnliche Datei-, Ordner- und Archivnamen mit wenigen Tippfehlern finden |
| `--literal-wildcards` | Platzhalter wörtlich suchen; Regex und Ausschlüsse bleiben unverändert |
| `--max-depth N` | nur N Ordnerebenen tief suchen (1 = nur direkt im Startpfad, wie `find -maxdepth`) |
| `--no-archives` | nicht in Archive hineinschauen; sie bleiben normale Dateien (siehe unten) |
| `--archive-depth N` | Verschachtelungstiefe (0 = wie `--no-archives`, Default 1) |
| `--max-archive-member-bytes BYTES` | maximal gelesene entpackte Bytes pro Archivmitglied |
| `--max-archive-total-bytes BYTES` | maximal gelesene entpackte Archivbytes pro Suchlauf |
| `--max-archive-ratio FAKTOR` | maximales ZIP-Kompressionsverhältnis (endlich und positiv) |
| `--only both\|files\|dirs` | Treffer auf Dateien, Ordner oder beides (Default) begrenzen |
| `--hidden` | unsichtbare (Punkt-)Dateien und -Ordner mitdurchsuchen |
| `--exclude GLOB` | passende Dateien und Teilbäume vor Öffnen oder Abstieg ausschließen (wiederholbar; Groß-/Kleinschreibung gilt; siehe unten) |
| `--encoding NAME` | Inhaltskodierung: `utf-8` (Standard), `auto`, `utf-16-le`, `utf-16-be`, `windows-1252`, `iso-8859-1`, `mac-roman` |
| `--content-preview` | begrenzte Originalausschnitte und Hervorhebungsbereiche im JSONL erfassen; braucht `--json` |
| `--preview-request JSON` | begrenzt eine Fundstelle oder mehr Kontext eines Vorschautreffers laden; siehe [Vertrag](CONTENT_PREVIEW.md) |
| `--json` | JSONL-Ausgabe für Skripte/Agenten (mit `size` in Bytes, soweit das Format sie nennt) |
| `--json-path-bytes` | Versionierte JSONL-Treffer mit verlustfreien POSIX-Pfadbytes; benötigt `--json` |
| `--search-roots-bytes JSON` | Absolute POSIX-Suchwurzeln als kanonische Base64-JSON-Liste; erhält nicht als UTF-8 lesbare Pfade |
| `--quick-pause-after SEKUNDEN` | Pausiert mit `--search-report` einmalig an der nächsten Lesegrenze. ASCII `1` an stdin setzt die Suche fort. EOF bricht sie ab. |
| `--search-report` | mit `--json` begrenzte strukturierte Suchberichte ausgeben; [Vertrag](SEARCH_REPORT.md) |
| `--progress` | laufend melden, wo gerade gesucht wird (mit `--json` als JSONL-Objekte, sonst auf stderr) |
| `--extract TREFFER` | Treffer-Pfad (`!/`-Notation) in einen Temp-Ordner auspacken und den nutzbaren Pfad ausgeben |
| `--extract-json JSON` | einen eindeutigen strukturierten JSON-Treffer auspacken |
| `--snapshot-position-json JSON` | begrenzten aktuellen Blattinhalt hashen und eine UTF-16-Inhaltsposition belegen; Vertrag unter lokaler Suchsteuerung |
| `--extract-root ORDNER` | Temp-Wurzel für die Extraktion (nutzen die Apps, die sie selbst aufräumen) |
| `--version` | Version anzeigen |

Ausschlüsse verwenden Glob-Muster für ganze Namen (`*`, `?`, `[abc]`),
unabhängig vom Suchmuster und von `--regex`, `--exact` oder `--case-sensitive`.
In der Shell die Muster in Anführungszeichen setzen. Ohne `/` gilt ein Muster
für jede ganze Pfadkomponente: `--exclude cache` lässt alle Ordner oder
Dateien namens `cache` samt Inhalt aus, behält aber `mycache` und `Cache`.
Mit `/` gilt das Muster für den vollständigen Pfad relativ zum jeweiligen
Startordner: `--exclude build/generated` lässt diesen Teilbaum aus, behält
aber `other/build/generated`. `*` darf `/` überqueren:
`--exclude 'build/*/cache'` lässt auch `build/a/b/cache` aus. `**` hat keine
eigene Bedeutung. Ein abschließendes `/` (wie es die Tab-Vervollständigung der
Shell anhängt) und ein führendes `./` werden ignoriert: `--exclude build/`
meint weiterhin das Pfadmuster `build`, und ein Muster mit `/` bleibt ein
Pfadmuster.

Jedes Archiv, auch ein verschachteltes, beginnt für diese Muster eine neue
relative Wurzel. Elternpfade werden auch geprüft, wenn das Archiv keinen
eigenen Ordnereintrag nennt. `./`-Komponenten in Archivpfaden werden beim
Vergleich ausgelassen. Ein echtes `!` im Eintragsnamen bleibt Teil des
Namens: `--exclude 'odd!/skip.txt'` trifft diesen relativen Eintragspfad,
keinen Wechsel zwischen Archiven. Mehrere Startpfade gelten unabhängig
voneinander. Ein ausdrücklich gewählter Startordner bleibt die Suchwurzel,
auch wenn sein eigener Name passt; eine ausdrücklich gewählte Datei wird
anhand ihres Dateinamens geprüft. Muster werden immer relativ zu dieser
Wurzel verglichen; ein absolutes Muster (führendes `/`) wird deshalb mit
Exit-Code 2 abgelehnt, statt still nichts auszuschließen.

Zum Beispiel lässt `./favenio.py --exclude cache --exclude '*.zip' rechnung ~/Documents`
Cache-Teilbäume aus und öffnet die ausgeschlossenen ZIP-Dateien auch für eine
Inhaltssuche in ihren Rohbytes nicht. Die passenden Objekte erscheinen auch
nicht als Treffer. Es gibt keine voreingestellten Ausschlussmuster; die
bisherige Option `--hidden` steuert Punktdateien und Punktordner unabhängig
davon.

`--no-archives` (und `--archive-depth 0`) heißt **nicht hineinschauen**,
nicht **auslassen**. Die Datei zählt dann als ganz normale Datei, mit `-c` wird
also ihr roher Inhalt durchsucht. Genau so verhält sich eine `.7z` ohne
`bsdtar` — der Grund, warum Favenio nicht hineinschaut, darf das Ergebnis nicht
ändern, sonst hinge es vom Zufall der installierten Werkzeuge ab, ob eine Datei
überhaupt angefasst wird. Praktisch entsteht ein Treffer auf dem Behälter
selbst nur, wenn der Text wirklich in seinen Rohbytes steht, also bei
unkomprimiert abgelegten Einträgen. Dasselbe gilt eine Ebene tiefer: Ein
Archiv IM Archiv, das die verbleibende `--archive-depth` nicht mehr öffnet,
zählt ebenfalls als ganz normaler Eintrag.

Die Endung ist dabei nur ein Hinweis. Lässt sich eine Datei nicht als das
Format öffnen, das ihre Endung verspricht, entscheiden ihre ersten Bytes:

- Sie tragen **keine** Archiv-Signatur — dann war die Endung mehrdeutig
  (`.key` ist weit häufiger ein TLS-Schlüssel als eine Keynote-Datei). Die
  Datei ist eine ganz normale Datei, ohne Meldung.
- Sie tragen die Signatur — dann ist die Datei ein **beschädigtes Archiv**,
  etwa ein abgebrochener Download. Sie wird mit einer Warnung auf stderr
  übersprungen, statt als Rohbytes durchsucht zu werden: Ein unkomprimiert
  abgelegter Eintrag darin ergab sonst einen ganz gewöhnlichen Dateitreffer,
  und dass das Archiv kaputt ist, erfuhr niemand.

Ausnahme: Eine `.tar.gz`, `.tar.bz2`, `.tar.xz` oder `.tar.zst` ohne Tar darin
wird als einzeln komprimierte Datei gelesen.

## Suchmodi — und wie man z. B. nur `.md`-Dateien findet

Standardmäßig bestimmt das Muster die Regeln für den Namensvergleich.

| Eingabe | Modus | Findet |
|---|---|---|
| `notiz` | „enthält" (Default) | alles, was den Text **irgendwo** im Namen hat |
| `*.md` | Glob/Wildcards (`* ? [`) | **nur** Namen, die genau auf `.md` enden |
| `rechnung-\d{4}` mit `-r` | Regex | frei definierbares Muster (`re.search`) |

Deshalb findet die Eingabe `.md` auch `.mdi`, `.mdx` oder `readme.md` —
`.md` kommt dort ja *irgendwo* vor. **Für nur echte `.md`-Dateien: `*.md`
suchen.** Das `*` schaltet auf Glob-Matching um, das den **ganzen** Namen
prüft. (Endet ein *Ordner* auf `.md`, zusätzlich `--only files` bzw. in der
GUI „Nur Dateien" wählen.) Exakt gleichwertig wäre der Regex `\.md$`.

Bei Inhalt und Metadaten steht `*` wie in fastra für **mindestens ein
Zeichen innerhalb derselben Zeile**: `bla*blubb` findet auch
`vor bla dazwischen blubb nach`, aber weder `blablubb` noch Begriffe auf
verschiedenen Zeilen. Andere Zeichen wie `?` und `[` sind hier wörtlich.
`--exact` verlangt die ganze Zeile bzw. den ganzen Metadatenwert.
Unter „Weitere Filter“ in beiden Apps unterdrückt **„* wörtlich“** alle
Platzhalter (CLI: `--literal-wildcards`), auch in weiteren Suchbegriffen.
Mehrere Sterne wirken wie einer; es gibt keine mehrzeilige `**`-Suche.
Regex und Ausschlussmuster bleiben unverändert.

Normale Namens-, Inhalts- und Metadatensuchen vergleichen kanonisch gleiche
Unicode-Schreibweisen in NFC, auch bei Literal- und Glob-Mustern. `Büro`
findet daher auch `Bu` mit anschließendem kombinierendem Umlaut und `ro`.
Ausschlüsse verwenden denselben Vergleich und bleiben groß-/kleinschreibungsabhängig.
Regex prüft ursprüngliche Codepoints. Akzente bleiben erhalten; eine
Kompatibilitätsnormalisierung findet nicht statt. Anzeigenamen, Archivnamensbytes
und Belege bleiben original. Unterschiedliche Archivnamen bleiben getrennte
Treffer, auch wenn ihre sichtbare Schreibweise gleich ist.

Der inkrementelle Normalisierer hält höchstens 65.536 noch nicht abgeschlossene
Zeichen zurück. Überschreitet eine Kombinationsfolge diese Grenze in einer
fragmentierten Zeile, wird der ungeprüfte Rest gemeldet und bleibt auch unter
Negation unbekannt. Bereits belegte Treffer zählen weiter. Zeilennummern und
UTF-16-Zeilenbereiche beziehen sich auf den ursprünglichen Inhalt.

Ordner können eine Namenssuche und bekannte Datumsfakten erfüllen;
Dateigrößen-, Maß-, eingebettete Medienmetadaten- und Inhaltsfilter erfüllen sie nicht. Finder-Kriterien können erfasste Ordnereigenschaften prüfen.

### Ähnliche Namen

```bash
favenio.py --fuzzy-name proejkt ~/Dokumente
```

Das findet etwa `Projekt.txt`. Namen dürfen um ein eingefügtes,
gelöschtes oder ersetztes Zeichen oder durch Vertauschen zweier
benachbarter Zeichen abweichen. Begriffe mit 8 bis 128 Zeichen erlauben
bis zu zwei Änderungen. Jeder Begriff braucht nach NFC-Normalisierung
und Kleinschreibung mindestens 3 Zeichen. Verglichen wird der ganze
Blattname. Ein Muster ohne Endung wird auch mit dem Namen vor der
letzten Endung verglichen.

Ein Positionsmuster oder mindestens ein `--term` ist erforderlich. Alle Begriffe folgen
denselben Regeln und müssen alle zutreffen. Platzhalterzeichen gelten
wörtlich. Mit `--case-sensitive` zählen Abweichungen der Groß- und
Kleinschreibung als Änderungen.
`--regex`, `--exact`, `--content`, `--document-text` und `--metadata`
sind mit dieser Option unvereinbar.

### Textkodierung

Unter **Weitere Filter → Textkodierung** wählen beide Apps dieselbe globale
Inhaltskodierung wie `--encoding`. Sie gilt auch für Inhaltsbedingungen im
Kriterienbaum, wenn der Hauptmodus Name oder Metadaten ist. Namen und
Metadatenwerte bleiben davon unberührt.

Der Standard `utf-8` erhält das bisherige Verhalten, einschließlich einer BOM
im Suchtext. `auto` entfernt genau eine UTF-8- oder UTF-16-BOM und verwendet
ohne BOM UTF-8. UTF-32-BOM wird ausdrücklich als nicht unterstützt gemeldet.
Für UTF-16 ohne BOM muss `utf-16-le` oder `utf-16-be` gewählt werden. Diese
beiden Optionen entfernen eine passende Datei-BOM; eine entgegengesetzte BOM
wird gemeldet und bleibt auch unter Negation unbekannt. Die Legacy-Optionen
`windows-1252`, `iso-8859-1` und `mac-roman` dekodieren ausdrücklich die
angegebenen Bytes und erkennen keine BOM. Es gibt keine Kodierungsraterei.

Beispiel: `favenio --content --encoding=mac-roman 'Jahresbericht für Köln' ordner`.
Ungültige Zeichenfolgen werden für positive Suchen ersetzt; ihre Abwesenheit
kann keine negative Inhaltsbedingung beweisen. Exakte Editorpositionen brauchen
fehlerfreie Dekodierung. JSONL und CSV nennen den tatsächlich gelesenen Decoder
als `contentEncoding`, sofern Inhalt gelesen wurde. JSONL erhält ihn auch in
Inhaltsbelegen. Ein allein entscheidender Namenszweig öffnet dafür keine Datei.

Alte Vorlagen und Aufzeichnungen ohne Option bleiben bei UTF-8. Eine andere
Wahl verwendet das strikte Format 2; alte Empfänger weisen die neue Option ab.
Quick prüft vor der Übergabe zusätzlich die Fähigkeit der Haupt-App. Fastra
braucht für Nichtstandardkodierungen `sourceSnapshotTextEncodings`; Rohbytes,
Texthash und ursprüngliche UTF-16-Auswahl werden unabhängig bestätigt.

### Fundstellenvorschau im Suchfenster

Unter macOS ist die **Fundstellenvorschau** beim ersten Start eingeschaltet.
Haupt-App und Schnellsuche merken sich die letzte Einstellung getrennt.
Ist die Vorschau beim Suchstart aktiv, erfasst Favenio den ersten Inhaltsbeleg
je Begriff bzw. entscheidendem positivem Inhaltskriterium. Bei
Auswahl eines Treffers erscheinen Originalausschnitt und markierter Fundtext,
auch aus verschachtelten Archiven und mit gewählter Textkodierung. Die Leertaste
öffnet weiterhin Quick Look. Für ältere Treffer bietet die zugeschaltete
Vorschau ausdrücklich **Mit Vorschau neu suchen** an, ohne die Suche selbst zu starten.

Die Ausschnitte enthalten Kontext innerhalb der Fundzeile und bleiben begrenzt:
je 256 Codepoints, insgesamt 2048 je Treffer, höchstens 32 Ausschnitte und 8 MiB
Vorschauobjekte je Suchlauf. Frühes Leseende und Archivbudgets bleiben erhalten;
ohne Vorschau läuft der bisherige Leser. Geänderte oder fehlende Quellen leeren
die Vorschau und verlangen eine neue Suche. Fehlerhafte Dekodierung oder nicht
belegbare Bereiche werden ohne angeblich exakte Hervorhebung erklärt. JSONL-Export,
Aufzeichnungen und Quick-Übergabe erhalten die Ausschnitte. Details stehen im
[Vorschauvertrag](CONTENT_PREVIEW.md).

Im Menü der Vorschau einen Begriff oder eine positive Inhaltsbedingung wählen,
dann **Vorherige**, **Nächste** oder **Mehr Kontext** anklicken. Die Navigation
liest ausschließlich die ausgewählte Quelle erneut und startet keine globale
Suche. Mehr Kontext umfasst bis zu drei Zeilen davor und danach. Pro Auftrag
gelten höchstens 64 MiB erneutes Lesen, drei Sekunden im Leser und fünf Sekunden
einschließlich Auspacken. **Abbrechen**, Auswahlwechsel oder Ausschalten beenden
den Auftrag. Eine Grenzmeldung unterscheidet unvollständiges Lesen vom Quellende.

### Mehrere Begriffe (`--term`)

Leerzeichen trennen das Muster nie: `alpha beta` ist eine Phrase. Sollen
mehrere Begriffe zutreffen, kommt jeder weitere über `--term`:

```bash
favenio.py --content alpha --term beta --term 2026 ~/Dokumente
```

Jeder Begriff folgt denselben Regeln wie das Muster („enthält" / Glob / mit
`-r` Regex, `-s`, `-e`) und läuft gegen dasselbe Ziel (Name, `--content` oder
`--metadata`). Verknüpft wird mit UND **über die ganze Datei**: Im Inhalt
dürfen die Begriffe auf verschiedenen Zeilen stehen, in den Metadaten in
verschiedenen Feldern. Favenio prüft Regex-Muster zeilenweise: Ein Lookahead kann mehrere Begriffe
in derselben Zeile verlangen; für Begriffe auf verschiedenen Zeilen dient
`--term`. Doppelte
Begriffe zählen einmal; ein leerer `--term` ist ein Fehler; ohne Muster wird
der erste `--term` zum Muster, und Positionsargumente, die alle als Pfad
existieren, sind Startpfade. Billig zuerst: Feste Begriffe werden in einem
Durchlauf vorgeprüft, bevor eine Zeile gezählt wird, und der genaue Lauf
endet beim letzten gefundenen Begriff — der Inhalt wird nicht je Begriff
neu gelesen.

Im Namensmodus erlaubt `--exact` sich überschneidende Glob- oder Regex-Muster,
etwa `'*.txt' --term 'bericht*'`. Nur widersprüchliche wörtliche Namen werden
abgelehnt; ohne Groß-/Kleinschreibung gelten Schreibvarianten desselben Namens.

Belege je Begriff: `--json` ergänzt `terms` — `[{"term": "alpha", "line":
1}, {"term": "beta", "line": 3}]` bei Inhalt, `[{"term": …, "field": …,
"value": …}]` bei Metadaten —, während `line`, `field` und `value` weiter den
ersten Begriff nennen. Die Textausgabe nennt alle Zeilen (`pfad:1,3`) bzw.
alle Felder (`pfad:Keywords: Winter | Title: Alpen`). `--term` verknüpft
weiterhin nur dasselbe Ziel per UND; gemischte Ziele und ODER stehen im
Kriterienbaum zur Verfügung.

## PDF-, DOCX-, ODT-, EPUB-, XLSX- und PPTX-Dokumenttext

Im Suchzielmenü **Dokumenttext** wählen oder `favenio --document-text suchtext ordner` verwenden.
Das liest die PDF-Textebene einschließlich komprimierter Ströme. **Inhalt** / `--content` durchsucht weiterhin Rohbytes.
Beide macOS-Apps enthalten einen lokalen PDFKit-Helfer. Unter macOS findet ihn
die CLI im Bundle, unter `.build/favenio-pdf` oder im PATH. Mit
`FAVENIO_PDF_HELPER` kannst du einen ausführbaren Pfad wählen. Ein leerer Wert
schaltet den Helfer ab. Linux nutzt [Poppler](LINUX.md#vorschau-und-plattformgrenzen),
Windows [PDFium](WINDOWS.md#plattformgrenzen).

Python entscheidet sämtliche Muster und Kriterien. Begriffe können auf verschiedenen Seiten stehen; Inhaltskriterien lassen sich mit Name, Pfad und Fakten kombinieren. Seitenbelege bleiben in Vorschau, begrenztem Nachladen, JSONL- und CSV-Export erhalten. Der PDF-Leser der Plattform bestimmt die Reihenfolge von Text und Spalten. Textlose Seiten lassen sich mit der unten beschriebenen separaten Option `--pdf-ocr` lesen. Verschlüsselte oder nicht lesbare Seiten, textlose Seiten ohne OCR, fehlender Helfer und Grenzen sind ausdrückliche Berichtsgründe, keine vollständig geprüften Negativergebnisse.

Grenzen: 64 MiB PDF/Materialisierung, fünf Sekunden je Dokument, 512 angefragte Seiten, 256 KiB UTF-8 je Seite und 8 MiB extrahierter Text je Dokument; Archivbudgets gelten zusätzlich. Bei ausreichendem Treffer endet das Lesen früh. Siehe [Leser-, Positions- und Helfervertrag](DOCUMENT_TEXT.md).

DOCX benötigt keinen PDF-Helfer. Getrennte Word-Textläufe werden verbunden; Haupttext, Tabellen, verknüpfte Kopf-/Fußzeilen und Fuß-/Endnoten erhalten Teil-/Absatzbelege. Kommentare, gelöschte Änderungen, Feldanweisungen, Notentrenner und Textkästen sind ausgeschlossen; Einfügungen und Feldergebnisse enthalten. XML-Tags und Formatattribute werden nicht durchsucht. Rohinhaltssuche bleibt separat verfügbar.

DOCX-Grenzen: 64 MiB Paket, fünf Sekunden, 64 Textteile, 32768 Absätze, 256 KiB UTF-8 je Absatz und 8 MiB Text insgesamt. ZIP-Katalog, XML und bestehende Archivbudgets sind zusätzlich begrenzt. Fehlende/beschädigte Teile oder erreichte Grenzen bleiben unter Negation unbekannt. Einzelheiten und Belegvertrag: [Dokumenttext](DOCUMENT_TEXT.md).

ODT verbindet Textspans und liest Haupttext-/Tabellenabsätze. Annotationen,
Änderungsaufzeichnungen, Noten, Verzeichnisse und Zeichenobjekte bleiben aus.
EPUB folgt Container, OPF und Spine, verbindet HTML-Inline-Text und löst
Entities auf; Navigation, nicht lineare Zusatzkapitel, Skripte und Stile bleiben
aus. Kapitel-/Absatzbelege bleiben in Vorschau, Navigation, Übergabe und Export
erhalten; CSV ergänzt `documentChapter`. Beide Leser verwenden die Standardbibliothek
und die bestehenden Paket-/Archivgrenzen. [Projektion und Grenzen](DOCUMENT_TEXT.md).

XLSX liest tatsächliche Zellen in der Blattreihenfolge der Arbeitsmappe. Shared
Strings werden bei Verwendung über einen begrenzten Cache aufgelöst; unbenutzte
Strings erzeugen keine Zelltreffer. Inline- und Rich-Text-Läufe werden verbunden.
Formeln tragen nur ausdrücklich beschriftete gespeicherte Ergebnisse bei, die
veraltet sein können. Formeltext bleibt aus, Zahlen bleiben unformatierte
Speicherwerte. Versteckte Blätter/Zellen sind enthalten, Kommentare und Zeichnungen
ausgeschlossen. Die CLI-Textausgabe nennt Blattname und Zelladresse.
Vorschau, Navigation und Exporte erhalten Blattnamen, Zelladressen und Wertarten.
[XLSX-Projektion und Grenzen](DOCUMENT_TEXT.md).

PPTX folgt Präsentationsliste und Folienbeziehungen; Form-/Textkastenläufe und
Tabellenabsätze bleiben mit Folie, gespeicherter Objekt-ID und Absatz belegt.
Tabellen ergänzen Zeile/Spalte. Ausgeblendete Folien sind enthalten; Notizen,
Master-/Layouttexte, Kommentare, Felder, Diagramme und eingebettete
Fremdobjekte bleiben aus. Innerhalb einer Folie gilt XML-Objektreihenfolge;
keine visuelle Leserichtung oder PowerPoint-Berechnung wird versprochen.
64 Folien, 32768 Objekte/Absätze und 131072 Tabellenzellen/-zeilen ergänzen die bestehenden
Paket-/XML-/Textgrenzen. Vorschau, Navigation, Übergabe und Export erhalten die
jeweiligen Lokatoren. Einzelheiten: [Dokumenttext](DOCUMENT_TEXT.md).


Im Suchziel **Dokumenttext** findet **Eingebettete PPTX-Bilder per OCR lesen**
Text in Screenshots auf Folien. In der CLI schaltet
`--document-text --pptx-ocr` diese Suche ein. Die Vorschau kennzeichnet den
erkannten Text mit Folie und Bildobjekt. [PPTX-Bild-OCR](DOCUMENT_TEXT.md#pptx-bild-ocr)

### Lokale Bild-OCR

Im Suchziel **Dokumenttext** unter **Weitere Filter** die Bild-OCR aktivieren
oder `--document-text --ocr` verwenden. Unter macOS liest der Vision-Helfer
deutschen und englischen Text aus Einzelbildern innerhalb der dokumentierten
Grenzen. Linux verwendet Tesseract, Windows die lokale Windows-Texterkennung.
Python prüft die Ergebnisse mit denselben Mustern und Kriterien. OCR ist standardmäßig aus. Vorschau, JSONL und
CSV kennzeichnen erkannten Text und ungefähre Bildregionen. Erkennung kann Text
übersehen oder falsch lesen; negative Inhaltsbedingungen bleiben deshalb unbekannt.
Siehe [OCR](OCR.md).

Scan-PDFs: `--document-text --pdf-ocr` ergänzt ausdrücklich die lokale OCR textloser Seiten. Vorhandene Textebenen werden bevorzugt; Seite und Herkunft bleiben erhalten. Grenzen und unvollständige Originalabdeckung stehen unter [PDF-OCR](PDF_OCR.md). Bild-OCR bleibt eine eigene Option.

## Ordnervergleich

```bash
favenio.py --compare-folders ~/Dokumente/Referenz ~/Dokumente/Kopie --json
```

Diese Einmalaktion vergleicht zwei Verzeichnisbäume anhand ihrer exakten
relativen Pfade einschließlich versteckter Einträge. Reguläre Dateien
gelten bei gleichen Bytes als gleich. Unterschiedliche Größen belegen
einen Unterschied. Übereinstimmende Ordnerpfade gelten als Einträge
als gleich. Ihre Inhalte haben eigene Zeilen. Auch leere Ordner bekommen
eine Zeile. Datumswerte,
Rechte, erweiterte Attribute und Inhalte innerhalb von Archiven gehen
nicht in den Vergleich ein. Symbolische Links, Windows-Junctions und
Spezialdateien werden als Fehler gemeldet, ohne ihre Ziele zu lesen.
Startpfade dürfen keine symbolischen Linkkomponenten und kein `..` enthalten.
Unter macOS und Windows aktiviert `--local-only` die
[Regeln für lokal verfügbare Inhalte](LOCAL_CONTENT.md).

Jedes JSONL-Objekt mit `type: "folderComparison"` und `schemaVersion: 1`
enthält `relativePath` und `relativePathBytes`. Pfade verwenden `/` als
Trennzeichen. Das Base64-Feld erhält die genauen Dateisystembytes von
Pythons `os.fsencode()`, einschließlich für die Anzeige ersetzter Bytes.
`status` ist `equal`, `different`, `leftOnly`, `rightOnly` oder
`error`. `left` und `right` sind bei fehlenden oder unbekannten
Einträgen null. Sonst enthalten sie `kind` (`file`, `directory`,
`symlink` oder `other`) und für Dateien `size` in Bytes. Eine Fehlerzeile
ergänzt `reason` und eine lokalisierte `message`.

Das abschließende Objekt `folderComparisonSummary` enthält
`schemaVersion: 1`, `complete`, `counts` nach Status und die insgesamt
auf beiden Seiten gelesenen `readBytes`. Bei einem Abbruch kommen `reason`
und `message` hinzu. Exit 0 bedeutet vollständige Übereinstimmung,
Exit 1 einen vollständigen Vergleich mit Unterschieden und Exit 2
einen Fehler oder unvollständigen Vergleich. Ohne Abschlussobjekt gilt
der Vergleich als unvollständig.

Der Vergleich schreibt keine Dateien. Es gelten insgesamt höchstens
50.000 gelistete Einträge beider Seiten, 64 Ordnerebenen einschließlich
der Startpfadkomponenten, 16 MiB an ausgegebenen relativen Pfadbytes vor
der Kodierung, 64 GiB an gelesenen Inhaltsbytes beider Seiten und 120
Sekunden. Windows prüft die Zeit zwischen Dateisystemoperationen. Der
Vergleich prüft Änderungen während einzelner Lesevorgänge und Abstiege.
Der gesamte Baum wird am laufenden Dateisystem beobachtet.

## Strukturierte Kriterien

`--criteria-json` oder `--criteria-file` ergänzt einen verschachtelten
UND-/ODER-Baum für Name, Endung, relativen Pfad, Inhalt, Medien-/Finder-Metadaten, Dateigröße,
Zeitpunkte und Bildmaße. Negative Bedingungen
verwandeln unbekannte Werte nicht in Treffer. Vorhandene Suchbegriffe und
Filter gelten zusätzlich per UND; jeder Baum besitzt eigene Musteroptionen.
Ein Baum genügt auch ohne Suchmuster. JSONL-Treffer tragen zusätzlich begrenzte
`criteriaEvidence` mit stabilen Bedingungskennungen. Schema, Beispiele,
Archivwurzelbezug und Grenzen stehen unter [Suchkriterien](CRITERIA.md).
In beiden Apps öffnet **Zusätzliche Kriterien → Bearbeiten…** den grafischen
Editor. `+` ergänzt eine Bedingung, `⌥+` eine Untergruppe; **Gruppe hinzufügen**
bietet denselben Weg. Jede Gruppe wählt UND oder ODER. Änderungen werden mit
**Übernehmen** angewendet; **Abbrechen** erhält den bisherigen Stand.
Der Kern prüft den Baum vor der Übernahme. Die bisherigen Suchbegriffe und
weiteren Filter oben bleiben zusätzlich wirksam. Quick übergibt den vollständigen
Baum samt Trefferauswahl an die Haupt-App. Kriterienvorlagen und -aufzeichnungen
verwenden Format 2; bisherige Dateien bleiben lesbar.

## Finder-Tags und Finder-Kommentare

CLI-Kriterienschema 3 ergänzt `finderTags` und `finderComment`, getrennt von
eingebetteten Medienmetadaten. `--finder-metadata --json` erfasst beide Werte
für passende lokale Dateien und Ordner ohne Spotlight oder exiftool. Fehlende,
unlesbare und geänderte Werte bleiben unter Negation unbekannt. Beide Apps bieten
**Finder-Tag** und **Finder-Kommentar** im Kriterieneditor und Ansichtsfilter.
Unter **Weitere Filter** erfasst **Finder-Eigenschaften erfassen** beide Werte
auch bei einer gewöhnlichen Namenssuche. **Finder-Eigenschaften** unter der Liste
zeigt die erfassten Werte samt Tagfarben; das Kontextmenü des Tabellenkopfs
bietet optionale Tag- und Kommentarspalten. Eine Spalte einzublenden aktiviert
die Erfassung für die nächste Suche. Auswahl und Filter einer aufgezeichneten
Liste verwenden die erfassten Werte.

Finder-Fragen nutzen Kriterienschema 3 und Konfigurationsformat 4; Finder-Vorlagen,
Quick-Übergaben und Aufzeichnungen verwenden Format 5. Erfasste Finder-Werte
brauchen das neue Format auch bei einer reinen Namensfrage. Kombinierte
Kalenderfragen behalten ihre Frage und eingefrorenen Grenzen. Alte Empfänger
werden vor Übernahme der neuen Daten abgewiesen.
Details: [Finder-Eigenschaften](FINDER_METADATA.md).

## Dateigrößen- und Datumsfilter

`--min-size` und `--max-size` vergleichen Dateigrößen in Bytes. Die Grenzen
sind inklusive; `--min-size 0 --max-size 0` findet leere Dateien mit bekannter
Größe. Werte sind ganze nichtnegative Zahlen, optional mit `B`, `KiB`, `MiB`,
`GiB` oder `TiB`: `'2 MiB'` bedeutet 2 × 1024² Bytes. Die Schreibweise der
Einheiten gilt genau; Dezimalwerte und mehrdeutige `KB`/`MB` werden abgelehnt.
Ordner haben für diese Filter keine Dateigröße; `--only dirs` zusammen mit
einer Größengrenze liefert deshalb keine Treffer.

`--modified-from`/`--modified-to` filtern die Änderungszeit,
`--created-from`/`--created-to` die Erstellungszeit. Alle Grenzen sind inklusive
Zeitpunkte, keine ganzen Kalendertage. Eine Obergrenze schließt die ganze
genannte Sekunde ein (ohne Sekunden: die ganze Minute): `--modified-to
2024-01-01T23:59:59Z` behält eine um 23:59:59,7 geänderte Datei; mit
ausdrücklichen Sekundenbruchteilen gilt die Grenze genau. Format:
`YYYY-MM-DDTHH:MM[:SS[.ffffff]]` mit `Z` oder ausdrücklichem `±HH:MM`-Offset,
zum Beispiel `2024-01-01T00:00:00Z` oder `2024-01-01T01:00+01:00`; beide
Werte bezeichnen denselben Zeitpunkt. Ein Datum ohne Uhrzeit und eine Uhrzeit
ohne Zone werden abgelehnt. Bis zu sechs Nachkommastellen der Sekunde sind
erlaubt, auch mit dem macOS-System-Python. Eine Untergrenze über der
Obergrenze ist ein Fehler.

Angefragte Fakten müssen bekannt und gültig sein. ZIP- und TAR-Einträge
liefern Größe und Änderungszeit aus ihrem Katalog, aber keine Erstellungszeit.
Ungültige Katalogdaten bleiben unbekannt und fehlen in der JSON-Ausgabe.
Einzeln komprimierte Einträge und über bsdtar gelesene Einträge nennen im
bisherigen Katalog weder Größe noch Zeitpunkte. Sie erfüllen einen solchen
Filter nicht; Favenio entpackt sie nicht allein zum Ermitteln einer Größe.
Lokale Erstellungszeiten hängen davon ab, ob das Dateisystem sie nennt.
Datumsfilter gelten auch für Ordner mit bekannten Zeitpunkten. Größe oder
Datum eines Containers entscheiden nie über seine Archiv-Einträge: Favenio
steigt weiter in ein erlaubtes Archiv ab und prüft die eigenen Fakten jedes
Eintrags.

Alle gesetzten Filter gelten per UND zusätzlich zum Suchmuster und
zueinander. Sobald ein Größen-, Datums- oder Pixelmaßfilter gesetzt ist, darf
das Muster fehlen; mehrere Startpfade bleiben möglich. `--content` und
`--metadata` brauchen weiterhin ein Muster. Zum Beispiel:

```sh
./favenio.py --min-size '2 MiB' --max-size '10 MiB' ~/Documents
./favenio.py --modified-from 2024-01-01T00:00:00Z '*.pdf' ~/Documents ~/Downloads
```

Dateifakten werden je Objekt einmal für Filter und Trefferausgabe gelesen.
So ausgeschlossene Dateien erreichen weder Bildkopf-, Metadaten- noch
Inhaltsleser; der Archivabstieg bleibt wie beschrieben unabhängig davon.

Kalendercontrols und relative Datumsbereiche (Heute, letzte sieben Kalendertage, dieser Monat) verwenden einen ausdrücklichen Laufzeitpunkt und eine Zeitzone. Vorlagen unterscheiden feste Grenzen von bei jedem neuen Start aufgelösten Bereichen; Berichte und Aufzeichnungen bewahren die verwendeten Grenzen. Siehe [Kalenderbereiche](DATE_RANGES.md).

## Metadaten- und Bildmaßsuche

`--metadata` prüft das Muster gegen eine **kuratierte Liste von Textfeldern**
(Stichwörter, Titel, Beschreibung, Kommentar, Künstler, Album …;
`--list-metadata-fields` gibt sie aus). „Alle Metadaten" taugen nicht als
Suchraum: In einem realen Bestand aus Bildern, PDFs und Audio sind die
häufigsten Felder ICC-Profil-Rauschen, der nutzerrelevante Text steckt in etwa
fünfzehn Feldern. Die Liste ist eine Konstante in `favenio.py` und darf sich
ändern. Gelesen wird über das optionale [`exiftool`](https://exiftool.org)
(`brew install exiftool`) in **einem** Prozess je Suchlauf (`-stay_open`); das
kostet deutlich unter einer Millisekunde je Bild und etwa 60 ms je PDF. Nur
Dateien mit Medienendung gehen an exiftool. Ein Metadatentreffer nennt Feld und
Wert: in der Textausgabe als `pfad:Keywords: Winter`, in JSON als `field` und
`value`. Einträge in Archiven und Ordner können eine Metadatensuche nicht
erfüllen.

Die vier Maßfilter `--min-width`, `--max-width`, `--min-height` und
`--max-height` gelten immer **zusätzlich** (UND) zum Muster, egal in welchem
Modus es läuft — `--metadata Winter --min-width 1000` findet Bilder mit
Stichwort „Winter", die mindestens 1000 px breit sind. Breite und Höhe kommen
aus dem Dateikopf (JPEG, PNG, GIF, BMP, WebP, TIFF; auch in Archiven) ohne
jede Abhängigkeit; nur HEIC, AVIF, RAW und Video fallen auf `exiftool` zurück.
Dateien ohne lesbare Maße erfüllen einen Maßfilter nie. Mit Maßfilter darf das
Muster fehlen (`favenio.py --min-width 3000 ~/Pictures`, auch mit mehreren
Startpfaden); die Suche läuft dann ganz ohne Textkriterium, weshalb
`--content` und `--metadata` — die sagen, wogegen das Muster läuft — eines
brauchen. JSON-Treffer tragen `width` und `height`. Billige Prüfungen laufen
zuerst: Name, dann Dateigröße und Zeitpunkte, dann Maße, Metadaten und Inhalt.
Für die Formate, die der
eingebaute Leser kennt, sieht exiftool deshalb nur Dateien, die den Maßfilter
schon bestanden haben. Bei HEIC, AVIF, RAW und Video wird es früher gefragt —
dort kommen die Maße selbst von exiftool, billiger sind sie nicht zu haben.

## Wie die Inhaltssuche liest

Mit `-c` liest Favenio häppchenweise und hört auf, sobald alle angefragten
Begriffe gefunden sind. Bei
einem festen Suchtext (ohne `-r`, ohne Platzhalter) arbeitet die Suche in zwei
Schritten: erst ein billiger Test, ob der Text überhaupt vorkommt, und nur bei
einem echten Treffer ein zweiter Durchlauf für die Zeilennummer. Das ist rund
**1,4- bis 1,9-mal schneller** als jede Zeile jeder Datei zu prüfen — auch
innerhalb von Archiven — und liefert genau dieselben Treffer und
Zeilennummern.

Drei Punkte, die man dazu wissen sollte:

- Inhalt wird als UTF-8 mit `errors="replace"` gelesen. Deshalb bleiben
  Treffer in teilweise binären Dateien möglich. Weitere Kodierungen sind
  ausdrücklich über `--encoding` wählbar.
- Nicht-UTF-8-Namen (etwa aus einem Latin-1-Tar) bleiben unterscheidbar:
  Textausgabe erhält rohe Bytes, Warnungen maskieren sie, und JSON zeigt U+FFFD
  im Anzeigenamen neben exakten Base64-Identitäten in `archiveMemberBytes`.
  Die Apps verwenden diese Byteidentität für Auswahl und Extraktion.
- Weil das Lesen beim ersten Treffer endet, wird die CRC-Prüfsumme eines
  ZIP-Eintrags **nicht** geprüft — Python prüft sie erst am Ende des Eintrags.
  Ein Treffer ist ein Fund, keine Aussage über die Unversehrtheit des Archivs.
  Dafür ist ein Archivwerkzeug zuständig.
