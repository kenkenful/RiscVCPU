#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -s tb_regression -o "$build_dir/regression" \
    CPU2/mdiv.sv CPU2/mem.sv CPU2/riscv.sv CPU2/tests/tb_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -s tb -o "$build_dir/smoke" \
    CPU2/mdiv.sv CPU2/mem.sv CPU2/riscv.sv CPU2/axi_mmio.sv CPU2/top.v CPU2/tb.v
