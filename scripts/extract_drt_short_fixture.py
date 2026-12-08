"""Extract routed signal geometry and reported two-net shorts from a round DEF."""
import argparse
from collections import Counter, defaultdict
from decimal import Decimal
from pathlib import Path
import re

import klayout.db as db


def canonical(name):
    return re.sub(r'\\(.)', r'\1', name)


def extract_markers(report, dbu):
    checks = []
    types = Counter()
    pattern = re.compile(r'bbox = \(([-.\d]+), ([-.\d]+)\) - \(([-.\d]+), ([-.\d]+)\) on Layer (\S+)')
    for section in report.read_text().split('violation type: ')[1:]:
        if section.splitlines()[0] != 'Short':
            continue
        src, bbox = section.splitlines()[1:3]
        names = src.strip().removeprefix('srcs: ').split()
        if len(names) != 2 or not all(n.startswith('net:') for n in names):
            types['other'] += 1
            continue
        match = pattern.fullmatch(bbox.strip())
        points = [Decimal(v) / dbu for v in match.groups()[:4]]
        if any(v != int(v) for v in points):
            raise ValueError('off-grid marker')
        layer = match[5]
        checks.append((*( (canonical(n[4:]),layer) for n in names), tuple(map(int,points))))
        types['two_signal_or_supply_nets'] += 1
    return checks, types


def load_layout(def_file, lefs):
    options = db.LoadLayoutOptions()
    cfg = options.lefdef_config
    cfg.lef_files = [str(p.resolve()) for p in lefs]
    cfg.net_property_name = 'net'
    for item in ('blockages','cell_outlines','fills','labels','lef_labels','lef_pins',
                 'obstructions','pins','placement_blockages','regions','special_routing'):
        setattr(cfg, 'produce_' + item, False)
    layout = db.Layout()
    layout.read(str(def_file), options)
    return layout


def via_placements(path):
    """Course DEF emits one unrotated via per path. Reject unhandled suffixes."""
    net = None
    started = False
    with path.open() as f:
        for line in f:
            text = line.strip()
            if text.startswith('NETS '):
                started = True
            elif not started:
                continue
            elif text == 'END NETS':
                return
            elif text.startswith('- '):
                net = canonical(text.split()[1])
            elif text.startswith(('NEW ', '+ ROUTED ')):
                suffix = text.rsplit(')',1)[-1].rstrip(' ;')
                if suffix:
                    m = re.fullmatch(r'.*\(\s*(-?\d+)\s+(-?\d+)\s*\)\s+(\w+)\s*;?', text)
                    if not m:
                        raise ValueError(f'unhandled DEF path: {text}')
                    yield net, m[3], int(m[1]), int(m[2])


def shape_box(shape):
    if not shape.is_box() and not shape.polygon.is_box():
        raise ValueError('nonrectangular routing shape')
    b = shape.bbox()
    return b.left,b.bottom,b.right,b.top


def main():
    p=argparse.ArgumentParser(description=__doc__)
    for arg in ('def_file','drc','output'):
        p.add_argument(arg,type=Path)
    p.add_argument('lefs',type=Path,nargs='+')
    a=p.parse_args()
    ly=load_layout(a.def_file,a.lefs)
    dbu=Decimal(str(ly.dbu))
    units=re.search(r'^UNITS DISTANCE MICRONS (\d+) ;',a.def_file.read_text(),re.M)
    if Decimal(units[1])*dbu != 1:
        raise ValueError('DEF and layout units differ')
    checks,counts=extract_markers(a.drc,dbu)
    signal_nets=set()
    with a.def_file.open() as f:
        for line in f:
            if line.startswith('NETS '):
                break
        for line in f:
            if line.startswith('END NETS'):
                break
            if line.lstrip().startswith('- '):
                signal_nets.add(canonical(line.split()[1]))
    signal_checks = [q for q in checks if q[0][0] in signal_nets and q[1][0] in signal_nets]
    counts['excluded_special_nets'] = len(checks) - len(signal_checks)
    checks = signal_checks
    ids={pair:i for i,pair in enumerate(sorted({key for n1,n2,_ in checks for key in (n1,n2)}))}
    layer_ids={ly.get_info(i).name:i for i in ly.layer_indices()}
    wanted={key[1] for key in ids}
    geometry=defaultdict(list)
    top=ly.top_cell()
    for layer in wanted:
        for shape in top.shapes(layer_ids[layer]).each():
            name=shape.property('net')
            if name is None:
                raise ValueError('signal wire has no net')
            key=(canonical(name),layer)
            if key in ids:
                geometry[key].append(shape_box(shape))
    counts['wire_rects']=sum(map(len,geometry.values()))
    masters={}
    seen=Counter()
    for net,via,x,y in via_placements(a.def_file):
        if via not in masters:
            cell=ly.cell('VIA_'+via)
            if cell is None:
                raise ValueError(f'unknown via {via}')
            masters[via]=[(layer,shape_box(s)) for layer in wanted for s in cell.shapes(layer_ids[layer]).each()]
        seen[via,x,y]+=1
        for layer,(xl,yl,xh,yh) in masters[via]:
            key=(net,layer)
            if key in ids:
                geometry[key].append((xl+x,yl+y,xh+x,yh+y))
                counts['via_rects']+=1
    instantiated=Counter()
    for inst in top.each_inst():
        if inst.cell.name.startswith('VIA_') and inst.cell.name[4:] in masters:
            if inst.trans.angle!=0 or inst.trans.is_mirror() or inst.is_regular_array():
                raise ValueError('unsupported via transform')
            instantiated[inst.cell.name[4:],inst.trans.disp.x,inst.trans.disp.y]+=1
    if seen!=instantiated:
        raise ValueError(f'unmatched signal vias {sum((seen-instantiated).values())}, extra {sum((instantiated-seen).values())}')
    counts['verified_signal_vias']=sum(seen.values())
    with a.output.open('x') as f:
        print(len(ids),len(checks),file=f)
        for key in ids:
            boxes=geometry[key]
            print(len(boxes),file=f)
            for b in boxes:
                print(*b,file=f)
        for n1,n2,box in checks:
            print(ids[n1],ids[n2],*box,file=f)
    print(dict(counts), 'net_layers=',len(ids),'empty_net_layers=',sum(not geometry[k] for k in ids))


if __name__=='__main__':
    main()
