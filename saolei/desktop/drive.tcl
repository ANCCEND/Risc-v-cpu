# Handshake with the local viewer in a private simulation directory.
# $stop in tb_saolei_mouse yields control after each completed transaction.
proc advance {} {
    run 100 ms
    if {![file exists frame.tmp]} {error "Missing framebuffer, check BRIDGE_ERROR"}
    file rename -force frame.tmp reply.dat
}
advance
set checks 0
while {![file exists close.req]} {
    if {[file exists mouse.req]} {
        file rename -force mouse.req input.dat
        advance
    } else {
        after 5
        # Don't leave a simulator running if the desktop client was killed.
        if {[incr checks] >= 500} {
            set checks 0
            if {![file exists alive] || [clock seconds]-[file mtime alive]>90} {break}
        }
    }
}
quit
