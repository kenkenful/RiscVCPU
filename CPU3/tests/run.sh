#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -s tb_regression -o "$build_dir/regression" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU3/riscv.sv CPU3/top.sv CPU3/imem.sv CPU3/dmem.sv CPU3/tests/tb_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -s tb -o "$build_dir/smoke" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU3/riscv.sv CPU3/imem.sv CPU3/dmem.sv CPU3/top.sv CPU3/tb.v
