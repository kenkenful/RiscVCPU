`timescale 1ns/1ps
module tb_regression;
    reg clk = 1;
    reg reset = 1;
    wire uart_en, trap;
    wire [7:0] uart_tx_data;
    wire [3:0] trap_cause;
    integer checks = 0;
    top #(.AXI_MMIO(1'b0), .IMEM_FILE(""), .DMEM_FILE("")) dut (.clk(clk), .reset(reset), .uart_en(uart_en), .uart_tx_data(uart_tx_data), .trap(trap), .trap_cause(trap_cause));

    function automatic [31:0] r_inst(input [6:0] f7, input [2:0] f3);
        r_inst = {f7, 5'd2, 5'd1, f3, 5'd3, 7'h33};
    endfunction
    function automatic [31:0] i_inst(input [11:0] imm, input [2:0] f3,
                                    input [6:0] op);
        i_inst = {imm, 5'd1, f3, 5'd3, op};
    endfunction
    function automatic [31:0] s_inst(input [11:0] imm, input [2:0] f3);
        s_inst = {imm[11:5], 5'd2, 5'd1, f3, imm[4:0], 7'h23};
    endfunction
    task automatic tick;
        // Address/control settle after posedge, RAM operates at negedge,
        // then the instruction retires at the following posedge.
        #5 clk = 0;
        #5 clk = 1;
        #1;
    endtask
    task automatic check(input bit ok, input string label_text);
        checks = checks + 1;
        if (!ok) $fatal(1, "FAIL: %s (pc=%h)", label_text, dut.riscv_0.pc);
    endtask
    task automatic setup(input [31:0] instruction, input [31:0] a, b);
        reset = 1;
        tick();
        dut.imem_0.mem[0] = instruction;
        dut.imem_0.mem[1] = 32'h00000013;
        dut.riscv_0.regfile[1] = a;
        dut.riscv_0.regfile[2] = b;
        dut.riscv_0.regfile[3] = 32'hdeadbeef;
        reset = 0;
        #2;
    endtask
    task automatic alu(input [31:0] instruction, input [31:0] a, b, expected);
        setup(instruction, a, b);
        if (instruction[6:0] == 7'h33 && instruction[31:25] == 7'd1 && instruction[14])
            repeat (b == 0 ? 1 : 34) begin
                tick();
                check(!trap && dut.riscv_0.pc === 0 &&
                      dut.riscv_0.regfile[3] === 32'hdeadbeef, "division holds PC and destination");
            end
        tick();
        if (dut.riscv_0.regfile[3] !== expected)
            $fatal(1, "ALU inst=%h a=%h b=%h got=%h expected=%h",
                   instruction, a, b, dut.riscv_0.regfile[3], expected);
        check(!trap && dut.riscv_0.pc === 4, "ALU retires");
    endtask
    task automatic fault_test(input [31:0] instruction, input [31:0] a, b,
                              input [3:0] cause);
        setup(instruction, a, b);
        dut.dmem_0.mem[64] = 32'h11223344;
        tick();
        check(trap === 1 && trap_cause === cause && dut.riscv_0.pc === 0, "fault cause/PC");
        check(dut.riscv_0.regfile[3] === 32'hdeadbeef && dut.dmem_0.mem[64] === 32'h11223344,
              "fault suppresses side effects");
        dut.imem_0.mem[0] = 32'h00100193; // addi x3,x0,1: must not execute while halted
        tick();
        check(trap === 1 && dut.riscv_0.pc === 0 && dut.riscv_0.regfile[3] === 32'hdeadbeef,
              "fault sticky until reset");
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
        // All byte lanes and both aligned halfword lanes preserve neighbours.
        for (integer lane = 0; lane < 4; lane = lane + 1) begin
            setup(s_inst(lane,0), 32'h100, 32'haa);
            dut.dmem_0.mem[64] = 32'h11223344;
            tick();
            check(dut.dmem_0.mem[64] === ((32'h11223344 & ~(32'hff << (8*lane))) |
                  (32'haa << (8*lane))) && !trap, "SB preserves neighbours");
            setup(i_inst(lane,4,7'h03), 32'h100, 0);
            tick();
            check(dut.riscv_0.regfile[3] === 32'haa, "LBU lane");
            setup(i_inst(lane,0,7'h03), 32'h100, 0);
            tick();
            check(dut.riscv_0.regfile[3] === 32'hffffffaa, "LB sign extension");
        end
        for (integer lane = 0; lane < 4; lane = lane + 2) begin
            setup(s_inst(lane,1), 32'h100, 32'hbeef);
            dut.dmem_0.mem[64] = 32'h11223344;
            tick();
            check(dut.dmem_0.mem[64] === (lane == 0 ? 32'h1122beef : 32'hbeef3344)
                  && !trap, "SH preserves neighbours");
            setup(i_inst(lane,5,7'h03), 32'h100, 0);
            tick();
            check(dut.riscv_0.regfile[3] === 32'hbeef, "LHU lane");
            setup(i_inst(lane,1,7'h03), 32'h100, 0);
            tick();
            check(dut.riscv_0.regfile[3] === 32'hffffbeef, "LH sign extension");
        end
        setup(s_inst(0,2), 32'h100, 32'h12345678);
        tick();
        check(dut.dmem_0.mem[64] === 32'h12345678, "SW");
        alu(i_inst(0,2,7'h03), 32'h100, 0, 32'h12345678);
        // Reset blocks memory, register and UART effects.
        setup(s_inst(0,2), 32'h100, 0);
        reset = 1;
        tick();
        check(dut.dmem_0.mem[64] === 32'h12345678 && dut.riscv_0.pc === 0 && !trap, "reset store");
        setup(i_inst(1,0,7'h13), 0, 0);
        reset = 1;
        tick();
        check(dut.riscv_0.regfile[3] === 32'hdeadbeef, "reset writeback");
        setup(s_inst(0,0), 32'h40600004, 32'h5a);
        check(uart_en === 1 && uart_tx_data === 8'h5a && dut.riscv_0.is_store === 0,
              "UART excludes RAM");
        reset = 1;
        #2;
        check(uart_en === 0, "reset UART");
        tick();
        reset = 0;
        #2;
        tick();
        check(!trap && dut.riscv_0.pc === 4, "UART store retires");
        // Misalignment, access faults, unsupported CSR, ECALL and EBREAK.
        fault_test(i_inst(1,1,7'h03), 32'h100, 0, 4);
        fault_test(i_inst(3,5,7'h03), 32'h100, 0, 4);
        fault_test(i_inst(2,2,7'h03), 32'h100, 0, 4);
        fault_test(s_inst(1,1), 32'h100, 0, 6);
        fault_test(s_inst(2,2), 32'h100, 0, 6);
        fault_test(i_inst(0,2,7'h03), 32'h20000, 0, 5);
        fault_test(s_inst(0,2), 32'h20000, 0, 7);
        fault_test(32'h00000073, 0, 0, 11);
        fault_test(32'h00100073, 0, 0, 3);
        fault_test(i_inst(12'h300,1,7'h73), 0, 0, 2);
        fault_test(32'hffffffff, 0, 0, 2);
        fault_test(i_inst(2,0,7'h67), 0, 0, 0); // JALR misaligned target
        fault_test(32'h002001ef, 0, 0, 0); // JAL x3,+2
        fault_test(32'h00208163, 1, 1, 0); // BEQ x1,x2,+2 taken
        setup(32'h00208163, 1, 2);
        tick();
        check(!trap && dut.riscv_0.pc === 4, "untaken branch does not fault");
        setup(i_inst(0,0,7'h67), 9, 0);
        tick();
        check(!trap && dut.riscv_0.pc === 8 && dut.riscv_0.regfile[3] === 4, "JALR clears bit zero");
        setup(i_inst(0,0,7'h67), 32'h10000, 0);
        tick();
        tick();
        check(trap && trap_cause === 1 && dut.riscv_0.pc === 32'h10000, "fetch access fault");
        setup(32'h0000000f, 0, 0); // FENCE
        tick();
        check(!trap && dut.riscv_0.pc === 4, "FENCE");
        setup(32'h0000100f, 0, 0); // FENCE.I
        tick();
        check(!trap && dut.riscv_0.pc === 4, "FENCE.I");
        // x0 reads as zero and discards writes.
        setup(32'h00100013, 0, 0); // addi x0,x0,1
        dut.imem_0.mem[1] = 32'h00000193; // addi x3,x0,0
        tick();
        tick();
        check(dut.riscv_0.regfile[3] === 0, "x0 remains zero");
        // CPU3-specific edge timing and consecutive dependent instructions.
        setup(i_inst(0,2,7'h03), 32'h100, 0); // lw x3,0(x1)
        dut.dmem_0.mem[64] = 32'h12345678;
        #1;
        check(dut.riscv_0.regfile[3] === 32'hdeadbeef, "load waits for RAM edge");
        #4 clk = 0;
        #1;
        check(dut.riscv_0.mem_out === 32'h12345678 && dut.riscv_0.regfile[3] === 32'hdeadbeef,
              "negedge reads RAM without register writeback");
        #4 clk = 1;
        #1;
        check(dut.riscv_0.regfile[3] === 32'h12345678, "posedge retires load");

        setup(s_inst(0,2), 32'h100, 32'habcdef01);
        dut.dmem_0.mem[64] = 32'h11223344;
        #1;
        check(dut.dmem_0.mem[64] === 32'h11223344, "store waits for negedge");
        #4 clk = 0;
        #1;
        check(dut.dmem_0.mem[64] === 32'habcdef01 && dut.riscv_0.pc === 0,
              "negedge commits store before PC advances");
        #4 clk = 1;
        #1;

        setup(i_inst(0,2,7'h03), 32'h100, 0); // lw x3,0(x1)
        dut.dmem_0.mem[64] = 41;
        dut.imem_0.mem[1] = 32'h00118213; // addi x4,x3,1
        dut.imem_0.mem[2] = 32'h0040a223; // sw x4,4(x1)
        dut.imem_0.mem[3] = 32'h0040a283; // lw x5,4(x1)
        dut.imem_0.mem[4] = 32'h00000013;
        tick(); tick(); tick(); tick();
        check(!trap && dut.riscv_0.regfile[3] === 41 && dut.riscv_0.regfile[4] === 42 &&
              dut.riscv_0.regfile[5] === 42 && dut.dmem_0.mem[65] === 42,
              "load-use-store-load sequence");

        // Check CPU3's actual capacity, including final byte/word and first invalid byte.
        setup(s_inst(0,0), 32'h1ffff, 32'h80);
        dut.dmem_0.mem[32767] = 32'h11223344;
        tick();
        check(!trap && dut.dmem_0.mem[32767] === 32'h80223344, "last RAM byte store");
        alu(i_inst(0,4,7'h03), 32'h1ffff, 0, 32'h80);
        alu(i_inst(0,2,7'h03), 32'h1fffc, 0, 32'h80223344);
        fault_test(i_inst(0,4,7'h03), 32'h20000, 0, 5);
        fault_test(s_inst(0,0), 32'h20000, 0, 7);
        // UART address would alias a valid low RAM index if truncated incorrectly.
        setup(s_inst(0,0), 32'h40600004, 32'h5a);
        dut.dmem_0.mem[8] = 32'h11223344;
        tick();
        check(!trap && dut.dmem_0.mem[8] === 32'h11223344, "UART cannot alias RAM");
        setup(i_inst(0,0,7'h67), 32'h3ffc, 0);
        dut.imem_0.mem[4095] = 32'h00700193; // addi x3,x0,7
        tick(); tick();
        check(!trap && dut.riscv_0.regfile[3] === 7 && dut.riscv_0.pc === 32'h4000,
              "last instruction word executes");
        tick();
        check(trap && trap_cause === 1 && dut.riscv_0.pc === 32'h4000,
              "first address outside instruction memory faults");
        // PC advances on every cycle of a dependent straight-line sequence.
        setup(i_inst(0,2,7'h03),32'h100,0);
        dut.dmem_0.mem[64] = 41;
        dut.imem_0.mem[1] = 32'h00118213; // addi x4,x3,1
        dut.imem_0.mem[2] = 32'h0040a223; // sw x4,4(x1)
        dut.imem_0.mem[3] = 32'h0040a283; // lw x5,4(x1)
        dut.imem_0.mem[4] = 32'h00000013;
        for (integer j=0;j<4;j=j+1) begin
            check(!trap && dut.riscv_0.pc === 4*j,"CPU3 consecutive execution cycles");
            tick();
        end
        check(dut.riscv_0.regfile[3] === 41 && dut.riscv_0.regfile[4] === 42 &&
              dut.riscv_0.regfile[5] === 42 && dut.dmem_0.mem[65] === 42,"CPU3 dependent sequence");
        $display("PASS: %0d checks", checks);
        $finish;
    end
    initial begin
        #100000;
        $fatal(1, "timeout");
    end
endmodule
