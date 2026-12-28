"""Prozessvertrag der Schnellsuche mit getrenntem Kriterien- und Steuerkanal."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ENGINE = Path(__file__).resolve().parents[1] / 'favenio.py'


def read_pause(stream):
    records = []
    for line in stream:
        record = json.loads(line)
        records.append(record)
        if record.get('state') == 'paused':
            break
    return records


class WindowsQuickPauseTest(unittest.TestCase):
    def test_quick_pauses_and_resumes_with_optional_criteria_file(self):
        with tempfile.TemporaryDirectory(prefix='Favenio Quick ') as folder:
            scratch = Path(folder)
            root = scratch / 'scope'
            root.mkdir()
            (root / 'needle-small.txt').write_bytes(b'x')
            (root / 'needle-large.txt').write_bytes(b'xxxxx')
            criteria = scratch / 'criteria file.json'
            criteria.write_text(json.dumps({'schemaVersion': 1, 'root': {
                'id': 'size', 'field': 'size', 'operator': 'equals', 'value': '5',
            }}), encoding='utf-8')
            for options, names in [([], {'needle-small.txt', 'needle-large.txt'}),
                                   ([f'--criteria-file={criteria}'], {'needle-large.txt'})]:
                with self.subTest(criteria=bool(options)):
                    args = [sys.executable, '-I', '-B', '-X', 'utf8', '-u', str(ENGINE), '--json',
                            '--json-path-bytes', '--search-report', '--quick-pause-after=0',
                            *options, '--term=needle', '--', str(root)]
                    with ThreadPoolExecutor(1) as reader, subprocess.Popen(
                        args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                        encoding='utf-8',
                    ) as child:
                        try:
                            before = reader.submit(read_pause, child.stdout).result(timeout=10)
                            self.assertEqual([row.get('state') for row in before], ['running', 'paused'])
                            self.assertIsNone(child.poll())
                            output, error = child.communicate(input='1', timeout=10)
                            self.assertEqual(child.returncode, 0, error)
                        finally:
                            if child.poll() is None:
                                child.kill()
                    after = [json.loads(line) for line in output.splitlines()]
                    reports = [row for row in before + after if row['type'] == 'searchReport']
                    self.assertEqual(reports[2]['state'], 'running')
                    self.assertEqual(reports[-1]['state'], 'finished')
                    self.assertEqual(sum(row['state'] == 'paused' for row in reports), 1)
                    self.assertEqual({row['runID'] for row in reports}, {reports[0]['runID']})
                    self.assertEqual({Path(row['hit']['filesystemPath']).name for row in after
                                      if row['type'] == 'hitV2'}, names)
