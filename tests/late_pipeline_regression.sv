`ifdef UNIFIED_MEMORY
`define IMEM dut.mem0.mem
`define DMEM dut.mem0.mem
`define DATA_LIMIT 32'h4000
`define UART_ADDR 32'h20020
`else
`define IMEM dut.imem_0.mem
`define DMEM dut.dmem_0.mem
`define DATA_LIMIT 32'h20000
`define UART_ADDR 32'h20000010
`endif
`ifdef DECODE_BRANCH
`undef UART_ADDR
`define UART_ADDR 32'h20000010
`endif
`timescale 1ns/1ps
module tb_regression;
    reg clk = 1, reset = 1;
    wire uart_en, trap;
    wire [7:0] uart_tx_data;
    wire [3:0] trap_cause;
    integer checks = 0, uart_count = 0;
    reg [7:0] last_uart;
`ifdef UNIFIED_MEMORY
    top #(.AXI_MMIO(1'b0), .MEM_FILE("")) dut (.clk(clk), .reset(reset), .uart_en(uart_en), .uart_tx_data(uart_tx_data), .trap(trap), .trap_cause(trap_cause));
`else
    top #(.AXI_MMIO(1'b0), .IMEM_FILE(""), .DMEM_FILE("")) dut (.clk(clk), .reset(reset), .uart_en(uart_en), .uart_tx_data(uart_tx_data), .trap(trap), .trap_cause(trap_cause));
