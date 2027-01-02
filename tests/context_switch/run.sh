#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
cc=${RISCV_GCC:-/opt/riscv/bin/riscv32-unknown-elf-gcc}
prefix=${cc%gcc}
cpu=${1:-10}
case "$cpu" in 10|13) ;; *) exit 1 ;; esac
defines=()
if [[ $cpu == 13 ]]; then
    defines+=(-DPIPELINED_UNIFIED)
fi
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
"$cc" -march=rv32ima_zicsr -mabi=ilp32 -O0 -msmall-data-limit=0 -ffreestanding \
    -fno-builtin -nostdlib -nostartfiles -Wl,--no-relax -T CPU10/soft/link.ld \
    CPU10/soft/start.S CPU10/soft/test.c -o "$build_dir/program.elf"
"${prefix}objcopy" -O binary "$build_dir/program.elf" "$build_dir/program.bin"
python3 - "$build_dir/program.bin" "$build_dir/program.hex" <<'PY'
import sys
from pathlib import Path
b=Path(sys.argv[1]).read_bytes()
if len(b)>16384: raise SystemExit('program too large')
b=b.ljust(16384,b'\0')
Path(sys.argv[2]).write_text(''.join(f'{int.from_bytes(b[i:i+4],"little"):08x}\n' for i in range(0,len(b),4)))
PY
"${prefix}nm" "$build_dir/program.elf" > "$build_dir/symbols"
end_pc=$(awk '$3=="_end" {print $1}' "$build_dir/symbols")
fib_pc=$(awk '$3=="fib" {print $1}' "$build_dir/symbols")
timer_pc=$(awk '$3=="Timer" {print $1}' "$build_dir/symbols")
"${IVERILOG:-iverilog}" -g2012 -I "CPU$cpu" "${defines[@]}" -s tb_context -o "$build_dir/sim" \
    CPU0/axi_mmio.sv CPU1/mdiv.sv "CPU$cpu/riscv.sv" "CPU$cpu/clint.sv" "CPU$cpu/mem.sv" "CPU$cpu/top.sv" tests/context_switch/tb.sv \
    2> "$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
"${VVP:-vvp}" "$build_dir/sim" +HEX="$build_dir/program.hex" +END="$end_pc" +FIB="$fib_pc" +TIMER="$timer_pc"

# Build a second main while retaining the original startup and context switch routines.
"$cc" -march=rv32ima_zicsr -mabi=ilp32 -O0 -msmall-data-limit=0 -ffreestanding -fno-builtin \
    -Dmain=demo_main -c CPU10/soft/test.c -o "$build_dir/demo.o"
"$cc" -march=rv32ima_zicsr -mabi=ilp32 -O0 -msmall-data-limit=0 -ffreestanding \
    -fno-builtin -nostdlib -nostartfiles -Wl,--no-relax -T CPU10/soft/link.ld \
    CPU10/soft/start.S "$build_dir/demo.o" tests/context_switch/tasks.c -o "$build_dir/tasks.elf"
"${prefix}objcopy" -O binary "$build_dir/tasks.elf" "$build_dir/tasks.bin"
python3 - "$build_dir/tasks.bin" "$build_dir/tasks.hex" <<'PYCODE'
import sys
from pathlib import Path
b=Path(sys.argv[1]).read_bytes().ljust(16384,b'\0')
Path(sys.argv[2]).write_text(''.join(f'{int.from_bytes(b[i:i+4],"little"):08x}\n' for i in range(0,len(b),4)))
PYCODE
"${prefix}nm" "$build_dir/tasks.elf" > "$build_dir/symbols"
end_pc=$(awk '$3=="_end" {print $1}' "$build_dir/symbols")
done_addr=$(awk '$3=="task_done" {print $1}' "$build_dir/symbols")
"${VVP:-vvp}" "$build_dir/sim" +HEX="$build_dir/tasks.hex" +END="$end_pc" +FIB=0 +TIMER=0 +TASK_DONE="$done_addr"
