"""Signierter, benutzerlokaler Versionswechsel für beide Linux-Apps."""
import base64
import contextlib
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import signal
import stat
import sys
import subprocess
import tarfile
import tempfile
import time
import urllib.parse
import urllib.request

CHANNEL = 'https://github.com/DanielMuellerIR/favenio/releases/download/linux-stable/linux-update.json'
CONTEXT = b'Favenio Linux Update v1\n'
MAX_PACKAGE = 256 * 1024**2
MAX_EXPANDED = 1024**3
INVENTORY = ".favenio-inventory.json"


class UpdateError(Exception):
    pass


def _language_primary(value):
    for separator in ('_', '-', '.', '@'):
        if separator in value:
            value = value.split(separator, 1)[0]
    return value.lower()


def _is_german():
    explicit = os.environ.get('FAVENIO_LANG', '').strip()
    if explicit:
        primary = _language_primary(explicit)
        if primary in ('de', 'en'):
            return primary == 'de'
    for key in ('LANGUAGE', 'LC_ALL', 'LC_MESSAGES', 'LANG'):
        value = os.environ.get(key, '').strip()
        if key == 'LANGUAGE':
            value = value.split(':', 1)[0].strip()
        if value:
            return _language_primary(value) == 'de'
    return False


def _tr(de, en):
    return de if _is_german() else en


def version_key(value):
    if not isinstance(value, str) or re.fullmatch(r'0|[1-9][0-9]*', value):
        raise UpdateError(_tr('Version braucht drei numerische Komponenten.', 'Version requires three numeric components.'))
    if not re.fullmatch(r'(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)', value):
        raise UpdateError(_tr('Ungültige Version.', 'Invalid version.'))
    return tuple(map(int, value.split('.')))


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise UpdateError(_tr('Doppeltes Manifestfeld.', 'Duplicate manifest field.'))
        result[key] = value
    return result


def verify_manifest(data, signature, public_key):
    if len(data) > 65536 or len(signature) > 128:
        raise UpdateError(_tr('Manifest oder Signatur zu groß.', 'Manifest or signature is too large.'))
    try:
        raw_key = base64.b64decode(public_key.strip(), validate=True)
        raw_signature = base64.b64decode(signature.strip(), validate=True)
        if len(raw_key) != 32 or len(raw_signature) != 64:
            raise ValueError()
        with tempfile.TemporaryDirectory(prefix='favenio-verify-') as directory:
            root = Path(directory)
            (root/'public.der').write_bytes(bytes.fromhex('302a300506032b6570032100') + raw_key)
            (root/'signature').write_bytes(raw_signature)
            (root/'message').write_bytes(CONTEXT + data)
            result = subprocess.run(['/usr/bin/openssl', 'pkeyutl', '-verify', '-pubin', '-keyform', 'DER', '-inkey', str(root/'public.der'), '-rawin', '-in', str(root/'message'), '-sigfile', str(root/'signature')], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
            if result.returncode:
                raise UpdateError(_tr('Herausgebersignatur ist ungültig.', 'Publisher signature is invalid.'))
        manifest = json.loads(data, object_pairs_hook=unique_object)
        if not isinstance(manifest, dict) or set(manifest) != {'schemaVersion','platform','version','engineVersion','size','sha256','url'} or manifest['schemaVersion'] != 1 or isinstance(manifest['schemaVersion'], bool) or manifest['platform'] != 'linux-x86_64':
            raise UpdateError(_tr('Unbekanntes Updateformat.', 'Unknown update format.'))
        version_key(manifest['version'])
        if manifest['engineVersion'] != manifest['version'] or type(manifest['size']) is not int or not 0 < manifest['size'] <= MAX_PACKAGE or not re.fullmatch(r'[a-f0-9]{64}', manifest['sha256']):
            raise UpdateError(_tr('Ungültige Paketbindung.', 'Invalid package binding.'))
        parsed = urllib.parse.urlsplit(manifest['url'])
        if parsed.scheme != 'https' or parsed.netloc != 'github.com' or not parsed.path.startswith('/DanielMuellerIR/favenio/releases/download/') or parsed.query or parsed.fragment:
            raise UpdateError(_tr('Paketadresse gehört nicht zum Favenio-Releasekanal.', 'Package URL does not belong to the Favenio release channel.'))
        return manifest
    except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError) as error:
        raise UpdateError(_tr('Manifest konnte nicht verifiziert werden.', 'Manifest could not be verified.')) from error


class HTTPSRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, message, headers, newurl):
        if urllib.parse.urlsplit(newurl).scheme != 'https':
            raise UpdateError(_tr('Unsichere Downloadweiterleitung.', 'Insecure download redirect.'))
        return super().redirect_request(request, fp, code, message, headers, newurl)


def download(url, destination, maximum):
    if urllib.parse.urlsplit(url).scheme != 'https':
        raise UpdateError(_tr('Nur HTTPS ist erlaubt.', 'Only HTTPS is allowed.'))
    opener = urllib.request.build_opener(HTTPSRedirect())
    request = urllib.request.Request(url, headers={'User-Agent':'Favenio-Linux-Updater/1'})
    size = 0
    with opener.open(request, timeout=20) as response, open(destination, 'xb') as output:
        deadline = time.monotonic() + 300
        while True:
            if time.monotonic() >= deadline:
                raise UpdateError(_tr('Download überschreitet fünf Minuten.', 'Download exceeded five minutes.'))
            chunk = response.read1(min(65536, maximum + 1 - size))
            if not chunk:
                break
            size += len(chunk)
            if size > maximum:
                raise UpdateError(_tr('Download überschreitet die erlaubte Größe.', 'Download exceeded the allowed size.'))
            output.write(chunk)
        output.flush()
        os.fsync(output.fileno())


def check(public_key):
    with tempfile.TemporaryDirectory(prefix='favenio-update-check-') as directory:
        root=Path(directory)
        download(CHANNEL, root/'manifest', 65536)
        download(CHANNEL+'.sig', root/'signature', 128)
        data, signature = (root/'manifest').read_bytes(), (root/'signature').read_bytes()
        return verify_manifest(data, signature, public_key), data, signature


def secure_directory(path):
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    info=path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022:
        raise UpdateError(_tr('Installationsordner ist fremd oder für andere beschreibbar.', 'Installation folder is owned by another user or writable by others.'))


