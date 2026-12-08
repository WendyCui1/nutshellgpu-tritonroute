#!/usr/bin/env python3
"""Run a fresh course flow with exact timing and an explicit OpenROAD binary."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BACKENDS = {'cpu': 'CPU (OpenMP)', 'upstream_gpu': 'GPU (Kokkos)',
            'custom_gpu': 'GPU (HW2 fused CUDA HPWL)'}


def verify_backend(case, mode):
    log = (Path(case) / 'logs/03_placement.log').read_text(errors='replace')
    found = set(re.findall(r'HPWL backend:\s*([^\r\n]+)', log))
    expected = BACKENDS[mode]
    if found != {expected}:
        raise ValueError(f'expected HPWL backend {expected}; observed {sorted(found)}')
    return expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--course', type=Path, required=True)
    parser.add_argument('--tool-env', type=Path, required=True)
    parser.add_argument('--openroad', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--mode', choices=['cpu', 'upstream_gpu', 'custom_gpu'], required=True)
    parser.add_argument('--smoke', action='store_true')
    args = parser.parse_args()
    binary = args.openroad.resolve(strict=True)
    if not os.access(binary, os.X_OK):
        parser.error('OpenROAD binary is not executable')
    course = args.course.resolve(strict=True)
    tool_env = args.tool_env.resolve(strict=True)
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    flow = course / 'flow'
    # The copied driver must stay in flow/: course scripts derive paths there.
    driver = flow / 'run_measured.sh'
    patched = subprocess.run(['patch', '--silent', '-o', str(driver),
                              str(flow / 'run_all.sh'),
                              str(ROOT / 'patches/accurate-stage-timing.patch')])
    if patched.returncode:
        raise RuntimeError('timing patch did not apply to the recorded course driver')
    text = driver.read_text()
    anchor = 's03() { oa 03_placement     03_placement.tcl      "$WORK/3_place.odb"; }'
    if text.count(anchor) != 1:
        raise RuntimeError('course placement invocation changed; refusing unverified backend')
    text = text.replace(anchor, '''s03() {
    oa 03_placement 03_placement_hw2_probe.tcl "$WORK/3_place.odb"
    python3 "$HW2_RUNNER" --verify-backend "$BASELINE_DIR" "$HW2_EXPECTED_MODE"
}''')
    driver.write_text(text)
    (flow / '03_placement_hw2_probe.tcl').write_text(
        'set_debug_level GPL init 1\nsource $::env(FLOW_DIR)/03_placement.tcl\n')
    (flow / 'util/time_command.py').write_bytes((ROOT / 'scripts/time_command.py').read_bytes())
    subprocess.run(['bash', '-n', str(driver)], check=True)
    bin_dir = out / 'bin'
    bin_dir.mkdir()
    (bin_dir / 'openroad').symlink_to(binary)
    metadata = dict(mode=args.mode, openroad=str(binary),
                    scope='fresh_process_full_flow', os_cache='not_flushed',
                    smoke=args.smoke, resume=False, skip_validation=False,
                    lanes=4, warps=2, simt_stack_depth=8, core_util_percent=30,
                    custom_subgroup=32 if args.mode == 'custom_gpu' else None)
    (out / 'configuration.json').write_text(json.dumps(metadata, indent=2))
    command = ['bash', '-c', '''
set -euo pipefail
source "$1"
export PATH="$2/bin:$PATH"
export BASELINE_DIR_EXT="$2/case" RESUME=0 CORE_UTIL_EXT=30
export RTL_NUM_LANES_EXT=4 RTL_SIMT_STACK_DEPTH_EXT=8 KEEP_HIER_EXT=1
unset ONLY WORK_DIR_EXT DRT_END_ITER DRT_END_ITER_EXT SKIP_VALIDATE SKIP_VALIDATE_EXT FENCE FENCE_EXT
export SMOKE="$3" ENABLE_GPU="$4"
export HW2_RUNNER="$7" HW2_EXPECTED_MODE="$8"
unset HW2_HPWL_SUBGROUP
if [[ -n "$5" ]]; then export HW2_HPWL_SUBGROUP="$5"; fi
exec bash "$6"
''', 'full-flow', str(tool_env), str(out), '1' if args.smoke else '0',
               '0' if args.mode == 'cpu' else '1',
               '32' if args.mode == 'custom_gpu' else '', str(driver),
               str(Path(__file__).resolve()), args.mode]
    env = {key: value for key, value in os.environ.items() if not key.endswith('_EXT')}
    result = subprocess.run(['python3', str(ROOT / 'scripts/time_command.py'),
                             str(out / 'full.kv'), str(out / 'full.log'), '--', *command],
                            env=env)
    if result.returncode:
        raise SystemExit(result.returncode)
    metadata['backend_confirmed'] = verify_backend(out / 'case', args.mode)
    (out / 'configuration.json').write_text(json.dumps(metadata, indent=2))
    print(f'Completed {args.mode}: {out}', flush=True)


if __name__ == '__main__':
    if len(sys.argv) == 4 and sys.argv[1] == '--verify-backend':
        print(verify_backend(Path(sys.argv[2]), sys.argv[3]))
    else:
        main()
