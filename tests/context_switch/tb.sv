`timescale 1ns/1ps
module tb_context;
    reg clk=0,reset=1;
    wire uart_en;
    wire [7:0] uart_tx_data;
`ifdef SPLIT_MEMORY
    riscv #(.IMEM_FILE(""),.DMEM_FILE("")) dut(.*);
`ifdef THREE_STAGE
    wire [31:0] executing_pc = dut.pc_ex;
    wire executing_valid = dut.valid_ex;
`else
    wire [31:0] executing_pc = dut.pc_de;
    wire executing_valid = dut.valid_de;
`endif
`else
    riscv #(.MEM_FILE("")) dut(.*);
    wire [31:0] executing_pc = dut.pc;
    wire executing_valid = 1;
`endif
    always #5 clk=~clk;
    string hex_path;
    integer end_pc,fib_pc,timer_pc,done_addr,task_mode=0;
    integer cycles=0,interrupts=0,returns=0;
    reg in_handler=0, fib_active=0, fib_ok=0;
    reg [31:0] saved[1:31];
    reg [31:0] saved_resume, fib_resume;
    initial begin
        if (!$value$plusargs("HEX=%s",hex_path) || !$value$plusargs("END=%h",end_pc) ||
            !$value$plusargs("FIB=%h",fib_pc) || !$value$plusargs("TIMER=%h",timer_pc)) $fatal(1,"missing arguments");
        if ($value$plusargs("TASK_DONE=%h",done_addr)) task_mode=1;
`ifdef SPLIT_MEMORY
        begin
            reg [31:0] words [0:32767];
            $readmemh(hex_path,words,0,32767);
            for(integer j=0;j<4096;j=j+1) dut.imem0.mem[j]=words[j];
            for(integer j=4096;j<32768;j=j+1) dut.dmem0.mem[j]=words[j];
        end
`else
        $readmemh(hex_path,dut.mem0.mem,0,4095);
`endif
        repeat(3) @(negedge clk);
        reset=0;
    end
    always @(posedge clk) if (!reset) begin
        cycles=cycles+1;
        if (dut.is_exception) $fatal(1,"exception cause=%0d pc=%h",dut.exception_code,dut.pc);
        if (!task_mode && !in_handler && executing_valid && executing_pc == fib_pc && !fib_active) begin
            fib_active=1;
            fib_resume=dut.regfile[1];
        end
        if (!task_mode && !in_handler && fib_active && executing_valid && executing_pc == fib_resume) begin
            if (dut.regfile[10] !== 89) $fatal(1,"fib(10) got %h expected 89",dut.regfile[10]);
            fib_ok=1;
            fib_active=0;
        end
        if (dut.raise_timer_interrupt) begin
            if (in_handler) $fatal(1,"unexpected nested interrupt");
            in_handler=1;
            interrupts=interrupts+1;
            // Current instruction commits before interrupt entry.
            #1;
            saved_resume=dut.csr_reg.mepc;
            for(integer j=1;j<32;j=j+1) saved[j]=dut.regfile[j];
        end else if (dut.is_mret && in_handler) begin
            for(integer j=1;j<32;j=j+1)
                if(dut.regfile[j] !== saved[j])
                    $fatal(1,"interrupt %0d x%0d got=%h expected=%h",interrupts,j,dut.regfile[j],saved[j]);
            if (dut.csr_reg.mepc !== saved_resume) $fatal(1,"mepc changed in handler");
            returns=returns+1;
            in_handler=0;
            #1;
            if(dut.pc !== saved_resume) $fatal(1,"MRET wrong resume address");
        end else if (executing_valid && executing_pc == end_pc) begin
            if (task_mode) begin
                `ifdef SPLIT_MEMORY
                if (dut.dmem0.mem[done_addr/4] !==
`else
                if (dut.mem0.mem[done_addr/4] !==
`endif 32'h600dcafe || dut.regfile[10] !== 255)
                    $fatal(1,"cooperative switch failed");
                $display("PASS context switch_context/load_context: two tasks x10 rounds, main restored, cycles=%0d",cycles);
                $finish;
            end
            if (!fib_ok || interrupts == 0 || returns != interrupts || in_handler)
                $fatal(1,"incomplete fib=%b interrupts=%0d returns=%0d",fib_ok,interrupts,returns);
            if (dut.regfile[10] !== 255) $fatal(1,"main return incorrect");
            $display("PASS context fib(10)=89, main=255, interrupts=%0d, full register restores=%0d, cycles=%0d",interrupts,returns,cycles);
            $finish;
        end
        if (cycles>1000000) $fatal(1,"timeout pc=%h interrupts=%0d returns=%0d",dut.pc,interrupts,returns);
    end
endmodule
