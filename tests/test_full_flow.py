import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('full_flow', ROOT/'scripts/run_full_flow.py')
flow = importlib.util.module_from_spec(spec)
spec.loader.exec_module(flow)


class BackendEvidenceTests(unittest.TestCase):
    def check(self, message, mode):
        with tempfile.TemporaryDirectory() as directory:
            case = Path(directory)
            (case/'logs').mkdir()
            (case/'logs/03_placement.log').write_text(message)
            return flow.verify_backend(case, mode)

    def test_reject_silent_cpu_fallback(self):
        with self.assertRaises(ValueError):
            self.check('HPWL backend: CPU (OpenMP)\n', 'custom_gpu')

    def test_reject_missing_or_mixed_evidence(self):
        for log in ['', 'HPWL backend: GPU (Kokkos)\nHPWL backend: CPU (OpenMP)\n']:
            with self.subTest(log=log), self.assertRaises(ValueError):
                self.check(log, 'upstream_gpu')

    def test_accept_actual_backend(self):
        for mode, marker in [('cpu', 'CPU (OpenMP)'), ('upstream_gpu', 'GPU (Kokkos)'),
                             ('custom_gpu', 'GPU (HW2 fused CUDA HPWL)')]:
            self.assertEqual(self.check(f'[DEBUG GPL-init] HPWL backend: {marker}\n', mode), marker)
