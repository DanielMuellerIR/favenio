"""Gemeinsamen Rust-Kern mit echter Linux-Suche und nativen Pfadbytes prüfen."""
import base64
from concurrent.futures import ThreadPoolExecutor
import json
import os
import runpy
from pathlib import Path
import shutil
import subprocess
import sys
import threading
import tempfile
import time
import unittest
from unittest import mock
import zipfile


class LinuxReaderTests(unittest.TestCase):
    def test_reader_fingerprint_changes_with_effective_ocr_confidence(self):
        helpers = Path(__file__).resolve().parents[1] / "linux" / "helpers"
        with mock.patch.object(sys, "path", [str(helpers), *sys.path]):
            fingerprint = runpy.run_path(str(helpers / "favenio-document"))["reader_fingerprint"]
        parameters = fingerprint.__globals__
        with (
            mock.patch.object(parameters["shutil"], "which", return_value=None),
            mock.patch.dict(parameters, {"tessdata_directory": lambda: None}),
        ):
            before = fingerprint()
            self.assertEqual(fingerprint(), before)
            with mock.patch.dict(parameters, {"OCR_MINIMUM_CONFIDENCE": 0.99}):
                self.assertNotEqual(fingerprint(), before)


class CoreModelTests(unittest.TestCase):
    def setUp(self):
        self.lock = threading.Lock()
        self.launch()
        self.addCleanup(self.close)

    def launch(self, engine=None):
        environment = os.environ.copy()
        environment.setdefault("FAVENIO_LANG", "en")
        if engine is not None:
            environment["FAVENIO_ENGINE"] = str(engine)
        self.process = subprocess.Popen(
            [environment["FAVENIO_CORE_PROBE"]], stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, text=True, env=environment, encoding="utf8",
        )

    def close(self):
        if self.process.stdin.closed:
            return
        self.process.stdin.close()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stdout.close()
        self.assertEqual(self.process.returncode, 0)

    def call(self, **value):
        with self.lock:
            self.process.stdin.write(json.dumps(value, ensure_ascii=False) + "\n")
            self.process.stdin.flush()
            return json.loads(self.process.stdout.readline())

    def parse(self, **changes):
        hit = dict(path='/tmp/Bu\u0308ro.txt', filesystemPath='/tmp/Bu\u0308ro.txt',
                   type='file', archiveMembers=[], isDirectory=False)
        hit.update(changes)
        return self.call(operation='parse', line=json.dumps(hit, ensure_ascii=False))

    def tearDown(self):
        self.call(operation='cleanup')

    def test_original_unicode_identity_is_not_canonicalized(self):
        first = self.parse()['hit']
        second = self.parse(path='/tmp/Büro.txt', filesystemPath='/tmp/Büro.txt')['hit']
        self.assertNotEqual(first['id'], second['id'])
        self.assertEqual(first['name'], 'Bu\u0308ro.txt')

    def test_archive_bytes_disambiguate_identical_display_names(self):
        first = self.parse(type='member', archiveMembers=['bad-�.txt'], archiveMemberBytes=[base64.b64encode(b'bad-\xff.txt').decode()])
        second = self.parse(type='member', archiveMembers=['bad-�.txt'], archiveMemberBytes=[base64.b64encode(b'bad-\xfe.txt').decode()])
        self.assertNotEqual(first['hit']['id'], second['hit']['id'])

    def test_missing_directory_flag_is_rejected(self):
        value = dict(path='/tmp/test', filesystemPath='/tmp/test', type='file', archiveMembers=[])
        self.assertFalse(self.call(operation='parse', line=json.dumps(value))['ok'])

    def test_directory_inside_archive_is_not_openable(self):
        self.assertFalse(self.parse(type='member', archiveMembers=['folder/'], isDirectory=True)['hit']['openable'])

    @unittest.skipUnless(shutil.which("7z") and shutil.which("bsdtar"), "7z und bsdtar benötigt")
    def test_solid_archive_content_preview_and_materialization(self):
        with tempfile.TemporaryDirectory(prefix="favenio-solid-") as directory:
            root = Path(directory)
            source = root / "sources"
            source.mkdir()
            content = "needle first\nneedle next\n"
            for name in ("one.txt", "two.txt"):
                (source / name).write_text(content, encoding="utf-8")
            archive = root / "solid.7z"
            subprocess.run(
                ["7z", "a", "-ms=on", str(archive), "one.txt", "two.txt"],
                cwd=source, check=True, capture_output=True, timeout=15,
            )
            listing = subprocess.check_output(["7z", "l", "-slt", str(archive)], text=True, timeout=10)
            self.assertIn("Solid = +", listing)
            started = self.call(operation="start", pattern="needle", roots=[str(archive)],
                                options=[dict(name="mode", value="content"), dict(name="archives", value="1")],
                                contentPreview=True)
            hits, ending = self.finish(started)
            self.assertEqual(ending["state"], "finished", ending)
            self.assertEqual(len(hits), 2, hits)
            raw = hits[0]["raw"]
            self.assertEqual(self.call(operation="previewStatus", raw=raw)["preview"]["status"], "ready")
            action = self.call(operation="materialize", raw=raw, ephemeral=True)["actionID"]
            load = self.call(operation="loadPreview", raw=raw, queryIndex=0, occurrence=1, context=True)["loadID"]
            materialized = preview = None
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and not (materialized and preview):
                for event in self.call(operation="poll", runID=started["runID"])["events"]:
                    if event.get("actionID") == action:
                        materialized = event
                    if event.get("loadID") == load:
                        preview = event
                time.sleep(0.01)
            self.assertIsNotNone(materialized)
            self.assertEqual(Path(materialized["path"]).read_text(), content)
            self.assertIsNotNone(preview)
            self.assertIn("needle next", json.dumps(preview["preview"], ensure_ascii=False))
            self.call(operation="release", actionID=action)

    def test_python_arguments_preserve_patterns_and_roots(self):
        result = self.call(operation='arguments', pattern='-needle', roots=['/tmp/a b'], options=[dict(name='mode', value='content'), dict(name='term', value='second')])
        self.assertTrue(result['ok'], result)
        self.assertIn('--term=second', result['arguments'])
        self.assertEqual(result['arguments'][-3:], ['--', '-needle', '/tmp/a b'])

    def test_real_stream_and_early_quick_limit(self):
        with tempfile.TemporaryDirectory(prefix='favenio-ffi-') as directory:
            for index in range(40):
                Path(directory, f'needle-{index}.txt').write_text('content needle\n')
            started = self.call(operation='start', pattern='needle', roots=[directory], options=[], quick=True)
            self.assertTrue(started['ok'], started)
            hits, ending = [], None
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and ending is None:
                response = self.call(operation='poll', runID=started['runID'])
                for event in response['events']:
                    hits += event.get('hits', [])
                    if event['kind'] == 'finish':
                        ending = event
                time.sleep(.01)
            self.assertIsNotNone(ending)
            self.assertEqual(len(hits), 20)
            self.assertEqual(ending['state'], 'limitReached')

    def test_distinct_outer_posix_bytes_remain_distinct_in_the_core(self):
        with tempfile.TemporaryDirectory(prefix='favenio-ffi-bytes-') as directory:
            for name in (b'bad-\xff.txt', b'bad-\xfe.txt'):
                with open(os.fsencode(directory) + b'/' + name, 'wb') as handle:
                    handle.write(b'needle')
            started = self.call(operation='start', pattern='bad-', roots=[directory], options=[])
            hits, ending = [], None
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and ending is None:
                for event in self.call(operation='poll', runID=started['runID'])['events']:
                    hits += event.get('hits', [])
                    if event['kind'] == 'finish': ending = event
                time.sleep(.01)
            self.assertEqual(len(hits), 2)
            self.assertEqual(len({hit['id'] for hit in hits}), 2)
            self.assertEqual(len({hit['pathBytes'] for hit in hits}), 2)

    def test_invalid_pixel_input_cannot_start_a_search(self):
        result = self.call(operation='start', pattern='needle', roots=['/tmp'], options=[dict(name='minw', value='-12')])
        self.assertFalse(result['ok'])

    def test_new_run_discards_previous_events(self):
        with tempfile.TemporaryDirectory(prefix='favenio-ffi-') as directory:
            Path(directory, 'first').touch()
            old = self.call(operation='start', pattern='first', roots=[directory], options=[])
            new = self.call(operation='start', pattern='absent', roots=[directory], options=[])
            self.assertNotEqual(old['runID'], new['runID'])
            self.assertEqual(self.call(operation='poll', runID=old['runID'])['events'], [])

    def test_arrival_order_stays_consistent_across_projections_and_pages(self):
        with tempfile.TemporaryDirectory(prefix='favenio-ffi-arrival-') as directory:
            roots = []
            for filename in ('needle-z.txt', 'needle-a.txt', 'needle-m.txt'):
                path = Path(directory, filename)
                path.touch()
                roots.append(str(path))
            started = self.call(operation='start', pattern='needle', roots=roots, options=[])
            hits, ending = self.finish(started)
            self.assertEqual(ending['state'], 'finished')
            self.assertEqual([hit['path'] for hit in hits], roots)
            run = dict(runID=started['runID'], sort='arrival', ascending=False)
            current = self.call(operation='projection', mode='none', **run)
            self.assertTrue(current['arrivalPrefix'])
            self.assertEqual([row['index'] for row in current['rows']], [0, 1, 2])
            page = self.call(operation='page', offset=0, limit=3, **run)
            self.assertEqual([row.get('hit', row)['path'] for row in page['hits']], roots)
            by_name = self.call(operation='projection', runID=started['runID'], mode='none', sort='name')
            self.assertFalse(by_name['arrivalPrefix'])
            self.assertEqual([row['index'] for row in by_name['rows']], [1, 2, 0])
            grouped = self.call(operation='projection', mode='fileExtension', **run)
            self.assertFalse(grouped['arrivalPrefix'])
            self.assertEqual([row['index'] for row in grouped['rows'] if row['kind'] == 'hit'], [0, 1, 2])
            self.call(operation='remove', indices=[1])
            current = self.call(operation='projection', mode='none', **run)
            self.assertFalse(current['arrivalPrefix'])
            self.assertEqual([row['index'] for row in current['rows']], [0, 2])

    def test_sorted_selection_and_export_share_result_indices(self):
        with tempfile.TemporaryDirectory(prefix='favenio-ffi-order-') as directory:
            roots = [str(Path(directory, name)) for name in ('needle-b', 'needle-c', 'needle-a')]
            for name in roots:
                Path(name).touch()
            started = self.call(operation='start', pattern='needle', roots=roots, options=[])
            self.finish(started)
            run = dict(runID=started['runID'], sort='name', ascending=False)
            initial = self.call(operation='projection', **run)
            self.assertEqual([row['index'] for row in initial['rows']], [1, 0, 2])
            self.assertTrue(self.call(operation='remove', indices=[0])['ok'])
            page = self.call(operation='page', offset=0, limit=1, **run)
            self.assertEqual(page['count'], 2)
            self.assertTrue(page['hasMore'])
            self.assertEqual(page['nextOffset'], 1)
            result = self.call(operation='exportCurrent', format='pathsNUL', **run)
            self.assertEqual(base64.b64decode(result['data']), os.fsencode(roots[1]) + b'\0' + os.fsencode(roots[2]) + b'\0')
            invalid = self.call(operation='exportCurrent', format='pathsNUL', indices=['0'], **run)
            self.assertFalse(invalid['ok'], invalid)

    def test_parallel_pages_keep_their_own_sort_order(self):
        with tempfile.TemporaryDirectory(prefix="favenio-ffi-concurrent-") as directory:
            roots = [str(Path(directory, f"needle-{number:02d}.txt")) for number in reversed(range(16))]
            sizes = {path: index for index, path in enumerate(roots, start=1)}
            for path, size in sizes.items():
                Path(path).write_bytes(b"x" * size)
            started = self.call(operation="start", pattern="needle", roots=roots, options=[])
            hits, _ = self.finish(started)
            self.assertEqual([hit["path"] for hit in hits], roots)
            expected_paths = roots.copy()

            def check_page(number):
                ascending = number % 2 == 0
                offset = number % 8
                field = "name" if number % 4 < 2 else "size"
                page = self.call(operation="page", runID=started["runID"], sort=field,
                                 ascending=ascending, offset=offset, limit=5)
                key = sizes.__getitem__ if field == "size" else None
                expected = sorted(expected_paths, key=key, reverse=not ascending)[offset:offset + 5]
                self.assertTrue(page["ok"], page)
                self.assertEqual(page["count"], len(expected_paths))
                self.assertEqual([row.get("hit", row)["path"] for row in page["hits"]], expected)

            with ThreadPoolExecutor(max_workers=4) as workers:
                list(workers.map(check_page, range(24)))
                self.assertTrue(self.call(operation="remove", indices=[0, 7, 15])["ok"])
                expected_paths = [path for index, path in enumerate(roots) if index not in {0, 7, 15}]
                list(workers.map(check_page, range(24)))

    def test_sorted_page_includes_a_later_search_batch(self):
        with tempfile.TemporaryDirectory(prefix="favenio-ffi-later-batch-") as directory:
            root = Path(directory)
            first, later = [str(root / name) for name in ("needle-b", "needle-a")]
            ready = root / "resume"
            engine = root / "fixture.py"
            engine.write_text(
                "import json, time\nfrom pathlib import Path\n"
                "def hit(path):\n"
                "    print(json.dumps(dict(path=path, type='file', isDirectory=False, "
                "filesystemPath=path, archiveMembers=[])), flush=True)\n"
                f"hit({first!r})\n"
                "deadline = time.monotonic() + 10\n"
                f"while not Path({str(ready)!r}).exists():\n"
                "    if time.monotonic() >= deadline: raise SystemExit(2)\n"
                "    time.sleep(.01)\n"
                f"hit({later!r})\n",
                encoding="utf-8",
            )
            self.close()
            self.launch(engine)
            try:
                started = self.call(operation="start", pattern="needle", roots=[directory], options=[])
                self.assertTrue(started["ok"], started)
                parameters = dict(runID=started["runID"], sort="name", ascending=True, offset=0, limit=4)
                deadline = time.monotonic() + 8
                while True:
                    page = self.call(operation="page", **parameters)
                    self.assertTrue(page["ok"], page)
                    if page["count"] or time.monotonic() >= deadline:
                        break
                    time.sleep(.01)
                self.assertEqual([row.get("hit", row)["path"] for row in page["hits"]], [first])
                state = self.call(operation="resultState", **parameters)
                self.assertEqual(state["generation"], page["generation"])
                generation = page["generation"]
                ready.touch()
                deadline = time.monotonic() + 8
                while time.monotonic() < deadline:
                    state = self.call(operation="resultState", **parameters)
                    if state["count"] == 2:
                        break
                    time.sleep(.01)
                self.assertEqual(state["count"], 2, state)
                # Der Kern kennt den neuen Treffer, bevor GTK Poll oder Projektion aufruft.
                self.assertEqual(
                    self.call(operation="page", generation=generation, **(parameters | {"offset": 1})),
                    {"ok": False, "error": "stale"},
                )
                page = self.call(operation="page", **parameters)
                self.assertEqual(page["generation"], state["generation"])
                self.assertEqual(page["count"], 2, page)
                _, ending = self.finish(started)
                self.assertEqual(ending["state"], "finished")
                self.assertEqual([row.get("hit", row)["path"] for row in page["hits"]], [later, first])
            finally:
                self.call(operation="cleanup")

    def finish(self, started):
        self.assertTrue(started['ok'], started)
        hits, ending = [], None
        stop = time.monotonic()+15
        while time.monotonic()<stop and ending is None:
            for event in self.call(operation='poll',runID=started['runID'])['events']:
                hits.extend(event.get('hits',[]))
                if event['kind']=='finish':ending=event
            time.sleep(.005)
        self.assertIsNotNone(ending)
        return hits, ending

    def test_raw_root_recording_group_filter_and_duplicate_roundtrip(self):
        with tempfile.TemporaryDirectory(prefix='favenio-ffi-full-') as directory:
            raw=os.fsencode(directory)+b'/root-\xe2\x82'
            os.mkdir(raw)
            for name in (b'needle-a.\xe2\x82',b'needle-b.\xe2\x82'):
                with open(raw+b'/'+name,'wb') as handle:handle.write(b'equal content')
            display=directory+'/root-��'
            started=self.call(operation='start',pattern='needle',roots=[display],rootBytes=[base64.b64encode(raw).decode()],options=[])
            hits,ending=self.finish(started)
            self.assertEqual(len(hits),2)
            projection=self.call(operation='projection',runID=started['runID'],mode='fileExtension',sort='name')
            self.assertEqual(projection['rows'][0]['count'],2)
            self.assertEqual(projection['rows'][0]['title'], '.��')
            grouped = self.call(operation='projection', runID=started['runID'],
                                mode='folder', sort='name')
            self.assertEqual(grouped['rows'][0]['title'], display)
            capture=self.call(operation='captureRecording',indices=[1])
            self.assertTrue(capture['ok'],capture)
            opened=self.call(operation='openRecording',data=capture['data'])
            self.assertTrue(opened['ok'],opened)
            self.assertEqual(opened['configuration']['rootBytes'],[base64.b64encode(raw).decode()])
            self.assertEqual(opened['hits'][1]['id'],hits[1]['id'])
            check=self.call(operation='duplicates',indices=[0,1]);self.assertTrue(check['ok'],check)
            result=None;stop=time.monotonic()+15
            while time.monotonic()<stop and result is None:
                for event in self.call(operation='poll',runID=opened['runID'])['events']:
                    if event['kind'] in ('duplicateResult','duplicateError'):result=event
                time.sleep(.01)
            self.assertEqual(result['kind'],'duplicateResult',result)
            self.assertEqual(len(result['result']['groups']),1)
            query=json.dumps(dict(schemaVersion=1,root=dict(id='selected',field='name',operator='contains',value='-a')))
            filtered=self.call(operation='filter',criteria=query)
            self.assertTrue(filtered['ok'],filtered)
            result=None;stop=time.monotonic()+10
            while time.monotonic()<stop and result is None:
                for event in self.call(operation='poll',runID=opened['runID'])['events']:
                    if event['kind']=='filtered':result=event
                time.sleep(.01)
            self.assertIsNotNone(result)
            self.assertNotIn('error',result,result)
            projection=self.call(operation='projection',runID=opened['runID'],mode='none',sort='path')
            self.assertEqual(projection['visible'],1,projection)
            arrival=self.call(operation='projection',runID=opened['runID'],mode='none',sort='arrival')
            self.assertEqual(arrival['visible'],1,arrival)
            self.assertFalse(arrival['arrivalPrefix'])
            self.call(operation='resetFilter')
            self.assertEqual(self.call(operation='projection',runID=opened['runID'],mode='none',sort='path')['visible'],2)


    def test_duplicate_comparison_shares_archive_materialization_and_raw_source_guard(self):
        with tempfile.TemporaryDirectory(prefix='favenio-ffi-archive-') as directory:
            raw=os.fsencode(directory)+b'/root-\xff';os.mkdir(raw)
            spool = raw + b'/spool-\xe2\x82'
            os.mkdir(spool)
            self.close()
            with mock.patch.dict(os.environ, {'TMPDIR': os.fsdecode(spool)}):
                self.launch()
            for name in (b'needle-a.txt',b'needle-b.txt'):
                with open(raw+b'/'+name,'wb') as source:source.write(b'identical archive and native content')
            with zipfile.ZipFile(os.fsdecode(raw+b'/bundle.zip'),'w') as archive:
                archive.writestr('needle-in.txt',b'identical archive and native content')
            started=self.call(operation='start',pattern='needle',roots=[raw.decode('utf-8','replace')],rootBytes=[base64.b64encode(raw).decode()],options=[dict(name="archives",value="1")])
            hits,_=self.finish(started);self.assertEqual(len(hits),3)
            archive_hit = next(hit for hit in hits if json.loads(hit['raw'])['hit']['archiveMembers'])
            materialized_request = self.call(operation='materialize', raw=archive_hit['raw'])
            self.assertTrue(materialized_request['ok'], materialized_request)
            materialized = None; stop = time.monotonic() + 15
            while time.monotonic() < stop and materialized is None:
                for event in self.call(operation='poll', runID=started['runID'])['events']:
                    if event['kind'] == 'materialized' and event.get('actionID') == materialized_request['actionID']:
                        materialized = event
                time.sleep(.01)
            self.assertIsNotNone(materialized)
            self.assertNotIn('path', materialized, materialized)
            self.assertIn('pathBytes', materialized, materialized)
            raw_materialized = base64.b64decode(materialized['pathBytes'])
            with open(raw_materialized, 'rb') as extracted:
                self.assertEqual(extracted.read(), b'identical archive and native content')
            self.assertTrue(self.call(operation='release', actionID=materialized_request['actionID'])['ok'])
            self.assertTrue(self.call(operation='duplicates',indices=[0,1,2])['ok'])
            response=None;stop=time.monotonic()+15
            while time.monotonic()<stop and response is None:
                for event in self.call(operation='poll',runID=started['runID'])['events']:
                    if event['kind'] in ('duplicateResult','duplicateError'):response=event
                time.sleep(.01)
            self.assertIsNotNone(response);self.assertEqual(response['kind'],'duplicateResult',response)
            result=response['result'];self.assertTrue(result['complete'],result)
            self.assertEqual(len(result['groups']),1,result)
            self.assertEqual(len(result['groups'][0]['memberIDs']),3,result)
            self.assertTrue(result['groups'][0]['byteVerified'],result)

    def test_platform_requirements_are_not_silently_ignored(self):
        for option in ['finder-metadata','local-only']:
            result=self.call(operation='start',pattern='needle',roots=['/tmp'],options=[dict(name=option,value='1')])
            self.assertFalse(result['ok'])


    def test_clear_discards_the_session_and_file_actions(self):
        with tempfile.TemporaryDirectory(prefix='favenio-clear-') as directory:
            Path(directory, 'needle.txt').write_text('needle', encoding='utf-8')
            started = self.call(operation='start', pattern='needle', roots=[directory], options=[])
            hits, _ = self.finish(started)
            self.assertEqual(len(hits), 1)
            self.assertTrue(self.call(operation='handoff')['ok'])
            self.assertTrue(self.call(operation='captureRecording', indices=[])['ok'])
            pending_clear = self.call(operation='materialize', raw=hits[0]['raw'])
            self.assertTrue(pending_clear['ok'], pending_clear)
            self.assertTrue(self.call(operation='clear')['ok'])
            for operation in ('handoff', 'captureRecording', 'duplicates', 'filter'):
                with self.subTest(operation=operation):
                    self.assertEqual(self.call(operation=operation)['error'],
                                     ('Kein Suchlauf vorhanden.' if os.environ.get("FAVENIO_LANG") == "de"
                                      else 'No search run available.'))
            self.assertEqual(
                self.call(operation='poll', runID=started['runID'])['events'],
                [{'kind': 'materialized', 'actionID': pending_clear['actionID'], 'cancelled': True}],
            )
            self.assertEqual(self.call(operation='poll', runID=started['runID'])['events'], [])
            pending_replace = self.call(operation='materialize', raw=hits[0]['raw'])
            self.assertTrue(pending_replace['ok'], pending_replace)
            again = self.call(operation='start', pattern='needle', roots=[directory], options=[])
            self.assertNotEqual(started['runID'], again['runID'])
            self.assertEqual(
                self.call(operation='poll', runID='')['events'],
                [{'kind': 'materialized', 'actionID': pending_replace['actionID'], 'cancelled': True}],
            )
            self.assertEqual(self.call(operation='poll', runID='')['events'], [])
            self.assertEqual(len(self.finish(again)[0]), 1)

    def test_shared_preview_load_uses_raw_native_path_and_rejects_changed_source(self):
        with tempfile.TemporaryDirectory(prefix='favenio-preview-bytes-') as directory:
            path=os.fsencode(directory)+b'/bad-\xe2\x82'
            with open(path,'wb') as handle:handle.write(b'needle first\nneedle second\n')
            started=self.call(operation='start',pattern='needle',roots=[directory],options=[dict(name='mode',value='content')],contentPreview=True)
            hits,ending=self.finish(started)
            self.assertEqual(len(hits),1)
            loaded=self.call(operation='loadPreview',raw=hits[0]['raw'],queryIndex=0,occurrence=1,context=True)
            self.assertTrue(loaded['ok'],loaded)
            response=None;stop=time.monotonic()+10
            while time.monotonic()<stop and response is None:
                for event in self.call(operation='poll',runID=started['runID'])['events']:
                    if event['kind']=='preview':response=event
                time.sleep(.01)
            self.assertIsNotNone(response)
            self.assertNotIn('error',response,response)
            self.assertIn('second',response['preview']['snippets'][0]['text'])
            with open(path,'wb') as handle:handle.write(b'changed')
            self.assertFalse(self.call(operation='previewStatus',raw=hits[0]['raw'])['ok'])


if __name__ == '__main__':
    unittest.main()
