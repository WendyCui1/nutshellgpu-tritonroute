"""Stage checksum-verified release archives for an offline Bazel build."""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
from urllib.parse import urlsplit


def modules(registry, lock):
    prefix = 'https://bcr.bazel.build/modules/'
    for url, digest in lock['registryFileHashes'].items():
        if not url.startswith(prefix) or not url.endswith('/source.json'):
            continue
        rel = url[len(prefix):]
        data = (registry / 'modules' / rel).read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f'registry mismatch: {rel}')
        yield rel.split('/')[0], json.loads(data)


def stage(item, cache):
    name, source = item
    algorithm, encoded = source['integrity'].split('-', 1)
    if algorithm != 'sha256' or urlsplit(source['url']).scheme != 'https':
        raise ValueError(f'unsupported source: {name}')
    expected = base64.b64decode(encoded, validate=True).hex()
    dest = cache / 'content_addressable' / 'sha256' / expected / 'file'
    if dest.exists():
        if hashlib.sha256(dest.read_bytes()).hexdigest() != expected:
            raise ValueError(f'cache digest mismatch: {name}')
        return name, dest.stat().st_size
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dest.parent) as temp:
        subprocess.run(['curl','--fail','--location','--silent','--show-error',
                        '--proto','=https','--proto-redir','=https','--connect-timeout','8',
                        '--max-time','600','--retry','1',
                        '--output',temp.name,source['url']],check=True)
        digest = hashlib.sha256()
        size = 0
        while chunk := temp.read(1024*1024):
            digest.update(chunk)
            size += len(chunk)
        if digest.hexdigest() != expected:
            raise ValueError(f'archive digest mismatch: {name}')
        # The temporary file and final entry share a filesystem.
        os.link(temp.name,dest)
    return name, size


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('registry',type=Path)
    cli.add_argument('lock',type=Path)
    cli.add_argument('cache',type=Path)
    cli.add_argument('names',nargs='+')
    args=cli.parse_args()
    records=dict(modules(args.registry,json.loads(args.lock.read_text())))
    selected=[(name,records[name]) for name in dict.fromkeys(args.names)]
    errors=[]
    with ThreadPoolExecutor(max_workers=4) as pool:
        jobs=[(name,pool.submit(stage,(name,src),args.cache)) for name,src in selected]
        for name,job in jobs:
            try:
                print(*job.result(),flush=True)
            except (ValueError,OSError,subprocess.SubprocessError) as error:
                print(name,error,flush=True)
                errors.append(name)
    if errors:
        raise SystemExit(1)
