#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU10 -DCPU_LEVEL=10 -DUNIFIED_MEMORY -s tb_regression -o "$build_dir/regression" \
    CPU10/riscv.sv CPU10/mem.sv tests/native_regression.sv
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU10 -s top -o "$build_dir/smoke" \
    CPU10/riscv.sv CPU10/mem.sv CPU10/top.v
