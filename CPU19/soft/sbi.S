    .section .text
    .balign 4
    .globl boot_supervisor
boot_supervisor:
    csrci mstatus, 8
    csrw mie, zero
    csrw mideleg, zero
    csrw satp, zero
    la t0, sbi_trap
    csrw mtvec, t0
    la t0, sbi_scratch_end
    csrw mscratch, t0
    // Delegate U-mode traps to the kernel. S-mode ECALL (9) stays in M-mode.
    li t0, 0xb1ff
    csrw medeleg, t0
    csrw mepc, a0
    li t0, 0x800                   // MPP = S, interrupts disabled.
    csrw mstatus, t0
    li a0, 0                       // hart ID
    li a1, 0                       // This kernel uses a fixed platform map.
    fence.i
    mret

    .balign 4
sbi_trap:
    // Preserve the caller's sp and the three temporaries used by this handler.
    csrrw sp, mscratch, sp
    addi sp, sp, -16
    sw t0, 0(sp)
    sw t1, 4(sp)
    sw t2, 8(sp)
    csrr t0, mcause
    li t1, 9
    bne t0, t1, .Lunexpected_trap
    li t0, 0x40600000
    li t1, 1
    beq a7, t1, .Lputchar
    li t1, 2
    beq a7, t1, .Lgetchar
    li a0, -2                      // SBI_ERR_NOT_SUPPORTED
    j .Lreturn

.Lputchar:
    lw t1, 8(t0)
    andi t1, t1, 8                 // TX FIFO full
    bnez t1, .Lputchar
    andi t1, a0, 255
    sw t1, 4(t0)
    li a0, 0
    j .Lreturn

.Lgetchar:
    lw t1, 8(t0)
    andi t1, t1, 1                 // RX FIFO valid
    li a0, -1
    beqz t1, .Lreturn
    lw a0, 0(t0)
    andi a0, a0, 255

.Lreturn:
    csrr t2, mepc
    addi t2, t2, 4
    csrw mepc, t2
    lw t0, 0(sp)
    lw t1, 4(sp)
    lw t2, 8(sp)
    addi sp, sp, 16
    csrrw sp, mscratch, sp
    mret

.Lunexpected_trap:
    // Keep mcause, mepc and mtval available for diagnostics.
    j .Lunexpected_trap

    .section .bss
    .balign 16
sbi_scratch:
    .space 16
sbi_scratch_end:
