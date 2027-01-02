#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT

SD_BOOT_LBA=23 bash CPU19/soft/build_os.sh "${1:-CPU19/operating-system-in-1000-lines}" "$build_dir"
repo=$PWD
sources=("$repo"/CPU19/{axi_mmio,mdiv,riscv,mem,ddr_cache,plic,clint,mmu,virtio}.sv
         "$repo"/CPU19/{top.v,tb.v,tests/tb_axi_uart.sv})
cd "$build_dir"
if [[ -n ${VERILATOR:-} ]]; then
    "$VERILATOR" --binary --timing -j 4 -Wno-fatal --top-module tb \
        -I"$repo/CPU19" "${sources[@]}" >compile.log 2>&1 || { cat compile.log; exit 1; }
    stdbuf -oL ./obj_dir/Vtb +OS_BOOT
else
    "${IVERILOG:-iverilog}" -g2012 -I "$repo/CPU19" -s tb -o sim "${sources[@]}" \
        2>compile.log || { cat compile.log; exit 1; }
    "${VVP:-vvp}" -i ./sim +OS_BOOT
fi
