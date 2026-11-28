#!/usr/bin/env python3
"""Lizenzdateien der tatsächlich aufgelösten Rust-Pakete mit ins Paket nehmen."""
import json
from pathlib import Path
import shutil
import subprocess
import sys

repo=Path(__file__).resolve().parent.parent
out=Path(sys.argv[1]);out.mkdir(parents=True,exist_ok=True)
manifest=Path(sys.argv[2]) if len(sys.argv)>2 else repo/'linux/Cargo.toml'
target=sys.argv[3] if len(sys.argv)>3 else 'x86_64-unknown-linux-gnu'
metadata=json.loads(subprocess.check_output(['cargo','metadata','--manifest-path',str(manifest),'--locked','--filter-platform',target,'--format-version','1']))
nodes={node['id']:node for node in metadata['resolve']['nodes']}
todo=[metadata['resolve']['root']]
linked=set()
while todo:
    package_id=todo.pop()
    if package_id in linked:
        continue
    linked.add(package_id)
    todo.extend(dep['pkg'] for dep in nodes[package_id]['deps']
                if any(kind['kind'] is None for kind in dep['dep_kinds']))
for package in metadata['packages']:
    if package['id'] not in linked:
        continue
    source=Path(package['manifest_path']).parent
    names=[p for p in source.iterdir() if p.is_file() and p.name.upper().startswith(('LICENSE','LICENCE','COPYING','NOTICE','COPYRIGHT'))]
    if not names and package['name'] in ('favenio-linux', 'favenio-core'):
        names=[repo/'LICENSE']
    if not names:
        raise SystemExit('Lizenztext fehlt: '+package['name'])
    destination=out/(package['name']+'-'+package['version']);destination.mkdir(exist_ok=True)
    for path in names:shutil.copyfile(path,destination/path.name)
    (destination/'source.txt').write_text('Name: '+package['name']+'\nVersion: '+package['version']+'\nLicense: '+str(package.get('license'))+'\nRepository: '+str(package.get('repository'))+'\n')

sysroot=Path(subprocess.check_output(['rustc','--print','sysroot'],text=True).strip())/'share/doc/rust'
shutil.copyfile(sysroot/'COPYRIGHT-library.html',out/'Rust-standard-library-COPYRIGHT.html')
shutil.copytree(sysroot/'licenses',out/'Rust-standard-library-licenses',dirs_exist_ok=True)
