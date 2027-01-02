#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU17 -DCPU_LEVEL=17 -s tb_regression -o "$build_dir/regression" \
    CPU17/{mdiv,mem,riscv,axi_mmio,ddr_cache,clint,uart_irq_gateway}.sv CPU17/top.v CPU17/tests/tb_regression.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
"${VVP:-vvp}" "$build_dir/regression"
CPU17/tests/run_axi_uart.sh
