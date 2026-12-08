"""Derive a resource-budget routing experiment from the measured stage script."""
import argparse
from pathlib import Path


def replace_one(text, old, new):
    if text.count(old) != 1:
        raise ValueError("route input differs from the measured script: " + old)
    return text.replace(old, new)


def generate(route, stall, first_cap, repair_cap):
    route = replace_one(route, "lset schedule 0 8 $guide",
                        f"lset schedule 0 2 {first_cap}\nlset schedule 0 8 $guide")
    route = replace_one(route, "set begin [clock microseconds]",
                        f"lset schedule 1 2 {repair_cap}\nset begin [clock microseconds]")
    if stall:
        route = replace_one(route, "set pass 0", stall + "\nset policy [dict create attempts 0 previous -1 latest -1]\nset pass 0")
        route = replace_one(route, "    set t [clock microseconds]",
                            "    set args [drt_budget::repair_args $args policy]\n"
                            "    puts \"HW2_ARGS=$pass $args\"\n    set t [clock microseconds]")
        route = replace_one(route, "    if {$markers == 0}",
                            "    drt_budget::observe $markers policy\n    if {$markers == 0}")
    return route


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("input", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--first-cap", type=int, choices=(1, 2, 3), required=True)
    p.add_argument("--repair-cap", type=int, choices=(1, 3, 8), required=True)
    p.add_argument("--stall-policy", type=Path)
    a = p.parse_args()
    generated = generate(a.input.read_text(), a.stall_policy.read_text() if a.stall_policy else "",
                         a.first_cap, a.repair_cap)
    with a.output.open("x") as f:
        f.write(generated)
