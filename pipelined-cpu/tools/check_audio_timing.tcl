# Create the report directory first, then run:
# vivado -mode batch -source check_audio_timing.tcl -tclargs 1 <report-dir>
# CLK_DIV=1 tests the 100 MHz CPU; CLK_DIV=2 tests the default 50 MHz CPU.
# Non-project flow: does not delete or modify existing Vivado projects.
# Vivado 2020.2 can crash on non-ASCII source paths on Windows. Map this repo
# to an ASCII drive with subst and run the script through that drive if needed.
if {[llength $argv] != 2} { error {expected CLK_DIV and output directory} }
set div [lindex $argv 0]
if {$div ni {1 2}} { error {CLK_DIV must be 1 or 2} }
set out_dir [lindex $argv 1]
if {![file isdirectory $out_dir]} { error "output directory must already exist: $out_dir" }
set root [file join [file dirname [info script]] ..]
set rtl_dir [file join $root srcs rtl]
set board_dir [file join $root srcs board]
set constr [file join $root srcs constrs cpu21_board_top.xdc]

read_verilog \
    [concat [glob [file join $rtl_dir *.v]] [list [file join $board_dir cpu21_board_top.v]]]
read_xdc $constr
synth_design -top cpu21_board_top -part xc7a100tcsg324-1 \
    -generic [list CLK_DIV=$div] -verilog_define {SAOLEI_ROM} \
    -include_dirs [list $rtl_dir $board_dir]
if {$div == 2 && [llength [get_clocks -quiet cpu_clk]] == 0} {
    create_generated_clock -name cpu_clk -source [get_ports {clk100}] \
        -divide_by 2 [get_pins {clk_div_reg/Q}]
}
report_utilization -file [file join $out_dir utilization.txt]
report_timing_summary -delay_type max -max_paths 10 \
    -file [file join $out_dir post_synth_timing.txt]
opt_design
place_design
route_design
report_timing_summary -delay_type max -max_paths 10 \
    -file [file join $out_dir post_route_timing.txt]
report_timing -delay_type max -max_paths 20 \
    -file [file join $out_dir worst_paths.txt]
puts "TIMING_REPORT_DIR=$out_dir"
