"""Sum the course stage timers through the annotated GDS export."""
import argparse
from decimal import Decimal
from pathlib import Path

STAGES = (
    'synth', 'floorplan', 'placement', 'cts', 'global_route', 'detail_route',
    'rcx', 'sta', 'write_def', 'lyt_tech', 'gds_stream', 'mmod_dump', 'annotate',
)

def through_gds(run):
    total = Decimal(0)
    for stage in STAGES:
        path = run / 'metrics' / ('time_' + stage + '.kv')
        fields = dict(line.split('=', 1) for line in path.read_text().splitlines() if '=' in line)
        total += Decimal(fields['elapsed_s'])
    return total

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run', type=Path)
    print(f'{through_gds(parser.parse_args().run):.2f} s through annotated GDS')
