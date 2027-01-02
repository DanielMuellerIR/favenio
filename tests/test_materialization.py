"""Abbrechbare Materialisierung von Archivtreffern: echte Unterprozesse,
keine App, kein Fenster (Probe: tests/materialization_probe.swift)."""
import json
import shutil
import sys
import tempfile
import textwrap
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from swift_test_support import run_probe  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO))
import favenio  # noqa: E402

# Ein Kern-Ersatz, der die Argumente von --extract-json/--extract-root
# versteht und sich sonst verhält, wie der jeweilige Fall es braucht.
FAKE_CLI_HEAD = textwrap.dedent('''\
    import json, os, sys, tempfile, time
    args = sys.argv[1:]
    root = args[args.index("--extract-root") + 1]
    record = json.loads(args[args.index("--extract-json") + 1])
    def wait_for_file(path):
        deadline = time.monotonic() + 15
        while not os.path.exists(path):
            if time.monotonic() >= deadline:
                raise RuntimeError("Freigabe der Probe fehlt")
            time.sleep(0.001)
    def emit():
        out_dir = tempfile.mkdtemp(prefix="hit-", dir=root)
        path = os.path.join(out_dir, os.path.basename(record["archiveMembers"][-1]))
        with open(path, "w") as handle:
            handle.write("FAKE")
        print(path)
    ''')


