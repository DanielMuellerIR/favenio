# Hält die Dokumentation am CLI-Vertrag fest.
#
# Die Optionstabellen, Versionsangaben und JSONL-Felder am CLI-Vertrag halten.

import json
import re
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CLI = (REPO / "favenio.py").read_text(encoding="utf-8")
READMES = {
    "README.md": (REPO / "README.md").read_text(encoding="utf-8"),
    "README.de.md": (REPO / "README.de.md").read_text(encoding="utf-8"),
}
CLI_REFERENCES = {
    "README.md": "docs/CLI-REFERENCE.md",
    "README.de.md": "docs/CLI-REFERENCE.de.md",
}
CHANGELOG = (REPO / "CHANGELOG.md").read_text(encoding="utf-8")


def cli_constant(name):
    """Wert einer Konstante aus favenio.py, z. B. __version__."""
    return re.search(r'^%s = "([^"]+)"' % name, CLI, re.M).group(1)


def cli_long_options():
    help_text = subprocess.check_output(
        [sys.executable, str(REPO / "favenio.py"), "--help"], text=True, timeout=10)
    return set(re.findall(r"^  (?:-[a-zA-Z], )?(--[a-z-]+)\b", help_text, re.M)) - {"--help"}


def option_table(text):
    """Der Abschnitt „Optionen"/„Options" bis zur nächsten Überschrift."""
    start = text.index("| Option |")
    rest = text[start:]
    return rest[:rest.index("\n##")]


def table_long_options(text):
    """Die langen Optionen, die eine Optionstabelle wirklich aufführt.

    Zwei Fallstricke, beide echt (Review-Fund 2026-08-20):

    1. Ein Test auf Teilstrings fände `--json` auch in `--extract-json` und
       `--extract` in `--extract-root`. Deshalb werden ganze Backtick-Wörter
       geschnitten: `[a-z-]+` endet von selbst am Leerzeichen oder am
       schließenden Backtick.
    2. Optionen stehen auch in fremden Beschreibungstexten — die Zeile zu
       `--progress` nennt zum Beispiel `--json`. Gezählt wird deshalb nur die
       erste Tabellenspalte, also die eigene Zeile einer Option."""
    options = set()
    for row in option_table(text).splitlines():
        if not row.startswith("|"):
            continue
        first_cell = row.split("|")[1]
        options.update(re.findall(r"`(--[a-z-]+)", first_cell))
    return options


class OptionTableTest(unittest.TestCase):
    def test_every_cli_option_is_documented_in_both_references(self):
        options = set(cli_long_options())
        self.assertIn("--exact", options)       # Sanity: Regex greift noch.
        for readme, name in CLI_REFERENCES.items():
            with self.subTest(reference=name):
                text = (REPO / name).read_text(encoding="utf-8")
                self.assertIn("](%s)" % name, READMES[readme])
                self.assertIn("](../%s)" % readme, text)
                listed = table_long_options(text)
                self.assertEqual(sorted(options - listed), [],
                                 "fehlt in %s" % name)
                # Auch andersherum: Eine Tabelle darf keine Option führen,
                # die es in favenio.py gar nicht (mehr) gibt.
                self.assertEqual(sorted(listed - options), [],
                                 "steht in %s, kennt argparse aber nicht"
                                 % name)


class ReadmeExamplesTest(unittest.TestCase):
    def test_current_source_version_and_windows_download_match(self):
        links = {}
        for name, text in READMES.items():
            self.assertIn(f"**{cli_constant('__version__')}**", text, name)
            links[name] = re.findall(
                r"https://github\.com/DanielMuellerIR/favenio/releases/tag/v[\d.]+", text
            )
            self.assertEqual(len(links[name]), 1, name)
        self.assertEqual(links["README.md"], links["README.de.md"])

    def test_shell_blocks_parse_without_running_commands(self):
        for readme, reference in CLI_REFERENCES.items():
            for name in (readme, reference):
                document = (REPO / name).read_text(encoding="utf-8")
                blocks = re.findall(r"^```(?:bash|sh)\n(.*?)^```$", document, re.M | re.S)
                self.assertTrue(blocks, name)
                for number, block in enumerate(blocks, start=1):
                    with self.subTest(document=name, block=number):
                        result = subprocess.run(
                            ["bash", "-n"], input=block, text=True, capture_output=True, timeout=10
                        )
                        self.assertEqual(result.returncode, 0, result.stderr)


