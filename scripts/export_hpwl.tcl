# Real placed-design geometry for the standalone HPWL correctness/scale tests.
# GNet trace integration uses the placer-owned pins; this exporter uses OpenDB
# ITerm average shapes and first BTerm locations and labels its scope separately.
read_db $::env(HW2_ODB)
set groups {}
set skipped 0
foreach net [[ord::get_db_block] getNets] {
    if {[$net getSigType] in {POWER GROUND}} { continue }
    set points {}
    foreach iterm [$net getITerms] {
        lassign [$iterm getAvgXY] valid x y
        if {!$valid} { error "ITerm has no geometry: [$net getName]" }
        lappend points $x $y
    }
    foreach bterm [$net getBTerms] {
        lassign [$bterm getFirstPinLocation] valid x y
        if {!$valid} { error "BTerm has no location: [$bterm getName]" }
        lappend points $x $y
    }
    lappend groups $points
}
set f [open $::env(HW2_HPWL_DATA) w]
puts $f HW2_HPWL_V1
puts $f [llength $groups]
foreach points $groups { puts $f "[expr {[llength $points]/2}] $points" }
close $f
puts "Exported [llength $groups] real OpenDB nets"
exit
