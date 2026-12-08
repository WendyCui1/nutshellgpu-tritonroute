"""Record the peak host RSS of a single course GPU tool and validate its budget."""
import resource
import subprocess
import sys
from pathlib import Path


def main():
    limit_kib = int(sys.argv[1])
    report = Path(sys.argv[2])
    result = subprocess.run(sys.argv[3:])
    peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    if sys.platform == "darwin":
        peak = (peak + 1023) // 1024
    report.write_text(f"{peak}\n")
    if result.returncode:
        return result.returncode if result.returncode > 0 else 128 - result.returncode
    if peak > limit_kib:
        print(f"GPU process peak host RSS {peak} KiB exceeds {limit_kib} KiB", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
