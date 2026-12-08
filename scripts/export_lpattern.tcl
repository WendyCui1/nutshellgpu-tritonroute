# Read-only OpenDB export for the isolated FastGR-style L-pattern scorer.
read_db $::env(HW2_PATTERN_ODB)
set block [ord::get_db_block]
set grid [$block getGCellGrid]
set width [llength [$grid getGridX]]
set height [llength [$grid getGridY]]
if {$width < 2 || $height < 2} {
    error "checkpoint has no usable global routing grid"
}

set endpoints [open $::env(HW2_PATTERN_ENDPOINTS) {WRONLY CREAT EXCL}]
set pairs 0
set l_pairs 0
foreach net [$block getNets] {
    if {[$net getSigType] ni {SIGNAL CLOCK}} {
        continue
    }
    set terminals [$net getITerms]
    if {[llength $terminals] != 2 || [llength [$net getBTerms]] != 0} {
        continue
    }
    lassign [[lindex $terminals 0] getAvgXY] ok1 x1 y1
    lassign [[lindex $terminals 1] getAvgXY] ok2 x2 y2
    if {!$ok1 || !$ok2} {
        continue
    }
    set gx1 [$grid getXIdx $x1]
    set gy1 [$grid getYIdx $y1]
    set gx2 [$grid getXIdx $x2]
    set gy2 [$grid getYIdx $y2]
    if {$gx1 >= $width || $gx2 >= $width || $gy1 >= $height || $gy2 >= $height} {
        error "pin falls outside the checkpoint grid"
    }
    puts $endpoints "$gx1 $gy1 $gx2 $gy2"
    incr pairs
    if {$gx1 != $gx2 && $gy1 != $gy2} {
        incr l_pairs
    }
}
close $endpoints
if {$l_pairs == 0} {
    error "no two-pin nets span both routing axes"
}

set congestion [open $::env(HW2_PATTERN_GRID) {WRONLY CREAT EXCL}]
set layers {}
foreach layer [[[$block getDb] getTech] getLayers] {
    if {[$layer getRoutingLevel] > 0} {
        lappend layers [list [$layer getRoutingLevel] $layer]
    }
}
set layer_index 0
foreach item [lsort -integer -index 0 $layers] {
    lassign $item level layer
    switch -- [$layer getDirection] {
        HORIZONTAL { set axis H }
        VERTICAL { set axis V }
        default { error "unsupported direction on routing layer [$layer getName]" }
    }
    for {set y 0} {$y < $height} {incr y} {
        for {set x 0} {$x < $width} {incr x} {
            set capacity [$grid getCapacity $layer $x $y]
            set usage [$grid getUsage $layer $x $y]
            puts $congestion "$layer_index $axis $x $y $capacity $usage"
        }
    }
    incr layer_index
}
close $congestion
puts "HW2_LPATTERN grid=${width}x${height} layers=$layer_index pairs=$pairs two_bend_directions=$l_pairs"
