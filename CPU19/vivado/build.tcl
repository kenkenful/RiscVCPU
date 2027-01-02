# vivado -mode batch -source CPU19/vivado/build.tcl -tclargs <Digilent board_files> <new project dir> ?100t|50t? ?boot.hex?
if {$argc < 2 || $argc > 4} {
    error "Usage: build.tcl <Digilent board_files> <new project dir> ?100t|50t? ?boot.hex?"
}
set board_repo [file normalize [lindex $argv 0]]
set build_dir [file normalize [lindex $argv 1]]
set model [lindex $argv 2]
if {$model eq ""} { set model 100t }
if {$model ni {100t 50t}} { error "Select 100t or 50t" }
if {[file exists $build_dir/cpu19.xpr]} { error "Select a new build directory" }
set root [file normalize [file join [file dirname [info script]] ../..]]
set_param board.repoPaths [list $board_repo]
set board [lindex [get_board_parts -latest_file_version digilentinc.com:nexys-a7-$model:part0:*] 0]
if {$board eq ""} { error "Nexys A7-$model board files not found in $board_repo" }
set boot_file [lindex $argv 3]
if {$boot_file eq ""} { set boot_file $root/CPU19/soft/boot.hex }
set boot_file [file normalize $boot_file]
if {![file exists $boot_file] || [file tail $boot_file] ne "boot.hex"} {
    error "Specify a generated boot.hex from CPU19/soft or CPU19/soft2"
}

create_project cpu19 $build_dir -part xc7a${model}csg324-1
set_property board_part $board [current_project]
add_files -norecurse [list $root/CPU19/vivado/cpu16_bd.v $root/CPU19/top.v \
    $root/CPU19/mem.sv $root/CPU19/riscv.sv $root/CPU19/define.sv \
    $root/CPU19/axi_mmio.sv $root/CPU19/ddr_cache.sv $root/CPU19/mdiv.sv \
    $root/CPU19/plic.sv $root/CPU19/clint.sv $root/CPU19/mmu.sv $root/CPU19/virtio.sv $boot_file]
set_property file_type {Memory Initialization Files} [get_files */boot.hex]
add_files -fileset constrs_1 -norecurse $root/CPU19/vivado/nexys_a7.xdc
set_property PROCESSING_ORDER LATE [get_files */nexys_a7.xdc]

create_bd_design system
create_bd_cell -type module -reference cpu16_bd cpu
set mig [create_bd_cell -type ip -vlnv xilinx.com:ip:mig_7series:4.2 mig]
set_property CONFIG.BOARD_MIG_PARAM Custom $mig
# Start from the board's DDR2 pinout and AXI timing preset.
set board_file [get_property FILE_NAME $board]
set mig_preset [file join $build_dir mig.prj]
set preset_input [open [file join [file dirname $board_file] mig.prj] r]
set preset_xml [read $preset_input]
close $preset_input
# Clocking Wizard buffers the oscillator and supplies all three clocks.
# Keep the board's DDR2 pinout/timing and select MIG's supported No Buffer input.
set preset_xml [regsub {<SystemClock>[^<]+</SystemClock>} $preset_xml {<SystemClock>No Buffer</SystemClock>}]
set preset_xml [regsub {(?s)<System_Clock>.*?</System_Clock>} $preset_xml {}]
set preset_output [open $mig_preset w]
puts -nonewline $preset_output $preset_xml
close $preset_output
set_property CONFIG.XML_INPUT_FILE $mig_preset $mig

set axi [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi]
set_property -dict {CONFIG.NUM_SI 1 CONFIG.NUM_MI 3} $axi
set uart [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_uartlite:2.0 uart]
set_property CONFIG.C_BAUDRATE 115200 $uart
set spi [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_quad_spi:3.2 spi]
set_property -dict {CONFIG.C_SPI_MODE 0 CONFIG.C_SCK_RATIO 16 CONFIG.Multiples16 8 \
    CONFIG.C_FIFO_DEPTH 16 CONFIG.C_USE_STARTUP 0} $spi
set cpu_clock [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz:6.0 cpu_clock]
set_property -dict {CONFIG.PRIM_IN_FREQ 100.000 CONFIG.USE_RESET false
    CONFIG.CLKOUT2_USED true CONFIG.CLKOUT3_USED true CONFIG.CLKOUT1_REQUESTED_OUT_FREQ 50.000
    CONFIG.CLKOUT2_REQUESTED_OUT_FREQ 100.000 CONFIG.CLKOUT3_REQUESTED_OUT_FREQ 200.000} $cpu_clock
set mig_resetn [create_bd_cell -type ip -vlnv xilinx.com:ip:util_vector_logic:2.0 mig_resetn]
set_property -dict {CONFIG.C_OPERATION and CONFIG.C_SIZE 1} $mig_resetn
foreach reset_name {rst_ddr rst_cpu} {
    set rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 $reset_name]
    set_property CONFIG.C_AUX_RESET_HIGH 1 $rst
}
set low [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 low]
set_property CONFIG.CONST_VAL 0 $low
set high [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 high]
set_property CONFIG.CONST_VAL 1 $high

