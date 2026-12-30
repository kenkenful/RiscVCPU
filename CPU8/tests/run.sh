#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU8 -DCPU_LEVEL=8  -s tb_regression -o "$build_dir/regression" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU8/riscv.sv CPU8/top.sv CPU8/imem.sv CPU8/dmem.sv tests/late_pipeline_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU8 -s top -o "$build_dir/smoke" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU8/riscv.sv CPU8/imem.sv CPU8/dmem.sv CPU8/top.sv
