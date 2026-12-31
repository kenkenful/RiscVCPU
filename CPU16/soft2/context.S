    .section .text.timer_context,"ax",@progbits
    .balign 4
    .globl timer_trap
    .type timer_trap, @function
// 128バイトのフレーム。0番目はmepc、1～31番目はx1～x31。
timer_trap:
    addi sp, sp, -128
    .irp n,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    sw x\n, (4*\n)(sp)
    .endr
    addi t0, sp, 128
    sw t0, 8(sp)
    csrr t0, mepc
    sw t0, 0(sp)
    mv a0, sp
    call timer_schedule
    j restore_context
    .size timer_trap, .-timer_trap

    .globl start_first_task
    .type start_first_task, @function
// 初回のmretでMモードに戻り、MPIEからMIEを有効化する。
start_first_task:
    li t0, 0x1880
    csrs mstatus, t0
    .size start_first_task, .-start_first_task

// a0は次のタスクのフレームを指す。spは最後に復元する。
restore_context:
    mv sp, a0
    lw t0, 0(sp)
    csrw mepc, t0
    .irp n,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    lw x\n, (4*\n)(sp)
    .endr
    lw sp, 8(sp)
    mret
