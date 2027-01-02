#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
cp CPU14/soft/{make,boot.c,link.ld,start.S,test.c} "$build_dir/"
SD_BOOT_LBA=23 "$build_dir/make"
"${IVERILOG:-iverilog}" -g2012 -I CPU14 -s tb_sd_ddr -o "$build_dir/sim" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv CPU14/{riscv,mem,top,clint}.sv CPU14/tests/tb_sd_ddr.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
cd "$build_dir"
"${VVP:-vvp}" ./sim