connect_bd_intf_net [get_bd_intf_pins cpu/m_axi] [get_bd_intf_pins axi/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi/M00_AXI] [get_bd_intf_pins mig/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi/M01_AXI] [get_bd_intf_pins uart/S_AXI]
connect_bd_net [get_bd_pins uart/interrupt] [get_bd_pins cpu/uart_irq]
connect_bd_intf_net [get_bd_intf_pins axi/M02_AXI] [get_bd_intf_pins spi/AXI_LITE]
make_bd_intf_pins_external [get_bd_intf_pins mig/DDR2]
set_property name ddr2 [get_bd_intf_ports DDR2_0]

create_bd_port -dir I -type clk -freq_hz 100000000 CLK100MHZ
create_bd_port -dir I -type rst CPU_RESETN
set_property CONFIG.POLARITY ACTIVE_LOW [get_bd_ports CPU_RESETN]
connect_bd_net [get_bd_ports CLK100MHZ] [get_bd_pins cpu_clock/clk_in1]
connect_bd_net [get_bd_ports CPU_RESETN] [get_bd_pins mig_resetn/Op1]
connect_bd_net [get_bd_pins cpu_clock/clk_out2] [get_bd_pins mig/sys_clk_i]
connect_bd_net [get_bd_pins cpu_clock/clk_out3] [get_bd_pins mig/clk_ref_i]
connect_bd_net [get_bd_pins mig_resetn/Res] [get_bd_pins mig/sys_rst]
connect_bd_net [get_bd_pins mig/ui_clk] [get_bd_pins {rst_ddr/slowest_sync_clk axi/M00_ACLK}]
connect_bd_net [get_bd_pins cpu_clock/clk_out1] [get_bd_pins {cpu/clk rst_cpu/slowest_sync_clk
    uart/s_axi_aclk spi/s_axi_aclk spi/ext_spi_clk axi/ACLK axi/S00_ACLK axi/M01_ACLK axi/M02_ACLK}]
connect_bd_net [get_bd_pins mig/ui_clk_sync_rst] [get_bd_pins rst_ddr/ext_reset_in]
connect_bd_net [get_bd_pins mig/init_calib_complete] [get_bd_pins rst_ddr/dcm_locked]
connect_bd_net [get_bd_pins cpu_clock/locked] [get_bd_pins {rst_cpu/dcm_locked mig_resetn/Op2}]
connect_bd_net [get_bd_pins rst_ddr/peripheral_reset] [get_bd_pins rst_cpu/ext_reset_in]
connect_bd_net [get_bd_pins rst_ddr/peripheral_aresetn] [get_bd_pins {mig/aresetn axi/M00_ARESETN}]
connect_bd_net [get_bd_pins rst_cpu/peripheral_reset] [get_bd_pins cpu/reset]
connect_bd_net [get_bd_pins rst_cpu/interconnect_aresetn] [get_bd_pins axi/ARESETN]
connect_bd_net [get_bd_pins rst_cpu/peripheral_aresetn] [get_bd_pins {cpu/ddr_ready
    uart/s_axi_aresetn spi/s_axi_aresetn axi/S00_ARESETN axi/M01_ARESETN axi/M02_ARESETN}]
connect_bd_net [get_bd_pins low/dout] [get_bd_pins {rst_cpu/aux_reset_in rst_cpu/mb_debug_sys_rst
    rst_ddr/aux_reset_in rst_ddr/mb_debug_sys_rst}]
connect_bd_net [get_bd_pins high/dout] [get_bd_pins {spi/io0_i spi/ss_i}]

foreach {direction port pin} {
    I UART_TXD_IN uart/rx
    O UART_RXD_OUT uart/tx
    O SD_RESET low/dout
    O SD_SCK spi/sck_o
    O SD_CMD spi/io0_o
    I SD_DAT0 spi/io1_i
    O SD_DAT3 spi/ss_o
    O DDR_READY_LED mig/init_calib_complete
    O DDR_FAULT_LED cpu/ddr_fault
} {
    create_bd_port -dir $direction $port
    connect_bd_net [get_bd_ports $port] [get_bd_pins $pin]
}

set cpu_addr [get_bd_addr_spaces cpu/m_axi]
assign_bd_address -target_address_space $cpu_addr -offset 0x80000000 -range 128M \
    [get_bd_addr_segs -of_objects [get_bd_intf_pins mig/S_AXI]]
assign_bd_address -target_address_space $cpu_addr -offset 0x40600000 -range 64K [get_bd_addr_segs uart/S_AXI/Reg]
assign_bd_address -target_address_space $cpu_addr -offset 0x44a00000 -range 64K [get_bd_addr_segs spi/AXI_LITE/Reg]
validate_bd_design
save_bd_design
set bd [get_files */system.bd]
generate_target all $bd
add_files -norecurse [make_wrapper -files $bd -top]
set_property top system_wrapper [current_fileset]
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
set bit [get_property DIRECTORY [get_runs impl_1]]/system_wrapper.bit
if {![file exists $bit]} { error "Bitstream generation failed" }
puts "CPU19 bitstream: $bit"
