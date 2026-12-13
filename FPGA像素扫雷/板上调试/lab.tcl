# Run from the VIO build directory only. No cfgmem/Flash commands.
# vivado -mode batch -source lab.tcl -tclargs <USB-serial> load|read|play|load_test
if {[llength $argv]!=2} {error "Specify target serial and load, read, play or load_test"}
lassign $argv serial action
if {$action ni {load read play load_test}} {error "Unexpected action"}
if {![regexp {^[A-Za-z0-9]+$} $serial]} {error "Missing Digilent serial"}
foreach f {saolei.ltx saolei.bit} {
    if {![file isfile $f]} {error "Missing $f"}
}
open_hw_manager
connect_hw_server -url localhost:3121
set candidates [get_hw_targets -quiet "*/Digilent/$serial"]
if {[llength $candidates]!=1} {error "Expected one matching target"}
set target [lindex $candidates 0]
current_hw_target $target
open_hw_target $target
set devices [get_hw_devices -quiet]
if {[llength $devices]!=1} {error "Unexpected JTAG chain"}
set device [lindex $devices 0]
if {[get_property PART $device] ne "xc7a100t"} {error "Wrong device"}
current_hw_device $device
set_property PROBES.FILE [file normalize saolei.ltx] $device
if {$action in {load load_test}} {
    set_property PROGRAM.FILE [file normalize saolei.bit] $device
    program_hw_devices $device
    after 400
}
refresh_hw_device $device
puts "DEVICE=$device DONE=[get_property REGISTER.IR.BIT5_DONE $device]"
set vio [get_hw_vios -quiet -of_objects $device]
if {[llength $vio]!=1} {error "Missing VIO"}
set probes [get_hw_probes -of_objects $vio]
puts "PROBES=$probes"
set data [get_hw_probes -quiet -of_objects $vio *pixel_report*]
set keys [get_hw_probes -quiet -of_objects $vio *test_keys*]
if {[llength $data]!=1 || [llength $keys]!=1} {
    foreach p $probes {report_property $p}
    error "Check VIO probe names"
}
set_property INPUT_VALUE_RADIX HEX $data
set_property OUTPUT_VALUE_RADIX HEX $keys
proc sample {name} {
    global data vio scene won lost sw3 hid x y op left frames timer sig
    refresh_hw_vio $vio
    set val [string toupper [get_property INPUT_VALUE $data]]
    if {![regexp {^A7[0-9A-F]{30}$} $val]} {error "Unexpected video report $val"}
    scan [string range $val 2 7] %2x%2x%2x flags x y
    set scene [expr {$flags>>5}]
    set won [expr {($flags>>4)&1}]
    set lost [expr {($flags>>3)&1}]
    set sw3 [expr {($flags>>2)&1}]
    set hid [expr {($flags>>1)&1}]
    set op [string range $val 8 11]
    set left [string range $val 12 15]
    scan [string range $val 16 19] %x frames
    set timer [string range $val 20 23]
    set sig [string range $val 24 31]
    puts "SAMPLE $name scene=$scene cursor=$x,$y open=$op remaining=$left timer=$timer win=$won lost=$lost sw3=$sw3 hid=$hid frame=$frames rgb=$sig"
    flush stdout
}
proc check {condition message} {
    if {![uplevel 1 [list expr $condition]]} {error $message}
}
proc drive {v} {
    global keys
    set_property OUTPUT_VALUE [format %02X $v] $keys
    commit_hw_vio $keys
}
proc press {bits} {
    drive $bits
    after 28
    drive 0
    after 34
}
proc point {tx ty} {
    global x y
    # A real PS/2 mouse may have left a fractional-cell offset. Never click
    # before the displayed cursor position has been checked.
    for {set k 0} {$k<3 && ($x!=$tx || $y!=$ty)} {incr k} {
        set dx [expr {$tx-$x}]
        set dy [expr {$ty-$y}]
        for {set i 0} {$i<abs($dy)} {incr i} {press [expr {$dy>0?4:8}]}
        for {set i 0} {$i<abs($dx)} {incr i} {press [expr {$dx>0?1:2}]}
        after 22
        sample move
    }
    check {$x==$tx && $y==$ty} "Cursor mismatch"
}
proc click {name} {
    press 16
    after 54
    sample $name
}
proc exercise {} {
    global scene x y left op sw3 hid timer won lost sig
    check {!$sw3 && $scene==1 && $x==19 && $y==20} "Need normal boot menu, SW0..3 OFF"
    # The first easy game after reset has a repeatable time-register seed.
    point 19 14
    click easy_menu
    check {$scene==0} "Easy selection failed"
    check {$sig eq ($hid ? "AC2F3745" : "5B1233B9")} "Easy menu RGB signature mismatch"
    click easy
    check {$scene==3 && $left eq "0010"} "Easy start failed"
    check {$sig eq ($hid ? "8F96167E" : "78AB1282")} "Easy board RGB signature mismatch"
    click reveal
    check {$op eq "0009"} "Unexpected first reveal"
    after 1150
    sample clock
    check {$timer ne "0000"} "Timer did not start"
    point 15 18
    press 48
    after 80
    sample flag
    check {$left eq "0009"} "Flag not placed"
    click protected
    check {!$lost && $op eq "0009"} "Flag did not protect cell"
    press 48
    after 80
    sample unflag
    check {$left eq "0010"} "Flag not cleared"
    foreach idx {0 80 18 20 21 24 42 17 8 7 6} {
        point [expr {15+$idx%9}] [expr {10+$idx/9}]
        click "tile_$idx"
        check {!$lost} "Seed differs or an external event occurred"
    }
    check {$won && $op eq "0071" && $left eq "0000"} "No easy victory"
    set saved $timer
    after 1100
    sample frozen
    check {$timer eq $saved} "Timer did not freeze"
    click back
    check {$scene==0} "Return after win failed"
    point 19 18
    click hard_menu
    click hard
    check {$scene==5 && $left eq "0099"} "Hard start failed"
    check {$sig eq ($hid ? "F9174079" : "0E2A4485")} "Hard board RGB signature mismatch"
    click hard_open
    check {!$lost && $op ne "0000"} "First click failed"
    point 4 6
    click hard_exit
    check {$scene==2} "Return arrow failed"
    point 19 16
    click normal_menu
    click normal
    check {$scene==4 && $left eq "0040"} "Normal start failed"
    check {$sig eq ($hid ? "C5A99DFB" : "32949907")} "Normal board RGB signature mismatch"
    click normal_reveal
    # Look for a mine by clicking through the first few rows.
    for {set i 0} {$i<64 && !$lost} {incr i} {
        set r [expr {$i/16}]
        set c [expr {$r%2 ? 15-$i%16 : $i%16}]
        point [expr {12+$c}] [expr {7+$r}]
        click "test_$i"
    }
    check {$lost && !$won} "Loss path not reached"
    click restored
    check {$scene==1 && $x==19 && $y==20} "Menu not restored"
    puts "PASS_BOARD_GAME"
}
after 120
sample initial
set oldframe $frames
after 600
sample running
check {$frames!=$oldframe} "Video frame counter stalled"
if {$action in {play load_test} && $scene==1 && !$sw3 && ($x!=19 || $y!=20)} {
    point 19 20
    after 100
    sample initial
}
if {!$sw3 && $scene==1 && $x==19 && $y==20} {
    check {$sig eq ($hid ? "4462E5EA" : "B35FE116")} "Menu RGB signature mismatch"
    puts "PASS_MENU_RGB"
}
if {$action in {play load_test}} {
    set failed [catch {exercise} err]
    drive 0
    if {$failed} {error $err}
}
close_hw_target $target
disconnect_hw_server
close_hw_manager
exit
