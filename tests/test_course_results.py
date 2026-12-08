import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = ('total_cells,chip_area_um2,time_placement,WNS,TNS,DRV_count,DRC_result,LVS_result\n')
ROW = '24275,879206.28,20.0,-1.0,-2.0,0,Pass,Fail\n'


class CourseResultsTests(unittest.TestCase):
    def load(self, rows=ROW, elapsed='100.123', status='0'):
        spec = importlib.util.spec_from_file_location('course_results', ROOT/'scripts/course_results.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            (p/'baseline_result.csv').write_text(HEADER + rows)
            (p/'full.kv').write_text(f'elapsed_s={elapsed}\nrss_kb=1000\nexit_code={status}\n')
            return module.read_result(p, p/'full.kv')

    def test_wall_time_not_stage_sum_and_lvs_preserved(self):
        result = self.load()
        self.assertEqual(result['elapsed_s'], 100.123)
        self.assertEqual(result['LVS_result'], 'Fail')
        self.assertEqual(result['timing_scope'], 'cold_full_flow')

    def test_failed_command_rejected(self):
        with self.assertRaises(ValueError):
            self.load(status='1')

    def test_multiple_rows_and_invalid_time_rejected(self):
        for kwargs in [{'rows': ROW+ROW}, {'elapsed': 'nan'}, {'elapsed': '0'}]:
            with self.subTest(kwargs=kwargs), self.assertRaises(ValueError):
                self.load(**kwargs)
