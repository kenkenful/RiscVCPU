#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU11 -DCPU_LEVEL=11  -s tb_regression -o "$build_dir/regression" \
    CPU11/riscv.sv CPU11/imem.sv CPU11/dmem.sv tests/native_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU11 -s top -o "$build_dir/smoke" \
    CPU11/riscv.sv CPU11/imem.sv CPU11/dmem.sv CPU11/top.v
