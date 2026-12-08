import sys
import tarfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from make_drt_repair_screen import screen


class RepairScreen(unittest.TestCase):
    def test_stops_after_second_repair_without_writing_a_routed_design(self):
        template=(ROOT/'archived-runs/drt-course-clip5-timing-evidence/06_policy.tcl').read_text()
        a, b = (screen(template, n) for n in (3, 2))
        self.assertEqual(a.replace("lset schedule 1 2 3", "lset schedule 1 2 2"), b)
        self.assertIn("drt::step_dr {*}$args", b)
        self.assertIn("incr pass", b)
        self.assertIn("$pass == 2", b)
        self.assertNotIn("write_db", b)
        self.assertNotIn("HW2_DESIGN_IS_ROUTED", b)
        with self.assertRaises(ValueError):
            screen(template.replace("lset schedule 1 2 3", ""), 2)
        upfront=screen(template,2,initial_limit=2)
        self.assertEqual(upfront.replace("lset schedule 0 2 2\n","lset schedule 0 2 1\n"),b)
