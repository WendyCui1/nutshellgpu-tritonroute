read_db $::env(HW2_ORIGINAL_DB)
set dir $::env(HW2_AUDIT_OUT)
set block [ord::get_db_block]
proc dump_iterms {block file} {
  set f [open $file w]
  foreach i [$block getInsts] {
    set name [$i getName]
    foreach t [$i getITerms] {
      set mt [$t getMTerm]
      set n [$t getNet]
      set net ""
      if {$n ne "NULL"} {set net [$n getName]}
      puts $f "$name\t[$mt getName]\t[$mt getSigType]\t$net"
    }
  }
  close $f
}
dump_iterms $block $dir/before.tsv
global_connect
dump_iterms $block $dir/after.tsv
write_db $dir/6_route.odb
write_def $dir/final.def
write_cdl -masters /work/flow/lvs/sky130hd.cdl $dir/final.cdl
puts "HW2_CONNECTED=[design_is_routed -verbose]"
