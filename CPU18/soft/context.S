    .section .text.switch_context,"ax",@progbits
    .balign 4
    .globl switch_context
    .type switch_context, @function
// a0: 次のコンテキストの保存SPへのポインタ、a1: 現在の保存SPへのポインタ。
// Cから呼ぶ協調型切り替え。呼び出し先保存レジスタと復帰アドレスを退避する。
// 64バイトのフレームで、スタックの16バイト境界を保つ。
switch_context:
    addi sp, sp, -64
    sw   s0, 0(sp)
    sw   s1, 4(sp)
    sw   s2, 8(sp)
    sw   s3, 12(sp)
    sw   s4, 16(sp)
    sw   s5, 20(sp)
    sw   s6, 24(sp)
    sw   s7, 28(sp)
    sw   s8, 32(sp)
    sw   s9, 36(sp)
    sw   s10, 40(sp)
    sw   s11, 44(sp)
    sw   ra, 48(sp)
    sw   sp, 0(a1)

    lw   sp, 0(a0)
    lw   s0, 0(sp)
    lw   s1, 4(sp)
    lw   s2, 8(sp)
    lw   s3, 12(sp)
    lw   s4, 16(sp)
    lw   s5, 20(sp)
    lw   s6, 24(sp)
    lw   s7, 28(sp)
    lw   s8, 32(sp)
    lw   s9, 36(sp)
    lw   s10, 40(sp)
    lw   s11, 44(sp)
    lw   ra, 48(sp)
    addi sp, sp, 64
    ret
    .size switch_context, .-switch_context
