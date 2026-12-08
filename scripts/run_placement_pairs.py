#!/usr/bin/env python3
"""Fresh-process, paired CPU / upstream GPU / custom GPU placement runs.

Run only after compiler jobs have finished. This measures the placement stage,
not routing or full-flow signoff. All variants read the identical floorplan ODB.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
MODES = [('cpu', '0', '', 'CPU (OpenMP)'),
         ('upstream_gpu', '1', '', 'GPU (Kokkos)'),
         ('custom_gpu', '1', '32', 'GPU (HW2 fused CUDA HPWL)')]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--course', required=True, type=Path)
    parser.add_argument('--tool-env', required=True, type=Path)
    parser.add_argument('--openroad', required=True, type=Path)
    parser.add_argument('--floorplan', required=True, type=Path)
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--repetitions', type=int, default=3)
    args = parser.parse_args()
    if args.repetitions < 1:
        parser.error('repetitions must be positive')
    args.out.mkdir(parents=True, exist_ok=False)
    probe = args.out / 'placement.tcl'
    probe.write_text('set_debug_level GPL init 1\nsource $::env(FLOW_DIR)/03_placement.tcl\n')
    digest = hashlib.sha256(args.floorplan.read_bytes()).hexdigest()
    records = []
    for rep in range(args.repetitions):
        for index in range(3):
            mode, enabled, width, marker = MODES[(rep + index) % 3]
            case = args.out / f'{rep:02d}-{mode}'
            (case / 'work').mkdir(parents=True)
            shutil.copyfile(args.floorplan, case / 'work/2_floorplan.odb')
            cmd = ['bash', '-c', '''
set -euo pipefail
source "$1"
set -a
source "$2/flow/env.config"
set +a
export BASELINE_DIR="$3" WORK_DIR="$3/work" CORE_UTIL=30
export ENABLE_GPU="$4"
unset HW2_HPWL_SUBGROUP
if [[ -n "$5" ]]; then export HW2_HPWL_SUBGROUP="$5"; fi
python3 "$6/scripts/time_command.py" "$3/placement.kv" "$3/placement.log" -- "$7" -exit -no_init "$8"
''', 'placement-runner', str(args.tool_env.resolve()), str(args.course.resolve()),
                   str(case.resolve()), enabled, width, str(ROOT),
                   str(args.openroad.resolve()), str(probe.resolve())]
            result = subprocess.run(cmd)
            log = (case / 'placement.log').read_text(errors='replace')
            if result.returncode or f'HPWL backend: {marker}' not in log:
                raise RuntimeError(f'{case}: stage failed or intended backend did not execute')
            artifact = case / 'def/place.def'
            if not artifact.is_file() or not (case / 'work/3_place.odb').is_file():
                raise RuntimeError(f'{case}: missing placement output')
            metrics = dict(line.split('=', 1) for line in (case / 'placement.kv').read_text().splitlines())
            if int(metrics['exit_code']) != 0:
                raise RuntimeError(f'{case}: invalid exit status')
            records.append({'repeat': rep, 'mode': mode, 'elapsed_s': float(metrics['elapsed_s']),
                            'rss_kb': int(metrics['rss_kb']), 'backend_confirmed': marker,
                            'def_sha256': hashlib.sha256(artifact.read_bytes()).hexdigest()})
            report = {'scope': 'fresh_process_placement_stage',
                      'os_cache': 'not_flushed', 'floorplan_sha256': digest, 'records': records}
            (args.out / 'placement-results.json').write_text(json.dumps(report, indent=2))
            print(f'{rep} {mode}: {metrics["elapsed_s"]} s', flush=True)


if __name__ == '__main__':
    main()
