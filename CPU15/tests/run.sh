#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU15 -DCPU_LEVEL=15 -s tb_regression -o "$build_dir/regression" \
    CPU15/{mdiv,mem,riscv,axi_mmio,clint}.sv CPU15/top.v CPU15/tests/tb_regression.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
"${VVP:-vvp}" "$build_dir/regression"
CPU15/tests/run_axi_uart.sh
