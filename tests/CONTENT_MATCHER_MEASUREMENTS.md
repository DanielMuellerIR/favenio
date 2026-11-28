# Inhaltssuche mit Rust, Messung vom 2026-11-28

Die Ausgangsmessung vor der Änderung verwendete Release `v0.70.2` (`82968b2`)
und den Entwicklungsstand `0.70.3` (`118a2f4`). Beide lieferten dieselbe
Ausgabe auf dem Ausgangsbestand. Beim späten Treffer in 64 MiB ASCII-Text
lagen ihre Median-Gesamtzeiten auf dem M5 bei 458 und 457 ms. Die
abschließende Messung vergleicht `v0.70.2` mit dem paketierten `0.71.0`.

```sh
git show v0.70.2:favenio.py > "$messordner/release.py"
python3 -B tests/benchmark_content.py "$messordner/fixture" \
  "$messordner/release.py" "$engine" --profile-io
```

`messordner` ist ein Ordner außerhalb des Checkouts. `engine` verweist auf
`Favenio.app/Contents/Resources/favenio.py` oder `.build/linux/favenio.py`.
Gemessen wurden sieben frische Prozesse je Variante mit warmem Dateicache,
abwechselnder Reihenfolge und einem ungewerteten Aufwärmlauf. `python3 -u`
entspricht dem Aufruf der Apps. Die Zeit bis zur ersten JSONL-Zeile beginnt
beim Prozessstart. Die Gesamtzeit endet nach dem Prozessende. Der Benchmark
vergleicht Exitcode, stdout und stderr Byte für Byte.

Der Generator erzeugt 2.000 Texte à etwa 4 KiB, einen 64-MiB-Text mit LF,
einen 32-MiB-Text mit CRLF, zwei ZIPs mit je etwa 64 MiB entpacktem Text
(32 Mitglieder bzw. ein großes Mitglied) und je rund 8 MiB Unicode- und
teilweise binäre Daten. Er prüft frühe, späte und fehlende Treffer, 2.000
ausgegebene Treffer, Fundstellenvorschau und reguläre Ausdrücke.

### Gesamtzeit in Millisekunden

Alle Werte sind Mediane. Bei den späten Treffern steht dahinter die Spanne
der sieben Läufe. M5 mit macOS und System-Python 3.9.6. Linux x86-64 mit
Python 3.12.3.

| Fall | M5 vorher → nachher | Linux vorher → nachher |
|---|---:|---:|
| 64 MiB LF, spät | 449,5 [443–454] → 146,3 [144–151] | 470,6 [466–502] → 179,4 [176–193] |
| ZIP mit einem großen Mitglied, spät | 454,8 [450–459] → 155,4 [153–158] | 523,7 [515–534] → 225,0 [221–234] |
| ZIP mit 32 Mitgliedern, spät | 179,1 [177–189] → 135,1 [134–142] | 225,9 [222–240] → 190,7 [187–196] |
| 32 MiB CRLF, spät mit Vorschau | 263,0 [261–269] → 115,7 [114–119] | 304,7 [303–313] → 164,4 [161–166] |
| Regex mit Pflichtliteral, spät | 434,0 [433–454] → 85,1 [84–90] | 424,5 [416–428] → 156,7 [155–161] |
| Regex mit Alternation, spät | 434,3 → 430,9 | 417,8 → 420,2 |
| 64 MiB LF, kein Treffer | 154,9 → 129,1 | 184,8 → 159,9 |
| 64 MiB LF, früh | 71,8 → 72,9 | 136,2 → 138,6 |
| Unicode, spät | 162,1 → 159,1 | 268,6 → 270,0 |
| Teilweise binär, kein Treffer | 106,2 → 106,3 | 195,8 → 197,6 |
| 2.000 kleine Dateien, 2.000 Treffer | 210,6 → 210,6 | 617,1 → 621,3 |
| CLI-Start einschließlich `--version` | 72,1 → 72,9 | 136,7 → 138,1 |

Bis zum ersten Treffer im späten LF-Fall vergingen auf dem M5 444,8 → 140,9 ms
und unter Linux 456,2 → 166,5 ms. Beim späten Treffer im ZIP mit einem großen
Mitglied waren es 449,9 → 149,4 ms bzw. 510,8 → 212,8 ms. Beim frühen Treffer
im großen Text blieben die Werte bei rund 67–68 ms bzw. 123–126 ms.

### Integrationsgrenze

Der erste Versuch übersprang die negativen Zeilen blockweise. Auf dem M5
dauerte der LF-Spättreffer im direkten Vergleich 470 ms in der Referenz,
251 ms mit gebündelter Suche in Python und 189 ms mit Rust einschließlich
Laden der Bibliothek und Übergabe der Blöcke. Die endgültige Fassung nutzt
dieselbe native Suche zusätzlich im Vortest und als Filter für einfache
reguläre Ausdrücke. Python prüft deren tatsächlichen Treffer.

Das Lesen von 64 MiB aus dem Dateicache allein brauchte rund 3 ms auf dem M5
und 7 ms unter Linux. Ein vollständiger ZIP-Durchlauf brauchte rund 8 bzw.
29 ms. Im Profil nach dem Einbau kostete die Dekodierung des ASCII-Spättreffers
insgesamt rund 5 bzw. 10 ms, beide nativen Aufrufpfade einschließlich
Datenübergabe zusammen rund 11 bzw. 13 ms. Das Lesen und Entpacken des
großen ZIP-Mitglieds in beiden Durchläufen kostete rund 18 bzw. 57 ms.
Die gesamte Ausgabe von 2.000 Treffern beanspruchte rund 18 bzw. 44 ms
im Profil. Bei großen ASCII-Dateien fällt der CLI-Prozessstart stark ins
Gewicht, bei großen ZIP-Treffern zusätzlich das wiederholte Entpacken.

Ein separater Versuch ließ den Vortest für einfache ASCII-Suchbegriffe weg.
Beim großen ZIP-Spättreffer unter Linux sank die Gesamtzeit von 230 auf
188 ms (fünf Paare). Ohne Treffer in teilweise binären Daten stieg sie
von 191 auf 358 ms, weil der schnelle Negativtest entfiel. Die Fassung
behält den gemeinsamen zweistufigen Leser für diese Eingaben bei.
