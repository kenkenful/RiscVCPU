#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
cc=${RISCV_GCC:-/opt/riscv/bin/riscv32-unknown-elf-gcc}
prefix=${cc%gcc}
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
for cpu in ${*:-3 4 5 6 7 8 9}; do
    layout=()
    if [[ $cpu == 11 || $cpu == 12 ]]; then
        layout=(-Wl,--defsym=TEST_DATA_BASE=0x4000 -Wl,--defsym=TEST_STACK_TOP=0x1fff0)
    fi
for opt in 0 2; do
    "$cc" -march=rv32i -mabi=ilp32 -O"$opt" -fno-optimize-sibling-calls \
        -msmall-data-limit=0 -ffreestanding -fno-builtin -nostdlib -nostartfiles \
        "${layout[@]}" -Wl,--no-relax -T tests/fibonacci/link.ld \
        tests/fibonacci/start.S tests/fibonacci/main.c -o "$build_dir/program.elf"
    "${prefix}objcopy" -O binary "$build_dir/program.elf" "$build_dir/program.bin"
    python3 - "$build_dir/program.bin" "$build_dir/program.hex" <<'PY'
import sys
from pathlib import Path
binary = Path(sys.argv[1]).read_bytes()
if len(binary) > 16384:
    raise SystemExit('program too large')
binary = binary.ljust(16384, b'\0')
Path(sys.argv[2]).write_text(''.join(f'{int.from_bytes(binary[i:i+4], "little"):08x}\n' for i in range(0,len(binary),4)))
PY
    "${prefix}nm" "$build_dir/program.elf" > "$build_dir/symbols"
    result_addr=$(awk '$3=="results" {print $1}' "$build_dir/symbols")
    done_addr=$(awk '$3=="done" {print $1}' "$build_dir/symbols")
        sources=(CPU0/axi_mmio.sv CPU1/mdiv.sv "CPU$cpu/riscv.sv" "CPU$cpu/top.sv")
        case "$cpu" in
            9|9_2|10|13) ;;
            *) sources+=("CPU$cpu/imem.sv" "CPU$cpu/dmem.sv") ;;
        esac
        case "$cpu" in
            3|4|5|6|7|8|9|9_2|10|11|12|13) ;;
            *) printf 'Unsupported CPU: %s\n' "$cpu" >&2; exit 1 ;;
        esac
        case "$cpu" in
            10|11|12|13) sources+=("CPU$cpu/clint.sv") ;;
        esac
        defines=("-DCPU_LABEL=\"$cpu\"")
        if [[ $cpu == 11 || $cpu == 12 ]]; then defines+=(-DNATIVE_EXCEPTIONS -DCPU11_LAYOUT); fi
        if [[ $cpu == 9 || $cpu == 9_2 || $cpu == 10 || $cpu == 13 ]]; then
            sources+=("CPU$cpu/mem.sv")
            defines+=(-DUNIFIED_MEMORY)
            if [[ $cpu == 10 || $cpu == 13 ]]; then defines+=(-DNATIVE_EXCEPTIONS); fi
        fi
        "${IVERILOG:-iverilog}" -g2012 -I "CPU$cpu" "${defines[@]}" -s tb_fibonacci \
            -o "$build_dir/sim" "${sources[@]}" tests/fibonacci/tb.sv \
            2> "$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
        printf 'O%s ' "$opt"
        "${VVP:-vvp}" "$build_dir/sim" +HEX="$build_dir/program.hex" +RESULT="$result_addr" +DONE="$done_addr"
    done
 done
