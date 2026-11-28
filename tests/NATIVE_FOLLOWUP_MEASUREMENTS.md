# 7z, ZIP, mehrere Suchbegriffe und XLSX mit Rust

Messung vom 2026-11-28 gegen Favenio 0.71.0 (`b8e413a`) mit jeweiliger
nativer Bibliothek. Sieben abwechselnde, gewertete CLI-Läufe nach einem
Aufwärmlauf. System-Python 3.9.6 auf dem Apple M5, Python 3.12.3 auf
Linux x86-64, warmer Dateicache. Der Benchmark vergleicht Exitcode,
stdout und stderr bytegenau. Die Zeit beginnt beim Prozessstart.

```sh
mkdir -p "$messordner/reference"
git archive b8e413a favenio.py native/content | tar -xf - -C "$messordner/reference"
cargo build --release --locked --manifest-path "$messordner/reference/native/content/Cargo.toml"
cp "$messordner/reference/native/content/target/release/libfavenio_content.$suffix" "$messordner/reference/"
python3 -B tests/benchmark_native_followup.py "$messordner/fixture" \
  "$messordner/reference/favenio.py" "$engine"
```

`messordner` liegt außerhalb des Checkouts, `suffix` ist `dylib` oder `so`.
`engine` bezeichnet die aktuelle Python-CLI neben der geladenen Bibliothek
oder in ihrem App-Bundle. Für einen neuen Bestand braucht der Generator ein
7z-Schreibwerkzeug wie `7z` oder `7zz`. Die Suche selbst nutzt `bsdtar`.

Der Bestand enthält einen rund 64 MiB großen Text jeweils in 7z und ZIP,
Solid- und Nicht-Solid-7z mit je 12 ASCII-Texten à rund 1 MiB plus 8 MiB
teilweise binärem Inhalt, ein ZIP mit 32 Mitgliedern und ein gemischtes ZIP.
Zwei XLSX-Dateien enthalten je 48.000 Zellen, einmal mit direkt gespeicherten
Strings, einmal mit gemeinsamem Stringcache.

| Fall | M5 Suchende, Median [min–max] in ms | Linux Suchende, Median [min–max] in ms |
|---|---:|---:|
| 7z, 64 MiB, spät | 176 [175–182] → 114 [113–118] | 265 [263–269] → 200 [197–204] |
| 7z, 64 MiB, fehlt | 147 [145–148] → 115 [113–116] | 200 [197–205] → 203 [198–209] |
| Solid-7z, mehrere Mitglieder, spät | 368 [362–370] → 354 [353–370] | 568 [562–570] → 559 [549–564] |
| Nicht-Solid-7z, mehrere Mitglieder, spät | 334 [326–356] → 327 [316–334] | 453 [447–461] → 451 [449–457] |
| ZIP, 64 MiB, spät | 158 [157–160] → 91 [90–93] | 222 [218–225] → 181 [179–187] |
| Gemischtes ZIP, fehlt | 114 [111–124] → 110 [109–111] | 203 [202–204] → 205 [204–209] |
| Drei Begriffe, 64 MiB Text, spät | 479 [475–482] → 182 [182–184] | 499 [496–513] → 214 [208–225] |
| XLSX, direkte Strings, spät | 499 [494–526] → 400 [387–425] | 868 [861–885] → 667 [659–672] |
| XLSX, gemeinsame Strings, spät | 584 [578–589] → 481 [473–485] | 1002 [998–1011] → 819 [817–845] |

Beim späten Treffer im großen 7z-Mitglied ging die Zeit bis zum ersten
JSONL-Treffer von 170 auf 108 ms bzw. von 251 auf 188 ms zurück. Beim
Solid-7z mit mehreren Mitgliedern waren es 158 → 144 ms bzw. 247 → 236 ms.
Für Archiv-Mitglieder, die der native Leser prüfen kann, genügt ein
Entpackstrom. Bei einem ungeeigneten Block erhält der Vortest den Rest
desselben Stroms. Erst ein möglicher Treffer außerhalb des kurzen
Wiederverwendungspuffers braucht eine zweite Extraktion. Im 7z-Archiv mit
vielen Mitgliedern kosten die verbleibenden `bsdtar`-Starts je Mitglied Zeit.

Für XLSX zeigte das erste M5-Profil bei 48.000 direkten Zellen rund 301 ms
kumuliert für die Expat-Aufrufe samt Python-Callbacks. Rust sammelt die
Arbeitsblatt-Ereignisse blockweise. Zellprojektion, Stringcache, Quellenprüfung
und Belege verwenden den bestehenden Pfad.

Das separate M5-Profil für einen späten Treffer in rund 8 MiB Unicode-Text
zeigte rund 33 ms in `str.lower()` und 12 ms in NFC-Normalisierung.
Der Blockfilter prüft ASCII. Nicht-ASCII-Blöcke verwenden weiterhin die
Unicode-Regeln des laufenden Python-Interpreters.
