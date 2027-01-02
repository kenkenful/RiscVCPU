#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU12 -DCPU_LEVEL=12 -s tb_regression -o "$build_dir/regression" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU12/riscv.sv CPU12/clint.sv CPU12/top.sv CPU12/imem.sv CPU12/dmem.sv CPU12/tests/tb_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU12 -s top -o "$build_dir/smoke" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU12/riscv.sv CPU12/clint.sv CPU12/imem.sv CPU12/dmem.sv CPU12/top.sv
