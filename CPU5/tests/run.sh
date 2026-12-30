#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU5 -DCPU_LEVEL=5 -s tb_regression -o "$build_dir/regression" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU5/riscv.sv CPU5/top.sv CPU5/imem.sv CPU5/dmem.sv tests/pipeline_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU5 -s top -o "$build_dir/smoke" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU5/riscv.sv CPU5/imem.sv CPU5/dmem.sv CPU5/top.sv
