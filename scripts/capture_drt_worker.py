#!/usr/bin/env python3
"""Capture a live TritonRoute worker and stop this diagnostic before convergence."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import time


CAPTURE = '''read_db $::env(HW2_WORKER_ODB)
set_thread_count 2
detailed_route_debug -dump_dr -dump_dir $::env(HW2_WORKER_DUMP) -iter $::env(HW2_WORKER_ITER) -box $::env(HW2_WORKER_BOX)
detailed_route -no_pin_access -droute_end_iter $::env(HW2_WORKER_ITER) -verbose 1
'''

REPLAY = '''set_thread_count 2
set_debug_level DRT autotuner 1
detailed_route_run_worker -dump_dir $::env(HW2_WORKER_DUMP) -worker_dir $::env(HW2_WORKER_NAME) -drc_rpt $::env(HW2_WORKER_DRC)
'''


def available_worker(dump, pid):
    for worker in sorted(dump.glob('workerx*_y*')):
        files = [dump / 'design.odb', dump / 'init_router_cfg.bin']
        files += [worker / name for name in ('worker.bin', 'updates.bin', 'viadata.bin',
                                             'worker_router_cfg.bin')]
        try:
            infos = [path.stat() for path in files]
        except FileNotFoundError:
            continue
        if any(info.st_size == 0 for info in infos):
            continue
        active = set()
        try:
            # Inspect descriptors after observing all six output files.
            for fd in Path(f'/proc/{pid}/fd').iterdir():
                try:
                    info = fd.stat()
                    active.add((info.st_dev, info.st_ino))
                except FileNotFoundError:
                    continue
        except FileNotFoundError:
            # The route may already have finished. Its file descriptors are closed.
            pass
        if all((info.st_dev, info.st_ino) not in active for info in infos):
            return worker
    return None


def capture(args):
    executable = args.openroad.resolve(strict=True)
    out = args.out.resolve()
    out.mkdir()
    dump = out / 'dump'
    dump.mkdir()
    (out / 'capture.tcl').write_text(CAPTURE)
    (out / 'replay.tcl').write_text(REPLAY)
    env = {**os.environ, 'ENABLE_GPU': '0', 'HW2_WORKER_DUMP': str(dump),
           'HW2_WORKER_ODB': str(args.odb.resolve(strict=True)),
           'HW2_WORKER_ITER': str(args.iteration),
           'HW2_WORKER_BOX': f'{args.x} {args.y} {args.x + 1} {args.y + 1}'}
    start = time.monotonic()
    with (out / 'capture.log').open('xb') as log:
        task = subprocess.Popen([executable, '-exit', '-no_init', out / 'capture.tcl'],
                                stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=env)
        try:
            worker = None
            while time.monotonic() - start < args.timeout:
                worker = available_worker(dump, task.pid)
                if worker or task.poll() is not None:
                    break
                time.sleep(0.3)
            if worker is None:
                raise RuntimeError('no complete worker snapshot; check capture.log and requested box')
        finally:
            if task.poll() is None:
                task.terminate()
                try:
                    task.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    task.kill()
                    task.wait(timeout=4)
    env.update(HW2_WORKER_NAME=worker.name, HW2_WORKER_DRC=str(out / 'stock.drc.rpt'))
    with (out / 'stock-replay.log').open('xb') as log:
        subprocess.run([executable, '-exit', '-no_init', out / 'replay.tcl'],
                       stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=env,
                       check=True, timeout=args.timeout)
    if 'End number of markers ' not in (out / 'stock-replay.log').read_text():
        raise RuntimeError('the stock router did not report worker completion')
    (out / 'snapshot.json').write_text(json.dumps({'worker': worker.name, 'box_dbu': env['HW2_WORKER_BOX'],
                                                   'iteration': args.iteration,
                                                   'capture_exit': task.returncode}, indent=2) + '\n')
    print(f'PASS worker snapshot and stock replay {worker.name}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('openroad', type=Path)
    parser.add_argument('odb', type=Path, help='global-route checkpoint with saved pin access')
    parser.add_argument('out', type=Path)
    parser.add_argument('x', type=int, help='X coordinate inside a target clip in DBU')
    parser.add_argument('y', type=int, help='Y coordinate inside a target clip in DBU')
    parser.add_argument('--iteration', type=int, default=0, help='routing iteration to capture')
    parser.add_argument('--timeout', type=float, default=800)
    args = parser.parse_args()
    if args.x <= 0 or args.y <= 0 or args.timeout <= 0:
        parser.error('box coordinates and timeout must be positive')
    if args.iteration < 0:
        parser.error('iteration must be nonnegative')
    capture(args)
