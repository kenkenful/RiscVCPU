	.section .text.start
	.align 2
	.global _start
	.global _end
	.extern main

	// スタック範囲はlink.ldで定義します（0x300〜0x3ff）。
	.extern __stack_top
	.extern __bss_start
	.extern __bss_end

_start:
	j  init_reg

_end:
	j  _end

init_reg:
	li  x1, 0
	li  x2, 0
	li  x3, 0
	li  x4, 0
	li  x5, 0
	li  x6, 0
	li  x7, 0
	li  x8, 0
	li  x9, 0
	li  x10, 0
	li  x11, 0
	li  x12, 0
	li  x13, 0
	li  x14, 0
	li  x15, 0
	li  x16, 0
	li  x17, 0
	li  x18, 0
	li  x19, 0
	li  x20, 0
	li  x21, 0
	li  x22, 0
	li  x23, 0
	li  x24, 0
	li  x25, 0
	li  x26, 0
	li  x27, 0
	li  x28, 0
	li  x29, 0
	li  x30, 0
	li  x31, 0
	la  sp, __stack_top

	// 未初期化のグローバル変数を0にします。
	la  t0, __bss_start
	la  t1, __bss_end
clear_bss:
	bgeu t0, t1, call_main
	sw  zero, 0(t0)
	addi t0, t0, 4
	j   clear_bss

call_main:
	call  main
   	j  _end
