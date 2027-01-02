`define UART_ADDR 32'h40600004
`define IMEM dut.mem0.mem
`define DMEM dut.mem0.mem
`define DATA_LIMIT 32'h4000
`define DATA_BASE 32'h100
`timescale 1ns/1ps
module tb_regression;
    reg clk = 1, reset = 1;
    wire uart_en;
    reg trap = 0;
    wire [7:0] uart_tx_data;
    reg [3:0] trap_cause;
    integer checks = 0, uart_count = 0;
    reg [7:0] last_uart;
    top #(.AXI_MMIO(1'b0), .MEM_FILE("")) dut (
        .clk(clk), .reset(reset), .ddr_ready(1'b1), .uart_irq(1'b0),
        .uart_en(uart_en), .uart_tx_data(uart_tx_data));
    wire execution_valid = dut.riscv_0.state == dut.riscv_0.EXECUTE;
    always @(posedge clk) begin
        if (reset) begin trap = 0; trap_cause = 0; end
        else if (dut.riscv_0.exception_take) begin trap = 1; trap_cause = dut.riscv_0.exception_code; end
    end
    always @(posedge clk) if (!reset && uart_en) begin
        uart_count = uart_count + 1;
        last_uart = uart_tx_data;
    end
    function automatic [31:0] r_inst(input [6:0] f7, input [2:0] f3);
        r_inst = {f7,5'd2,5'd1,f3,5'd3,7'h33};
    endfunction
    function automatic [31:0] i_inst(input [11:0] imm, input [2:0] f3, input [6:0] op);
        i_inst = {imm,5'd1,f3,5'd3,op};
    endfunction
    function automatic [31:0] s_inst(input [11:0] imm, input [2:0] f3);
        s_inst = {imm[11:5],5'd2,5'd1,f3,imm[4:0],7'h23};
    endfunction
    function automatic [31:0] amo(input [4:0] op, input [4:0] dest);
        amo = {op,2'b00,(op==2 ? 5'd0:5'd2),5'd1,3'b010,dest,7'h2f};
    endfunction
    task automatic tick;
        #5 clk = 0;
        #5 clk = 1;
        #1;
    endtask
    task automatic check(input bit ok, input string label_text);
        checks = checks + 1;
        if (!ok) $fatal(1,"CPU%0d FAIL %s pc=%h cause=%h",`CPU_LEVEL,label_text,dut.riscv_0.pc,trap_cause);
    endtask
    task automatic setup(input [31:0] instruction, input [31:0] a, b);
        reset = 1;
        tick(); tick();
        for (integer j=0;j<64;j=j+1) `IMEM[j] = 32'h00000013;
        for (integer j=1;j<32;j=j+1) dut.riscv_0.regfile[j] = 0;
        `IMEM[0] = instruction;
        `IMEM[1] = 32'h00100073; // EBREAK is the test program terminator.
        dut.riscv_0.regfile[1] = a;
        dut.riscv_0.regfile[2] = b;
        dut.riscv_0.regfile[3] = 32'hdeadbeef;
        `IMEM[32] = 32'h0000006f; // Trap handler: JAL x0,0, preserving state for assertions.
        dut.riscv_0.csr_reg.mtvec = 32'h80;
        uart_count = 0;
        reset = 0;
        #2;
    endtask
    task automatic run_to_trap(input [3:0] cause, input [31:0] address);
        integer cycles;
        cycles = 0;
        while (!trap && cycles < 80) begin tick(); cycles = cycles+1; end
        if (!(trap === 1 && trap_cause === cause && dut.riscv_0.csr_reg.mepc === address))
            $display("expected cause=%h pc=%h inst0=%h",cause,address,`IMEM[0]);
        check(trap === 1 && trap_cause === cause && dut.riscv_0.csr_reg.mepc === address,"halt cause/address");
    endtask
    task automatic alu(input [31:0] instruction, input [31:0] a,b,expected);
        setup(instruction,a,b);
        run_to_trap(3,4);
        if (dut.riscv_0.regfile[3] !== expected)
            $fatal(1,"CPU%0d ALU inst=%h a=%h b=%h got=%h expected=%h",
                   `CPU_LEVEL,instruction,a,b,dut.riscv_0.regfile[3],expected);
        check(dut.riscv_0.regfile[3] === expected,"ALU result before younger trap");
    endtask
    task automatic fault_test(input [31:0] instruction, input [31:0] a,b, input [3:0] cause);
        setup(instruction,a,b);
        `DMEM[`DATA_BASE/4] = 32'h11223344;
        `IMEM[1] = s_inst(0,2); // A younger store must be squashed.
        run_to_trap(cause,0);
        check(dut.riscv_0.regfile[3] === 32'hdeadbeef && `DMEM[`DATA_BASE/4] === 32'h11223344,
              "fault suppresses side effects");
        `IMEM[0] = 32'h00100193;
        tick(); tick(); tick();
        check(trap && dut.riscv_0.csr_reg.mepc === 0 && dut.riscv_0.regfile[3] === 32'hdeadbeef && uart_count == 0,
              "trap handler preserves exception state");
    endtask
    initial begin
        // Comparison true AND false results; unsigned immediate is sign extended.
        alu(r_inst(0,2), 32'hffffffff, 1, 1);
        alu(r_inst(0,2), 1, 32'hffffffff, 0);
        alu(r_inst(0,3), 32'hffffffff, 1, 0);
        alu(r_inst(0,3), 1, 32'hffffffff, 1);
        alu(i_inst(12'hfff,2,7'h13), 32'hfffffffe, 0, 1);
        alu(i_inst(12'hfff,2,7'h13), 0, 0, 0);
        alu(i_inst(12'hfff,3,7'h13), 1, 0, 1);
        alu(i_inst(12'hfff,3,7'h13), 32'hffffffff, 0, 0);
        alu(r_inst(1,0), 32'hffffffff, 2, 32'hfffffffe);
        alu(r_inst(1,1), 32'h10000, 32'h10000, 1);
        alu(r_inst(1,1), 32'h80000000, 2, 32'hffffffff);
        alu(r_inst(1,1), 32'h80000000, 32'h80000000, 32'h40000000);
        alu(r_inst(1,2), 32'h20000, 32'h10000, 2);
        alu(r_inst(1,2), 32'hffffffff, 32'hffffffff, 32'hffffffff);
        alu(r_inst(1,2), 32'h80000000, 32'hffffffff, 32'h80000000);
        alu(r_inst(1,3), 32'hffffffff, 32'hffffffff, 32'hfffffffe);
        for (integer f = 4; f <= 7; f = f + 1)
            alu(r_inst(1,f[2:0]), 32'h87654321, 0,
                f < 6 ? 32'hffffffff : 32'h87654321);
        alu(r_inst(1,4), 32'h80000000, 32'hffffffff, 32'h80000000);
        alu(r_inst(1,6), 32'h80000000, 32'hffffffff, 0);
        alu(r_inst(1,4), -7, 3, -2);
        alu(r_inst(1,6), -7, 3, -1);
        alu(r_inst(1,5), 7, 3, 2);
        alu(r_inst(1,7), 7, 3, 1);
        for (integer lane=0;lane<4;lane=lane+1) begin
            setup(s_inst(lane,0),`DATA_BASE,32'haa);
            `DMEM[`DATA_BASE/4] = 32'h11223344;
            run_to_trap(3,4);
            check(`DMEM[`DATA_BASE/4] === ((32'h11223344 & ~(32'hff << (8*lane))) |
                  (32'haa << (8*lane))),"SB preserves neighbours");
            alu(i_inst(lane,4,7'h03),`DATA_BASE,0,32'haa);
            alu(i_inst(lane,0,7'h03),`DATA_BASE,0,32'hffffffaa);
        end
        for (integer lane=0;lane<4;lane=lane+2) begin
            setup(s_inst(lane,1),`DATA_BASE,32'hbeef);
            `DMEM[`DATA_BASE/4] = 32'h11223344;
            run_to_trap(3,4);
            check(`DMEM[`DATA_BASE/4] === (lane==0 ? 32'h1122beef:32'hbeef3344),"SH preserves neighbours");
            alu(i_inst(lane,5,7'h03),`DATA_BASE,0,32'hbeef);
            alu(i_inst(lane,1,7'h03),`DATA_BASE,0,32'hffffbeef);
        end
        setup(s_inst(0,2),`DATA_BASE,32'h12345678);
        run_to_trap(3,4);
        check(`DMEM[`DATA_BASE/4] === 32'h12345678,"SW");
        alu(i_inst(0,2,7'h03),`DATA_BASE,0,32'h12345678);
        setup(s_inst(0,0),`UART_ADDR,32'h5a);
        `DMEM[`DATA_BASE/4+4] = 32'h11223344;
        run_to_trap(3,4);
        check(uart_count == 1 && last_uart === 8'h5a && `DMEM[`DATA_BASE/4+4] === 32'h11223344,
              "UART does not alias RAM");
        fault_test(i_inst(1,1,7'h03),`DATA_BASE,0,4);
        fault_test(i_inst(3,5,7'h03),`DATA_BASE,0,4);
        fault_test(i_inst(2,2,7'h03),`DATA_BASE,0,4);
        fault_test(s_inst(1,1),`DATA_BASE,0,6);
        fault_test(s_inst(2,2),`DATA_BASE,0,6);
        fault_test(i_inst(0,2,7'h03),32'h20000,0,5);
        fault_test(s_inst(0,2),32'h20000,0,7);
        fault_test(32'h00000073,0,0,11);
        fault_test(32'h00100073,0,0,3);
        fault_test(i_inst(12'hfff,1,7'h73),0,0,2);
        fault_test(32'h00000000,0,0,2); // Zero is illegal; a bubble is not.
        fault_test(32'hffffffff,0,0,2);
        fault_test(i_inst(2,0,7'h67),0,0,0);
        fault_test(32'h002001ef,0,0,0);
        fault_test(32'h00208163,1,1,0);
        setup(32'h00208163,1,2);
        run_to_trap(3,4); // Untaken misaligned target is harmless.

        // Branch/jump flushes must squash illegal instructions and stores.
        setup(32'h00c001ef,`DATA_BASE,32'hbad); // jal x3,+12
        `DMEM[`DATA_BASE/4] = 32'h11223344;
        `IMEM[1] = s_inst(0,2);
        `IMEM[2] = 32'hffffffff;
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[3] === 4 && `DMEM[`DATA_BASE/4] === 32'h11223344,"JAL link and flush");
        setup(32'h00208663,`DATA_BASE,`DATA_BASE); // beq x1,x2,+12
        `IMEM[1] = s_inst(0,2);
        `IMEM[2] = 32'h00000000;
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(`DMEM[`DATA_BASE/4] === 32'h11223344,"taken branch flush");
        setup(i_inst(0,0,7'h67),13,0);
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[3] === 4,"JALR clears bit zero and links");

        // Consecutive loads and load-use/store-data forwarding.
        setup(i_inst(0,2,7'h03),`DATA_BASE,0); // lw x3,0(x1)
        `DMEM[`DATA_BASE/4] = 41;
        `DMEM[`DATA_BASE/4+1] = 99;
        `IMEM[1] = 32'h0040a303; // lw x6,4(x1)
        `IMEM[2] = 32'h00118213; // addi x4,x3,1
        `IMEM[3] = 32'h0040a423; // sw x4,8(x1)
        `IMEM[4] = 32'h0080a283; // lw x5,8(x1)
        `IMEM[5] = 32'h00128393; // addi x7,x5,1
        `IMEM[6] = 32'h00100073;
        run_to_trap(3,24);
        check(dut.riscv_0.regfile[3] === 41 && dut.riscv_0.regfile[6] === 99 && dut.riscv_0.regfile[4] === 42 &&
              dut.riscv_0.regfile[5] === 42 && dut.riscv_0.regfile[7] === 43 && `DMEM[`DATA_BASE/4+2] === 42,
              "consecutive loads and forwarding");
        setup(32'h00100013,`DATA_BASE,0); // addi x0,x0,1
        `IMEM[1] = 32'h00000193; // addi x3,x0,0
        `IMEM[2] = 32'h0000a003; // lw x0,0(x1)
        `IMEM[3] = 32'h00000233; // add x4,x0,x0
        `IMEM[4] = 32'h00100073;
        `DMEM[`DATA_BASE/4] = 32'hffffffff;
        run_to_trap(3,16);
        check(dut.riscv_0.regfile[3] === 0 && dut.riscv_0.regfile[4] === 0,"x0 forwarding");

        // Reset while a live instruction is in execute, before the RAM edge.
        for (integer kind=0;kind<3;kind=kind+1) begin
            setup(kind==0 ? s_inst(0,2) : kind==1 ? i_inst(1,0,7'h13) : s_inst(0,0),
                  kind==2 ? `UART_ADDR:`DATA_BASE,32'h5a);
            `DMEM[`DATA_BASE/4] = 32'h11223344;
            while (execution_valid !== 1) tick();
            reset = 1;
            #1;
            check(uart_en === 0,"reset gates UART immediately");
            tick(); tick();
            check(!trap && dut.riscv_0.csr_reg.mepc === 0 && dut.riscv_0.regfile[3] === 32'hdeadbeef &&
                  `DMEM[`DATA_BASE/4] === 32'h11223344 && uart_count==0,"reset cancels execute");
            `IMEM[0] = 32'h00100073;
            reset = 0;
            run_to_trap(3,0);
        end
        // Reset between execute and architectural writeback.
        setup(i_inst(1,0,7'h13),0,0);
        while (!execution_valid) tick();
        tick();
        check(dut.riscv_0.regfile[3] === 32'hdeadbeef,"writeback is a separate cycle");
        reset = 1;
        tick();
        check(dut.riscv_0.regfile[3] === 32'hdeadbeef && !trap,"reset cancels pending WB");
        // Capacity boundaries are different from CPU0.
        setup(s_inst(0,0),(`DATA_LIMIT-1),32'h80);
        `DMEM[(`DATA_LIMIT/4)-1] = 32'h11223344;
        run_to_trap(3,4);
        check(`DMEM[(`DATA_LIMIT/4)-1] === 32'h80223344,"last RAM byte");
        alu(i_inst(0,4,7'h03),(`DATA_LIMIT-1),0,32'h80);
        alu(i_inst(0,2,7'h03),(`DATA_LIMIT-4),0,32'h80223344);
        setup(i_inst(0,0,7'h67),32'h3ffc,0);
        `IMEM[4095] = 32'h00700193;
        run_to_trap(1,32'h4000);
        check(dut.riscv_0.regfile[3] === 7,"last instruction retires before fetch fault");
        setup(32'h0000000f,0,0);
        `IMEM[1] = 32'h0000100f;
        `IMEM[2] = 32'h00100073;
        run_to_trap(3,8);
        // All implemented AMOs return the original word and update all four bytes.
        for (integer op=0;op<9;op=op+1) begin
            reg [4:0] funct5;
            reg [31:0] expected;
            case (op)
                0: begin funct5=0; expected=32'h80000001; end // ADD
                1: begin funct5=12; expected=0; end // AND
                2: begin funct5=20; expected=1; end // MAX signed
                3: begin funct5=28; expected=32'h80000000; end // MAX unsigned
                4: begin funct5=16; expected=32'h80000000; end // MIN signed
                5: begin funct5=24; expected=1; end // MIN unsigned
                6: begin funct5=8; expected=32'h80000001; end // OR
                7: begin funct5=1; expected=1; end // SWAP
                8: begin funct5=4; expected=32'h80000001; end // XOR
            endcase
            setup(amo(funct5,3),`DATA_BASE,1);
            `DMEM[`DATA_BASE/4] = 32'h80000000;
            run_to_trap(3,4);
            check(dut.riscv_0.regfile[3] === 32'h80000000 && `DMEM[`DATA_BASE/4] === expected,"AMO result");
        end
        setup(amo(2,3),`DATA_BASE,5); // LR must not store.
        `DMEM[`DATA_BASE/4] = 32'h12345678;
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 32'h12345678 && `DMEM[`DATA_BASE/4] === 32'h12345678,"LR read only");
        setup(amo(3,3),`DATA_BASE,5); // No reservation after reset.
        `DMEM[`DATA_BASE/4] = 32'h12345678;
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 1 && `DMEM[`DATA_BASE/4] === 32'h12345678,"failed SC has no store");
        setup(amo(2,3),`DATA_BASE,5);
        `DMEM[`DATA_BASE/4] = 32'h12345678;
        `IMEM[1] = amo(3,4);
        `IMEM[2] = amo(3,5);
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[3] === 32'h12345678 && dut.riscv_0.regfile[4] === 0 &&
              dut.riscv_0.regfile[5] === 1 && `DMEM[`DATA_BASE/4] === 5,"LR SC reservation consumed");
        fault_test(amo(0,3),`DATA_BASE+2,1,6);
        fault_test(amo(2,3),`DATA_BASE+2,1,4);
        fault_test(amo(0,3),`DATA_LIMIT,1,7);
        fault_test(amo(2,3),`DATA_LIMIT,1,5);

        // CSR operations retain their native write/read behaviour.
        setup(32'h304091f3,32'h80,0); // csrrw x3,mie,x1
        `IMEM[1] = 32'h30402273; // csrrs x4,mie,x0
        `IMEM[2] = 32'h3040b2f3; // csrrc x5,mie,x1
        `IMEM[3] = 32'h3040d373; // csrrwi x6,mie,1
        `IMEM[4] = 32'h304163f3; // csrrsi x7,mie,2
        `IMEM[5] = 32'h30417473; // csrrci x8,mie,2
        `IMEM[6] = 32'h00100073;
        run_to_trap(3,24);
        check(dut.riscv_0.regfile[3] === 0 && dut.riscv_0.regfile[4] === 32'h80 && dut.riscv_0.regfile[5] === 32'h80 &&
              dut.riscv_0.regfile[6] === 0 && dut.riscv_0.regfile[7] === 0 && dut.riscv_0.regfile[8] === 2 &&
              dut.riscv_0.csr_reg.mie === 0,"CSR read modify write");

        setup(32'h340091f3,32'h89abcde0,0); // csrrw x3,mscratch,x1
        `IMEM[1] = 32'h3401e273; // csrrsi x4,mscratch,3
        `IMEM[2] = 32'h3400f2f3; // csrrci x5,mscratch,1
        `IMEM[3] = 32'h34002373; // csrrs x6,mscratch,x0
        `IMEM[4] = 32'h00100073;
        run_to_trap(3,16);
        check(dut.riscv_0.regfile[3] === 0 &&
              dut.riscv_0.regfile[4] === 32'h89abcde0 &&
              dut.riscv_0.regfile[5] === 32'h89abcde3 &&
              dut.riscv_0.regfile[6] === 32'h89abcde2,"mscratch reset and read modify write");
        setup(32'h301011f3,32'hffffffff,0); // csrrw x3,misa,x0
        `IMEM[1] = 32'h30109273; // csrrw x4,misa,x1
        `IMEM[2] = 32'h301022f3; // csrrs x5,misa,x0
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[3] === 32'h40141101 &&
              dut.riscv_0.regfile[4] === 32'h40141101 &&
              dut.riscv_0.regfile[5] === 32'h40141101,"misa reports fixed RV32IMA with S-mode and U-mode");
        setup(32'h30200073,0,0); // mret to U-mode
        dut.riscv_0.csr_reg.mepc = 4;
        `IMEM[1] = 32'h301021f3; // csrrs x3,misa,x0
        run_to_trap(2,4);

        // The ID CSR reads used by Linux apply_boot_alternatives().
        setup(32'hf11027f3,0,0); // csrr a5,mvendorid
        `IMEM[1] = 32'hf1202873; // csrr a6,marchid
        `IMEM[2] = 32'hf13028f3; // csrr a7,mimpid
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[15] === 0 && dut.riscv_0.regfile[16] === 0 &&
              dut.riscv_0.regfile[17] === 0,"machine ID CSRs report unassigned IDs");
        fault_test(32'hf11011f3,0,0,2); // csrrw x3,mvendorid,x0
        fault_test(32'hf12011f3,0,0,2); // csrrw x3,marchid,x0
        fault_test(32'hf13011f3,0,0,2); // csrrw x3,mimpid,x0

        alu(32'hf14021f3,0,0,0); // csrrs x3,mhartid,x0
        fault_test(32'hf14011f3,0,0,2); // csrrw x3,mhartid,x0
        fault_test(32'hf140a1f3,0,0,2); // csrrs x3,mhartid,x1, even if x1 holds zero
        setup(32'h30200073,0,0); // mret to U-mode
        dut.riscv_0.csr_reg.mepc = 4;
        `IMEM[1] = 32'hf14021f3;
        run_to_trap(2,4);
        setup(32'h30200073,1,0); // mret to U-mode
        dut.riscv_0.csr_reg.mepc = 4;
        `IMEM[1] = 32'h340091f3;
        run_to_trap(2,4);
        check(dut.riscv_0.csr_reg.mscratch === 0,"U-mode cannot write mscratch");

        setup(32'h10500073,0,0); // wfi
        `IMEM[1] = 32'h00700213; // addi x4,x0,7
        `IMEM[2] = 32'h00100073;
        run_to_trap(3,8);
        check(dut.riscv_0.regfile[3] === 32'hdeadbeef &&
              dut.riscv_0.regfile[4] === 7,"WFI is a NOP and executes the next instruction");

        setup(32'h30200073,`DATA_BASE,5); // MRET
        dut.riscv_0.csr_reg.mepc = 12;
        dut.riscv_0.csr_reg.mstatus.mpie = 1;
        `DMEM[`DATA_BASE/4] = 32'h12345678;
        `IMEM[1] = s_inst(0,2); // Must not execute on MRET.
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(`DMEM[`DATA_BASE/4] === 32'h12345678,"MRET flushes younger store");

        setup(s_inst(0,2),32'h20004000,123);
        run_to_trap(3,4);
        check(dut.clint_0.mtimecmp === 123,"timer MMIO store");
        setup(i_inst(0,2,7'h03),32'h20004000,0);
        dut.clint_0.mtimecmp = 123;
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 123,"timer MMIO load");
        setup(i_inst(0,2,7'h03),32'h20000000,0); // lw x3,0(x1)
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 0,"CLINT MSIP resets to zero");
        fault_test(s_inst(0,0),32'h20000000,1,7); // MSIP does not accept byte stores.
        setup(32'h30200073,32'h20000000,0); // mret to U-mode
        dut.riscv_0.csr_reg.mepc = 4;
        `IMEM[1] = i_inst(0,2,7'h03);
        run_to_trap(5,4);

        for (integer vect=0;vect<2;vect=vect+1) begin
            integer handler_word, cycles;
            // Set MSIP with MIE cleared, then read and attempt to clear mip via CSR.
            setup(s_inst(0,2),32'h20000000,32'hffffffff);
            dut.clint_0.mtimecmp = '1;
            dut.riscv_0.csr_reg.mtvec = vect ? 32'h81 : 32'h80;
            `IMEM[1] = i_inst(0,2,7'h03); // lw x3,0(x1)
            `IMEM[2] = 32'h34401273; // csrrw x4,mip,x0
            `IMEM[3] = 32'h344022f3; // csrrs x5,mip,x0
            `IMEM[4] = 32'h30446073; // csrsi mie,8
            `IMEM[5] = 32'h30046073; // csrsi mstatus,8
            `IMEM[6] = i_inst(0,2,7'h03); // Read MSIP after returning.
            `IMEM[7] = 32'h00100073;
            handler_word = vect ? 35 : 32;
            `IMEM[handler_word] = 32'h34402373; // csrrs x6,mip,x0
            `IMEM[handler_word+1] = 32'h0000a023; // sw x0,0(x1)
            `IMEM[handler_word+2] = 32'h30200073; // mret
            cycles=0;
            while (!dut.riscv_0.csr_reg.mcause.interrupt && cycles<80) begin tick(); cycles=cycles+1; end
            check(dut.riscv_0.csr_reg.mcause === 32'h80000003 &&
                  dut.riscv_0.csr_reg.mepc === 24 &&
                  dut.riscv_0.pc === (vect ? 32'h8c : 32'h80) &&
                  dut.riscv_0.regfile[3] === 1 &&
                  dut.riscv_0.regfile[4] === 8 &&
                  dut.riscv_0.regfile[5] === 8,"MSIP bit mask, CSR access and trap entry");
            run_to_trap(3,28);
            check(dut.riscv_0.regfile[6] === 8 &&
                  dut.riscv_0.regfile[3] === 0 && !dut.clint_0.msip,
                  "MSIP stays pending in the handler until MMIO clear");
        end

        // A pending PLIC source remains claimable even when the threshold masks notification.
        setup(s_inst(0,2),32'h0c200000,1);
        dut.plic_0.pending = 1;
        dut.plic_0.uart_enabled = 1;
        dut.plic_0.uart_priority = 1;
        dut.clint_0.mtimecmp = '1;
        `IMEM[1] = 32'h34402273; // csrrs x4,mip,x0
        `IMEM[2] = i_inst(4,2,7'h03); // lw x3,4(x1): claim
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[4] === 0 && dut.riscv_0.regfile[3] === 1 &&
              dut.plic_0.claimed && !dut.plic_0.pending,"PLIC threshold masks MEIP without filtering claim");

        // Vectored handlers record the order when all three sources are pending.
        setup(s_inst(0,2),32'h20000000,1);
        dut.plic_0.pending = 1;
        dut.plic_0.uart_enabled = 1;
        dut.plic_0.uart_priority = 1;
        dut.riscv_0.regfile[10] = 32'h0c200004;
        dut.riscv_0.csr_reg.mtvec = 32'h81;
        dut.riscv_0.csr_reg.mie = 32'h888;
        `IMEM[1] = 32'h30046073; // csrsi mstatus,8
        `IMEM[2] = 32'h00100073;
        `IMEM[43] = 32'h34202373; // MEI: csrrs x6,mcause,x0
        `IMEM[44] = 32'h00052583; // lw x11,0(x10): claim
        `IMEM[45] = 32'h00b52023; // sw x11,0(x10): complete
        `IMEM[46] = 32'h30200073; // mret
        `IMEM[35] = 32'h342023f3; // MSI: csrrs x7,mcause,x0
        `IMEM[36] = 32'h00030493; // addi x9,x6,0
        `IMEM[37] = 32'h0000a023; // sw x0,0(x1)
        `IMEM[38] = 32'h30200073; // mret
        `IMEM[39] = 32'h34202473; // MTI: csrrs x8,mcause,x0
        `IMEM[40] = 32'h30401073; // csrw mie,x0
        `IMEM[41] = 32'h30200073; // mret
        run_to_trap(3,8);
        check(dut.riscv_0.regfile[9] === 32'h8000000b && dut.riscv_0.regfile[11] === 1 &&
              dut.riscv_0.regfile[7] === 32'h80000003 &&
              dut.riscv_0.regfile[8] === 32'h80000007,"external IRQ precedes software IRQ, then timer IRQ");

        for (integer vect=0;vect<2;vect=vect+1) begin
            integer cycles;
            setup(32'h00700193,`DATA_BASE,5); // addi x3,x0,7
            `DMEM[`DATA_BASE/4] = 32'h12345678;
            `IMEM[1] = s_inst(0,2);
            `IMEM[39] = 32'h0000006f; // vectored timer handler 0x80+28
            dut.riscv_0.csr_reg.mtvec = vect ? 32'h81:32'h80;
            dut.riscv_0.csr_reg.mstatus.mie = 1;
            dut.riscv_0.csr_reg.mie.mtie = 1;
            cycles=0;
            while (!dut.riscv_0.csr_reg.mcause.interrupt && cycles<20) begin tick(); cycles=cycles+1; end
            check(dut.riscv_0.csr_reg.mcause.interrupt && dut.riscv_0.csr_reg.mcause.exception_code === 7 &&
                  dut.riscv_0.csr_reg.mepc === 0 && dut.riscv_0.regfile[3] === 32'hdeadbeef &&
                  dut.riscv_0.pc === (vect ? 32'h9c:32'h80),"timer interrupt cause and return PC");
            tick(); tick();
            check(`DMEM[`DATA_BASE/4] === 32'h12345678,"interrupt squashes younger store");
        end
        // CPU10/CPU11 architectural corner cases beyond basic CSR/AMO operation.
        setup(32'h00000013,0,0);
        begin
            reg [63:0] before_time;
            before_time = dut.clint_0.mtime;
            tick(); tick();
            check(dut.clint_0.mtime === before_time+2,"mtime runs with interrupts disabled");
        end
        setup(32'h344021f3,0,0); // csrrs x3,mip,x0
        dut.clint_0.mtime = 10; dut.clint_0.mtimecmp = 5;
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 32'h80,"MTIP pending while disabled");
        setup(32'h344021f3,0,0);
        dut.clint_0.mtime = 10; dut.clint_0.mtimecmp = 100;
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 0,"MTIP clears when compare is in future");
        setup(32'h3440d1f3,0,0); // csrrwi x3,mip,1 cannot change hardware pending
        dut.clint_0.mtime = 10; dut.clint_0.mtimecmp = 5;
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 32'h80,"MIP write preserves hardware pending");
        setup(s_inst(0,2),32'h20004004,32'h12345678);
        run_to_trap(3,4);
        check(dut.clint_0.mtimecmp === 64'h1234567800000000,"mtimecmp high word write");
        setup(i_inst(0,2,7'h03),32'h20004004,0);
        dut.clint_0.mtimecmp = 64'h123456789abcdef0;
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 32'h12345678,"mtimecmp high word read");
        setup(i_inst(0,2,7'h03),32'h2000bffc,0);
        dut.clint_0.mtime = 64'h8765432100000000;
        run_to_trap(3,4);
        check(dut.riscv_0.regfile[3] === 32'h87654321,"mtime high word read");
        setup(32'h300091f3,32'hffffffff,0); // csrrw x3,mstatus,x1
        run_to_trap(3,4);
        check($bits(dut.riscv_0.csr_reg.mstatus) == 32 &&
              (dut.riscv_0.csr_reg.mstatus & ~32'h007e_19aa) === 0,"mstatus width and reserved bits");
        setup(32'h305091f3,32'h123,0); // reserved mtvec mode 3 becomes direct
        `IMEM[1] = 32'h0000006f;
        repeat (2) tick();
        tick();
        check(dut.riscv_0.csr_reg.mtvec === 32'h120,"mtvec mode WARL");
        setup(32'h341091f3,7,0);
        `IMEM[1] = 32'h0000006f;
        repeat (2) tick();
        tick();
        check(dut.riscv_0.csr_reg.mepc === 4,"mepc alignment");
        setup(32'h3ba091f3,32'hffffffff,0); // pmpaddr10 correct encoding, zero entries
        `IMEM[1] = 32'h3ba02273; // csrrs x4,pmpaddr10,x0
        `IMEM[2] = 32'h00100073; // ebreak
        dut.riscv_0.regfile[4] = 32'hdeadbeef;
        run_to_trap(3,8);
        check(dut.riscv_0.regfile[3] === 0 && dut.riscv_0.regfile[4] === 0,"PMP zero entries");
        fault_test(32'h1020a1af,`DATA_BASE,0,2); // LR.W with nonzero rs2
        setup(32'h30200073,0,0);
        dut.riscv_0.curr_cpu_mode = 0;
        run_to_trap(2,0);
        // In U-mode, machine timer interrupts ignore MSTATUS.MIE.
        setup(32'h00700193,0,0);
        dut.riscv_0.curr_cpu_mode = 0;
        dut.riscv_0.csr_reg.mie.mtie = 1;
        dut.riscv_0.csr_reg.mstatus.mie = 0;
        dut.clint_0.mtimecmp = 0;
        repeat (2) tick();
        tick();
        while (!dut.riscv_0.csr_reg.mcause.interrupt) tick();
        check(dut.riscv_0.csr_reg.mcause.interrupt && dut.riscv_0.csr_reg.mepc === 0,"U-mode timer interrupt");
        // Pure CSR reads have no write event, immediate and register forms.
        setup(32'h304021f3,0,0);
        repeat (2) tick();
        check(dut.riscv_0.csr_write_enable === 0,"CSRRS x0 suppresses write");
        setup(32'h304071f3,0,0);
        repeat (2) tick();
        check(dut.riscv_0.csr_write_enable === 0,"CSRRCI zero suppresses write");

        // Interrupt after a taken jump must resume at the target, not prefetched PC.
        setup(32'h00c001ef,`DATA_BASE,5); // jal x3,+12
        dut.riscv_0.csr_reg.mie.mtie = 1;
        dut.riscv_0.csr_reg.mstatus.mie = 1;
        dut.clint_0.mtimecmp = 0;
        repeat (2) tick();
        tick();
        while (!dut.riscv_0.csr_reg.mcause.interrupt) tick();
        check(dut.riscv_0.csr_reg.mcause.interrupt && dut.riscv_0.csr_reg.mepc === 0 &&
              dut.riscv_0.regfile[3] === 32'hdeadbeef,"pending interrupt saves not-yet-issued PC");
        // AMO followed immediately by a load sees the committed updated value.
        setup(amo(0,3),`DATA_BASE,5);
        `DMEM[`DATA_BASE/4] = 10;
        `IMEM[1] = i_inst(0,2,7'h03);
        `IMEM[2] = 32'h00100073;
        run_to_trap(3,8);
        check(dut.riscv_0.regfile[3] === 15 && `DMEM[`DATA_BASE/4] === 15,"AMO then load");
        // Intervening store invalidates a reservation, even when SC uses same address.
        setup(amo(2,3),`DATA_BASE,5);
        `DMEM[`DATA_BASE/4] = 10;
        `IMEM[1] = s_inst(0,2);
        `IMEM[2] = amo(3,4);
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[4] === 1 && `DMEM[`DATA_BASE/4] === 5,"store invalidates LR reservation");
        // Forwarding covers ordinary, CSR and atomic results across EX/MEM/WB.
        setup(i_inst(0,2,7'h03),`DATA_BASE,5);
        `DMEM[`DATA_BASE/4] = 41;
        `IMEM[1] = 32'h00118213; // addi x4,x3,1
        `IMEM[2] = 32'h0040a223; // sw x4,4(x1)
        `IMEM[3] = 32'h0040a283; // lw x5,4(x1)
        `IMEM[4] = 32'h00100073;
        run_to_trap(3,16);
        check(dut.riscv_0.regfile[4] === 42 && dut.riscv_0.regfile[5] === 42,"load is visible to following instruction");
        setup(32'h306091f3,`DATA_BASE,0); // unsupported mcounteren must fault
        run_to_trap(2,0);
        setup(32'h341091f3,`DATA_BASE,0); // csrrw x3,mepc,x1; old value zero
        `IMEM[1] = 32'h00118213; // addi x4,x3,1
        `IMEM[2] = 32'h00100073;
        run_to_trap(3,8);
        check(dut.riscv_0.regfile[4] === 1,"CSR old value forwards to next instruction");
        setup(amo(0,3),`DATA_BASE,5);
        `DMEM[`DATA_BASE/4] = 10;
        `IMEM[1] = 32'h00118213;
        `IMEM[2] = 32'h00100073;
        run_to_trap(3,8);
        check(dut.riscv_0.regfile[4] === 11,"AMO old value forwards");
        setup(amo(3,3),`DATA_BASE,5); // SC fails without reservation, result=1
        `IMEM[1] = 32'h00118213;
        `IMEM[2] = 32'h00100073;
        run_to_trap(3,8);
        check(dut.riscv_0.regfile[4] === 2,"SC status forwards");
        // Decode-stage branches wait for forwarded load values without losing the branch.
        setup(i_inst(0,2,7'h03),`DATA_BASE,7);
        `DMEM[`DATA_BASE/4]=7;
        `IMEM[1]=32'h00218663; // beq x3,x2,+12
        `IMEM[2]=32'hffffffff;
        `IMEM[3]=s_inst(0,2);
        `IMEM[4]=32'h00100073;
        run_to_trap(3,16);
        check(`DMEM[`DATA_BASE/4]===7,"decode branch squashes younger store");
        setup(i_inst(0,2,7'h03),`DATA_BASE,0);
        `DMEM[`DATA_BASE/4]=16;
        `IMEM[1]=32'h00018267; // jalr x4,0(x3)
        `IMEM[2]=32'hffffffff;
        `IMEM[4]=32'h00100073;
        run_to_trap(3,16);
        check(dut.riscv_0.regfile[4]===8,"decode JALR load dependency and link");
        setup(s_inst(0,2),8,32'h00700193);
        `IMEM[1]=32'h0000100f;
        `IMEM[2]=32'h00100193;
        `IMEM[3]=32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[3]===7,"FENCE.I refetches self modified instruction");
        setup(amo(0,3),`DATA_BASE,5);
        `DMEM[`DATA_BASE/4]=10;
        while (!dut.riscv_0.ram_rd) tick();
        while (dut.riscv_0.state != dut.riscv_0.AMO_WRITE) tick();
        check(`DMEM[`DATA_BASE/4]===10 && dut.riscv_0.pc===0,
              "AMO holds PC and memory until write cycle");
        reset=1;
        tick(); tick();
        check(`DMEM[`DATA_BASE/4]===10 && dut.riscv_0.regfile[3]===32'hdeadbeef,
              "reset cancels AMO between read and write");
        $display("CPU%0d PASS: %0d checks",`CPU_LEVEL,checks);
        $finish;
    end
    initial begin #200000; $fatal(1,"timeout"); end
endmodule
