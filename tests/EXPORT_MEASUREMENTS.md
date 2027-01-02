# Hintergrundexport: Messung 2026-09-05

Reproduktion im Checkout `f39d984` mit macOS und Swift:
`python3 tests/benchmark_export.py --baseline 5c2243d --repetitions 3`.

macOS/Apple M5, Swift `-O`; 100.000 künstliche Treffer mit Pfad, Größe sowie
Änderungs- und Erstellungszeit, drei frische Prozesse je Format und Variante.
Gemessen wird Serialisieren plus atomarer Dateiaustausch in eine temporäre
Datei. Vorher läuft der unveränderte `exportData`-Serializer auf Main, nachher
über `ExportWriter` auf einer Worker-Queue. Das Dateizeitformat,
CSV-Präfixschutz/BOM, JSONL und beide Pfadformate bleiben unverändert.

`ru_maxrss` bezeichnet unter macOS den Prozess-Spitzenspeicher in Bytes.
Ein Main-RunLoop-Timer mit 5 ms Intervall misst seine größte Verspätung über
sein Sollintervall hinaus. Auch nach dem synchronen Vorher-Export wird der
verspätete Timer einmal bedient, damit die blockierte Zeit nicht fälschlich
als Null erscheint. Die Exportdauer endet beim Schreiben bzw. bei der
Main-Completion des Workers; das anschließende Timer-Nachholen verlängert die
Vorher-Dauer nicht.

Median von jeweils drei Läufen; Main-Verzögerung ist der Median der drei
jeweiligen Maxima:

| Format | Dauer vorher/nachher s | RSS vorher/nachher MiB | Main-Verzögerung vorher/nachher ms |
|---|---|---|---|
| Pfade | 0,00926 / 0,00943 | 60,25 / 60,53 | 4,42 / 0,19 |
| Pfade NUL | 0,00937 / 0,00947 | 60,28 / 60,53 | 4,52 / 0,18 |
| JSONL | 0,276 / 0,302 | 513,16 / 513,67 | 271,30 / 0,98 |
| CSV | 16,576 / 16,779 | 111,20 / 111,95 | 16571,61 / 2,88 |

Der Export wird insgesamt nicht schneller: CSV dauert rund 1 % länger,
JSONL rund 10 %. Die Main-Queue bleibt während dieser Arbeit bedienbar.
JSONL benötigt nach wie vor rund 514 MiB Spitzenspeicher, da Objekte und die
vollständige `Data`-Ausgabe im Speicher entstehen. Der Einzeljob verhindert
mehrere gleichzeitige große Snapshots, begrenzt aber nicht einen einzelnen
Export. Gemessen wurden Worker, Serialisierung und Dateien; keine Sichern-
Dialog-Interaktion oder Finder-Anzeige.

`test_export_writer.py` kompiliert den Produktionskern und prüft alle vier
Formate mit echten Dateien. Die Pfad- und CSV-Bytes stimmen exakt mit dem
unveränderten Serializer überein; JSONL wird wegen variabler Schlüsselreihenfolge
als geordnete Trefferliste verglichen. CSV-BOM/Formelpräfixe, Unicode,
Zeilenumbrüche, unbekannte Größen und Zeitpunkte sind in der Fixture enthalten.
Eine nach Start geänderte Eingabe verändert den Export nicht. Ein zweiter Job
wird abgelehnt; Completion läuft auf Main und gibt den Writer für einen Retry
frei. Fehler beim atomaren Austausch lassen sowohl ein bestehendes Verzeichnis
mit Sentinel als auch eine Datei in einem nicht beschreibbaren Elternordner
unverändert. Seit 2026-09-08 prüft ein steuerbarer Exportauftrag die Ausführung außerhalb
von Main ohne Last- oder Geschwindigkeitsannahme. Main gibt den Auftrag erst
nach Rückkehr von `write` frei; der Auftrag prüft seinen Thread und die
übergebenen Treffer, das Format und das Ziel. Die Completion prüft Main und
die wieder freigegebene Einzeljob-Sperre. Eine temporär synchronisierte
ExportWriter-Kopie scheitert an dieser Probe (Exit -5); Produktionscode besteht.
Die frühere 3.000-Treffer-/0,2-s-/Timer-Prüfung entfällt.
Der Bundle-Selbsttest prüft zusätzlich, dass eine neue Suche und ihr Fehlerstatus
neben einem späteren Exportstatus sichtbar bleiben.

## Serializer-Optimierung 2026-09-08