class JsonContractTest(unittest.TestCase):
    """Welche Felder JEDER Treffer trägt, steht im Kern in Search.emit()."""

    ALWAYS = ("path", "type", "isDirectory", "filesystemPath",
              "archiveMembers")

    def test_every_kind_of_hit_really_carries_the_always_fields(self):
        """Prüft echte CLI-Ausgabe für Datei, Ordner, Archiveintrag und
        Ordner im Archiv — ein Feldname im Quelltext wäre kein Nachweis."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "wurzel"
            (root / "ordner").mkdir(parents=True)
            (root / "datei.txt").write_text("x", encoding="utf-8")
            (root / "toter-link").symlink_to(root / "fehlt")
            with zipfile.ZipFile(root / "archiv.zip", "w") as archive:
                archive.writestr("innen/", "")
                archive.writestr("innen/eintrag.txt", "x")
            proc = subprocess.run(
                [sys.executable, str(REPO / "favenio.py"), "--json", "*",
                 str(root)],
                capture_output=True, text=True, check=False, timeout=10)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        records = [json.loads(line) for line in proc.stdout.splitlines()
                   if line.strip()]
        records = [r for r in records if r.get("type") != "progress"]
        for record in records:
            for field in self.ALWAYS:
                with self.subTest(path=record.get("path"), field=field):
                    self.assertIn(field, record)
            self.assertIsInstance(record["isDirectory"], bool)
        # Alle vier Trefferarten sind dabei — sonst prüft der Test weniger,
        # als er verspricht.
        kinds = {(r["type"], r["isDirectory"]) for r in records}
        self.assertEqual(kinds, {("file", False), ("dir", True),
                                 ("member", False), ("member", True)})
        by_name = {Path(record["path"]).name: record for record in records}
        self.assertEqual(by_name["datei.txt"]["size"], 1)
        self.assertEqual(by_name["toter-link"]["type"], "file")
        self.assertNotIn("size", by_name["toter-link"])

    def test_readmes_name_the_always_fields(self):
        for name, text in READMES.items():
            for field in self.ALWAYS:
                with self.subTest(document=name, field=field):
                    self.assertIn("`%s`" % field, text)

class ChangelogTest(unittest.TestCase):
    """`favenio.py::__version__` ist die einzige Versionsquelle, und der
    CHANGELOG ist die einzige Stelle, an der Nutzer nachlesen, was diese
    Version ändert — beide Readmes verlinken ihn. Ohne Kopplung entsteht
    stillschweigend eine Version ohne Eintrag: Der Versionssprung fällt beim
    Bauen auf, der fehlende Eintrag niemandem."""

    def test_newest_entry_matches_version_and_date(self):
        entry = re.search(r"^## (\S+) — (\S+)$", CHANGELOG, re.M)
        self.assertIsNotNone(
            entry, "CHANGELOG.md hat keinen Eintrag der Form "
                   "'## X.Y.Z — JJJJ-MM-TT'")
        version, date = entry.group(1), entry.group(2)
        self.assertEqual(version, cli_constant("__version__"),
                         "oberster CHANGELOG-Eintrag passt nicht zu "
                         "__version__")
        self.assertEqual(date, cli_constant("__date__"),
                         "oberster CHANGELOG-Eintrag passt nicht zu __date__")
        self.assertRegex(date, r"^\d{4}-\d{2}-\d{2}$")


if __name__ == "__main__":
    unittest.main()
