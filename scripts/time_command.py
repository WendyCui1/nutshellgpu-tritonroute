#!/usr/bin/env python3
"""Measure one child to completion without the course wrapper's 5 s polling."""
import argparse
from pathlib import Path
import resource
import subprocess
import sys
import time


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('metrics', type=Path)
    parser.add_argument('log', type=Path)
    parser.add_argument('command', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ['--'] else args.command
    if not command:
        parser.error('command is required')
    with args.log.open('wb') as log:
        start = time.perf_counter_ns()
        try:
            result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=log,
                                    stderr=subprocess.STDOUT)
            rc = result.returncode if result.returncode >= 0 else 128 - result.returncode
        except OSError as error:
            log.write((str(error) + '\n').encode())
            rc = 127
        elapsed = (time.perf_counter_ns() - start) / 1e9
    rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    if sys.platform == 'darwin':
        rss /= 1024
    args.metrics.write_text(f'elapsed_s={elapsed:.9f}\nrss_kb={int(rss)}\nexit_code={rc}\n')
    return rc


if __name__ == '__main__':
    raise SystemExit(main())
