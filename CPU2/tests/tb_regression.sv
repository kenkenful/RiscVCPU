`timescale 1ns/1ps
module tb_regression;
    reg clk = 0;
    reg reset = 1;
    wire uart_en, trap;
    wire [7:0] uart_tx_data;
    wire [3:0] trap_cause;
    integer checks = 0;
    wire ram_en;
    wire [7:0] ram_addr;
    wire [31:0] ram_wdata, ram_read;
    wire [3:0] ram_wstrb;
    mem #(.MEM_FILE("")) mem_0 (.clk(clk), .en(ram_en), .addr(ram_addr),
        .wdata(ram_wdata), .wstrb(ram_wstrb), .rdata(ram_read));
    riscv dut (.clk(clk), .reset(reset), .uart_en(uart_en),
        .uart_tx_data(uart_tx_data), .trap(trap), .trap_cause(trap_cause),
        .ram_en(ram_en), .ram_addr(ram_addr), .ram_wdata(ram_wdata),
        .ram_wstrb(ram_wstrb), .ram_read(ram_read));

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
        #5 clk = 1;
        #5 clk = 0;
    endtask
    task automatic retire;
        reg [31:0] start_pc;
        start_pc = dut.pc;
        for (integer i = 0; i < 40 && !trap && dut.pc == start_pc; i = i + 1)
            tick();
        if (!trap && dut.pc == start_pc) $fatal(1, "instruction timed out");
    endtask
    task automatic check(input bit ok, input string label_text);
        checks = checks + 1;
        if (!ok) $fatal(1, "FAIL: %s (pc=%h)", label_text, dut.pc);
    endtask
    task automatic setup(input [31:0] instruction, input [31:0] a, b);
        reset = 1;
        tick();
        mem_0.mem[0] = instruction;
        mem_0.mem[1] = 32'h00000013;
        dut.regfile[1] = a;
        dut.regfile[2] = b;
        dut.regfile[3] = 32'hdeadbeef;
        reset = 0;
        #2;
    endtask
    task automatic alu(input [31:0] instruction, input [31:0] a, b, expected);
        setup(instruction, a, b);
        repeat (3) begin
            tick();
            check(!trap && dut.pc === 0 && dut.regfile[3] === 32'hdeadbeef,
                  "ALU holds PC and destination before writeback");
        end
        if (instruction[6:0] == 7'h03) tick();
        tick();
        if (dut.regfile[3] !== expected)
            $fatal(1, "ALU inst=%h a=%h b=%h got=%h expected=%h",
                   instruction, a, b, dut.regfile[3], expected);
        check(!trap && dut.pc === 4, "ALU retires");
    endtask
    task automatic divide(input [2:0] f3, input [31:0] a, b, expected);
        setup(r_inst(1, f3), a, b);
        repeat (b == 0 ? 4 : 37) begin
            tick();
            check(!trap && dut.pc === 0 && dut.regfile[3] === 32'hdeadbeef,
                  "division holds PC and destination");
            check(!uart_en && !dut.mmio_valid, "division issues no I/O");
        end
        tick();
        check(!trap && dut.pc === 4 && dut.regfile[3] === expected,
              "division retires with the expected result");
    endtask
    task automatic fault_test(input [31:0] instruction, input [31:0] a, b,
                              input [3:0] cause);
        setup(instruction, a, b);
        mem_0.mem[64] = 32'h11223344;
        retire();
        check(trap === 1 && trap_cause === cause && dut.pc === 0, "fault cause/PC");
        check(dut.regfile[3] === 32'hdeadbeef && mem_0.mem[64] === 32'h11223344,
              "fault suppresses side effects");
        mem_0.mem[0] = 32'h00100193; // addi x3,x0,1: must not execute while halted
        tick();
        check(trap === 1 && dut.pc === 0 && dut.regfile[3] === 32'hdeadbeef,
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
            divide(f[2:0], 32'h87654321, 0,
                f < 6 ? 32'hffffffff : 32'h87654321);
        divide(4, 32'h80000000, 32'hffffffff, 32'h80000000);
        divide(6, 32'h80000000, 32'hffffffff, 0);
        divide(4, -7, 3, -2);
        divide(6, -7, 3, -1);
        divide(5, 7, 3, 2);
        divide(7, 7, 3, 1);
        divide(4, 7, -3, -2);
        divide(6, 7, -3, 1);
        divide(5, 32'hffffffff, 32'h80000000, 1);
        divide(7, 32'hffffffff, 32'h80000000, 32'h7fffffff);

        // The second division consumes the first result and overwrites it.
        setup(r_inst(1,4), 85, 4);
        mem_0.mem[1] = {7'd1, 5'd2, 5'd3, 3'd4, 5'd3, 7'h33};
        mem_0.mem[2] = i_inst(1,0,7'h13);
        repeat (38) tick();
        check(dut.pc === 4 && dut.regfile[3] === 21, "first DIV commits once");
        repeat (38) tick();
        check(dut.pc === 8 && dut.regfile[3] === 5, "dependent DIV commits once");
        retire();
        check(dut.pc === 12 && dut.regfile[3] === 86, "ALU resumes after DIV");

        setup(r_inst(1,4), 42, 2);
        repeat (4) tick();
        reset = 1;
        tick();
        mem_0.mem[0] = i_inst(1,0,7'h13);
        reset = 0;
        retire();
        check(!trap && dut.pc === 4 && dut.regfile[3] === 43 &&
              !dut.div_busy && !dut.div_done, "reset cancels in-flight DIV");

        // All byte lanes and both aligned halfword lanes preserve neighbours.
        for (integer lane = 0; lane < 4; lane = lane + 1) begin
            setup(s_inst(lane,0), 32'h100, 32'haa);
            mem_0.mem[64] = 32'h11223344;
            retire();
            check(mem_0.mem[64] === ((32'h11223344 & ~(32'hff << (8*lane))) |
                  (32'haa << (8*lane))) && !trap, "SB preserves neighbours");
            setup(i_inst(lane,4,7'h03), 32'h100, 0);
            retire();
            check(dut.regfile[3] === 32'haa, "LBU lane");
            setup(i_inst(lane,0,7'h03), 32'h100, 0);
            retire();
            check(dut.regfile[3] === 32'hffffffaa, "LB sign extension");
        end
        for (integer lane = 0; lane < 4; lane = lane + 2) begin
            setup(s_inst(lane,1), 32'h100, 32'hbeef);
            mem_0.mem[64] = 32'h11223344;
            retire();
            check(mem_0.mem[64] === (lane == 0 ? 32'h1122beef : 32'hbeef3344)
                  && !trap, "SH preserves neighbours");
            setup(i_inst(lane,5,7'h03), 32'h100, 0);
            retire();
            check(dut.regfile[3] === 32'hbeef, "LHU lane");
            setup(i_inst(lane,1,7'h03), 32'h100, 0);
            retire();
            check(dut.regfile[3] === 32'hffffbeef, "LH sign extension");
        end
        setup(s_inst(0,2), 32'h100, 32'h12345678);
        retire();
        check(mem_0.mem[64] === 32'h12345678, "SW");
        alu(i_inst(0,2,7'h03), 32'h100, 0, 32'h12345678);
        // Reset blocks memory, register and UART effects.
        setup(s_inst(0,2), 32'h100, 0);
        repeat (3) tick();
        check(dut.ram_wr && mem_0.mem[64] === 32'h12345678, "store awaits memory edge");
        reset = 1;
        tick();
        check(mem_0.mem[64] === 32'h12345678 && dut.pc === 0 && !trap, "reset store");
        setup(i_inst(1,0,7'h13), 0, 0);
        repeat (3) tick();
        reset = 1;
        tick();
        check(dut.regfile[3] === 32'hdeadbeef, "reset writeback");
        setup(s_inst(0,0), 32'h40600004, 32'h5a);
        repeat (3) tick();
        check(uart_en === 1 && uart_tx_data === 8'h5a && !dut.ram_wr,
              "UART excludes RAM");
        reset = 1;
        #2;
        check(uart_en === 0, "reset UART");
        tick();
        reset = 0;
        #2;
        retire();
        check(!trap && !uart_en && dut.pc === 4, "UART store retires");
        // Misalignment, access faults, unsupported CSR, ECALL and EBREAK.
        fault_test(i_inst(1,1,7'h03), 32'h100, 0, 4);
        fault_test(i_inst(3,5,7'h03), 32'h100, 0, 4);
        fault_test(i_inst(2,2,7'h03), 32'h100, 0, 4);
        fault_test(s_inst(1,1), 32'h100, 0, 6);
        fault_test(s_inst(2,2), 32'h100, 0, 6);
        // 1 KiBの最終ワードは有効、直後の0x400は範囲外です。
        setup(s_inst(0,2), 32'h3fc, 32'h12345678);
        retire();
        check(!trap && mem_0.mem[255] === 32'h12345678, "last RAM word store");
        setup(i_inst(0,2,7'h03), 32'h3fc, 0);
        mem_0.mem[255] = 32'h12345678;
        retire();
        check(!trap && dut.regfile[3] === 32'h12345678, "last RAM word load");
        fault_test(i_inst(0,2,7'h03), 32'h400, 0, 5);
        fault_test(s_inst(0,2), 32'h400, 0, 7);
        fault_test(i_inst(0,2,7'h03), 32'h10000, 0, 5);
        fault_test(s_inst(0,2), 32'h10000, 0, 7);
        fault_test(32'h00000073, 0, 0, 11);
        fault_test(32'h00100073, 0, 0, 3);
        fault_test(i_inst(12'h300,1,7'h73), 0, 0, 2);
        fault_test(32'hffffffff, 0, 0, 2);
        fault_test(i_inst(2,0,7'h67), 0, 0, 0); // JALR misaligned target
        fault_test(32'h002001ef, 0, 0, 0); // JAL x3,+2
        fault_test(32'h00208163, 1, 1, 0); // BEQ x1,x2,+2 taken
        setup(32'h00208163, 1, 2);
        retire();
        check(!trap && dut.pc === 4, "untaken branch does not fault");
        setup(i_inst(0,0,7'h67), 9, 0);
        retire();
        check(!trap && dut.pc === 8 && dut.regfile[3] === 4, "JALR clears bit zero");
        setup(i_inst(0,0,7'h67), 32'h10000, 0);
        retire();
        retire();
        check(trap && trap_cause === 1 && dut.pc === 32'h10000, "fetch access fault");
        setup(32'h0000000f, 0, 0); // FENCE
        retire();
        check(!trap && dut.pc === 4, "FENCE");
        setup(32'h0000100f, 0, 0); // FENCE.I
        retire();
        check(!trap && dut.pc === 4, "FENCE.I");
        // x0 reads as zero and discards writes.
        setup(32'h00100013, 0, 0); // addi x0,x0,1
        mem_0.mem[1] = 32'h00000193; // addi x3,x0,0
        retire();
        retire();
        check(dut.regfile[3] === 0, "x0 remains zero");
        setup(s_inst(0,2), 4, 32'h02a00193); // overwrite next instruction
        retire();
        retire();
        check(!trap && dut.regfile[3] === 42, "fetch sees preceding RAM store");
        $display("PASS: %0d checks", checks);
        $finish;
    end
    initial begin
        #100000;
        $fatal(1, "timeout");
    end
endmodule
