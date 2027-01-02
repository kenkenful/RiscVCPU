#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"${IVERILOG:-iverilog}" -g2012 -I CPU19 -DCPU_LEVEL=19 -s tb_regression -o "$build_dir/regression" \
    CPU19/{mdiv,mem,riscv,axi_mmio,ddr_cache,plic,clint,mmu,virtio}.sv CPU19/top.v CPU19/tests/tb_regression.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
"${VVP:-vvp}" "$build_dir/regression"
"${IVERILOG:-iverilog}" -g2012 -I CPU19 -s tb_sv32 -o "$build_dir/sv32" \
    CPU19/{mdiv,mem,riscv,axi_mmio,ddr_cache,plic,clint,mmu,virtio}.sv CPU19/top.v CPU19/tests/tb_sv32.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
"${VVP:-vvp}" "$build_dir/sv32"
"${IVERILOG:-iverilog}" -g2012 -I CPU19 -s tb_virtio -o "$build_dir/virtio" \
    CPU19/{mdiv,mem,riscv,axi_mmio,ddr_cache,plic,clint,mmu,virtio}.sv CPU19/top.v CPU19/tests/tb_virtio.sv \
    2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
"${VVP:-vvp}" "$build_dir/virtio"
bash CPU19/tests/run_axi_uart.sh
