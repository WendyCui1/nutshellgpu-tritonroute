"""Embed a measured single-step policy in the course's complete stage 06."""
import argparse
from pathlib import Path


def course_stage(template, route, min_access=None, first_clip=None, reconnect_pg=False,
                 first_repair_limit=None, second_repair_limit=None, repair_clip=None):
    def once(text, old, new):
        if text.count(old) != 1:
            raise ValueError("unexpected stage structure: " + old)
        return text.replace(old, new)
    # The course script loads the libraries, database, and SDC and writes the
    # final database/DEF after filler insertion. Remove the pilot's duplicate I/O.
    for line in ('set result $::env(HW2_DRT_OUTPUT)', 'read_db $::env(HW2_DRT_ODB)',
                 'write_db $result/6_route.odb', 'write_def $result/route.def'):
        route=once(route,line+'\n','')
    if first_clip is not None:
        if first_clip not in (5,7):
            raise ValueError("unsupported initial clip width")
        route=once(route,'lset schedule 0 8 $guide',f'lset schedule 0 0 {first_clip}\nlset schedule 0 8 $guide')
    args='detailed_route -single_step_dr {*}$drt_args'
    if repair_clip is not None:
        if repair_clip not in (5,7):
            raise ValueError("unsupported first repair clip width")
        route=once(route, 'foreach args $schedule {',
                   f'lset schedule 1 0 {repair_clip}\nforeach args $schedule {{')
    if second_repair_limit is not None:
        if second_repair_limit not in (4,8):
            raise ValueError("unsupported second repair limit")
        route=once(route,'lset schedule 1 2 3\n',
                   f'lset schedule 1 2 3\nlset schedule 2 2 {second_repair_limit}\n')
    if first_repair_limit is not None:
        if first_repair_limit not in (2,3):
            raise ValueError("unsupported first repair limit")
        route=once(route,'lset schedule 1 2 3\n',f'lset schedule 1 2 {first_repair_limit}\n')
    if min_access is not None:
        if min_access not in (1,2,3):
            raise ValueError("unsupported access-point count")
        args+=f' -min_access_points {min_access}'
    route=once(route,'detailed_route -single_step_dr -output_drc $result/route.drc.rpt -verbose 1',args)
    if reconnect_pg:
        template=once(template,'filler_placement $FILL_CELLS\n',
                      'filler_placement $FILL_CELLS\nglobal_connect\n')
    return once(template,'detailed_route {*}$drt_args',route)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for k in ('template','route','out'):
        p.add_argument(k,type=Path)
    p.add_argument('--min-access',type=int,choices=(1,2,3))
    p.add_argument('--first-repair-limit',type=int,choices=(2,3))
    p.add_argument('--second-repair-limit',type=int,choices=(4,8))
    p.add_argument('--first-clip',type=int,choices=(5,7))
    p.add_argument('--repair-clip',type=int,choices=(5,7))
    p.add_argument('--reconnect-pg',action='store_true')
    a=p.parse_args()
    with a.out.open('x') as f:
        f.write(course_stage(a.template.read_text(),a.route.read_text(),a.min_access,a.first_clip,
                             a.reconnect_pg,a.first_repair_limit,a.second_repair_limit,a.repair_clip))
