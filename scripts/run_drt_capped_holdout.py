"""Check the same reverse budget on other long searches. Call IDs are diagnostic only."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SAMPLES = {'initial': ('drt-worker-ablation-20261205-100326', 15),
           'repair': ('drt-first-repair-capture-20261205-120354', 349)}


def tagged(lines, tag):
    return [dict(item.split('=', 1) for item in line.split()[1:])
            for line in lines if line.startswith(tag + ' ')]


def select(paths, excluded, population):
    rows = tagged(paths, 'HW2_MAZE_TRACE')
    ranked = sorted(((int(r['expanded']), i) for i, r in enumerate(rows, 1)
                     if i != excluded and r['found'] == '1'), key=lambda x: (-x[0], x[1]))
    if population == 'tail':
        return [ranked[k] for k in (0, 3, 11)]
    # Include common searches to measure the setup cost on a broader workload.
    # Percentiles describe the diagnostic sample, never the router's policy.
    return [ranked[(len(ranked)-1)*p//100] for p in (5, 10, 25, 50, 75, 90)]


def run(out, population, budget):
    results = ROOT / 'results'
    validated = results / 'drt-capped-guidance-replay-node2-v1'
    assert (validated/'run.exit').read_text().strip() == '0'
    binary = validated/'router'
    env = os.environ.copy()
    for key in ('HW2_DRT_USE_POTENTIAL','HW2_DRT_BOUND_BUDGET','HW2_DRT_BOUND_DUMP'):
        env.pop(key,None)
    env.update(dict(line.split('=',1) for line in
                    (results/'drt-full-fused-three-new-20261206-221305/optimized.env').read_text().splitlines()))
    env.update(ENABLE_GPU='0', OMP_NUM_THREADS='2', OMP_DYNAMIC='FALSE',
               HW2_DRT_PROFILE='1', HW2_DRT_TRACE_PATHS='1')
    evidence = []
    for stage, (dirname, excluded) in SAMPLES.items():
        snap = results/dirname/'snapshot'
        env.update(HW2_WORKER_DUMP=str(snap/'dump'),
                   HW2_WORKER_NAME=json.loads((snap/'snapshot.json').read_text())['worker'])
        paths = (validated/f'{stage}-reference.paths').read_text().splitlines()
        orig = (validated/f'{stage}-reference.routes').read_text().splitlines()
        orig_markers = (validated/f'{stage}-reference.markers').read_text().splitlines()
        orig_drc = (validated/f'{stage}-reference.drc').read_bytes()
        for n, (expanded, call) in enumerate(select(paths, excluded, population)):
            record = {'stage': stage, 'call':call,'original_expansions':expanded,
                      'reverse_budget':budget}
            for candidate in ((False, True) if n % 2 == 0 else (True, False)):
                mode = 'guided' if candidate else 'reference'
                name = f'{stage}-{call}-{mode}'
                (out/'state').write_text(name+'\n')
                drc = out/(name+'.drc')
                case_env=dict(env,HW2_DRT_POTENTIAL_CALL=str(call), HW2_WORKER_DRC=str(drc))
                if candidate:
                    case_env.update(HW2_DRT_USE_POTENTIAL='1',HW2_DRT_BOUND_BUDGET=str(budget))
                log = out/(name+'.log')
                with log.open('w') as stream:
                    subprocess.run([binary,'-exit','-no_init',snap/'replay.tcl'],env=case_env,
                                   stdout=stream,stderr=subprocess.STDOUT,check=True)
                lines = log.read_text().splitlines()
                routes = [re.sub(r' expanded=[0-9]+','',l) for l in lines if l.startswith('HW2_MAZE_TRACE ')]
                markers = [l for l in lines if 'End number of markers ' in l]
                if not markers or len(routes) != len(orig):
                    raise RuntimeError('incomplete replay '+name)
                searches = tagged(lines,'HW2_GUIDANCE_SEARCH')
                fields = tagged(lines,'HW2_GUIDANCE_FIELD')
                match = routes == orig and markers == orig_markers and drc.read_bytes() == orig_drc
                if not candidate and not match:
                    raise RuntimeError('reference divergence '+name)
                if len(searches)>1 or len(fields)>1 or any(int(p['call'])!=call for p in searches+fields):
                    raise RuntimeError('incorrect call identity '+name)
                if not candidate and searches and int(searches[0]['expanded'])!=expanded:
                    raise RuntimeError('reference expansion count changed '+name)
                record[mode] = {'search':searches,'field':fields,'quality_matches':match}
            evidence.append(record)
            (out/'comparison.json').write_text(json.dumps(evidence,indent=2)+'\n')
    (out/'state').write_text('measured\n')


if __name__ == '__main__':
    os.chdir(ROOT)
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('out',type=Path)
    cli.add_argument('--population',choices=('tail','percentiles'),default='tail')
    cli.add_argument('--budget',type=int,choices=(512, 2048, 8192, 32768),default=32768)
    args=cli.parse_args()
    out=args.out.resolve()
    out.mkdir()
    (out/'state').write_text('queued\n')
    try:
        with (ROOT/'results/course-rerun.lock').open('a') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            run(out,args.population,args.budget)
    except BaseException:
        (out/'run.exit').write_text('1\n')
        raise
    (out/'run.exit').write_text('0\n')
