#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT

for cpu in ${*:-3 4 5 6 7 8 9 9_2 10 11 12 13 14}; do
    dir="CPU$cpu"
    sources=(CPU1/mdiv.sv "$dir/riscv.sv")
    defines=()
    if [[ $cpu == 14 ]]; then
        CPU14/tests/run.sh
        continue
    else
        sources+=(CPU0/axi_mmio.sv "$dir/top.sv")
        case "$cpu" in
            9|9_2|10|13) ;;
            *) sources+=("$dir/imem.sv" "$dir/dmem.sv") ;;
        esac
        case "$cpu" in
            9|9_2|10|13) sources+=("$dir/mem.sv"); defines+=(-DUNIFIED_MEMORY) ;;
        esac
        case "$cpu" in
            10|11|12|13) sources+=("$dir/clint.sv"); defines+=(-DCSR_EXCEPTIONS) ;;
        esac
        if [[ $cpu == 13 ]]; then
            defines+=(-DCPU13)
        fi
    fi
    "${IVERILOG:-iverilog}" -g2012 -I "$dir" "${defines[@]}" -s tb_axi_mmio \
        -o "$build_dir/sim" "${sources[@]}" tests/axi_mmio/tb.sv \
        2>"$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
    printf 'CPU%s ' "$cpu"
    "${VVP:-vvp}" "$build_dir/sim"
done
