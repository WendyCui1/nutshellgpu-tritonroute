from pathlib import Path
import sys
import subprocess
import tempfile
import tarfile
import unittest

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'scripts'))
from make_drt_course_stage import course_stage


class CourseStage(unittest.TestCase):
    def test_gpu_memory_guard_uses_resident_peak_and_preserves_exit(self):
        guard=ROOT/'scripts/run_gpu_rss_guard.py'
        with tempfile.TemporaryDirectory() as directory:
            peak=Path(directory)/'rss.kb'
            def probe(limit,code):
                return subprocess.run([sys.executable,str(guard),str(limit),str(peak),
                                       sys.executable,'-c',code],capture_output=True)
            self.assertEqual(probe(9437184,'pass').returncode,0)
            self.assertGreater(int(peak.read_text()),0)
            self.assertNotEqual(probe(1,'pass').returncode,0)
            self.assertEqual(probe(9437184,'raise SystemExit(7)').returncode,7)

    def test_only_router_changes(self):
        template=(ROOT/'course/flow/06_detail_route.tcl').read_text()
        code=(ROOT/'scripts/drt_targeted_route.tcl').read_text()
        merged=course_stage(template,code)
        before,after=template.split('detailed_route {*}$drt_args')
        self.assertTrue(merged.startswith(before))
        self.assertTrue(merged.endswith(after))
        self.assertEqual(merged.count('or_load_db $D_WORK/5_grt.odb'),1)
        self.assertNotIn('read_db $::env(HW2_DRT_ODB)',merged)
        self.assertNotIn('write_db $result/6_route.odb',merged)
        self.assertIn('detailed_route -single_step_dr {*}$drt_args',merged)
        self.assertLess(merged.index('drt::step_end'),merged.index('filler_placement $FILL_CELLS'))

    def test_clip_change_affects_only_initial_partition(self):
        template=(ROOT/'course/flow/06_detail_route.tcl').read_text()
        route=(ROOT/'scripts/drt_targeted_route.tcl').read_text()
        normal=course_stage(template,route,2)
        smaller=course_stage(template,route,2,5)
        self.assertEqual(smaller.replace("lset schedule 0 0 5\n",""),normal)
        self.assertIn("-min_access_points 2", smaller)

    def test_first_repair_window_changes_only_pass_one(self):
        template=(ROOT/'course/flow/06_detail_route.tcl').read_text()
        route=(ROOT/'scripts/drt_targeted_route.tcl').read_text()
        base=course_stage(template,route,2,5,True)
        changed=course_stage(template,route,2,5,True,repair_clip=5)
        line='lset schedule 1 0 5\n'
        self.assertEqual(changed.count(line),1)
        self.assertEqual(changed.replace(line,''),base)
        self.assertLess(changed.index(line),changed.index('foreach args $schedule'))

    def test_restore_declared_pg_connections_after_cts_and_fill(self):
        template=(ROOT/'course/flow/06_detail_route.tcl').read_text()
        route=(ROOT/'scripts/drt_targeted_route.tcl').read_text()
        plain=course_stage(template,route,2,5)
        repaired=course_stage(template,route,2,5,reconnect_pg=True)
        self.assertIn('filler_placement $FILL_CELLS\nglobal_connect\ncheck_placement',repaired)
        self.assertEqual(repaired.replace('\nglobal_connect\n','\n'),plain)

    def test_access_and_retry_options_preserve_other_operations(self):
        template=(ROOT/'course/flow/06_detail_route.tcl').read_text()
        route=(ROOT/'scripts/drt_targeted_route.tcl').read_text()
        route=route.replace("set begin [clock microseconds]", "lset schedule 1 2 3\nset begin [clock microseconds]")
        original=course_stage(template,route,2,5,True)
        trial=course_stage(template,route,1,5,True,first_repair_limit=2)
        self.assertEqual(trial.replace('-min_access_points 1','-min_access_points 2')
                         .replace('lset schedule 1 2 2\n','lset schedule 1 2 3\n'),original)
        with self.assertRaises(ValueError):
            course_stage(template,route,0,5,True,first_repair_limit=2)
        second=course_stage(template,route,1,5,True,first_repair_limit=2,second_repair_limit=4)
        self.assertEqual(second.replace("lset schedule 2 2 4\n",""),trial)
        self.assertIn("lset schedule 1 2 2\nlset schedule 2 2 4\n",second)
