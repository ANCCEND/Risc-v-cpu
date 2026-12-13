# Non-project Vivado flow. Run inside the ASCII staging directory created by run.py.
set part xc7a100tcsg324-1
set debug [expr {[lsearch -exact $argv vio] >= 0}]
set defs [list SAOLEI_ROM SAOLEI_PIXEL]
set_param general.maxThreads 6
create_project -in_memory -part $part
if {$debug} {
    lappend defs SAOLEI_VIO
    create_ip -name vio -vendor xilinx.com -library ip -module_name pixel_vio -dir [pwd]
    set_property -dict [list CONFIG.C_NUM_PROBE_IN 1 CONFIG.C_NUM_PROBE_OUT 1 \
            CONFIG.C_PROBE_IN0_WIDTH 128 CONFIG.C_PROBE_OUT0_WIDTH 6 \
            CONFIG.C_PROBE_OUT0_INIT_VAL 0x00] [get_ips pixel_vio]
    set_property generate_synth_checkpoint false [get_files pixel_vio.xci]
    generate_target all [get_ips pixel_vio]
}
read_verilog [concat [glob rtl/*.v] [list board/cpu21_board_top.v]]
read_xdc cpu21_board_top.xdc
synth_design -top cpu21_board_top -part $part -verilog_define $defs -include_dirs [list rtl board]
if {![llength [get_clocks -quiet cpu_clk]]} {
    create_generated_clock -name cpu_clk -source [get_ports clk100] \
        -divide_by 2 [get_pins clk_div_reg/Q]
}
if {abs([get_property PERIOD [get_clocks cpu_clk]] - 20.0) > 0.001} {error "Incorrect CPU clock"}
if {![llength [get_cells -quiet -hier -filter {REF_NAME =~ RAMB*}]]} {error "Video ROM missing"}
report_utilization -file synth_area.rpt
opt_design
place_design
phys_opt_design
route_design
report_route_status -file route.rpt
report_utilization -file area.rpt
report_utilization -hierarchical -file modules.rpt
report_clock_interaction -file clocks.rpt
report_timing_summary -delay_type min_max -max_paths 12 -report_unconstrained -file timing.rpt
if {$debug} {report_bus_skew -file bus_skew.rpt}
report_drc -file drc.rpt
write_checkpoint -force saolei_routed.dcp
set setup [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set hold [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "PIXEL_TIMING setup=$setup hold=$hold"
if {$setup < 0 || $hold < 0} {error "Timing failed; do not program"}
if {$debug} {write_debug_probes -force saolei.ltx}
write_bitstream -force saolei.bit
puts "PASS_PIXEL_BUILD part=$part vio=$debug"
exit
