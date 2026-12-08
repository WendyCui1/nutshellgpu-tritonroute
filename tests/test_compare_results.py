import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        path = ROOT / 'scripts/compare_results.py'
        self.assertTrue(path.exists(), 'quality comparison implementation is missing')
        spec = importlib.util.spec_from_file_location('comparison', path)
        self.mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.mod)
        self.cpu = dict(total_cells=24275, chip_area_um2=879206.28,
                        WNS=-5.0, TNS=-200.0, DRV_count=0,
                        DRC_result='Pass', LVS_result='Pass', elapsed_s=100.0,
                        timing_scope='cold_full_flow')

    def test_equal_quality_and_half_time(self):
        gpu = dict(self.cpu, elapsed_s=50.0)
        out = self.mod.compare(self.cpu, gpu)
        self.assertTrue(out['quality_pass'])
        self.assertEqual(out['speedup'], 2.0)

    def test_missing_metrics_rejected(self):
        for key in self.cpu:
            gpu = dict(self.cpu)
            del gpu[key]
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.mod.compare(self.cpu, gpu)

    def test_nonfinite_and_nonpositive_time_rejected(self):
        for key, value in [('WNS', float('nan')), ('elapsed_s', 0),
                           ('elapsed_s', -1), ('chip_area_um2', float('inf'))]:
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                self.mod.compare(self.cpu, dict(self.cpu, **{key: value}))

    def test_quality_regression_disqualifies_speedup(self):
        for key, value in [('WNS', -5.1), ('TNS', -200.1), ('DRV_count', 1),
                           ('total_cells', 24274), ('chip_area_um2', 879207.28),
                           ('DRC_result', 'Fail'), ('LVS_result', 'NA')]:
            with self.subTest(key=key):
                out = self.mod.compare(self.cpu, dict(self.cpu, **{key: value}))
                self.assertFalse(out['quality_pass'])
                self.assertIsNone(out['speedup'])

    def test_unvalidated_baseline_cannot_produce_accepted_speedup(self):
        cpu = dict(self.cpu, DRC_result='NA')
        self.assertFalse(self.mod.compare(cpu, self.cpu)['quality_pass'])

    def test_cold_and_steady_scope_not_mixed(self):
        with self.assertRaises(ValueError):
            self.mod.compare(self.cpu, dict(self.cpu, timing_scope='steady_module'))


if __name__ == '__main__':
    unittest.main()
