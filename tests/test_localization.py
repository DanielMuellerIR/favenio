"""Sprachwahl, reale Ausgaben und typische unübersetzte UI-Texte."""
import ast
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import favenio

GERMAN = re.compile(
    r'[äöüß„]|\b(?:abbrechen|anzeigen|ausgewählt|bedingung|datei(?:en)?|dateisuche|'
    r'dubletten|fehler|gefunden|keine?|konnte|nicht|oder|ordner|pfad|speichern|'
    r'suche[n]?|suchbericht|suchlauf|treffer|unbekannt|und|verzeichnis|warnung|wird)\b',
    re.I,
)


def python_literals(source):
    """Python kennt mehrzeilige Literale, f-Strings und implizite Verkettung."""
    tree = ast.parse(source)
    skip = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            if ast.get_docstring(node) is not None:
                skip.add(node.body[0])
        elif isinstance(node, ast.Call) and getattr(node.func, 'id', '') == '_tr' and node.args:
            skip.add(node.args[0])
        elif isinstance(node, (ast.If, ast.IfExp)) and '_is_german()' in ast.unparse(node.test):
            skip.update(node.body if isinstance(node, ast.If) else [node.body])
        elif isinstance(node, ast.Assign):
            for target in node.targets:
                if getattr(target, 'attr', '') == '__doc__':
                    skip.add(node.value)
                if getattr(target, 'id', '') in ('REPORT_REASONS', 'MESSAGES'):
                    for pair in node.value.values:
                        # Der Ordnervergleich verwendet einige bereits
                        # geprüfte Meldungspaare der Dublettenprüfung erneut.
                        # Verweise bleiben im normalen AST-Durchlauf sichtbar.
                        if isinstance(pair, ast.Tuple) and len(pair.elts) >= 2:
                            skip.add(pair.elts[-2])

    def visit(node):
        if node in skip:
            return
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            yield node.lineno, re.sub(r'(?m)^Comment\[de\]=.*$', '', node.value)
        for child in ast.iter_child_nodes(node):
            yield from visit(child)
    yield from visit(tree)


# Nur eigene Texte untersuchen. Kommentare und die deutschen Zweige bleiben
# außen vor, auch bei mehrzeiligen Aufrufen und verschachtelten Formatierungen.
TOKEN = re.compile(
    r"'(?:\\.|[^'\\])'|"
    r'//[^\n]*|/\*.*?\*/|"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|'
    r'\btr\s*\(|\bif\s+(?:is_german\(\)|L10n\.isGerman)\s*\{|'
    r'L10n\.isGerman\s*\?|[(){}\[\],:]',
    re.S,
)


def native_literals(source):
    source = re.sub(r'(?ms)^#\[cfg\(test\)\]\s*mod tests \{.*?^\}', '', source)
    # GTK übergibt die beiden Titel aus den gemeinsamen Feld- und
    # Spaltentabellen später als tr(de, en). Nur diese Typen von
    # Übersetzungspaaren wie tr-Aufrufe lesen. Englisch bleibt prüfbar.
    def localized_table(match):
        return re.sub(r'(\(\s*"[^"\n]+"\s*,\s*)\((?="[^"\n]+"\s*,\s*"[^"\n]+"\))',
                      r'\1tr(', match.group())
    source = re.sub(r'(?ms)^pub\(super\) const (?:COLUMNS|FIELDS): [^\n]*?= &?\[.*?^\];',
                    localized_table, source)
    depth = 0
    ignored = []
    for token in TOKEN.finditer(source):
        value = token.group()
        if value.startswith(('/', "'")):
            continue
        if value.startswith('"'):
            if not ignored and GERMAN.search(value):
                yield source.count('\n', 0, token.start()) + 1, value
        elif value in (',', ':', '}'):
            if ignored and ignored[-1] == (depth, value):
                ignored.pop()
            if value == '}':
                depth -= 1
        elif value in (']', ')'):
            depth -= 1
        elif value.endswith('?'):
            ignored.append((depth, ':'))
        else:
            depth += 1
            if value.startswith('tr'):
                ignored.append((depth, ','))
            elif value.startswith('if'):
                ignored.append((depth, '}'))


