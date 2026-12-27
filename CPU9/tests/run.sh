#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU9 -DCPU_LEVEL=9 -DUNIFIED_MEMORY -s tb_regression -o "$build_dir/regression" \
    CPU9/riscv.sv CPU9/mem.sv tests/late_pipeline_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU9 -s top -o "$build_dir/smoke" \
    CPU9/riscv.sv CPU9/mem.sv CPU9/top.v
