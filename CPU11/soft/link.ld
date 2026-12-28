OUTPUT_FORMAT("elf32-littleriscv");
OUTPUT_ARCH("riscv")

ENTRY(_start);
MEMORY {
  ROM(rxai) : ORIGIN = 0x0000, LENGTH = 16k
  RAM(wa) : ORIGIN = 0x4000, LENGTH = 112k
}

SECTIONS
{ 
  .text : { *(.text .text.*) } > ROM
  .rodata : { *(.rodata .rodata.*) } > RAM
  .data : { *(.data .data.* .sdata .sdata.*) } > RAM
  . = ALIGN(4);
  __bss_start = .;
  .bss : { __bss_start = .; *(.bss .bss.* .sbss .sbss.*) *(COMMON) . = ALIGN(4); __bss_end = .; } > RAM
}