class LocalizationTest(unittest.TestCase):
    def cli(self, lang, *args, status=0):
        env = dict(os.environ, FAVENIO_LANG=lang, LANGUAGE='en' if lang == 'de' else 'de')
        result = subprocess.run([sys.executable, '-B', str(ROOT / 'favenio.py'), *args],
                                text=True, capture_output=True, timeout=20, env=env)
        self.assertEqual(result.returncode, status, result.stderr)
        return result

    def test_language_precedence_and_fallback(self):
        for env, expected in [
            ({}, False), ({'LANG': 'de_AT.UTF-8'}, True),
            ({'LANG': 'de', 'LC_MESSAGES': 'C.UTF-8'}, False),
            ({'LC_MESSAGES': 'en', 'LC_ALL': 'de_CH'}, True),
            ({'LC_ALL': 'de', 'LANGUAGE': 'fr:de'}, False),
            ({'LANGUAGE': 'de-CH:en', 'FAVENIO_LANG': 'invalid'}, True),
            ({'LANGUAGE': 'de', 'FAVENIO_LANG': 'en'}, False),
            ({'LANGUAGE': ':en', 'LC_ALL': 'de_AT'}, True),
            ({'LANGUAGE': 'de :en', 'LANG': 'en'}, True),
            ({'FAVENIO_LANG': '-de', 'LANG': 'en'}, False),
        ]:
            with self.subTest(env=env), patch.dict(os.environ, env, clear=True):
                self.assertEqual(favenio._is_german(), expected)

    def test_help_and_validation(self):
        for lang, help_text, error in [
            ('en', 'Indexless file search', 'favenio: error: --search-report requires --json'),
            ('de', 'Dateisuche ohne Index', 'favenio: fehler: --search-report braucht --json'),
        ]:
            with self.subTest(lang=lang):
                help_result = self.cli(lang, '--help')
                self.assertIn(help_text, help_result.stdout)
                self.assertEqual(help_result.stderr, '')
                failure = self.cli(lang, '--search-report', 'needle', status=2)
                self.assertEqual(failure.stdout, '')
                self.assertIn(error, failure.stderr)
                if lang == 'en':
                    self.assertNotRegex(help_result.stdout + failure.stderr, GERMAN)

    def test_parser_diagnostics(self):
        for args, de, en in [
            (['--unknown'], 'Unbekannte Argumente', 'unrecognized arguments'),
            (['--term'], 'erwartet einen Wert', 'expected one argument'),
            (['--only', 'invalid'], 'ungültige Auswahl', 'invalid choice'),
            (['--max-depth', 'abc'], 'ungültiger Wert', 'invalid'),
        ]:
            for lang, expected in [('de', de), ('en', en)]:
                with self.subTest(lang=lang, args=args):
                    message = self.cli(lang, *args, status=2).stderr.splitlines()[-1]
                    self.assertIn(expected, message)
                    self.assertIn(args[0], message)

        invalid = 'a (choose from b)'
        message = self.cli('de', '--only', invalid, status=2).stderr.splitlines()[-1]
        self.assertIn(repr(invalid) + ' (zulässig:', message)

    def test_warning_and_report(self):
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, 'broken.zip').write_bytes(b'PK\x03\x04bad')
            for lang, prefix, label in [('en', 'warning', 'Damaged archive'),
                                        ('de', 'warnung', 'Beschädigtes Archiv')]:
                with self.subTest(lang=lang):
                    result = self.cli(lang, '--json', '--search-report', '--content', '--',
                                      'needle', folder, status=1)
                    self.assertTrue(result.stderr.startswith(f'favenio: {prefix}: '), result.stderr)
                    report = json.loads(result.stdout.splitlines()[-1])
                    self.assertEqual(report['type'], 'searchReport')
                    self.assertEqual(report['state'], 'finished')
                    reason, = report['reasons']
                    self.assertEqual((reason['id'], reason['label']), ('damagedArchive', label))
                    if lang == 'en':
                        self.assertNotRegex(result.stderr.replace(folder, '') + reason['label'], GERMAN)

    def test_all_report_reasons(self):
        for key, (category, de, en) in favenio.REPORT_REASONS.items():
            with self.subTest(reason=key):
                self.assertTrue(de and en)
                self.assertNotEqual(de, en)
                self.assertNotRegex(en, GERMAN)
                for lang, label in [('en', en), ('de', de)]:
                    with patch.dict(os.environ, FAVENIO_LANG=lang):
                        report = favenio.SearchReport({})
                        report.record(key)
                        reason, = report.snapshot('finished')['reasons']
                        self.assertEqual((reason['category'], reason['label']), (category, label))

    @unittest.skipUnless(sys.platform == 'darwin' and (ROOT / 'Favenio.app').is_dir(),
                         'Benötigt den macOS-Build')
    def test_bundles(self):
        for name in ('Favenio', 'FavenioQuick'):
            contents = ROOT / (name + '.app') / 'Contents'
            info = plistlib.loads((contents / 'Info.plist').read_bytes())
            self.assertEqual(info['CFBundleDevelopmentRegion'], 'en')
            self.assertEqual(set(info['CFBundleLocalizations']), {'en', 'de'})
            for lang in ('de', 'en'):
                strings = contents / 'Resources' / (lang + '.lproj') / 'InfoPlist.strings'
                data = subprocess.check_output(['plutil', '-convert', 'xml1', '-o', '-', str(strings)], timeout=5)
                values = plistlib.loads(data)
                self.assertIn('asks Finder' if lang == 'en' else 'fragt den Finder',
                              values['NSAppleEventsUsageDescription'])
                self.assertTrue(values['CFBundleDisplayName'])
                if lang == 'en':
                    self.assertNotRegex(' '.join(values.values()), GERMAN)

    def test_gtk_table_checks_the_english_title(self):
        table = ('pub(super) const COLUMNS: &[(&str, (&str, &str), i32)] = &[\n'
                 '    ("folder", ("Pfad", "Path"), 310),\n'
                 '    ("size", ("Größe", "Größe"), 85),\n];')
        self.assertEqual(list(native_literals(table)), [(3, '"Größe"')])

    def test_source_strings(self):
        files = [ROOT / 'favenio.py', ROOT / 'tools/search-recording.py']
        for directory in ('common', 'gui', 'quick', 'control'):
            files.extend(p for p in (ROOT / directory).glob('*.swift') if not p.name.endswith('SelfTest.swift'))
        for directory in ('core/src', 'linux/src'):
            files.extend((ROOT / directory).rglob('*.rs'))
        files.extend([ROOT / 'linux/install.py', ROOT / 'linux/uninstall.py'])
        for directory in ('linux/update', 'linux/integration', 'linux/helpers'):
            files.extend((ROOT / directory).glob('*.py'))
        files.extend((ROOT / 'linux/helpers').glob('favenio-*'))
        # Eingangsformate beider Sprachen werden unabhängig von der UI erkannt.
        accepted = {
            'ContentPreviewLoad.swift': {'"Quelle verändert. Bitte neu suchen."'},
            # Nur der zweisprachige Diagnosekopf ist Eingabe, nicht die angezeigte Meldung.
            'CriteriaEditor.swift': {r'"\b(?i:Bedingung|condition) [A-Za-z0-9_-]{1,64}:"'},
            'hits_ffi.rs': {'"Suchbericht:"'},
            'process.rs': {'"favenio: warnung: "', '"favenio: fehler: "'},
            'results.rs': {'"Größe"', '"Pfad"', '"Änderungsdatum"', '"Erstellungsdatum"', '"Maße"'},
        }
        leaks = []
        for path in sorted(files):
            source = path.read_text(encoding='utf-8')
            scan = native_literals if path.suffix in ('.swift', '.rs') else python_literals
            if scan is native_literals:
                # Ein unerkannter Stringbegrenzer darf den Rest einer Datei
                # nicht lautlos von der Prüfung ausschließen.
                marker = '"Fehler am Dateiende"'
                self.assertIn(marker, [v for _, v in scan(source + '\n' + marker)], path)
            for line, value in scan(source):
                if GERMAN.search(value) and value not in accepted.get(path.name, ()):
                    leaks.append(f'{path.relative_to(ROOT)}:{line}: {value[:100]}')
        self.assertFalse(leaks, '\n' + '\n'.join(leaks))
