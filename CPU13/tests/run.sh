#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU13 -DCPU_LEVEL=13 -DUNIFIED_MEMORY -s tb_regression -o "$build_dir/regression" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU13/riscv.sv CPU13/clint.sv CPU13/mem.sv CPU13/top.sv CPU13/tests/tb_regression.sv 2> "$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU13 -s top -o "$build_dir/smoke" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU13/riscv.sv CPU13/clint.sv CPU13/mem.sv CPU13/top.sv 2> "$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
