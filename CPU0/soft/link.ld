OUTPUT_FORMAT("elf32-littleriscv")
OUTPUT_ARCH("riscv")
ENTRY(_start)

/* CPU0: 256ワード × 4バイト = 1 KiB。上位256バイトをスタックに予約します。 */
MEMORY {
    RAM (rwx) : ORIGIN = 0x0000, LENGTH = 1K
}

__stack_size = 256;
__stack_top = ORIGIN(RAM) + LENGTH(RAM);
__stack_bottom = __stack_top - __stack_size;

SECTIONS {
    .text : {
        KEEP(*(.text.start))
        *(.text .text.*)
    } > RAM
    .rodata : { *(.rodata .rodata.*) } > RAM
    .data : { *(.data .data.* .sdata .sdata.*) } > RAM
    .bss (NOLOAD) : {
        . = ALIGN(4);
        __bss_start = .;
        *(.bss .bss.* .sbss .sbss.*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > RAM
    __program_end = .;
    ASSERT(__program_end <= __stack_bottom,
           "CPU0: program exceeds 768 bytes and overlaps the 256-byte stack")
    .stack __stack_bottom (NOLOAD) : {
        . += __stack_size;
    } > RAM
}
