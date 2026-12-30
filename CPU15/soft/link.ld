OUTPUT_FORMAT("elf32-littleriscv")
OUTPUT_ARCH("riscv")
ENTRY(_start)

/* ./make はローダーとSDカード用プログラムにBRAMとDDRの別アドレスを割り当てます。 */
PROVIDE(__ram_origin = 0x0000);
PROVIDE(__ram_length = 1K);
PROVIDE(__stack_size = 256);
MEMORY {
    RAM (rwx) : ORIGIN = __ram_origin, LENGTH = __ram_length
}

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
           "CPU15: program overlaps the reserved stack")
    .stack __stack_bottom (NOLOAD) : {
        . += __stack_size;
    } > RAM
}
