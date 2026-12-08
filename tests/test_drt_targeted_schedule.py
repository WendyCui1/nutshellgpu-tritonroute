import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"


class ScheduleTest(unittest.TestCase):
    def test_route_calls_and_quality_checks(self):
        setup = """
namespace eval drt {}
set steps {}
set done 0
proc read_db {f} {}
proc set_thread_count {n} {if {$n != 2} {error threads}}
proc detailed_route {args} {
    if {"-single_step_dr" ni $args || "-no_pin_access" in $args} {error bounds}
}
proc drt::step_dr {args} {lappend ::steps $args}
proc detailed_route_num_drvs {} {expr {[llength $::steps] < 4 ? 7 : $::env(REMAINING)}}
proc drt::step_end {} {incr ::done}
proc design_is_routed {args} {return $::env(CONNECTED)}
proc write_def {f} {}
proc write_db {f} {}
"""
        with tempfile.TemporaryDirectory() as tmp:
            test = Path(tmp) / "mock.tcl"
            test.write_text(setup + """
if {[catch {source [lindex $argv 0]} msg]} {puts stderr $msg; exit 1}
if {$done != 1 || [llength $steps] != 4} {error "termination"}
if {[lindex $steps 0] ne {7 0 3 8 0 8 0.950 1 true}} {error initial}
if {[lindex $steps 1] ne {7 -2 8 8 32 8 0.950 0 false}} {error repair1}
if {[lindex $steps 2] ne {7 -5 8 8 32 8 0.950 0 false}} {error repair2}
""")
            for remaining, connected in [(0, 1), (0, 0), (1, 1)]:
                env = dict(os.environ, HW2_DRT_ODB="original.odb", HW2_DRT_OUTPUT=tmp,
                           HW2_INITIAL_GUIDE="true", CONNECTED=str(connected),
                           REMAINING=str(remaining))
                r = subprocess.run(["tclsh", str(test), str(SCRIPTS / "drt_targeted_route.tcl")],
                                   capture_output=True, text=True, env=env)
                if remaining or not connected:
                    self.assertNotEqual(r.returncode, 0)
                    self.assertIn("incomplete routing", r.stderr)
                else:
                    self.assertEqual(r.returncode, 0, r.stderr)
                    self.assertIn("HW2_DETAILED_ROUTE_US=", r.stdout)
