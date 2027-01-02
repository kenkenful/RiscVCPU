#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
cp CPU17/soft/{make,boot.c,link.ld,start.S,uart_irq.c} "$build_dir/"
SD_BOOT_LBA=23 "$build_dir/make"
"${IVERILOG:-iverilog}" -g2012 -I CPU17 -s tb -o "$build_dir/sim" \
    CPU17/{axi_mmio,mdiv,riscv,mem,ddr_cache,clint,uart_irq_gateway}.sv CPU17/top.v CPU17/tb.v CPU17/tests/tb_axi_uart.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
cd "$build_dir"
for error_mode in 0 1 2 3 4; do
    "${VVP:-vvp}" ./sim +DDR_ERROR="$error_mode"
done
