from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/time_command.py'


class TimerTests(unittest.TestCase):
    def run_case(self, code):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            result = subprocess.run([sys.executable, str(SCRIPT), str(d/'time.kv'),
                                     str(d/'out.log'), '--', sys.executable, '-c', code],
                                    capture_output=True, text=True)
            kv = dict(line.split('=', 1) for line in (d/'time.kv').read_text().splitlines())
            return result.returncode, kv, (d/'out.log').read_text()

    def test_success_and_log_capture(self):
        rc, kv, log = self.run_case('import sys; print("out"); print("err",file=sys.stderr)')
        self.assertEqual(rc, 0)
        self.assertIn('out', log)
        self.assertIn('err', log)
        self.assertGreater(float(kv['elapsed_s']), 0)
        self.assertGreater(int(kv['rss_kb']), 0)

    def test_failure_is_not_reported_as_success(self):
        rc, kv, _ = self.run_case('raise SystemExit(7)')
        self.assertEqual(rc, 7)
        self.assertEqual(int(kv['exit_code']), 7)

    def test_no_five_second_polling_floor(self):
        start = time.monotonic()
        rc, kv, _ = self.run_case('import time; time.sleep(0.08)')
        self.assertEqual(rc, 0)
        self.assertGreaterEqual(float(kv['elapsed_s']), 0.08)
        self.assertLess(time.monotonic() - start, 3)


if __name__ == '__main__':
    unittest.main()
