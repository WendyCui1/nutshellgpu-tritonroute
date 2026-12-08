"""Add post-CTS cell mirroring to the course global-routing stage."""
import sys
from pathlib import Path


def with_mirroring(template):
    marker="global_route -congestion_report_file"
    if template.count(marker)!=1 or "optimize_mirroring" in template:
        raise ValueError("unexpected course global-routing stage")
    return template.replace(marker,"optimize_mirroring\ncheck_placement -verbose\n"+marker)


if __name__=="__main__":
    source,destination=map(Path,sys.argv[1:])
    with destination.open("x") as f:
        f.write(with_mirroring(source.read_text()))
