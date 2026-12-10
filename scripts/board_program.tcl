# SPDX-License-Identifier: Apache-2.0
# Program the Basys 3 FPGA over JTAG (volatile: SRAM configuration only; this
# script never touches the QSPI configuration flash).
#   vivado -mode batch -nojournal -nolog -source scripts/board_program.tcl -tclargs <file.bit>
# Prints "PROGRAM OK DONE=1" or "PROGRAM FAIL ..." and exits non-zero on failure.
# Run it under `timeout` (scripts/board_selftest.py does): a missing cable can
# make the hardware server wait.
set bit [lindex $argv 0]
if {$bit eq "" || ![file exists $bit]} { puts "PROGRAM FAIL no bitstream '$bit'"; exit 2 }
open_hw_manager
if {[catch {connect_hw_server -url localhost:3121} e]} { puts "PROGRAM FAIL hw_server: $e"; exit 3 }
set targets [get_hw_targets]
if {[llength $targets] != 1} { puts "PROGRAM FAIL targets: '$targets'"; exit 4 }
open_hw_target [lindex $targets 0]
set dev [lindex [get_hw_devices xc7a35t*] 0]
if {$dev eq ""} { puts "PROGRAM FAIL no xc7a35t on [lindex $targets 0]"; exit 5 }
current_hw_device $dev
set_property PROGRAM.FILE $bit $dev
set_property PROBES.FILE {} $dev
if {[catch {program_hw_devices $dev} e]} { puts "PROGRAM FAIL program_hw_devices: $e"; exit 6 }
refresh_hw_device -update_hw_probes false $dev
set done [get_property REGISTER.IR.BIT5_DONE $dev]
close_hw_target
disconnect_hw_server
if {$done ne "1"} { puts "PROGRAM FAIL DONE=$done"; exit 7 }
puts "PROGRAM OK DONE=1"
exit 0