@contextlib.contextmanager
def installation_lease(root, exclusive=False, create=True):
    if not create and not root.exists():
        yield
        return
    secure_directory(root)
    descriptor=os.open(root/'lifecycle.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(descriptor,'r+') as lock:
        try:fcntl.flock(lock,(fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH)|fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise UpdateError(_tr('Favenio, FavenioQuick und laufende Updates zuerst schließen; die Installation wird gerade benutzt oder entfernt.', 'Close Favenio, FavenioQuick, and running updates first; the installation is currently in use or being removed.')) from error
        yield


def safe_extract(package, destination, version):
    total=0
    names=set()
    prefix='favenio-'+version
    with tarfile.open(package, 'r:gz') as archive:
        for index, member in enumerate(archive):
            path=PurePosixPath(member.name)
            if index>=8192 or path.is_absolute() or '..' in path.parts or not path.parts or path.parts[0] != prefix or str(path) in names or not (member.isfile() or member.isdir()):
                raise UpdateError(_tr('Unsicherer Archiveintrag.', 'Unsafe archive entry.'))
            names.add(str(path))
            total+=member.size
            if total>MAX_EXPANDED or member.size<0:
                raise UpdateError(_tr('Entpacktes Paket ist zu groß.', 'Extracted package is too large.'))
            target=destination.joinpath(*path.parts[1:])
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True, mode=0o700)
            else:
                target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                with archive.extractfile(member) as source, target.open('xb') as output:
                    shutil.copyfileobj(source,output,65536)
                target.chmod(0o755 if member.mode & 0o111 else 0o644)


def atomic_json(path, value):
    temporary=path.with_name(path.name+'.new')
    descriptor=os.open(temporary, os.O_WRONLY|os.O_CREAT|os.O_TRUNC|os.O_NOFOLLOW,0o600)
    with os.fdopen(descriptor,'w') as output:
        json.dump(value,output,sort_keys=True)
        output.flush();os.fsync(output.fileno())
    os.replace(temporary,path)


def switch(root, version):
    temporary=root/('current-'+str(os.getpid()))
    temporary.symlink_to('versions/'+version)
    os.replace(temporary,root/'current')
    descriptor=os.open(root,os.O_RDONLY|os.O_DIRECTORY)
    try:os.fsync(descriptor)
    finally:os.close(descriptor)


def installation_root():
    return Path(os.environ.get('XDG_DATA_HOME',Path.home()/'.local/share'))/'favenio'


def refresh_integration(root, folder):
    # Auch ältere verifizierte Pakete besitzen dieselbe Installer-Funktion.
    script = 'import runpy,sys; from pathlib import Path; runpy.run_path(sys.argv[1])["integration"](Path(sys.argv[2]))'
    try:
        result = subprocess.run(['/usr/bin/python3', '-B', '-c', script, str(folder/'install.py'), str(root)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
    except subprocess.TimeoutExpired as error:
        raise UpdateError(_tr('Dateimanager-Anbindung überschreitet die Zeitgrenze. Den verifizierten Stand mit --recover wiederherstellen.', 'File manager integration timed out. Restore the verified state with --recover.')) from error
    if result.returncode:
        raise UpdateError(_tr('Dateimanager-Anbindung konnte nicht aktualisiert werden. Den verifizierten Stand mit --recover wiederherstellen.', 'File manager integration could not be updated. Restore the verified state with --recover.'))


def install(root, package, data, signature, public_key):
    with installation_lease(root):
        return install_package(root, package, data, signature, public_key)


def install_package(root, package, data, signature, public_key):
    manifest=verify_manifest(data, signature, public_key)
    with open(package,'rb') as source:
        digest=hashlib.file_digest(source,'sha256').hexdigest() if hasattr(hashlib,'file_digest') else hashlib.sha256(source.read(MAX_PACKAGE+1)).hexdigest()
    if Path(package).stat().st_size != manifest['size'] or digest != manifest['sha256']:
        raise UpdateError(_tr('Paketgröße oder SHA-256 stimmt nicht.', 'Package size or SHA-256 does not match.'))
    secure_directory(root);secure_directory(root/'versions')
    descriptor=os.open(root/'update.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(descriptor,'w') as lock:
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError as error:raise UpdateError(_tr('Eine andere Installation läuft bereits.', 'Another installation is already running.')) from error
        current=(root/'current').resolve() if (root/'current').is_symlink() else None
        old=current.name if current and current.parent == (root/'versions').resolve() and current.is_dir() else None
        target=root/'versions'/manifest['version']
        state_path=root/'update-state.json'
        previous=json.loads(state_path.read_text()) if state_path.exists() else {}
        greatest=previous.get('highestVersion',old)
        if greatest and version_key(manifest['version'])<=version_key(greatest):
            raise UpdateError(_tr('Diese Version ist bereits installiert oder älter als der verifizierte Stand.', 'This version is already installed or older than the verified state.'))
        orphan = None
        if target.exists():
            if (root/'current').resolve() == target.resolve() or not (target/'verified-manifest.json').is_file() or (target/'verified-manifest.json').read_bytes() != data or (target/'verified-manifest.sig').read_bytes() != signature:
                raise UpdateError(_tr('Versionsordner existiert bereits und ist keine verifizierte unterbrochene Installation.', 'Version folder already exists and is not a verified interrupted installation.'))
            orphan = root/'versions'/('.recovery-'+str(time.time_ns()))
            os.rename(target, orphan)
        with tempfile.TemporaryDirectory(prefix='.staging-',dir=root/'versions') as directory:
            staging=Path(directory)
            safe_extract(package,staging,manifest['version'])
            required=['favenio','favenio.py','favenio_native.py','libfavenio_content.so','launch','install.py','helpers/favenio-update','update/public-key.txt']
            if not all((staging/name).is_file() for name in required):
                raise UpdateError(_tr('Paket ist unvollständig.', 'Package is incomplete.'))
            if (staging/'update/public-key.txt').read_bytes().strip()!=public_key.strip():
                raise UpdateError(_tr('Unangekündigter Herausgeberschlüsselwechsel.', 'Unannounced publisher key change.'))
            if (staging/'VERSION').read_text().strip()!=manifest['version']:
                raise UpdateError(_tr('Paketversion stimmt nicht.', 'Package version does not match.'))
            engine = subprocess.run(['/usr/bin/python3', '-B', str(staging/'favenio.py'), '--version'], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)
            if engine.returncode or engine.stdout.decode('utf-8', 'strict').strip() != 'favenio ' + manifest['engineVersion']:
                raise UpdateError(_tr('Suchkern und Paketversion passen nicht zusammen.', 'Search core and package version do not match.'))
            with tempfile.TemporaryDirectory(prefix='favenio-update-probe-') as probe_directory:
                probe_file = Path(probe_directory) / 'probe.txt'
                probe_file.write_text('update probe needle\n', encoding='utf-8')
                search = subprocess.run(
                    ['/usr/bin/python3', '-B', str(staging / 'favenio.py'), '--json', '--content', 'needle', str(probe_directory)],
                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15,
                )
                if search.returncode:
                    raise UpdateError(_tr('Suchkern besteht die Suchprobe nicht: ', 'Search core failed the search probe: ') + search.stderr[-2048:].decode('utf-8', 'replace'))
                try:
                    hits = [json.loads(line) for line in search.stdout.decode('utf-8', 'strict').splitlines() if line.strip()]
                except (UnicodeDecodeError, json.JSONDecodeError) as error:
                    raise UpdateError(_tr('Suchkern liefert ungültige Suchproben-Ausgabe.', 'Search core returned invalid search probe output.')) from error
                expected = os.path.realpath(probe_file)
                if not any(isinstance(hit, dict) and os.path.realpath(str(hit.get('path', ''))) == expected for hit in hits):
                    raise UpdateError(_tr('Suchkern liefert keinen erwarteten Treffer in der Suchprobe.', 'Search core did not return the expected hit in the search probe.'))
            probe=subprocess.run([str(staging/'launch'),'--self-test'],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=30)
            if probe.returncode:
                raise UpdateError(_tr('Paket besteht die Laufzeitprüfung nicht: ', 'Package failed the runtime check: ')+probe.stderr[-2048:].decode('utf-8','replace'))
            (staging/'verified-manifest.json').write_bytes(data)
            (staging/'verified-manifest.sig').write_bytes(signature)
            if any((staging / name).exists() for name in (INVENTORY, INVENTORY + ".new")):
                raise UpdateError(_tr('Das Paket belegt einen internen Dateinamen.', 'Package claims an internal file name.'))
            atomic_json(staging / INVENTORY, version_inventory(staging))
            os.rename(staging,target)
            # TemporaryDirectory darf nach dem Umbenennen nur seinen alten, nun fehlenden Pfad säubern.
        atomic_json(state_path,dict(highestVersion=manifest['version'],previousVersion=old,pendingVersion=manifest['version']))
        switch(root,manifest['version'])
        refresh_integration(root,target)
        atomic_json(state_path,dict(highestVersion=manifest['version'],previousVersion=old,currentVersion=manifest['version']))
    return manifest['version']


def recover(root, public_key):
    with installation_lease(root):
        return recover_package(root, public_key)


def recover_package(root, public_key):
    secure_directory(root)
    descriptor=os.open(root/'update.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(descriptor,'w') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        state=json.loads((root/'update-state.json').read_text())
        pending=state.get('pendingVersion')
        if not pending:
            return state.get('currentVersion')
        version_key(pending)
        folder=root/'versions'/pending
        manifest=verify_manifest((folder/'verified-manifest.json').read_bytes(),(folder/'verified-manifest.sig').read_bytes(),public_key)
        if manifest['version']!=pending or pending not in (state.get('highestVersion'),state.get('previousVersion')):
            raise UpdateError(_tr('Wiederherstellungsauftrag passt nicht zur verifizierten Version.', 'Recovery request does not match the verified version.'))
        result=subprocess.run([str(folder/'launch'),'--self-test'],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=30)
        if result.returncode:
            raise UpdateError(_tr('Unterbrochenes Update ist nicht startbar. Den verifizierten Rückfall verwenden.', 'Interrupted update cannot be started. Use the verified rollback.'))
        switch(root,pending)
        refresh_integration(root,folder)
        state['currentVersion']=pending;state.pop('pendingVersion',None);atomic_json(root/'update-state.json',state)
        return pending


def rollback(root, public_key):
    with installation_lease(root):
        return rollback_package(root, public_key)


def rollback_package(root, public_key):
    secure_directory(root)
    descriptor=os.open(root/'update.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(descriptor,'w') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        state=json.loads((root/'update-state.json').read_text())
        version=state.get('previousVersion')
        version_key(version)
        folder=root/'versions'/version
        manifest=verify_manifest((folder/'verified-manifest.json').read_bytes(),(folder/'verified-manifest.sig').read_bytes(),public_key)
        if manifest['version']!=version:raise UpdateError(_tr('Rückfallversion ist nicht verifiziert.', 'Rollback version is not verified.'))
        state['pendingVersion']=version;atomic_json(root/'update-state.json',state)
        switch(root,version)
        refresh_integration(root,folder)
        state['currentVersion']=version;state.pop('pendingVersion',None);atomic_json(root/'update-state.json',state)
        return version


def bounded_regular_file(path, maximum, leased=None):
    descriptor = (os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                  if leased is None else os.dup(leased))
    with os.fdopen(descriptor, 'rb') as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > maximum:
            raise UpdateError(_tr('Unerwartete Datei im Versionsordner.', 'Unexpected file in the version folder.'))
        data = source.read(maximum + 1)
        if len(data) != info.st_size:
            raise UpdateError(_tr('Datei im Versionsordner wurde geändert.', 'File in the version folder changed.'))
        return data


def inventory_entries(folder):
    entries = {}
    pending = [folder]
    total = 0
    while pending:
        for path in pending.pop().iterdir():
            name = path.relative_to(folder).as_posix()
            if name == INVENTORY:
                continue
            info = path.lstat()
            if stat.S_ISDIR(info.st_mode):
                pending.append(path)
                entries[name] = None
            elif stat.S_ISREG(info.st_mode):
                entries[name] = info.st_size
                total += info.st_size
            else:
                raise UpdateError(_tr('Unerwarteter Dateityp im Versionsordner.', 'Unexpected file type in the version folder.'))
            if len(entries) > 16384 or total > MAX_EXPANDED + 2 * 65536:
                raise UpdateError(_tr('Versionsordner ist zu groß.', 'Version folder is too large.'))
    return entries


def inventory_file_digest(path, size, leased=None):
    descriptor = (os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                  if leased is None else os.dup(leased))
    with os.fdopen(descriptor, 'rb') as source:
        before = os.fstat(source.fileno())
        if not stat.S_ISREG(before.st_mode) or before.st_size != size:
            return None
        digest = hashlib.sha256()
        remaining = size
        while remaining:
            block = source.read(min(remaining, 1024 * 1024))
            if not block:
                return None
            remaining -= len(block)
            digest.update(block)
        after = os.fstat(source.fileno())
        if (after.st_size, after.st_mtime_ns, after.st_ctime_ns) != (size, before.st_mtime_ns, before.st_ctime_ns):
            return None
        return digest.hexdigest()


def matches_inventory_shape(entries, expected):
    if entries.keys() != expected.keys():
        return False
    for name, size in entries.items():
        prior = expected[name]
        if size is None:
            if prior is not None:
                return False
        elif prior is None or (
            not isinstance(prior, str) and
            (not isinstance(prior, dict) or prior.get('size') != size)
        ):
            return False
    return True


def version_inventory(folder, expected=None, leased=None):
    entries = inventory_entries(folder)
    if expected is not None and not matches_inventory_shape(entries, expected):
        return None

    inventory = {}
    for name, size in entries.items():
        if size is None:
            inventory[name] = None
            continue
        found = inventory_file_digest(folder / name, size, None if leased is None else leased[name][2])
        if found is None:
            raise UpdateError(_tr('Datei im Versionsordner wurde geändert.', 'File in the version folder changed.'))
        if expected is not None:
            prior = expected[name]
            # Alte Belege ohne Größenfeld weiterhin prüfen.
            if expected[name] != (found if isinstance(prior, str) else {'size': size, 'sha256': found}):
                return None
        inventory[name] = {'size': size, 'sha256': found}
    return inventory


def restore_pruned_folder(source, destination, source_fd=-100, destination_fd=-100):
    # rename() würde einen neu angelegten leeren Ordner überschreiben.
    rename = getattr(ctypes.CDLL(None, use_errno=True), 'renameat2', None)
    if rename is None:
        return False
    # AT_FDCWD und RENAME_NOREPLACE aus den Linux-Headern.
    return rename(source_fd, os.fsencode(source), destination_fd, os.fsencode(destination), 1) == 0


@contextlib.contextmanager
def prune_entry_parent(root, relative):
    # Auch ein nachträglich eingesetzter Symlink in einem Zwischenordner
    # darf weder beim Verschieben noch bei der Wiederaufnahme verfolgt werden.
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    descriptor = os.open(root, flags)
    try:
        for component in relative.parent.parts:
            following = os.open(component, flags, dir_fd=descriptor)
            os.close(descriptor)
            descriptor = following
        yield descriptor
    finally:
        os.close(descriptor)


def recover_prune_directory(private):
    info = private.lstat()
    if (not stat.S_ISDIR(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o700
            or info.st_uid != os.getuid() or not re.fullmatch(r'\.prune-[a-z0-9_]{8}', private.name)):
        return
    payload = private / '.files'
    marker = private / '.deleting'
    if os.path.lexists(marker):
        # Ab der ersten möglichen Löschung darf kein Rest wieder als
        # vollständige Version erscheinen. Nur leere Verzeichnisse aufräumen.
        for child in private.iterdir():
            if child == marker or not stat.S_ISDIR(child.lstat().st_mode):
                continue
            for directory, _, _ in os.walk(child, topdown=False, followlinks=False):
                with contextlib.suppress(OSError):
                    os.rmdir(directory)
        if all(child == marker for child in private.iterdir()):
            marker.unlink()
            private.rmdir()
        else:
            print(_tr(f'Favenio hat die Dateien hier erhalten: {private}',
                      f'Favenio preserved the files here: {private}'), file=sys.stderr)
        return
    entries = [path for path in private.iterdir() if path != payload]
    if len(entries) > 1:
        return
    if entries:
        staged = entries[0]
        version_key(staged.name)
    if payload.exists():
        if not stat.S_ISDIR(payload.lstat().st_mode):
            return
        for directory, folders, files in os.walk(payload, topdown=False, followlinks=False):
            for name in files + folders:
                held = Path(directory) / name
                if stat.S_ISDIR(held.lstat().st_mode):
                    with contextlib.suppress(OSError):
                        held.rmdir()
                    continue
                if entries:
                    relative = held.relative_to(payload)
                    with contextlib.suppress(OSError):
                        with prune_entry_parent(staged, relative) as parent:
                            restore_pruned_folder(held, name, destination_fd=parent)
        with contextlib.suppress(OSError):
            payload.rmdir()
    # Den öffentlichen Namen wiederherstellen, sobald er frei ist. Wenn
    # eine Datei inzwischen neu belegt ist, bleibt die Sicherung separat.
    restored = not entries or restore_pruned_folder(staged, private.parent / staged.name)
    if restored and not os.path.lexists(payload):
        private.rmdir()
    else:
        print(_tr(f'Favenio hat die Dateien hier erhalten: {private}',
                  f'Favenio preserved the files here: {private}'), file=sys.stderr)


@contextlib.contextmanager
def prune_file_leases(payload, names):
    # Ein zuvor geöffneter Schreibdeskriptor folgt der Datei beim Umbenennen.
    # Linux-Leseleases scheitern dann und blockieren neue Schreibzugriffe.
    if not hasattr(fcntl, 'F_SETLEASE'):
        raise UpdateError(_tr('Dateileases sind nicht verfügbar.', 'File leases are unavailable.'))
    previous_handler = signal.signal(signal.SIGIO, signal.SIG_IGN)
    try:
        with contextlib.ExitStack() as stack:
            entries = {}
            parents = {}
            for name in names:
                relative = Path(name)
                parent = parents.get(relative.parent)
                if parent is None:
                    parent = stack.enter_context(prune_entry_parent(payload, relative))
                    parents[relative.parent] = parent
                descriptor = os.open(relative.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                                     dir_fd=parent)
                stack.callback(os.close, descriptor)
                if not stat.S_ISREG(os.fstat(descriptor).st_mode):
                    raise UpdateError(_tr('Unerwarteter Dateityp im Versionsordner.', 'Unexpected file type in the version folder.'))
                fcntl.fcntl(descriptor, fcntl.F_SETLEASE, fcntl.F_RDLCK)
                entries[name] = (parent, relative.name, descriptor)
            yield entries
    finally:
        signal.signal(signal.SIGIO, previous_handler)


def prune_lease_is_current(parent, name, descriptor):
    return (os.path.samestat(os.stat(name, dir_fd=parent, follow_symlinks=False), os.fstat(descriptor))
            and fcntl.fcntl(descriptor, fcntl.F_GETLEASE) == fcntl.F_RDLCK)


def remove_inventoried_version(folder, public_key):
    # Altversionen mit fehlendem Beleg, fremdem Manifest oder abweichenden
    # Namen/Größen gar nicht erst aus dem sichtbaren Pfad verschieben.
    receipt = bounded_regular_file(folder / INVENTORY, 2 * 1024**2)
    expected = json.loads(receipt)
    if not isinstance(expected, dict) or bounded_regular_file(folder / 'VERSION', 65536).strip() != folder.name.encode():
        return
    manifest = verify_manifest(bounded_regular_file(folder / 'verified-manifest.json', 65536),
                               bounded_regular_file(folder / 'verified-manifest.sig', 65536), public_key)
    if manifest['version'] != folder.name or not matches_inventory_shape(inventory_entries(folder), expected):
        return
    private = Path(tempfile.mkdtemp(prefix='.prune-', dir=folder.parent))
    staged = private / folder.name
    payload = private / '.files'
    try:
        folder.rename(staged)
        payload.mkdir(mode=0o700)
        if not stat.S_ISDIR(staged.lstat().st_mode):
            return
        # Der ganze Ordner bleibt wiederherstellbar. Erst die einzeln
        # verschobenen Dateien sind für vorher geöffnete Ordner-FDs unerreichbar.
        for name in (*expected, INVENTORY):
            relative = Path(name)
            held = payload / relative
            if name != INVENTORY and expected[name] is None:
                held.mkdir(mode=0o700, parents=True, exist_ok=True)
                continue
            held.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            with prune_entry_parent(staged, relative) as parent:
                if not restore_pruned_folder(relative.name, held, source_fd=parent):
                    return
        files = [name for name, info in expected.items() if info is not None] + [INVENTORY]
        with prune_file_leases(payload, files) as entries:
            # Beleg und Inhalt über dieselben Deskriptoren prüfen, die zur
            # Löschung berechtigen. Der Pfad dient nur als Name im Inventar.
            if bounded_regular_file(payload / INVENTORY, 2 * 1024**2, entries[INVENTORY][2]) != receipt:
                return
            inventory = version_inventory(payload, expected, entries)
            if inventory is None:
                return
            # Neue Dateien im verschobenen Verzeichnis sind keine Löschkandidaten.
            remaining = inventory_entries(staged)
            if (os.path.lexists(staged / INVENTORY) or
                    remaining != {name: None for name, entry in inventory.items() if entry is None}):
                return
            # Bei einer bereits angeforderten Aufhebung bleibt die ganze Version erhalten.
            if not all(prune_lease_is_current(*entry) for entry in entries.values()):
                return
            deleting = False
            for parent, name, descriptor in entries.values():
                if not prune_lease_is_current(parent, name, descriptor):
                    return
                if not deleting:
                    # Vor dem ersten unlink auch für eine spätere Wiederaufnahme festhalten.
                    with (private / '.deleting').open('xb') as marker:
                        os.fsync(marker.fileno())
                    with prune_entry_parent(private, Path('.deleting')) as directory:
                        os.fsync(directory)
                    deleting = True
                os.unlink(name, dir_fd=parent)
        for name in sorted(inventory, reverse=True):
            if inventory[name] is None:
                relative = Path(name)
                with prune_entry_parent(staged, relative) as parent:
                    os.rmdir(relative.name, dir_fd=parent)
        staged.rmdir()
    finally:
        recover_prune_directory(private)


@contextlib.contextmanager
def pruning_lease(root):
    secure_directory(root)
    descriptor = os.open(root / 'prune.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, 'r+') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        # Beim Start wartet die App auf prune.lock, wenn lifecycle.lock vorübergehend belegt ist.
        with installation_lease(root, exclusive=True, create=False):
            yield


def prune_installation_root(folder):
    root = installation_root()
    if not stat.S_ISDIR(root.lstat().st_mode):
        return None
    root = root.resolve(strict=True)
    return root if folder.parent == root / 'versions' else None


def prune_retired_versions(root, running_folder, public_key):
    # Die Apps und alle Paketwechsel brauchen eine gemeinsame Sperre. Nur
    # außerhalb dieser Sitzungen lassen sich ältere Programmdateien entfernen.
    with pruning_lease(root):
        versions = root / 'versions'
        if not versions.is_dir() or versions.is_symlink() or running_folder.parent != versions:
            return
        current = root / 'current'
        if not current.is_symlink() or current.resolve() != running_folder:
            return
        state = json.loads((root / 'update-state.json').read_text())
        if not isinstance(state, dict) or state.get('pendingVersion') or state.get('currentVersion') != running_folder.name:
            return
        cutoff = version_key(running_folder.name)
        previous = state.get('previousVersion')
        if previous is not None:
            cutoff = min(cutoff, version_key(previous))
        for private in versions.glob('.prune-*'):
            try:
                recover_prune_directory(private)
            except (OSError, ValueError, UpdateError):
                continue
        for folder in versions.iterdir():
            try:
                if (
                    not folder.is_dir() or folder.is_symlink()
                    or version_key(folder.name) >= cutoff
                    or folder.name == state.get('highestVersion')
                ):
                    continue
                remove_inventoried_version(folder, public_key)
            except (OSError, UpdateError, ValueError):
                # Verzeichnisse ohne überprüfbare Herkunft behalten.
                continue


if __name__ == '__main__' and sys.argv[1:] == ['--prune-after-run']:
    folder = Path(__file__).resolve().parent.parent
    try:
        root = prune_installation_root(folder)
        if root is not None:
            prune_retired_versions(root, folder, (folder / 'update/public-key.txt').read_bytes())
    except (OSError, UpdateError, ValueError):
        # Bereinigung nach einem erfolgreichen Start ist optional.
        pass
