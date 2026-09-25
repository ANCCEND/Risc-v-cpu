open_hw_manager
if {[catch {connect_hw_server} err]} {
    puts "HW_SERVER_ERROR=$err"
    exit 1
}
if {[catch {get_hw_targets} targets]} { set targets {} }
puts "HW_TARGET_COUNT=[llength $targets]"
foreach target $targets { puts "HW_TARGET=$target" }
disconnect_hw_server
close_hw_manager
