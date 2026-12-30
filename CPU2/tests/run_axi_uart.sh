#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
cc=${RISCV_GCC:-/opt/riscv/bin/riscv32-unknown-elf-gcc}
prefix=${cc%gcc}
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
for opt in s; do
    "$cc" -march=rv32i -mabi=ilp32 -O"$opt" -msmall-data-limit=0 \
        -ffreestanding -fno-builtin -ffunction-sections -fdata-sections \
        -nostdlib -nostartfiles -Wl,--no-relax,--gc-sections \
        -T CPU2/soft/link.ld CPU2/soft/start.S CPU2/soft/test.c -lgcc -o "$build_dir/test.elf"
    "${prefix}objcopy" -O binary "$build_dir/test.elf" "$build_dir/test.bin"
    python3 - "$build_dir/test.bin" "$build_dir/test.hex" <<'PY'
from pathlib import Path
import sys
b = Path(sys.argv[1]).read_bytes()
if len(b) > 768:
    raise SystemExit('program too large')
b = b.ljust(1024, b'\0')
Path(sys.argv[2]).write_text(''.join(f'{int.from_bytes(b[i:i+4], "little"):08x}\n'
                                   for i in range(0, len(b), 4)))
PY
    "${prefix}nm" "$build_dir/test.elf" > "$build_dir/symbols"
    end_pc=$(awk '$3=="_end" {print $1}' "$build_dir/symbols")
    "${IVERILOG:-iverilog}" -g2012 -s tb_axi_uart -o "$build_dir/sim" \
        CPU2/mdiv.sv CPU2/mem.sv CPU2/riscv.sv CPU2/axi_mmio.sv CPU2/top.v CPU2/tests/tb_axi_uart.sv \
        2> "$build_dir/compile.log" || { cat "$build_dir/compile.log"; exit 1; }
    for error in 0 1 2; do
        printf 'O%s ' "$opt"
        "${VVP:-vvp}" "$build_dir/sim" +HEX="$build_dir/test.hex" +END="$end_pc" +ERROR="$error"
    done
done

# コード・静的データがスタックへ侵入すると、リンク時に拒否されることを確認します。
cat > "$build_dir/overflow.c" <<'C'
volatile unsigned char too_large[800];
int main(void) { return too_large[0]; }
C
if "$cc" -march=rv32i -mabi=ilp32 -Os -msmall-data-limit=0 \
    -ffreestanding -nostdlib -nostartfiles -Wl,--no-relax,--gc-sections \
    -T CPU2/soft/link.ld CPU2/soft/start.S "$build_dir/overflow.c" \
    -o "$build_dir/overflow.elf" > "$build_dir/overflow.log" 2>&1; then
    echo 'FAIL: oversized program was accepted' >&2
    exit 1
fi
if ! rg -q 'program exceeds 768 bytes' "$build_dir/overflow.log"; then
    cat "$build_dir/overflow.log"
    exit 1
fi
printf 'PASS linker rejects program/stack overlap\n'
