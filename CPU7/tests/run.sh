#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU7 -DCPU_LEVEL=7 -s tb_regression -o "$build_dir/regression" \
    CPU7/riscv.sv CPU7/imem.sv CPU7/dmem.sv tests/pipeline_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU7 -s top -o "$build_dir/smoke" \
    CPU7/riscv.sv CPU7/imem.sv CPU7/dmem.sv CPU7/top.v
