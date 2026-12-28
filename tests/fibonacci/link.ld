OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
    . = 0;
    .text : { *(.text.start) *(.text*) *(.rodata*) }
    ASSERT(. < 0x800, "program exceeds test code region")
    . = DEFINED(TEST_DATA_BASE) ? TEST_DATA_BASE : 0x800;
    .data : { *(.data*) *(.sdata*) }
    . = ALIGN(4);
    __bss_start = .;
    .bss : { *(.bss*) *(.sbss*) *(COMMON) }
    . = ALIGN(4);
    __bss_end = .;
    __stack_top = DEFINED(TEST_STACK_TOP) ? TEST_STACK_TOP : 0x3ff0;
    /DISCARD/ : { *(.comment*) *(.eh_frame*) }
}
