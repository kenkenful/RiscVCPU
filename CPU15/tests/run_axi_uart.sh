#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
cp CPU15/soft/{make,boot.c,link.ld,start.S,test.c} "$build_dir/"
SD_BOOT_LBA=23 "$build_dir/make"
"${IVERILOG:-iverilog}" -g2012 -I CPU15 -s tb -o "$build_dir/sim" \
    CPU15/{axi_mmio,mdiv,riscv,mem,clint}.sv CPU15/top.v CPU15/tb.v CPU15/tests/tb_axi_uart.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
cd "$build_dir"
for error_mode in 0 1 2 3; do
    "${VVP:-vvp}" ./sim +DDR_ERROR="$error_mode"
done
