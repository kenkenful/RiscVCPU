#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU9_2 -DCPU_LEVEL=92 -DDECODE_BRANCH -DUNIFIED_MEMORY -s tb_regression -o "$build_dir/regression" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU9_2/riscv.sv CPU9_2/top.sv CPU9_2/mem.sv tests/late_pipeline_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU9_2 -s top -o "$build_dir/smoke" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU9_2/riscv.sv CPU9_2/mem.sv CPU9_2/top.sv
