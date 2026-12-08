"""Audit the capped reverse search on independently captured initial and repair inputs."""
import json
import sys
from pathlib import Path

out = Path(sys.argv[1])
report = {}
for stage, selected in [('initial', 15), ('repair', 349)]:
    def load(mode, suffix):
        return (out / f'{stage}-{mode}.{suffix}').read_text()

    def metrics(mode, name):
        row = next(row for row in load(mode, 'probe').splitlines() if row.startswith(name))
        return dict(item.split('=', 1) for item in row.split()[1:])

    ref = metrics('reference', 'HW2_GUIDANCE_SEARCH')
    original = load('reference', 'routes').splitlines()
    fields = {}
    for budget in ('512', '4096', '32768'):
        diag = metrics(budget, 'HW2_GUIDANCE_FIELD')
        search = metrics(budget, 'HW2_GUIDANCE_SEARCH')
        candidate = load(budget, 'routes').splitlines()
        assert candidate[:selected-1] == original[:selected-1]
        check = dict(s.split('=') for s in load(budget, 'check').split())
        assert int(check['checked_nodes']) == int(diag['nodes'])
        assert int(diag['budget']) == int(budget) and int(diag['settled']) <= int(budget)
        fields[budget] = {
            'field': diag, 'forward': search, 'bound_check': check,
            'setup_plus_forward_ms': float(diag['setup_ms']) + float(search['maze_ms']),
            'same_selected_route': candidate[selected-1] == original[selected-1],
            'same_worker_routes': candidate == original,
            'same_markers': load(budget, 'markers') == load('reference', 'markers'),
            'same_drc': load(budget, 'drc') == load('reference', 'drc'),
        }
    report[stage] = {'reference': ref, 'budgets': fields}
(out / 'comparison.json').write_text(json.dumps(report, indent=2) + '\n')
