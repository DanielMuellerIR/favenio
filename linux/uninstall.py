#!/usr/bin/python3 -B
"""Nur zu dieser Installation gehörende Starter und Dateimanager-Adapter entfernen."""
import os
import fcntl
from pathlib import Path
import shutil
import sys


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


def main():
    root=Path(__file__).resolve().parent.parent.parent
    data=Path(os.environ.get('XDG_DATA_HOME',Path.home()/'.local/share'))
    if root!=data/'favenio' or root.is_symlink():
        raise SystemExit(_tr('Unbekannter Installationsort; nichts entfernt.', 'Unknown installation location; nothing removed.'))
    if '--yes' not in sys.argv:
        yes='j' if _is_german() else 'y'
        if input(_tr('Favenio und FavenioQuick entfernen? Vorlagen und Einstellungen bleiben erhalten. [j/N] ', 'Remove Favenio and FavenioQuick? Templates and settings will be preserved. [y/N] ')).strip().lower()!=yes:return
    sys.path.insert(0,str(Path(__file__).resolve().parent/'update'))
    from coordinator import installation_lease, UpdateError
    try:
        with installation_lease(root,exclusive=True):
            descriptor=os.open(root/'update.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
            with os.fdopen(descriptor,'r+') as lock:
                try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
                except BlockingIOError:raise SystemExit(_tr('Eine Installation läuft. Danach erneut deinstallieren.', 'An installation is currently running. Uninstall again afterward.'))
                remove_installation(root,data)
    except UpdateError as error:raise SystemExit(str(error))


def remove_installation(root,data):
    for relative in ['applications/org.favenio.Main.desktop','applications/org.favenio.Quick.desktop','nemo-python/extensions/favenio_nemo.py','nemo/actions/favenio-quick.nemo_action','kio/servicemenus/favenio-quick.desktop']:
        path=data/relative
        if path.is_file() and ('Favenio' in path.read_text() or 'favenio' in path.read_text()):path.unlink()
    shutil.rmtree(root)
    print(_tr('Favenio und FavenioQuick entfernt. Vorlagen und Einstellungen bleiben erhalten.', 'Favenio and FavenioQuick removed. Templates and settings were preserved.'))


if __name__=='__main__':main()
