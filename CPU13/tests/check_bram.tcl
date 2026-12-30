# 実行例（生成物を作業ツリーに残さないよう、別ディレクトリから実行）:
# vivado -mode batch -source /path/to/CPU13/tests/check_bram.tcl
set cpu_dir [file normalize [file join [file dirname [info script]] ..]]
set_property include_dirs [list $cpu_dir] [current_fileset]
read_verilog -sv [file join $cpu_dir mem.sv]
synth_design -top mem -part xc7a100tcsg324-1 -mode out_of_context
report_utilization -file cpu13_bram_utilization.rpt
set brams [get_cells -hier -filter {REF_NAME =~ RAMB*}]
puts "CPU13_BRAM_COUNT=[llength $brams]"
foreach c $brams {
    puts "CPU13_BRAM_CELL=$c [get_property REF_NAME $c]"
}
if {[llength $brams] == 0} {
    error "CPU13 memory did not infer block RAM"
}
exit
