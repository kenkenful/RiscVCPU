#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
cc=${RISCV_GCC:-/opt/riscv/bin/riscv32-unknown-elf-gcc}
prefix=${cc%gcc}
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
for cpu in ${*:-11 12}; do
    case "$cpu" in 11|12) ;; *) exit 1;; esac
    defs=(-DSPLIT_MEMORY)
    if [[ $cpu == 12 ]]; then defs+=(-DTHREE_STAGE); fi
    "${IVERILOG:-iverilog}" -g2012 -I "CPU$cpu" "${defs[@]}" -s tb_context -o "$build_dir/sim" \
        CPU0/axi_mmio.sv CPU1/mdiv.sv "CPU$cpu/riscv.sv" "CPU$cpu/clint.sv" "CPU$cpu/top.sv" "CPU$cpu/imem.sv" "CPU$cpu/dmem.sv" tests/context_switch/tb.sv \
        2> "$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
    for mode in interrupt tasks; do
        sources=(CPU11/soft/start.S CPU11/soft/test.c)
        if [[ $mode == tasks ]]; then
            "$cc" -march=rv32ima_zicsr -mabi=ilp32 -O0 -msmall-data-limit=0 -ffreestanding \
                -Dmain=demo_main -c CPU11/soft/test.c -o "$build_dir/demo.o"
            sources=(CPU11/soft/start.S "$build_dir/demo.o" tests/context_switch/tasks.c)
        fi
        "$cc" -march=rv32ima_zicsr -mabi=ilp32 -O0 -msmall-data-limit=0 -ffreestanding \
            -fno-builtin -nostdlib -nostartfiles -Wl,--no-relax -T CPU11/soft/link.ld \
            "${sources[@]}" -o "$build_dir/program.elf"
        "${prefix}objcopy" -O binary "$build_dir/program.elf" "$build_dir/program.bin"
        python3 - "$build_dir/program.bin" "$build_dir/program.hex" <<'PY'
import sys
from pathlib import Path
b=Path(sys.argv[1]).read_bytes()
if len(b)>131072: raise SystemExit('image too large')
b=b.ljust(131072,b'\0')
Path(sys.argv[2]).write_text(''.join(f'{int.from_bytes(b[i:i+4],"little"):08x}\n' for i in range(0,len(b),4)))
PY
        "${prefix}nm" "$build_dir/program.elf" > "$build_dir/symbols"
        end_pc=$(awk '$3=="_end" {print $1}' "$build_dir/symbols")
        fib_pc=$(awk '$3=="fib" {print $1}' "$build_dir/symbols")
        timer_pc=$(awk '$3=="Timer" {print $1}' "$build_dir/symbols")
        args=(+HEX="$build_dir/program.hex" +END="$end_pc" +FIB="$fib_pc" +TIMER="$timer_pc")
        if [[ $mode == tasks ]]; then
            done_addr=$(awk '$3=="task_done" {print $1}' "$build_dir/symbols")
            args+=(+TASK_DONE="$done_addr")
        fi
        printf 'CPU%s %s: ' "$cpu" "$mode"
        "${VVP:-vvp}" "$build_dir/sim" "${args[@]}"
    done
done
