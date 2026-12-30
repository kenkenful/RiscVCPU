#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -s tb_regression -o "$build_dir/regression" \
    CPU1/mdiv.sv CPU1/riscv.sv CPU1/tests/tb_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -s tb -o "$build_dir/smoke" \
    CPU1/mdiv.sv CPU1/riscv.sv CPU1/axi_mmio.sv CPU1/top.v CPU1/tb.v
