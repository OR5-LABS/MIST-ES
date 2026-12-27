# vivado -mode batch -source scripts/build.tcl -tclargs <firmware.mem> <CLK_MHZ> <out dir> [SECURE 0|1]
# Exits non-zero (and writes no bitstream) if timing is not met.
lassign $argv mem mhz out secure
if {$secure eq ""} { set secure 0 }
set root [file normalize [file join [file dirname [info script]] ..]]
set rtl  [file normalize $root/../../rtl]
set cells [file normalize $root/../../rtl/common]
file mkdir $out
file copy -force [file normalize $mem] $out/firmware.mem
cd $out
read_verilog -sv [list $cells/mist_es_pkg.sv $cells/mist_es_alu.sv $cells/mist_es_branch.sv $cells/mist_es_csr.sv $cells/mist_es_decode.sv $cells/mist_es_immgen.sv $cells/mist_es_muldiv.sv $cells/mist_es_pmp.sv $cells/mist_es_regfile.sv $cells/mist_es_regfile_ecc.sv $cells/mist_es_rvc.sv]
read_verilog -sv [list $rtl/mist_es_core.sv $root/rtl/arty_soc.sv $root/rtl/arty_top.sv]
read_xdc $root/rtl/arty_a7_100t.xdc
read_mem firmware.mem
synth_design -top arty_top -part xc7a100tcsg324-1 -include_dirs [list $cells $rtl] -generic CLK_MHZ=$mhz -generic SECURE=1'b$secure
opt_design -directive Explore
place_design -directive ExtraTimingOpt
phys_opt_design -directive AggressiveExplore
route_design -directive AggressiveExplore
phys_opt_design -directive AggressiveExplore
report_utilization     -file util.rpt
report_utilization     -hierarchical -file util_hier.rpt
report_timing_summary  -file timing.rpt
report_timing -max_paths 30 -nworst 1 -unique_pins -file paths.rpt
set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -hold]]
puts "RESULT clk=${mhz}MHz SECURE=$secure WNS=$wns WHS=$whs"
if {$wns < 0 || $whs < 0} { puts "ERROR: timing not met, do not use this bitstream"; exit 1 }
write_bitstream -force core.bit
