#!/usr/bin/env python3
"""100.000 Treffer: bisheriger Export mit einem großen Puffer gegen Paketexport.

python3 tests/benchmark_export.py --repetitions 3
Ausgabe JSONL: Sekunden, macOS-Spitzenspeicher in Bytes, Main-Verzögerung.
"""
import argparse
import filecmp
import json
from itertools import zip_longest
import tempfile
from pathlib import Path
from swift_test_support import run_probe

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--repetitions', type=int, default=3)
args = parser.parse_args()
if args.repetitions < 1:
    parser.error("--repetitions muss positiv sein")

with tempfile.TemporaryDirectory() as temp:
    for repeat in range(args.repetitions):
        for format_name in ('paths', 'pathsNUL', 'jsonl', 'csv'):
            reports, outputs = {}, {}
            order = ('before', 'after') if repeat % 2 == 0 else ('after', 'before')
            for variant in order:
                destination = Path(temp) / (variant + '.export')
                result = run_probe('export-benchmark', format_name, destination, variant, timeout=130)
                report = json.loads(result.stdout)
                if report['hits'] != 100000 or report['bytes'] != destination.stat().st_size:
                    raise RuntimeError('Unvollständiger Export: ' + variant)
                outputs[variant] = destination
                reports[variant] = dict(report, variant=variant, repeat=repeat + 1)
            if format_name == 'jsonl':
                with outputs['before'].open('rb') as before, outputs['after'].open('rb') as after:
                    count = 0
                    for index, (left, right) in enumerate(zip_longest(before, after)):
                        expected = dict(path=f'/fixture/folder/file-{index}.txt', type='file',
                                        isDirectory=False, size=1000,
                                        filesystemPath=f'/fixture/folder/file-{index}.txt',
                                        archiveMembers=[], modified=1725500000,
                                        created=1725400000)
                        if left is None or right is None or json.loads(left) != expected or json.loads(right) != expected:
                            raise RuntimeError(f'JSONL-Treffer {index} weicht von der Eingabe ab')
                        count += 1
                    if count != 100000:
                        raise RuntimeError(f'Nur {count} JSONL-Treffer')
            elif not filecmp.cmp(outputs['before'], outputs['after'], shallow=False):
                raise RuntimeError('Exportvarianten unterscheiden sich: ' + format_name)
            for variant in order:
                print(json.dumps(dict(reports[variant], equivalent=True)), flush=True)
                outputs[variant].unlink()