`endif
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
        uart_count = 0;
        reset = 0;
        #2;
    endtask
    task automatic run_to_trap(input [3:0] cause, input [31:0] address);
        integer cycles;
        cycles = 0;
        while (!trap && cycles < 80) begin tick(); cycles = cycles+1; end
        if (!(trap === 1 && trap_cause === cause && dut.riscv_0.pc === address))
            $display("expected cause=%h pc=%h inst0=%h",cause,address,`IMEM[0]);
        check(trap === 1 && trap_cause === cause && dut.riscv_0.pc === address,"halt cause/address");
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
        `DMEM[64] = 32'h11223344;
        `IMEM[1] = s_inst(0,2); // A younger store must be squashed.
        run_to_trap(cause,0);
        check(dut.riscv_0.regfile[3] === 32'hdeadbeef && `DMEM[64] === 32'h11223344,
              "fault suppresses side effects");
        `IMEM[0] = 32'h00100193;
        tick(); tick(); tick();
        check(trap && dut.riscv_0.pc === 0 && dut.riscv_0.regfile[3] === 32'hdeadbeef && uart_count == 0,
              "sticky halt");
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
            setup(s_inst(lane,0),32'h100,32'haa);
            `DMEM[64] = 32'h11223344;
            run_to_trap(3,4);
            check(`DMEM[64] === ((32'h11223344 & ~(32'hff << (8*lane))) |
                  (32'haa << (8*lane))),"SB preserves neighbours");
            alu(i_inst(lane,4,7'h03),32'h100,0,32'haa);
            alu(i_inst(lane,0,7'h03),32'h100,0,32'hffffffaa);
        end
        for (integer lane=0;lane<4;lane=lane+2) begin
            setup(s_inst(lane,1),32'h100,32'hbeef);
            `DMEM[64] = 32'h11223344;
            run_to_trap(3,4);
            check(`DMEM[64] === (lane==0 ? 32'h1122beef:32'hbeef3344),"SH preserves neighbours");
            alu(i_inst(lane,5,7'h03),32'h100,0,32'hbeef);
            alu(i_inst(lane,1,7'h03),32'h100,0,32'hffffbeef);
        end
        setup(s_inst(0,2),32'h100,32'h12345678);
        run_to_trap(3,4);
        check(`DMEM[64] === 32'h12345678,"SW");
        alu(i_inst(0,2,7'h03),32'h100,0,32'h12345678);
        setup(s_inst(0,0),`UART_ADDR,32'h5a);
        `DMEM[4] = 32'h11223344;
        run_to_trap(3,4);
        check(uart_count == 1 && last_uart === 8'h5a && `DMEM[4] === 32'h11223344,
              "UART does not alias RAM");
        if (`CPU_LEVEL == 8 || `CPU_LEVEL == 9 || `CPU_LEVEL == 92) begin
            // UART supports byte stores only; reads and wider stores must fault.
            fault_test(i_inst(0,0,7'h03),`UART_ADDR,0,5);
            fault_test(i_inst(0,4,7'h03),`UART_ADDR,0,5);
            fault_test(i_inst(0,1,7'h03),`UART_ADDR,0,5);
            fault_test(i_inst(0,5,7'h03),`UART_ADDR,0,5);
            fault_test(i_inst(0,2,7'h03),`UART_ADDR,0,5);
            fault_test(s_inst(0,1),`UART_ADDR,32'h5a,7);
            fault_test(s_inst(0,2),`UART_ADDR,32'h5a,7);
            fault_test(s_inst(1,0),`UART_ADDR,32'h5a,7);
        end
        fault_test(i_inst(1,1,7'h03),32'h100,0,4);
        fault_test(i_inst(3,5,7'h03),32'h100,0,4);
        fault_test(i_inst(2,2,7'h03),32'h100,0,4);
        fault_test(s_inst(1,1),32'h100,0,6);
        fault_test(s_inst(2,2),32'h100,0,6);
        fault_test(i_inst(0,2,7'h03),32'h20000,0,5);
        fault_test(s_inst(0,2),32'h20000,0,7);
        fault_test(32'h00000073,0,0,11);
        fault_test(32'h00100073,0,0,3);
        fault_test(i_inst(12'h300,1,7'h73),0,0,2);
        fault_test(32'h00000000,0,0,2); // Zero is illegal; a bubble is not.
        fault_test(32'hffffffff,0,0,2);
        fault_test(i_inst(2,0,7'h67),0,0,0);
        fault_test(32'h002001ef,0,0,0);
        fault_test(32'h00208163,1,1,0);
        setup(32'h00208163,1,2);
        run_to_trap(3,4); // Untaken misaligned target is harmless.

        // Branch/jump flushes must squash illegal instructions and stores.
        setup(32'h00c001ef,32'h100,32'hbad); // jal x3,+12
        `DMEM[64] = 32'h11223344;
        `IMEM[1] = s_inst(0,2);
        `IMEM[2] = 32'hffffffff;
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[3] === 4 && `DMEM[64] === 32'h11223344,"JAL link and flush");
        setup(32'h00208663,32'h100,32'h100); // beq x1,x2,+12
        `IMEM[1] = s_inst(0,2);
        `IMEM[2] = 32'h00000000;
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(`DMEM[64] === 32'h11223344,"taken branch flush");
        setup(i_inst(0,0,7'h67),13,0);
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[3] === 4,"JALR clears bit zero and links");

        // Consecutive loads and load-use/store-data forwarding.
        setup(i_inst(0,2,7'h03),32'h100,0); // lw x3,0(x1)
        `DMEM[64] = 41;
        `DMEM[65] = 99;
        `IMEM[1] = 32'h0040a303; // lw x6,4(x1)
        `IMEM[2] = 32'h00118213; // addi x4,x3,1
        `IMEM[3] = 32'h0040a423; // sw x4,8(x1)
        `IMEM[4] = 32'h0080a283; // lw x5,8(x1)
        `IMEM[5] = 32'h00128393; // addi x7,x5,1
        `IMEM[6] = 32'h00100073;
        run_to_trap(3,24);
        check(dut.riscv_0.regfile[3] === 41 && dut.riscv_0.regfile[6] === 99 && dut.riscv_0.regfile[4] === 42 &&
              dut.riscv_0.regfile[5] === 42 && dut.riscv_0.regfile[7] === 43 && `DMEM[66] === 42,
              "consecutive loads and forwarding");
        setup(32'h00100013,32'h100,0); // addi x0,x0,1
        `IMEM[1] = 32'h00000193; // addi x3,x0,0
        `IMEM[2] = 32'h0000a003; // lw x0,0(x1)
        `IMEM[3] = 32'h00000233; // add x4,x0,x0
        `IMEM[4] = 32'h00100073;
        `DMEM[64] = 32'hffffffff;
        run_to_trap(3,16);
        check(dut.riscv_0.regfile[3] === 0 && dut.riscv_0.regfile[4] === 0,"x0 forwarding");

        // Reset while a live instruction is in execute, before the RAM edge.
        for (integer kind=0;kind<3;kind=kind+1) begin
            setup(kind==0 ? s_inst(0,2) : kind==1 ? i_inst(1,0,7'h13) : s_inst(0,0),
                  kind==2 ? `UART_ADDR:32'h100,32'h5a);
            `DMEM[64] = 32'h11223344;
            while (dut.riscv_0.valid_ex !== 1) tick();
            reset = 1;
            #1;
            check(uart_en === 0,"reset gates UART immediately");
            tick(); tick();
            check(!trap && dut.riscv_0.pc === 0 && dut.riscv_0.regfile[3] === 32'hdeadbeef &&
                  `DMEM[64] === 32'h11223344 && uart_count==0,"reset cancels execute");
            `IMEM[0] = 32'h00100073;
            reset = 0;
            run_to_trap(3,0);
        end
        if (`CPU_LEVEL == 7) begin
            // EX completed, but the register write is still pending in WB.
            setup(i_inst(1,0,7'h13),0,0);
            while (dut.riscv_0.valid_ex !== 1) tick();
            tick();
            check(dut.riscv_0.regfile[3] === 32'hdeadbeef,"CPU7 writeback is a separate stage");
            reset = 1;
            tick(); tick();
            check(dut.riscv_0.regfile[3] === 32'hdeadbeef && !trap,"reset cancels pending WB");
        end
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
        // A branch/JALR consuming a load must wait, including decode-stage jumps.
        setup(i_inst(0,2,7'h03),32'h100,7);
        `DMEM[64] = 7;
        `IMEM[1] = 32'h00218663; // beq x3,x2,+12
        `IMEM[2] = s_inst(0,2);
        `IMEM[3] = 32'hffffffff;
        `IMEM[4] = 32'h00100073;
        run_to_trap(3,16);
        check(`DMEM[64] === 7,"load dependent branch flush");
        setup(i_inst(0,2,7'h03),32'h100,0);
        `DMEM[64] = 16;
        `IMEM[1] = 32'h00018267; // jalr x4,0(x3)
        `IMEM[2] = 32'hffffffff;
        `IMEM[4] = 32'h00100073;
        run_to_trap(3,16);
        check(dut.riscv_0.regfile[4] === 8,"load dependent JALR");
`ifdef UNIFIED_MEMORY
        // Store a new instruction into a prefetched slot, then synchronize fetch.
        setup(s_inst(0,2),8,32'h00700193); // sw x2,0(x1): addi x3,x0,7 at PC=8
        `IMEM[1] = 32'h0000100f; // fence.i
        `IMEM[2] = 32'h00100193; // stale addi x3,x0,1
        `IMEM[3] = 32'h00100073;
        run_to_trap(3,12);
        check(dut.riscv_0.regfile[3] === 7,"FENCE.I refetches modified instruction");
`endif
`ifdef DECODE_BRANCH
        // A younger branch waiting on a load must not swallow an older FENCE.I redirect.
        setup(i_inst(0,2,7'h03),32'h100,0);
        `DMEM[64] = 0;
        `IMEM[1] = 32'h0000100f;
        `IMEM[2] = 32'h00018463; // beq x3,x0,+8
        `IMEM[3] = 32'hffffffff;
        `IMEM[4] = 32'h00100073;
        run_to_trap(3,16);

        // ADDI's immediate bits coincide with x3 but do not read rs2.
        setup(i_inst(0,2,7'h03),32'h100,0);
        `DMEM[64] = 7;
        `IMEM[1] = 32'h00300213; // addi x4,x0,3
        `IMEM[2] = 32'h00100073;
        begin
            integer stalls;
            stalls = 0;
            while (!trap) begin
                if (dut.riscv_0.is_stoll) stalls = stalls + 1;
                tick();
            end
            check(stalls == 0 && dut.riscv_0.regfile[4] === 3,"immediate does not cause false rs2 hazard");
        end
`endif
        if (`CPU_LEVEL == 8) begin
            // Immediate bits must not create a false dependency on rs2.
            setup(i_inst(0,2,7'h03),32'h100,0);
            `DMEM[64] = 7;
            `IMEM[1] = 32'h00300213; // addi x4,x0,3
            `IMEM[2] = 32'h00100073;
            begin
                integer stalls;
                stalls = 0;
                while (!trap) begin
                    if (dut.riscv_0.is_stoll) stalls = stalls + 1;
                    tick();
                end
                check(stalls == 0 && dut.riscv_0.regfile[4] === 3,"immediate avoids false load hazard");
            end
        end
        $display("CPU%0d PASS: %0d checks",`CPU_LEVEL,checks);
        $finish;
    end
    initial begin #200000; $fatal(1,"timeout"); end
endmodule
