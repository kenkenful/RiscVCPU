#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
timer_period=4096
SOFT2_OUTPUT_DIR="$build_dir" SD_BOOT_LBA=23 TIMER_PERIOD_CYCLES="$timer_period" CPU16/soft2/make
"${IVERILOG:-iverilog}" -g2012 -I CPU16 -s tb -o "$build_dir/sim" \
    CPU16/{axi_mmio,mdiv,riscv,mem,ddr_cache,clint}.sv CPU16/top.v CPU16/tb.v CPU16/tests/tb_axi_uart.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
cd "$build_dir"
"${VVP:-vvp}" ./sim +TIMER_TASKS +TIMER_PERIOD="$timer_period"