Reproduktion im Checkout `b91e15e` mit macOS und Swift:
`python3 tests/benchmark_export.py --baseline 87104d1 --repetitions 3`.
Beide Varianten verwenden jetzt den Hintergrundexport; alte Versionen ohne
`ExportWriter` bleiben als synchrone Baseline ausführbar. Die Variantenreihenfolge
wechselt je Wiederholung. Alle Prozesse laufen mit festem Arbeitsverzeichnis und
Frist; nichtpositive Wiederholungszahlen werden vor dem Kompilieren abgelehnt.

Die Messung vergleicht vollständige CSV-/Pfadbytes sowie geordnete JSONL-Objekte
und prüft jeden JSONL-Treffer zusätzlich gegen seine Eingabe. Erst nach erfolgreichem
Vergleich veröffentlicht sie ein Messpaar. Dateilesen und Vergleich liegen außerhalb
der Swift-Zeitmessung und des gemeldeten Prozess-Spitzenspeichers.

Apple M5, Swift `-O`, jeweils 100.000 Treffer wie oben. Drei Wiederholungen,
alle vier Formate gleichwertig; CSV ist bytegleich einschließlich BOM und Zeitstempeln.
CSV verwendet einen lokalen Formatter je Export; JSONL gibt Foundation-Objekte
nach jeder Zeile frei. Die gesamte Ausgabedatei liegt weiterhin im Speicher.

| Format | Lauf | Sekunden vorher | Sekunden nachher | MiB vorher | MiB nachher |
|---|---:|---:|---:|---:|---:|
| jsonl | 1 | 0.316151 | 0.262241 | 514.141 | 66.047 |
| jsonl | 2 | 0.303292 | 0.271757 | 514.016 | 66.328 |
| jsonl | 3 | 0.308894 | 0.266100 | 513.953 | 66.031 |
| csv | 1 | 16.262154 | 0.285445 | 112.547 | 101.203 |
| csv | 2 | 16.004963 | 0.288915 | 112.531 | 101.281 |
| csv | 3 | 15.963054 | 0.292854 | 112.500 | 101.125 |

CSV-Median: 16,005 auf 0,289 Sekunden (rund 55-mal schneller).
JSONL-Median: 0,309 auf 0,266 Sekunden und 514,016 auf 66,047 MiB
Spitzenspeicher (rund 87 % weniger). Einzelne kurze Pfadexportzeiten schwanken;
aus ihnen wird keine Leistungsänderung abgeleitet. Während des ersten Messpaars
lief zeitweise der separate Exporttest; Wiederholungen zwei und drei liefen ohne
weiteren von dieser Kampagne gestarteten Compiler oder Testprozess.

## Paketexport 2026-12-29

Ab 0.77.0 schreibt die Mac-App Gruppen von höchstens 128 Treffern in eine
temporäre Zieldatei. Der anschließende Austausch bleibt atomar. Die
vorherigen Angaben zur vollständigen Ausgabe im RAM beschreiben die damaligen
Versionen. Der Trefferstand selbst bleibt während des Exports im Speicher.

```sh
python3 -B tests/benchmark_export.py --repetitions 3
```

Der Vergleich verwendet denselben optimierten Swift-Build mit 100.000
künstlichen Treffern auf einem Apple M5. Jede Variante startet in einem
frischen Prozess. Die Variante mit einem großen Puffer nutzt die bisherige
Serialisierung. Die Paketvariante nutzt den neuen Dateischreiber. Die
Reihenfolge wechselt pro Wiederholung. Die Tabelle zeigt den Median von
je drei Durchläufen. Alle zwölf Ausgabepaare stimmten überein. Für Pfade
und CSV wurden die Bytes, für JSONL die geordneten Datensätze geprüft.

| Format | Großer Puffer, MiB RSS | Pakete, MiB RSS | Großer Puffer, s | Pakete, s |
|---|---:|---:|---:|---:|
| Pfade | 264,31 | 68,70 | 0,274 | 0,269 |
| Pfade mit NUL | 264,27 | 68,84 | 0,273 | 0,265 |
| JSONL | 291,34 | 69,39 | 0,488 | 0,497 |
| CSV | 288,55 | 69,52 | 0,556 | 0,594 |

RSS ist hier der Spitzenwert des Testprozesses einschließlich der
Eingabedaten. Die Messung erfasst weder den Speicher anderer Prozesse noch
die gesamte geöffnete Anwendung. Bei JSONL und CSV nahm die Laufzeit leicht zu.
