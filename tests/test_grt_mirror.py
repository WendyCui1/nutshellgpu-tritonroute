import sys
import tarfile
import unittest
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'scripts'))
from make_grt_mirror import with_mirroring


class MirrorStage(unittest.TestCase):
    def test_course_routing_configuration_and_exports_preserved(self):
        original=(ROOT/'course/flow/05_global_route.tcl').read_text()
        updated=with_mirroring(original)
        addition='optimize_mirroring\ncheck_placement -verbose\n'
        self.assertEqual(updated.replace(addition,''),original)
        self.assertLess(updated.index('or_load_db'),updated.index(addition))
        self.assertLess(updated.index(addition),updated.index('global_route -congestion_report_file'))
        with self.assertRaises(ValueError):
            with_mirroring(updated)