@unittest.skipUnless(shutil.which('swiftc'), 'swiftc fehlt')
class MaterializationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix='favenio-mat-test-')
        cls.root = Path(cls.tmp.name)
        cls.archive = cls.root / 'probe.zip'
        with zipfile.ZipFile(cls.archive, 'w') as archive:
            archive.writestr('inner/geheim.txt', 'FAVENIO_PROBE im Zip')
            for index in range(20):
                archive.writestr('member-%d.txt' % index, 'nr %d' % index)
        cls.broken = cls.root / 'kaputt.zip'
        cls.broken.write_bytes(b'PK\x03\x04 abgeschnitten')

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_different_local_policy_cannot_join_an_inflight_extraction(self):
        for local_only in ('true', 'false'):
            with self.subTest(local_only=local_only):
                release = self.root / ('local-policy-' + local_only + '.release')
                cli = self.fake_cli('local-policy-' + local_only, '''
                    wait_for_file(%r)
                    emit()
                    ''' % str(release))
                report = self.run_probe('local-policy', cli, self.archive, 'x.txt', release, local_only)
                self.assertTrue(report['finished'])
                self.assertTrue(report['opposite_synchronous'])
                self.assertEqual(report['opposite']['state'], 'failed')
                self.assertIn(favenio._tr('Zugriffsregel', 'access policy'), report['opposite']['reason'])
                self.assertEqual(report['first']['state'], 'ready')
                self.assertEqual(report['same']['path'], report['first']['path'])
                self.assertEqual(report['callbacks'], 3)

    def test_cache_storage_releases_only_unused_private_materializations(self):
        report = self.run_probe('cache-storage', self.archive)
        for key in ('allocated_measured', 'first_purge', 'active_safe', 'promise_copy_safe',
                    'released_after_lease', 'published_safe'):
            self.assertTrue(report[key], report)

    def test_changed_materialized_leaf_gets_fresh_copy(self):
        report = json.loads(run_probe('materialization', 'leaf-generation', self.archive).stdout)
        self.assertTrue(all(report.values()), report)

    def fake_cli(self, name, body):
        path = self.root / (name + '.py')
        path.write_text(FAKE_CLI_HEAD + textwrap.dedent(body))
        return str(path)

    def run_probe(self, *arguments, timeout=30):
        result = run_probe('materialization', *arguments, timeout=timeout)
        report = json.loads(result.stdout)
        self.assertTrue(report['on_main'])
        root = Path(report['temporary_root'])
        self.assertTrue(root.name.startswith('favenio-probe-'), report)
        for outcome in (report, report.get('first', {}), report.get('second', {})):
            if outcome.get('state') == 'ready':
                self.assertIn(root, Path(outcome['path']).parents)
        return report

    def test_replacing_results_suppresses_old_action_messages_but_escape_reports_cancel(self):
        for mode in ('action-reset', 'action-cancel', 'action-cancel-then-reset'):
            with self.subTest(mode=mode):
                release = self.root / (mode + '.release')
                cli = self.fake_cli(mode, '''
                    wait_for_file(%r)
                    emit()
                    ''' % str(release))
                report = self.run_probe(mode, cli, self.archive, 'x.txt', release)
                self.assertEqual(report['issues'], [favenio._tr('Auspacken abgebrochen.', 'Extraction cancelled.')]
                                 if mode == 'action-cancel' else [])
                self.assertFalse(report['performed'])
                self.assertFalse(report['materializing'])

    def test_synchronous_preview_replacement_clears_the_loading_state(self):
        report = self.run_probe('preview-sync', self.archive, 'inner/geheim.txt')
        self.assertEqual(report['states'], [True, False])
        self.assertFalse(report['materializing'])
        self.assertEqual(report['latest_urls'], [str(self.archive)])
        self.assertEqual(report['stale'], 0)
        self.assertEqual(report['callbacks'], 1)

    def test_open_and_preview_share_one_extracted_file(self):
        report = self.run_probe('same-file', self.archive, 'inner/geheim.txt')
        self.assertEqual(report['state'], 'ready')
        self.assertEqual(report['content'], 'FAVENIO_PROBE im Zip')
        self.assertTrue(report['deferred'])
        # Die zweite Anforderung kommt aus dem Cache: sofort, synchron,
        # dieselbe Datei — die auch knownURL() (Drag-and-drop) nennt.
        self.assertEqual(report['second']['state'], 'ready')
        self.assertEqual(report['second']['path'], report['path'])
        self.assertFalse(report['second_deferred'])
        self.assertEqual(report['known'], report['path'])
        self.assertEqual(report['reentrant_known'], report['path'])

    def test_changed_archive_invalidates_cache_and_rejects_old_preview_generation(self):
        archive = self.root / 'generation.zip'
        with zipfile.ZipFile(archive, 'w') as output:
            output.writestr('source.txt', 'OLD')
        report = self.run_probe('generation', archive, 'source.txt')
        self.assertEqual(report['first_content'], 'OLD')
        self.assertTrue(report['cache_invalidated'])
        self.assertEqual(report['old_bound']['state'], 'failed')
        self.assertEqual(report['second_content'], 'NEW')
        self.assertTrue(report['different_copy'])
        self.assertTrue(report['previous_copy_retained'])

    def test_container_changed_during_extraction_is_not_published(self):
        archive = self.root / 'generation-during.zip'
        archive.write_bytes(b'original container')
        marker = self.root / 'generation-during.marker'
        release = self.root / 'generation-during.release'
        cli = self.fake_cli('generation-during', '''
            open(%r, 'w').close()
            wait_for_file(%r)
            emit()
            ''' % (str(marker), str(release)))
        report = self.run_probe('generation-during', cli, archive, 'source.txt', marker, release)
        self.assertEqual(report['state'], 'failed')
        self.assertIn(favenio._tr('Quelle', 'Source'), report['reason'])
        self.assertTrue(report['cache_empty'])

    def test_trailing_filename_whitespace_survives_extraction_and_cache(self):
        for suffix in (' ', '\t', '\n', '\r', '\r\n', ' \t\n'):
            with self.subTest(suffix=repr(suffix)):
                member = 'inner/note.txt' + suffix
                archive_path = self.root / 'whitespace.zip'
                with zipfile.ZipFile(archive_path, 'w') as archive:
                    archive.writestr(member, b'unchanged bytes')
                report = self.run_probe('same-file', archive_path, member)
                self.assertEqual(report['state'], 'ready', report)
                self.assertEqual(Path(report['path']).name, 'note.txt' + suffix)
                self.assertEqual(report['bytes'], len(b'unchanged bytes'))
                self.assertEqual(report['second']['path'], report['path'])
                self.assertFalse(report['second_deferred'])
                self.assertEqual(report['known'], report['path'])

    def test_successful_core_cannot_publish_a_missing_path(self):
        cli = self.fake_cli('missing-path', '''
            print(os.path.join(root, "missing.txt"))
            ''')
        report = self.run_probe('stderr-flood', cli, self.archive, 'x.txt')
        self.assertEqual(report['state'], 'failed', report)

    def test_start_error_names_the_interpreter(self):
        report = self.run_probe('start-error', self.archive, 'inner/geheim.txt')
        self.assertEqual(report['state'], 'failed')
        self.assertIn(favenio._tr('nicht startbar', 'Could not start'), report['reason'])

    def test_a_broken_archive_reports_the_core_reason(self):
        report = self.run_probe('broken', self.broken, 'inner/geheim.txt')
        self.assertEqual(report['state'], 'failed')
        # Die Fehlerzeile des Kerns, nicht ein pauschales „fehlgeschlagen".
        self.assertIn('kaputt.zip', report['reason'])
        self.assertNotIn(favenio._tr('Status', 'status'), report['reason'])

    def test_a_budget_overrun_reports_the_limit(self):
        report = self.run_probe('budget', self.archive, 'inner/geheim.txt')
        self.assertEqual(report['state'], 'failed')
        self.assertIn(favenio._tr('Einzelgrenze 10', 'per-member limit 10'), report['reason'])

    def test_a_stderr_flood_does_not_stall_the_extraction(self):
        # Eine volle stderr-Pipe hält den Kern an, während wir auf stdout
        # warten. 4096 lange Zeilen überschreiten zusammen 1 MiB.
        cli = self.fake_cli('flood', '''
            for i in range(4096):
                print("favenio: warnung: %d " % i + "x" * 256, file=sys.stderr)
            emit()
            ''')
        report = self.run_probe('stderr-flood', cli, self.archive, 'x.txt')
        self.assertEqual(report['state'], 'ready', report)

    def test_cancel_terminates_the_core(self):
        pid_file = self.root / 'cancel.pid'
        cli = self.fake_cli('slow', '''
            with open(%r, "w") as handle:
                time.sleep(0.2)
                handle.write(str(os.getpid()))
            time.sleep(20)
            emit()
            ''' % str(pid_file))
        report = self.run_probe('cancel', cli, self.archive, 'x.txt', pid_file)
        self.assertTrue(report['started'], report)
        self.assertEqual(report['state'], 'cancelled')
        self.assertLess(report['cancel_seconds'], 2)
        self.assertTrue(report['process_gone'])

    def test_rapid_selection_changes_deliver_only_the_last(self):
        report = self.run_probe('rapid', self.archive, timeout=60)
        self.assertEqual(report['completed'], 20)
        self.assertFalse(report['last_cancelled'])
        self.assertEqual(len(report['last_urls']), 1)
        self.assertTrue(report['last_urls'][0].endswith('member-19.txt'))
        # Alle anderen wurden abgebrochen — kein alter Auftrag legt sich
        # über die letzte Auswahl.
        self.assertEqual(report['cancelled'], 19)

    def test_concurrent_requests_share_one_extraction(self):
        counter = self.root / 'shared.count'
        release = self.root / 'shared.release'
        cli = self.fake_cli('counted', '''
            with open(%r, "a") as handle:
                handle.write("x")
            wait_for_file(%r)
            emit()
            ''' % (str(counter), str(release)))
        report = self.run_probe('shared', cli, self.archive, 'x.txt', release)
        self.assertEqual(report['first']['state'], 'ready')
        self.assertEqual(report['second']['state'], 'ready')
        self.assertEqual(report['first']['path'], report['second']['path'])
        self.assertEqual(counter.read_text(), 'x')

    def test_extractions_run_concurrently_but_capped(self):
        """Eine grosse Auswahl darf nicht Dutzende Kernprozesse starten.

        Jeder Auftrag blockiert in `readDataToEndOfFile()` plus
        `waitUntilExit()`. Ohne Deckel wuchs der GCD-Threadpool bis an
        seine Decke: 200 Eintraege mit einer 3-s-Attrappe waren nach 9,3 s
        fertig (rund 64 gleichzeitig), mit dem echten Kern lief die Spitze
        auf 25 Python-Prozesse. Die Suche nimmt denselben Pool und lieferte
        unter dieser Last ihren ersten Treffer nach 5,19 s statt 0,02 s
        (gemessen 2026-09-10).

        Die Attrappe schreibt je Aufruf EINE Zeile mit Anfang und Ende;
        daraus rechnet der Test die groesste Ueberlappung aus."""
        log = self.root / 'concurrency.log'
        cli = self.fake_cli('concurrency', '''
            begin = time.time()
            time.sleep(0.3)
            with open(%r, "a") as handle:
                handle.write("%%.6f %%.6f\\n" %% (begin, time.time()))
            emit()
            ''' % str(log))
        report = self.run_probe('concurrency', cli, self.archive, '20',
                                timeout=120)
        self.assertEqual(report['done'], 20)
        self.assertEqual(report['ready'], 20)
        spans = [tuple(float(value) for value in line.split())
                 for line in log.read_text().splitlines() if line.strip()]
        self.assertEqual(len(spans), 20)
        # Groesste Zahl gleichzeitig offener Zeitfenster.
        events = sorted([(begin, 1) for begin, _ in spans]
                        + [(end, -1) for _, end in spans])
        running = peak = 0
        for _, delta in events:
            running += delta
            peak = max(peak, running)
        self.assertLessEqual(peak, report['cap'], spans)
        # Und die Nebenlaeufigkeit ist nicht versehentlich ganz weg:
        # 20 Aufrufe zu je 0,3 s in Blöcken von hoechstens `cap`.
        self.assertGreater(peak, 1, spans)

    def test_two_hit_versions_of_the_same_file_share_one_extraction(self):
        """Anzeige und Suchbelege ändern sich, das Objekt dahinter nicht.

        Derselbe Archiv-Eintrag aus einer Namenssuche (`line: nil`) und aus
        einer Inhaltssuche (`line: 12`, dazu Maße und Änderungszeit) ist
        dieselbe Datei. Bis 0.34.14 war der Cache auf den ganzen Hit-Wert
        verschlüsselt: zwei Einträge, zwei Unterprozesse, zwei Temp-Ordner —
        gegen die Zusage, dass gleichzeitige Anforderungen desselben
        Treffers EINEN Unterprozess und dieselbe Datei teilen."""
        counter = self.root / 'variants.count'
        release = self.root / 'variants.release'
        cli = self.fake_cli('counted_variants', '''
            with open(%r, "a") as handle:
                handle.write("x")
            wait_for_file(%r)
            emit()
            ''' % (str(counter), str(release)))
        report = self.run_probe('shared-variants', cli, self.archive, 'x.txt',
                                release)
        self.assertEqual(report['first']['state'], 'ready')
        self.assertEqual(report['second']['state'], 'ready')
        self.assertEqual(report['first']['path'], report['second']['path'])
        self.assertEqual(counter.read_text(), 'x')
        # Und der Zwischenspeicher antwortet danach beiden Fassungen.
        self.assertEqual(report['known_plain'], report['first']['path'])
        self.assertEqual(report['known_with_line'], report['first']['path'])

    def test_cleanup_stops_running_jobs_and_creates_nothing_afterwards(self):
        pid_file = self.root / 'cleanup.pid'
        cli = self.fake_cli('late', '''
            with open(%r, "w") as handle:
                handle.write(str(os.getpid()))
            time.sleep(20)
            emit()
            ''' % str(pid_file))
        report = self.run_probe('cleanup', cli, self.archive, 'x.txt', pid_file)
        self.assertTrue(report['process_gone'])
        self.assertEqual(report['state'], 'cancelled')
        # Der Root ist nach cleanup() weg und kommt durch den späten
        # Auftrag nicht wieder.
        self.assertEqual(report['dirs_after_cleanup'], report['dirs_before'])
        self.assertEqual(report['dirs_end'], report['dirs_before'])

    def test_cancel_and_cleanup_still_apply_before_queued_callbacks_arrive(self):
        for mode in ('late-selection', 'late-cancel', 'late-cleanup',
                     'reentrant-cancel', 'reentrant-cleanup'):
            with self.subTest(mode=mode):
                release = self.root / (mode + '.release')
                cli = self.fake_cli(mode, '''
                    wait_for_file(%r)
                    emit()
                    ''' % str(release))
                report = self.run_probe(mode, cli, self.archive, 'x.txt', release)
                if mode == 'late-selection':
                    self.assertTrue(report['selection_cancelled'], report)
                    self.assertEqual(report['callbacks'], 1)
                    continue
                first = 'cancelled' if mode.startswith('late-') else 'ready'
                second = 'ready' if mode == 'late-cancel' else 'cancelled'
                self.assertEqual(report['first']['state'], first, report)
                self.assertEqual(report['second']['state'], second, report)
                cleanup = mode.endswith('cleanup')
                self.assertEqual(report['cached'], not cleanup, report)
                self.assertEqual(report['file_exists'], not cleanup, report)
                self.assertEqual(report['callbacks'], 3 if mode == 'late-cancel' else 2)
                if mode == 'late-cancel':
                    self.assertTrue(report['cache_synchronous'], report)


if __name__ == '__main__':
    unittest.main()
