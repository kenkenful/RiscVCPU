#!/usr/bin/env bash
set -euo pipefail

soft_dir=$(cd -- "$(dirname -- "$0")" && pwd)
os_src=$(realpath -- "${1:-$soft_dir/../operating-system-in-1000-lines}")
output_dir=${2:-$soft_dir/os-build}
mkdir -p -- "$output_dir"
output_dir=$(realpath -- "$output_dir")
clang=${CLANG:-clang}
gcc=${RISCV_GCC:-/opt/riscv/bin/riscv32-unknown-elf-gcc}
prefix=${gcc%gcc}
nm=${prefix}nm
ld=${prefix}ld
objcopy=${prefix}objcopy
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT

cflags=(--target=riscv32-unknown-elf -march=rv32ima_zicsr_zifencei -mabi=ilp32
        -msmall-data-limit=0 -mno-relax -std=c11 -O2 -Wall -Wextra
        -ffreestanding -fno-stack-protector -fno-pic)
for name in common shell user kernel; do
    "$clang" "${cflags[@]}" -c "$os_src/$name.c" -o "$check_dir/$name.o"
done

"$ld" -m elf32lriscv --no-relax -T "$os_src/user.ld" -o "$check_dir/shell.elf" \
    "$check_dir"/{shell,user,common}.o
"$objcopy" --set-section-flags .bss=alloc,contents -O binary "$check_dir/shell.elf" "$check_dir/shell.bin"
(
    cd "$check_dir"
    "$objcopy" -I binary -O elf32-littleriscv shell.bin shell.bin.o
)
"$ld" -m elf32lriscv --no-relax -T "$os_src/kernel.ld" -o "$check_dir/kernel.elf" \
    "$check_dir"/{kernel,common,shell.bin}.o
"$objcopy" -O binary "$check_dir/kernel.elf" "$check_dir/kernel.bin"
"$nm" "$check_dir/kernel.elf" > "$check_dir/kernel.symbols"
kernel_base=$(awk '$3=="__kernel_base" {print $1}' "$check_dir/kernel.symbols")
boot_entry=$(awk '$3=="boot" {print $1}' "$check_dir/kernel.symbols")
ram_end=$(awk '$3=="__free_ram_end" {print $1}' "$check_dir/kernel.symbols")
if [[ $kernel_base != 80200000 || $boot_entry != "$kernel_base" ]] ||
    [[ ! $ram_end =~ ^[0-9a-fA-F]+$ ]] || (( 16#$ram_end > 0x87e00000 )); then
    echo 'CPU19: kernel entry or allocator does not fit the DDR layout' >&2
    exit 1
fi
(
    cd "$os_src/disk"
    tar -b 1 --format=ustar -cf "$check_dir/disk.tar" -- *.txt
)
"$soft_dir/make" --os "$check_dir/kernel.bin" "$check_dir/disk.tar" "$output_dir"
cp -- "$check_dir"/{kernel.elf,kernel.bin,shell.elf,disk.tar} "$output_dir/"
