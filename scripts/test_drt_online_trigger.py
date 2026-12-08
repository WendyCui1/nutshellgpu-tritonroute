"""Exercise the routing policy on an entire saved initial-routing worker."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def check(binary, out, threshold, stage, gpu_library=None):
    dirname, long_call, short_call = {
        'initial': ('drt-worker-ablation-20261205-100326', 555, 706),
        'repair': ('drt-first-repair-capture-20261205-120354', 785, 538)
    }[stage]
    snap = ROOT/'results'/dirname/'snapshot'
    ref = ROOT/'results/drt-capped-guidance-replay-node2-v1'
    env = os.environ.copy()
    for key in list(env):
        if key.startswith('HW2_DRT_'):
            del env[key]
    settings = ROOT/'results/drt-full-fused-three-new-20261206-221305/optimized.env'
    env.update(dict(line.split('=',1) for line in settings.read_text().splitlines()))
    env.update(ENABLE_GPU='0', OMP_NUM_THREADS='2', OMP_DYNAMIC='FALSE',
               HW2_DRT_PROFILE='0', HW2_DRT_TRACE_PATHS='1',
               HW2_DRT_GUIDANCE_TRIGGER=str(threshold), HW2_DRT_BOUND_BUDGET='2048',
               HW2_WORKER_DUMP=str(snap/'dump'),
               HW2_WORKER_NAME=json.loads((snap/'snapshot.json').read_text())['worker'],
               HW2_WORKER_DRC=str(out/'worker.drc'))
    out.mkdir()
    if gpu_library:
        env.pop('HW2_DRT_GUIDANCE_TRIGGER',None)
        env.update(HW2_DRT_GPU_FIELD_LIBRARY=str(gpu_library),
                   HW2_DRT_GPU_TRIGGER=str(threshold))
    log = out/'worker.log'
    with log.open('w') as stream:
        subprocess.run([binary,'-exit','-no_init',snap/'replay.tcl'],env=env,
                       stdout=stream,stderr=subprocess.STDOUT,check=True)
    lines=log.read_text().splitlines()
    checkpoints={}
    for line in lines:
        if line.startswith('HW2_GUIDANCE_RESTART '):
            values=dict(item.split('=',1) for item in line.split()[1:])
            call=int(values['call'])
            if call in checkpoints or int(values['expanded'])!=threshold:
                raise AssertionError(f'duplicate or premature restart at call {call}')
            checkpoints[call]=int(values['expanded'])
    original=(ref/f'{stage}-reference.paths').read_text().splitlines()
    sizes=[int(re.search(r' expanded=(\d+)',line)[1]) for line in original]
    if any(call < 1 or call > len(sizes) or sizes[call-1] <= threshold for call in checkpoints):
        raise AssertionError('restart on a search that should already have finished')
    # Both calls are eligible under the frozen worker settings. One is short,
    # the other is long enough to reach an 8,192-expansion checkpoint.
    if threshold == 8192 and (long_call not in checkpoints or short_call in checkpoints):
        raise AssertionError(f'expected a restart on long call {long_call} and none on short call {short_call}')
    if gpu_library:
        calls=[int(re.search(r'\bcall=(\d+)',line)[1]) for line in lines if line.startswith('HW2_GPU_FIELD ')]
        if sorted(calls)!=sorted(checkpoints) or (threshold and not calls):
            raise AssertionError('expected one real device field per workload-triggered restart')
    if not threshold and checkpoints:
        raise AssertionError('disabled policy restarted a search')
    actual=[re.sub(r' expanded=\d+','',l) for l in lines if l.startswith('HW2_MAZE_TRACE ')]
    markers=[l for l in lines if 'End number of markers ' in l]
    if actual!=(ref/f'{stage}-reference.routes').read_text().splitlines():
        raise AssertionError('ordered routed paths differ from reference')
    if markers!=(ref/f'{stage}-reference.markers').read_text().splitlines():
        raise AssertionError('worker marker count changed')
    if (out/'worker.drc').read_bytes()!=(ref/f'{stage}-reference.drc').read_bytes():
        raise AssertionError('worker DRC changed')
    print(f'checked {len(actual)} ordered paths, {len(checkpoints)} restarts, identical DRC')


if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('binary',type=Path)
    cli.add_argument('out',type=Path)
    cli.add_argument('--threshold',type=int,choices=(0,8192,131072),default=8192)
    cli.add_argument('--gpu-library',type=Path)
    cli.add_argument('--stage',choices=('initial','repair'),default='initial')
    args=cli.parse_args()
    check(args.binary.resolve(),args.out.resolve(),args.threshold,args.stage,
          args.gpu_library.resolve() if args.gpu_library else None)
