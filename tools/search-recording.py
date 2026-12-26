#!/usr/bin/env python3
"""Begrenzte Suchstände sichern, sichtbar öffnen oder ausdrücklich neu suchen."""
import argparse
import base64
import json
import os
from pathlib import Path
import stat
import sys
import subprocess
import tempfile
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from favenio import _tr

MAX_BYTES = 262144


def unique_json_object(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            raise ValueError(_tr('Doppelte JSON-Felder sind in Aufzeichnungen nicht zulässig.', 'Duplicate JSON fields are not allowed in recordings.'))
        value[key] = item
    return value


def configuration_key(value):
    if not isinstance(value, dict):
        raise ValueError(_tr('Ungültige Suchkonfiguration.', 'Invalid search configuration.'))
    if set(value) == {'pattern', 'root', 'options'} and isinstance(value['root'], str):
        roots = [value['root']]
    elif (set(value).difference({'rootBytes'} if value.get('schemaVersion') in (8, 9) else set()) == {'schemaVersion', 'pattern', 'roots', 'options'}
          and type(value['schemaVersion']) is int and value['schemaVersion'] in (2, 3, 4, 5, 6, 7, 8, 9)
          and isinstance(value['roots'], list) and 1 <= len(value['roots']) <= 16
          and all(isinstance(root, str) and len(root.encode('utf-8')) <= 4096 for root in value['roots'])
          and sum(len(root.encode('utf-8')) for root in value['roots']) <= 65536):
        roots = value['roots']
    else:
        raise ValueError(_tr('Unbekannte Suchkonfiguration.', 'Unknown search configuration.'))
    raw_roots = roots
    if value.get('schemaVersion') == 8 or 'rootBytes' in value:
        values = value.get('rootBytes')
        if not isinstance(values, list) or len(values) != len(roots):
            raise ValueError(_tr('POSIX-Suchwurzeln fehlen.', 'Missing POSIX search roots.'))
        raw_roots = [base64.b64decode(raw, validate=True) for raw in values]
        if any(not raw.startswith(b'/') or b'\0' in raw or len(raw) > 4096 or raw.decode('utf8', 'replace') != path or base64.b64encode(raw).decode() != encoded for raw, path, encoded in zip(raw_roots, roots, values)):
            raise ValueError(_tr('Ungültige POSIX-Suchwurzeln.', 'Invalid POSIX search roots.'))
    if (not all(root.startswith('/') and '\0' not in root for root in roots)
            or len(set(raw_roots)) != len(roots)
            or not isinstance(value['pattern'], str) or not isinstance(value['options'], list)):
        raise ValueError(_tr('Ungültige Suchbereiche.', 'Invalid search scopes.'))
    return value['pattern'], raw_roots, value['options']


def read_regular(path, limit):
    descriptor = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    with os.fdopen(descriptor, 'rb') as source:
        if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
            raise ValueError(_tr('Eingabe muss eine reguläre Datei sein.', 'Input must be a regular file.'))
        data = source.read(limit + 1)
    if len(data) > limit:
        raise ValueError(_tr('Eingabe überschreitet die Größenbegrenzung.', 'Input exceeds the size limit.'))
    return data


def read_recording(path):
    data = read_regular(path, MAX_BYTES)
    value = json.loads(data, object_pairs_hook=unique_json_object)
    if isinstance(value, dict) and 'recording' not in value and 'actions' not in value:
        required = {'schemaVersion', 'configuration', 'runID', 'startedAt', 'capturedAt',
                    'state', 'warningCount', 'hits', 'selection'}
        if (required <= value.keys() and type(value['schemaVersion']) is int
                and 1 <= value['schemaVersion'] <= 10 and len(data) <= 196608
                and isinstance(value['hits'], list) and isinstance(value['selection'], list)):
            configuration_key(value['configuration'])
            value = dict(schemaVersion=1, recording=value, actions=[])
    if (not isinstance(value, dict) or set(value) != {'schemaVersion', 'recording', 'actions'}
            or type(value['schemaVersion']) is not int or value['schemaVersion'] != 1
            or not isinstance(value['recording'], dict) or not isinstance(value['actions'], list)
            or len(value['actions']) > 32):
        raise ValueError(_tr('Ungültiges Aufnahmeformat.', 'Invalid recording format.'))
    for action in value['actions']:
        if (not isinstance(action, dict) or set(action) != {'operation', 'identity'}
                or action['operation'] not in ('select', 'handoff')
                or not isinstance(action['identity'], dict)):
            raise ValueError(_tr('Unzulässige Aufnahmeaktion.', 'Invalid recording action.'))
    return value


def save_recording(path, value):
    data = json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf8')
    if len(data) > MAX_BYTES:
        raise ValueError(_tr('Aufzeichnung überschreitet 262.144 Byte.', 'Recording exceeds 262,144 bytes.'))
    # Nur die ausdrücklich benannte Datei ersetzen; bei Fehler bleibt ihr alter Stand.
    descriptor, temporary = tempfile.mkstemp(prefix='.favenio-recording-', dir=path.parent)
    try:
        with os.fdopen(descriptor, 'wb') as target:
            target.write(data)
            target.flush()
            os.fsync(target.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


class Controller:
    def __init__(self, helper):
        self.helper = helper
        self.binding = {}
        caps = self.send('capabilities')
        self.binding = {key: caps[key] for key in ('runtimeID', 'windowID')}
        self.capabilities = caps['capabilities']
        if not set(self.recording_versions()).intersection(range(1, 11)):
            raise ValueError(_tr('Favenio unterstützt das Aufnahmeformat nicht.', 'Favenio does not support this recording format.'))

    def recording_versions(self):
        return [value for value in self.capabilities.get('recordingSchemaVersions', [self.capabilities.get('recordingSchemaVersion')]) if type(value) is int]

    def supports_capability(self, key):
        value = self.capabilities.get(key)
        return type(value) is int and value == 1

    def require_configuration(self, configuration, historical=False):
        configuration_key(configuration)
        version = configuration.get('schemaVersion', 1)
        if not any(type(value) is int and value == version for value in self.capabilities.get('configurationSchemaVersions', [1])):
            raise ValueError(_tr(f'Favenio unterstützt Konfigurationsformat {version} nicht; gemeinsam aktualisieren.', f'Favenio does not support configuration format {version}. Update both components together.'))
        if historical and self.supports_capability('portableRecordingSchemaVersion'):
            return
        for option in configuration['options']:
            if option['name'] == 'pptx-ocr' and option['value'] == '1' and not self.supports_capability('pptxOCRSchemaVersion'):
                raise ValueError(_tr('Favenio unterstützt PPTX-Bild-OCR nicht; gemeinsam aktualisieren.', 'Favenio does not support PPTX image OCR. Update both components together.'))
            if option['name'] == 'pdf-ocr' and option['value'] == '1' and not self.supports_capability('pdfOCRSchemaVersion'):
                raise ValueError(_tr('Favenio unterstützt PDF-OCR nicht; gemeinsam aktualisieren.', 'Favenio does not support PDF OCR. Update both components together.'))
            if option['name'] == 'ocr' and option['value'] == '1' and not self.supports_capability('ocrSchemaVersion'):
                raise ValueError(_tr('Favenio unterstützt OCR nicht; gemeinsam aktualisieren.', 'Favenio does not support OCR. Update both components together.'))
            if option['name'] == 'local-only' and option['value'] == '1' and not self.supports_capability('localContentSchemaVersion'):
                raise ValueError(_tr('Favenio unterstützt lokale Inhalte nicht; gemeinsam aktualisieren.', 'Favenio does not support local content. Update both components together.'))
            if option['name'] == 'finder-metadata' and option['value'] == '1':
                if not self.supports_capability('finderMetadataSchemaVersion'):
                    raise ValueError(_tr('Favenio unterstützt Finder-Eigenschaften nicht; gemeinsam aktualisieren.', 'Favenio does not support Finder properties. Update both components together.'))
            if option['name'] == 'criteria':
                criteria = json.loads(option['value'], object_pairs_hook=unique_json_object)
                schema = criteria['schemaVersion']
                if type(schema) is not int or not any(type(value) is int and value == schema for value in self.capabilities.get('criteriaSchemaVersions', [self.capabilities.get('criteriaSchemaVersion', 1)])):
                    raise ValueError(_tr(f'Favenio unterstützt Kriterienschema {schema} nicht; gemeinsam aktualisieren.', f'Favenio does not support criteria schema {schema}. Update both components together.'))
                if schema == 3 and not self.supports_capability('finderMetadataSchemaVersion'):
                    raise ValueError(_tr('Favenio unterstützt Finder-Eigenschaften nicht; gemeinsam aktualisieren.', 'Favenio does not support Finder properties. Update both components together.'))
                pending = [criteria['root']]
                count = 0
                while pending:
                    node = pending.pop()
                    count += 1
                    if count > 256 or not isinstance(node, dict):
                        raise ValueError(_tr('Ungültiger oder zu großer Kriterienbaum.', 'Invalid or oversized criteria tree.'))
                    if node.get('field') in ('modified', 'created') and isinstance(node.get('value'), dict):
                        if not self.supports_capability('dateRangeSchemaVersion'):
                            raise ValueError(_tr('Favenio unterstützt Kalenderbereiche nicht; gemeinsam aktualisieren.', 'Favenio does not support calendar ranges. Update both components together.'))
                    pending.extend(node.get('children', []))
            if option['name'] == 'date-ranges' and not self.supports_capability('dateRangeSchemaVersion'):
                raise ValueError(_tr('Favenio unterstützt Kalenderbereiche nicht; gemeinsam aktualisieren.', 'Favenio does not support calendar ranges. Update both components together.'))

    def require_recording(self, recording):
        if type(recording.get('schemaVersion')) is not int or recording['schemaVersion'] not in self.recording_versions():
            raise ValueError(_tr('Favenio unterstützt dieses Aufnahmeformat nicht; gemeinsam aktualisieren.', 'Favenio does not support this recording format. Update both components together.'))
        self.require_configuration(recording['configuration'], historical=True)
        if recording['schemaVersion'] == 10 and not self.supports_capability('pptxOCRSchemaVersion'):
            raise ValueError(_tr('Favenio unterstützt PPTX-Bild-OCR nicht; gemeinsam aktualisieren.', 'Favenio does not support PPTX image OCR. Update both components together.'))
        if recording['schemaVersion'] == 8 and not self.supports_capability('pdfOCRSchemaVersion'):
            raise ValueError(_tr('Favenio unterstützt PDF-OCR nicht; gemeinsam aktualisieren.', 'Favenio does not support PDF OCR. Update both components together.'))
        if any(option['name'] == 'ocr' and option['value'] == '1' for option in recording['configuration']['options']) and not self.supports_capability('ocrSchemaVersion'):
            raise ValueError(_tr('Favenio unterstützt OCR nicht; gemeinsam aktualisieren.', 'Favenio does not support OCR. Update both components together.'))
        if any(option['name'] == 'local-only' and option['value'] == '1' for option in recording['configuration']['options']) and not self.supports_capability('localContentSchemaVersion') and not self.supports_capability('portableRecordingSchemaVersion'):
            raise ValueError(_tr('Favenio unterstützt lokale Inhalte nicht; gemeinsam aktualisieren.', 'Favenio does not support local content. Update both components together.'))
        if (recording['schemaVersion'] == 5 or any('finderMetadata' in hit.get('hit', hit) for hit in recording.get('hits', []))) and not self.supports_capability('finderMetadataSnapshotSchemaVersion'):
            if not self.supports_capability('finderMetadataSchemaVersion'):
                raise ValueError(_tr('Favenio unterstützt erfasste Finder-Eigenschaften nicht; gemeinsam aktualisieren.', 'Favenio does not support recorded Finder properties. Update both components together.'))

    def send(self, operation, **fields):
        if operation == 'configure':
            self.require_configuration(fields['configuration'])
        elif operation == 'openRecording':
            self.require_recording(fields['recording'])
        request = dict(version=1, id=str(uuid.uuid4()), deadline=time.time() + 9,
                       operation=operation, **self.binding, **fields)
        result = subprocess.run([str(self.helper), '--no-launch', '--request', '-'],
                                input=json.dumps(request, ensure_ascii=False, separators=(',', ':')).encode('utf-8'), capture_output=True, timeout=12)
        value = json.loads(result.stdout)
        if result.returncode or 'error' in value:
            error = value.get('error', {})
            raise ValueError(f"{error.get('code', 'delivery')}: {error.get('message', _tr('Keine Antwort', 'No response'))}")
        return value

    def current(self):
        return self.send('status')['status']

    def wait_search(self, run_id, timeout):
        deadline = time.monotonic() + timeout
        while True:
            status = self.current()
            if status.get('runID') != run_id:
                raise ValueError(_tr('Suchlauf wurde während der Wiedergabe ersetzt.', 'Search run was replaced during playback.'))
            if status['state'] != 'running':
                return status
            if time.monotonic() >= deadline:
                self.send('cancel', runID=run_id)
                raise ValueError(_tr('Wiedergabe nach Zeitgrenze abgebrochen; Teilergebnisse bleiben sichtbar.', 'Playback timed out and was cancelled. Partial results remain visible.'))
            time.sleep(.1)

    def play_actions(self, actions, run_id):
        for action in actions:
            response = self.send(action['operation'], runID=run_id, identity=action['identity'])
            if action['operation'] == 'handoff':
                job = response['handoff']
                deadline = time.monotonic() + 35
                while job['state'] not in ('ready', 'failed', 'cancelled'):
                    if time.monotonic() >= deadline:
                        self.send('cancelHandoff', jobID=job['id'])
                        raise ValueError(_tr('Übergabe hat die Zeitgrenze erreicht.', 'Handoff timed out.'))
                    time.sleep(.1)
                    job = self.send('handoffStatus', jobID=job['id'])['handoff']
                if job['state'] != 'ready':
                    raise ValueError(_tr('Übergabe nicht bestätigt: ', 'Handoff not confirmed: ') + json.dumps(job.get('error', {}), ensure_ascii=False))


def main():
    parser = argparse.ArgumentParser(description=_tr(
        'Begrenzte Suchstände sichern, sichtbar öffnen oder ausdrücklich neu suchen.',
        'Save search recordings, open them in Favenio or rerun a search.'))
    parser.add_argument('--helper', type=Path, required=True)
    parser.add_argument('--timeout', type=float, default=60)
    sub = parser.add_subparsers(dest='command', required=True)
    for name in ('record', 'open', 'rerun'):
        command = sub.add_parser(name)
        command.add_argument('file', type=Path)
        if name in ('open', 'rerun'):
            command.add_argument('--actions', action='store_true', help=_tr('Aufgezeichnete Auswahl/Übergabe ausdrücklich ausführen', 'Replay the recorded selection or handoff'))
    action = sub.add_parser('append-action')
    action.add_argument('file', type=Path)
    action.add_argument('operation', choices=['select', 'handoff'])
    action.add_argument('identity', type=Path, help=_tr('JSON-Datei mit exakter HitIdentity', 'JSON file with the exact HitIdentity'))
    args = parser.parse_args()
    if not 0 < args.timeout <= 300:
        raise ValueError(_tr('Zeitgrenze muss zwischen 0 und 300 Sekunden liegen.', 'Timeout must be greater than 0 and at most 300 seconds.'))
    value = None if args.command == 'record' else read_recording(args.file)
    controller = Controller(args.helper)
    if args.command == 'record':
        status = controller.current()
        recording = controller.send('captureRecording', runID=status.get('runID'))['recording']
        save_recording(args.file, dict(schemaVersion=1, recording=recording, actions=[]))
    elif args.command == 'append-action':
        if len(value['actions']) >= 32:
            raise ValueError(_tr('Aufnahme ist auf 32 Aktionen begrenzt.', 'Recordings are limited to 32 actions.'))
        identity_data = read_regular(args.identity, 48000)
        identity = json.loads(identity_data)
        def hit_identity(raw):
            hit = raw.get('hit', raw)
            result = dict(filesystemPath=hit['filesystemPath'], archiveMembers=hit['archiveMembers'], archiveMemberBytes=hit.get('archiveMemberBytes', []))
            if 'filesystemPathBytes' in hit:
                result['filesystemPathBytes'] = hit['filesystemPathBytes']
            return result
        if identity not in [hit_identity(h) for h in value['recording']['hits']]:
            raise ValueError(_tr('Treffer fehlt im aufgezeichneten Stand.', 'Match is missing from the recording.'))
        status = controller.current()
        if configuration_key(status.get('configuration')) != configuration_key(value['recording']['configuration']):
            raise ValueError(_tr('Aktuelle Suche verwendet eine andere Konfiguration.', 'The current search uses a different configuration.'))
        value['actions'].append(dict(operation=args.operation, identity=identity))
        if len(json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf8')) > MAX_BYTES:
            raise ValueError(_tr('Aufzeichnung überschreitet 262.144 Byte.', 'Recording exceeds 262,144 bytes.'))
        controller.play_actions([value['actions'][-1]], status['runID'])
        save_recording(args.file, value)
    else:
        if args.command == 'open':
            status = controller.send('openRecording', recording=value['recording'])['status']
        else:
            status = controller.current()
            if status['state'] == 'running':
                raise ValueError(_tr('Laufende Suche zuerst ausdrücklich abbrechen.', 'Cancel the running search first.'))
            controller.send('configure', configuration=value['recording']['configuration'])
            status = controller.send('start')['status']
            status = controller.wait_search(status['runID'], args.timeout)
            if status['state'] not in ('completed', 'warnings'):
                raise ValueError(_tr('Neue Suche endete ohne erfolgreichen Abschluss: ', 'New search did not complete successfully: ') + status['state'])
        if args.actions:
            run_id = status['runID']
            controller.play_actions(value['actions'], run_id)
            status = controller.current()
            if status.get('runID') != run_id:
                raise ValueError(_tr('Suchlauf wurde während der Wiedergabe ersetzt.', 'Search run was replaced during playback.'))
        print(json.dumps(status, ensure_ascii=False))


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, subprocess.SubprocessError) as error:
        raise SystemExit(str(error))
