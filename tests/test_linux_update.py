"""Vertrauensgrenze: manipulierte Downloads dürfen keinen Versionswechsel auslösen."""
import base64
import errno
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

spec=importlib.util.spec_from_file_location('linux_update',Path(__file__).resolve().parents[1]/'linux/update/coordinator.py')
update=importlib.util.module_from_spec(spec);spec.loader.exec_module(update)


@unittest.skipUnless(sys.platform.startswith('linux'),'OpenSSL-3-Verifikation der Linux-Auslieferung')
class UpdateTrustTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='favenio-updater-test-');self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);self.installation=self.root/'installation'
        environment=patch.dict(os.environ,XDG_DATA_HOME=str(self.root/'data'))
        environment.start();self.addCleanup(environment.stop)
        self.key=self.root/'private.pem'
        subprocess.run(['/usr/bin/openssl','genpkey','-algorithm','ED25519','-out',str(self.key)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        public=subprocess.check_output(['/usr/bin/openssl','pkey','-in',str(self.key),'-pubout','-outform','DER'],stderr=subprocess.DEVNULL)[-32:]
        self.public=base64.b64encode(public)

    def manifest(self,package,version):
        value=dict(schemaVersion=1,platform='linux-x86_64',version=version,engineVersion=version,size=package.stat().st_size,sha256=hashlib.sha256(package.read_bytes()).hexdigest(),url='https://github.com/DanielMuellerIR/favenio/releases/download/v'+version+'/favenio.tar.gz')
        return self.sign(json.dumps(value).encode())

    def sign(self,data):
        message=self.root/'message';signature=self.root/'signature';message.write_bytes(update.CONTEXT+data)
        subprocess.run(['/usr/bin/openssl','pkeyutl','-sign','-rawin','-inkey',str(self.key),'-in',str(message),'-out',str(signature)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        return data,base64.b64encode(signature.read_bytes())

    def package(self,version='1.0.0',bad=None,*,include_bindings=True,bindings=None):
        repo = Path(__file__).resolve().parents[1]
        engine_source = re.sub(
            r'^__version__ = "[^"]+"',
            f'__version__ = "{version}"',
            (repo / 'favenio.py').read_text(encoding='utf-8'),
            count=1,
            flags=re.MULTILINE,
        ).encode('utf-8')
        bindings_source = (repo / 'favenio_native.py').read_bytes() if bindings is None else bindings
        path=self.root/(version+'.tar.gz')
        values={'favenio':b'fake binary','favenio.py':engine_source,'favenio_native.py':bindings_source,'libfavenio_content.so':b'native matcher','launch':b'#!/bin/sh\nexit 0\n','VERSION':version.encode(),'helpers/favenio-update':b'update','update/public-key.txt':self.public}
        values['install.py']=('from pathlib import Path\nimport os\ndef integration(root):\n p=Path(os.environ["XDG_DATA_HOME"])/"adapter-version"\n p.parent.mkdir(parents=True,exist_ok=True)\n p.write_text('+repr(version)+')\n').encode()
        if not include_bindings:
            del values['favenio_native.py']
        with tarfile.open(path,'w:gz') as archive:
            for name,data in values.items():
                member=tarfile.TarInfo('favenio-'+version+'/'+name);member.size=len(data);member.mode=0o755 if name=='launch' else 0o644;archive.addfile(member,io.BytesIO(data))
            if bad:
                member=tarfile.TarInfo(bad)
                if 'link' in bad:member.type=tarfile.SYMTYPE;member.linkname='/tmp'
                archive.addfile(member,io.BytesIO())
        return path

    def test_signed_upgrade_and_verified_rollback_preserve_monotonic_floor(self):
        for version in ['1.0.0','1.0.1']:
            package=self.package(version);data,signature=self.manifest(package,version)
            self.assertEqual(update.install(self.installation,package,data,signature,self.public),version)
            self.assertEqual((self.installation/'current').resolve().name,version)
            self.assertEqual((self.root/'data/adapter-version').read_text(),version)
        self.assertEqual(update.rollback(self.installation,self.public),'1.0.0')
        self.assertEqual((self.root/'data/adapter-version').read_text(),'1.0.0')
        package=self.package('1.0.0');data,signature=self.manifest(package,'1.0.0')
        with self.assertRaises(update.UpdateError):update.install(self.installation,package,data,signature,self.public)
        self.assertEqual((self.installation/'current').resolve().name,'1.0.0')

    def test_retired_versions_pruned_only_when_verified_unused_and_unchanged(self):
        for version in ('1.0.0', '1.0.1', '1.0.2', '1.0.3', '1.0.4', '1.0.5', '1.0.6'):
            package = self.package(version)
            data, signature = self.manifest(package, version)
            update.install(self.installation, package, data, signature, self.public)
        versions = self.installation / 'versions'
        current = versions / '1.0.6'
        predecessor = versions / '1.0.5'
        retired = versions / '1.0.0'
        receipt = retired / update.INVENTORY
        inventory = json.loads(receipt.read_text())
        receipt.write_text(json.dumps({name: info['sha256'] if info is not None else None
                                       for name, info in inventory.items()}))
        altered = versions / '1.0.1'
        (altered / 'verified-manifest.sig').write_text('invalid')
        extra = versions / '1.0.2' / 'added.txt'
        extra.write_text('keep this addition')
        modified = versions / '1.0.3' / 'favenio.py'
        modified.write_text('keep this change')
        legacy = versions / '1.0.4'
        (legacy / update.INVENTORY).unlink()
        foreign = versions / '0.8.0'
        foreign.mkdir()
        link = versions / '0.9.0'
        link.symlink_to(predecessor, target_is_directory=True)

        update.prune_retired_versions(self.installation, predecessor, self.public)
        self.assertTrue(retired.is_dir())
        with update.installation_lease(self.installation):
            with self.assertRaises(update.UpdateError):
                update.prune_retired_versions(self.installation, current, self.public)
        self.assertTrue(retired.is_dir())

        state_path = self.installation / 'update-state.json'
        stable_state = state_path.read_bytes()
        state = json.loads(stable_state)
        state['pendingVersion'] = current.name
        state_path.write_text(json.dumps(state))
        update.prune_retired_versions(self.installation, current, self.public)
        self.assertTrue(retired.is_dir())
        state_path.write_bytes(stable_state)

        update.prune_retired_versions(self.installation, current, self.public)
        self.assertFalse(retired.exists())
        self.assertTrue(all(path.is_dir() for path in (current, predecessor, foreign, altered)))
        self.assertTrue(link.is_symlink())
        self.assertEqual(extra.read_text(), 'keep this addition')
        self.assertEqual(modified.read_text(), 'keep this change')
        self.assertTrue(legacy.is_dir())
        self.assertEqual(update.rollback(self.installation, self.public), predecessor.name)

    def test_prune_never_restores_a_partially_deleted_version(self):
        for version in ('1.0.0', '1.0.1', '1.0.2'):
            package = self.package(version)
            data, signature = self.manifest(package, version)
            update.install(self.installation, package, data, signature, self.public)
        versions = self.installation / 'versions'
        unlink = os.unlink
        removed = []

        def interrupt(name, **kwargs):
            fd = kwargs.get('dir_fd')
            if fd is not None and '.files' in Path(os.readlink(f'/proc/self/fd/{fd}')).parts:
                if removed:
                    raise OSError('unterbrochen')
                removed.append(name)
            return unlink(name, **kwargs)

        with patch.object(update.os, 'unlink', interrupt):
            update.prune_retired_versions(self.installation, versions / '1.0.2', self.public)
        self.assertEqual(len(removed), 1)
        self.assertFalse((versions / '1.0.0').exists())
        update.prune_retired_versions(self.installation, versions / '1.0.2', self.public)
        self.assertFalse((versions / '1.0.0').exists())
        self.assertEqual(len(list(versions.glob('.prune-*/.files'))), 1)

    def test_prune_preserves_replacement_at_the_original_name(self):
        for version in ('1.0.0', '1.0.1', '1.0.2'):
            package = self.package(version)
            data, signature = self.manifest(package, version)
            update.install(self.installation, package, data, signature, self.public)
        retired = self.installation / 'versions/1.0.0'
        replacement = retired / 'favenio.py'
        original_digest = update.inventory_file_digest

        def replace(path, size, leased=None):
            found = original_digest(path, size, leased)
            if path.name == replacement.name and path.parent.name == '.files':
                retired.mkdir()
                replacement.write_text('replaced after hashing')
            return found

        with patch.object(update, 'inventory_file_digest', side_effect=replace):
            update.prune_retired_versions(self.installation, self.installation / 'versions/1.0.2', self.public)
        self.assertEqual(list(retired.iterdir()), [replacement])
        self.assertEqual(replacement.read_text(), 'replaced after hashing')

    def test_prune_keeps_an_edit_made_through_the_moved_directory(self):
        for version in ('1.0.0', '1.0.1', '1.0.2'):
            package = self.package(version)
            data, signature = self.manifest(package, version)
            update.install(self.installation, package, data, signature, self.public)
        retired = self.installation / 'versions/1.0.0'
        original = (retired / 'favenio.py').read_bytes()
        directory = os.open(retired, os.O_RDONLY | os.O_DIRECTORY)
        digest = update.inventory_file_digest

        def replace(path, size, leased=None):
            found = digest(path, size, leased)
            if path.name == 'favenio.py':
                editor = os.open('editor.tmp', os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                                 0o600, dir_fd=directory)
                with os.fdopen(editor, 'wb') as stream:
                    stream.write(b'edited after the file was read')
                os.replace('editor.tmp', 'favenio.py', src_dir_fd=directory, dst_dir_fd=directory)
            return found

        try:
            with patch.object(update, 'inventory_file_digest', side_effect=replace):
                update.prune_retired_versions(self.installation, self.installation / 'versions/1.0.2', self.public)
        finally:
            os.close(directory)
        self.assertEqual((retired / 'favenio.py').read_bytes(), b'edited after the file was read')
        backup, = retired.parent.glob('.prune-*/.files/favenio.py')
        self.assertEqual(backup.read_bytes(), original)

    def test_prune_keeps_file_open_for_writing_before_the_move(self):
        for version in ('1.0.0', '1.0.1', '1.0.2'):
            package = self.package(version)
            data, signature = self.manifest(package, version)
            update.install(self.installation, package, data, signature, self.public)
        retired = self.installation / 'versions/1.0.0'
        target = retired / 'favenio.py'
        digest = update.inventory_file_digest
        edited = b'edited through an existing descriptor'
        with target.open('r+b') as editor:
            def edit_after_hash(path, size, leased=None):
                found = digest(path, size, leased)
                if path.name == target.name:
                    editor.write(edited)
                    editor.flush()
                return found

            with patch.object(update, 'inventory_file_digest', side_effect=edit_after_hash):
                update.prune_retired_versions(self.installation, self.installation / 'versions/1.0.2', self.public)
            self.assertTrue(target.is_file())
            editor.seek(0)
            editor.write(edited)
        self.assertTrue(target.read_bytes().startswith(edited))

    def test_prune_releases_lease_and_keeps_version_after_write_request(self):
        for version in ('1.0.0', '1.0.1', '1.0.2'):
            package = self.package(version)
            data, signature = self.manifest(package, version)
            update.install(self.installation, package, data, signature, self.public)
        retired = self.installation / 'versions/1.0.0'
        target = retired / 'favenio.py'
        alias = self.root / 'alias.py'
        os.link(target, alias)
        digest = update.inventory_file_digest
        attempted = False

        def request_write(path, size, leased=None):
            nonlocal attempted
            found = digest(path, size, leased)
            if path.name == target.name:
                # Der andere Name ist auch nach dem Verschieben erreichbar.
                with self.assertRaises(BlockingIOError) as denied:
                    descriptor = os.open(alias, os.O_WRONLY | os.O_NONBLOCK)
                    os.close(descriptor)
                self.assertEqual(denied.exception.errno, errno.EAGAIN)
                attempted = True
            return found

        with patch.object(update, 'inventory_file_digest', side_effect=request_write):
            update.prune_retired_versions(self.installation, self.installation / 'versions/1.0.2', self.public)
        self.assertTrue(attempted)
        self.assertTrue(target.samefile(alias))
        alias.write_bytes(b'edit after the lease was released')
        self.assertEqual(target.read_bytes(), b'edit after the lease was released')

    def test_prune_restores_files_after_a_crash_following_the_directory_move(self):
        for version in ('1.0.0', '1.0.1', '1.0.2'):
            package = self.package(version)
            data, signature = self.manifest(package, version)
            update.install(self.installation, package, data, signature, self.public)
        versions = self.installation / 'versions'
        retired = versions / '1.0.0'
        # Das geänderte Nutzerdokument passt noch zu den erfassten Größen,
        # fällt aber bei der späteren Inhaltsprüfung auf.
        modified = retired / 'launch'
        original = modified.read_bytes()
        changed = original.replace(b'exit 0', b'exit 9')
        self.assertNotEqual(original, changed)
        modified.write_bytes(changed)
        move = Path.rename
        child = os.fork()
        if child == 0:
            try:
                def interrupt(path, target):
                    result = move(path, target)
                    if path == retired:
                        os._exit(90)
                    return result

                with patch.object(Path, 'rename', interrupt):
                    update.prune_retired_versions(self.installation, versions / '1.0.2', self.public)
            finally:
                os._exit(91)
        _, code = os.waitpid(child, 0)
        self.assertEqual(os.waitstatus_to_exitcode(code), 90)
        self.assertFalse(retired.exists())
        self.assertEqual(len(list(versions.glob('.prune-*'))), 1)
        update.prune_retired_versions(self.installation, versions / '1.0.2', self.public)
        self.assertEqual(modified.read_bytes(), changed)
        self.assertFalse(list(versions.glob('.prune-*')))

    def test_prune_preflights_names_and_sizes_and_resolves_xdg_parent(self):
        package = self.package()
        data, signature = self.manifest(package, '1.0.0')
        actual_data = self.root / 'real-data'
        actual_data.mkdir()
        linked_data = self.root / 'linked-data'
        linked_data.symlink_to(actual_data, target_is_directory=True)
        installation = actual_data / 'favenio'
        update.install(installation, package, data, signature, self.public)
        folder = installation / 'versions/1.0.0'
        with patch.dict(os.environ, XDG_DATA_HOME=str(linked_data)):
            self.assertEqual(update.prune_installation_root(folder), installation)
            installation.rename(actual_data / 'preserved')
            installation.symlink_to(actual_data / 'preserved', target_is_directory=True)
            self.assertIsNone(update.prune_installation_root(folder))
            installation.unlink()
            (actual_data / 'preserved').rename(installation)

        with (patch.object(update, 'inventory_file_digest', side_effect=AssertionError('unexpected hashing')),
              patch.object(Path, 'rename', side_effect=AssertionError('unexpected directory move'))):
            extra = folder / 'added.txt'
            extra.write_text('new content')
            update.remove_inventoried_version(folder, self.public)
            self.assertEqual(extra.read_text(), 'new content')
            extra.unlink()
            changed = folder / 'launch'
            with changed.open('ab') as stream:
                stream.write(b'\n# extra bytes')
            update.remove_inventoried_version(folder, self.public)
            self.assertTrue(changed.read_bytes().endswith(b'\n# extra bytes'))

    def test_package_without_native_bindings_is_rejected(self):
        package = self.package(include_bindings=False)
        data, signature = self.manifest(package, '1.0.0')
        with self.assertRaisesRegex(update.UpdateError, update._tr('Paket ist unvollständig', 'Package is incomplete')):
            update.install(self.installation, package, data, signature, self.public)
        self.assertFalse((self.installation / 'current').exists())

    def test_package_with_empty_native_bindings_keeps_old_version(self):
        package = self.package('1.0.0')
        data, signature = self.manifest(package, '1.0.0')
        self.assertEqual(update.install(self.installation, package, data, signature, self.public), '1.0.0')
        broken = self.package('1.0.1', bindings=b'')
        data, signature = self.manifest(broken, '1.0.1')
        with self.assertRaisesRegex(update.UpdateError, update._tr('Suchprobe', 'search probe')):
            update.install(self.installation, broken, data, signature, self.public)
        self.assertEqual((self.installation / 'current').resolve().name, '1.0.0')

    def test_tampered_manifest_and_package_never_switch(self):
        package=self.package();data,signature=self.manifest(package,'1.0.0')
        with self.assertRaises(update.UpdateError):update.install(self.installation,package,data.replace(b'1.0.0',b'1.0.1'),signature,self.public)
        package.write_bytes(package.read_bytes()+b'tamper')
        with self.assertRaises(update.UpdateError):update.install(self.installation,package,data,signature,self.public)
        self.assertFalse((self.installation/'current').exists())

    def test_even_signed_archives_cannot_escape_through_paths_or_links(self):
        for bad in ['../escaped','/absolute','favenio-1.0.0/../../escaped','favenio-1.0.0/link']:
            package=self.package(bad=bad);data,signature=self.manifest(package,'1.0.0')
            with self.assertRaises(update.UpdateError,msg=bad):update.install(self.installation,package,data,signature,self.public)
            self.assertFalse((self.installation/'current').exists())
        self.assertFalse((self.root/'escaped').exists())

    def test_failed_runtime_probe_keeps_old_version(self):
        package=self.package();data,signature=self.manifest(package,'1.0.0');update.install(self.installation,package,data,signature,self.public)
        package=self.package('1.0.1')
        # Eine fehlende Laufzeit wird unabhängig vom Archivbau als echter Kindprozessfehler geprüft.
        original=update.subprocess.run
        from unittest.mock import patch
        def failed(arguments,**kwargs):
            if arguments[-1]=='--self-test':return subprocess.CompletedProcess(arguments,2,b'',b'missing GTK')
            return original(arguments,**kwargs)
        data,signature=self.manifest(package,'1.0.1')
        with patch.object(update.subprocess,'run',side_effect=failed):
            with self.assertRaises(update.UpdateError):update.install(self.installation,package,data,signature,self.public)
        self.assertEqual((self.installation/'current').resolve().name,'1.0.0')

    def test_interrupted_atomic_switch_recovers_verified_pending_version(self):
        from unittest.mock import patch
        package=self.package();data,signature=self.manifest(package,'1.0.0')
        with patch.object(update,'switch',side_effect=OSError('simulierter Stromausfall')):
            with self.assertRaises(OSError):update.install(self.installation,package,data,signature,self.public)
        self.assertFalse((self.installation/'current').exists())
        self.assertEqual(update.recover(self.installation,self.public),'1.0.0')
        self.assertEqual((self.installation/'current').resolve().name,'1.0.0')
        state=json.loads((self.installation/'update-state.json').read_text())
        self.assertNotIn('pendingVersion',state)
        self.assertEqual(state['highestVersion'],'1.0.0')

    def test_concurrent_install_cannot_change_current_version(self):
        import fcntl
        self.installation.mkdir(mode=0o700)
        with (self.installation/'update.lock').open('w') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            package=self.package();data,signature=self.manifest(package,'1.0.0')
            with self.assertRaises(update.UpdateError):update.install(self.installation,package,data,signature,self.public)
        self.assertFalse((self.installation/'current').exists())

    def test_interrupted_rollback_refresh_recovers_adapters_and_keeps_floor(self):
        for version in ['1.0.0','1.0.1']:
            package=self.package(version);data,signature=self.manifest(package,version)
            update.install(self.installation,package,data,signature,self.public)
        with patch.object(update,'refresh_integration',side_effect=OSError('simulierter Stromausfall')):
            with self.assertRaises(OSError):update.rollback(self.installation,self.public)
        state=json.loads((self.installation/'update-state.json').read_text())
        self.assertEqual(state['pendingVersion'],'1.0.0')
        self.assertEqual(update.recover(self.installation,self.public),'1.0.0')
        self.assertEqual((self.root/'data/adapter-version').read_text(),'1.0.0')
        state=json.loads((self.installation/'update-state.json').read_text())
        self.assertEqual(state['highestVersion'],'1.0.1')
        self.assertNotIn('pendingVersion',state)

    def test_both_apps_share_one_daily_network_check_reservation(self):
        import fcntl
        from importlib.machinery import SourceFileLoader
        loader=SourceFileLoader('linux_update_helper',str(Path(__file__).resolve().parents[1]/'linux/helpers/favenio-update'))
        helper_spec=importlib.util.spec_from_loader(loader.name,loader)
        helper=importlib.util.module_from_spec(helper_spec);loader.exec_module(helper)
        state=self.root/'daily-state'
        self.assertTrue(helper.reserve_daily_check(state,100000))
        self.assertFalse(helper.reserve_daily_check(state,100001))
        self.assertTrue(helper.reserve_daily_check(state,200000))
        with (state/'daily-update-check').open('r+') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            self.assertFalse(helper.reserve_daily_check(state,300000))

    def test_uninstall_refuses_running_apps_then_removes_own_installation(self):
        import shutil
        data=self.root/'data';root=data/'favenio';root.mkdir(mode=0o700,parents=True)
        version=root/'versions/1.0.0';version.mkdir(parents=True)
        uninstall=version/'uninstall.py'
        shutil.copyfile(Path(__file__).resolve().parents[1]/'linux/uninstall.py',uninstall)
        (version/'update').mkdir()
        shutil.copyfile(Path(__file__).resolve().parents[1]/'linux/update/coordinator.py',version/'update/coordinator.py')
        (root/'current').symlink_to('versions/1.0.0')
        launcher=version/'active-app';launcher.write_text('#!/usr/bin/python3 -B\nimport fcntl,time\nfrom pathlib import Path\nroot=Path('+repr(str(root))+')\nlease=(root/"lifecycle.lock").open("w")\nfcntl.flock(lease,fcntl.LOCK_SH)\n(root/"running").touch()\ntime.sleep(30)\n');launcher.chmod(0o700)
        process=subprocess.Popen([str(launcher)],start_new_session=True)
        environment=dict(os.environ,XDG_DATA_HOME=str(data))
        import time
        deadline=time.monotonic()+5
        while not (root/'running').exists() and time.monotonic()<deadline:time.sleep(.01)
        self.assertTrue((root/'running').exists())
        try:
            result=subprocess.run([sys.executable,'-B',str(uninstall),'--yes'],env=environment,capture_output=True,timeout=5)
            self.assertNotEqual(result.returncode,0);self.assertTrue(root.exists())
        finally:
            import signal
            os.killpg(process.pid,signal.SIGTERM);process.wait()
        result=subprocess.run([sys.executable,'-B',str(uninstall),'--yes'],env=environment,capture_output=True,timeout=5)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertFalse(root.exists())


if __name__=='__main__':unittest.main()
