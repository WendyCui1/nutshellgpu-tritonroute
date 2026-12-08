"""Generate an isolated three-pass experiment from an existing course route."""
import argparse
from pathlib import Path


def screen(template, limit, initial_limit=None):
    if limit not in (2, 3):
        raise ValueError("first repair limit must be 2 or 3")
    retry = "lset schedule 1 2 3\n"
    stop = "    if {$markers == 0} {break}\n"
    end = "\ndrt::step_end\n"
    if any(template.count(line) != 1 for line in (retry, stop, end)):
        raise ValueError("unexpected repair loop in course stage")
    prefix = template.partition(end)[0]
    if initial_limit is not None:
        init="lset schedule 0 2 1\n"
        if initial_limit not in (1,2) or prefix.count(init)!=1:
            raise ValueError("unsupported initial routing limit or template")
        prefix=prefix.replace(init,f"lset schedule 0 2 {initial_limit}\n")
    return (prefix.replace(retry, f"lset schedule 1 2 {limit}\n")
            .replace(stop, "    if {$markers == 0 || $pass == 2} {break}\n")
            + '\nputs "HW2_PARTIAL_END pass=$pass markers=$markers"\n')


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("stage", type=Path)
    p.add_argument("limit", type=int, choices=(2, 3))
    p.add_argument("output", type=Path)
    p.add_argument("--initial-limit",type=int,choices=(1,2))
    args = p.parse_args()
    with args.output.open("x") as f:
        f.write(screen(args.stage.read_text(), args.limit,args.initial_limit))
