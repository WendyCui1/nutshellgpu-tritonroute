#!/usr/bin/env python3
"""Extract the trusted course OCI archive's tool/PDK closure, not its OS.

Run on the assigned Linux container as root. Refuse existing /nix or /opt/pdk
unless they already point to this installation. Never extract /etc or /usr.
"""
import json
import os
from pathlib import Path, PurePosixPath
import shlex
import sys
import tarfile


def main():
    archive, install, envfile = map(Path, sys.argv[1:])
    install = install.resolve()
    links = {Path('/nix'): install / 'nix',
             Path('/opt/pdk'): install / 'opt/pdk',
             Path('/openlane'): install / 'openlane'}
    for link, target in links.items():
        if os.path.lexists(link) and (not link.is_symlink() or link.resolve() != target):
            raise RuntimeError(f'Refusing to replace existing {link}')
    complete = install / '.course-image-complete'
    install.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive) as outer:
        manifest = json.load(outer.extractfile('manifest.json'))[0]
        config = json.load(outer.extractfile(manifest['Config']))
        if config['architecture'] != 'amd64':
            raise RuntimeError('Expected amd64 course image')
        if not complete.exists():
            for layer_name in manifest['Layers']:
                count = 0
                with tarfile.open(fileobj=outer.extractfile(layer_name), mode='r|*') as layer:
                    for member in layer:
                        name = member.name.lstrip('/')
                        parts = PurePosixPath(name).parts
                        if '..' in parts:
                            raise RuntimeError(f'Unsafe archive entry: {name}')
                        if not (name == 'nix' or name.startswith('nix/') or
                                name == 'openlane' or name.startswith('openlane/') or
                                name == 'opt/pdk' or name.startswith('opt/pdk/')):
                            continue
                        if any(p.startswith('.wh.') for p in parts):
                            raise RuntimeError(f'Unsupported OCI whiteout: {name}')
                        member.name = name
                        if member.islnk():
                            linkname = member.linkname.lstrip('/')
                            if '..' in PurePosixPath(linkname).parts:
                                raise RuntimeError(f'Unsafe hard link: {linkname}')
                            member.linkname = str(install / linkname)
                        layer.extract(member, path=install)
                        count += 1
                print(f'Extracted {count} tool/PDK entries', flush=True)
            complete.write_text('course image extracted\n')
        env = dict(item.split('=', 1) for item in config['config']['Env'])
    for link, target in links.items():
        if not target.exists():
            raise RuntimeError(f'Missing required closure: {target}')
        link.parent.mkdir(parents=True, exist_ok=True)
        if not os.path.lexists(link):
            link.symlink_to(target, target_is_directory=True)
    # Keep host CUDA and core commands accessible, after the course executables.
    path = env['PATH'] + ':/usr/local/cuda/bin:/usr/bin:/bin'
    envfile.write_text('export PATH=' + shlex.quote(path) + '\n'
                       'export PDK_ROOT=/opt/pdk\n'
                       'export QT_QPA_PLATFORM=offscreen\n'
                       'export OMP_NUM_THREADS=2\n')
    print(f'Tool environment written to {envfile}', flush=True)


if __name__ == '__main__':
    main()
