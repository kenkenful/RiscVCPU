`timescale 1ns/1ps
`ifdef UNIFIED_MEMORY
`define DATA dut.mem0.mem
`else
`define DATA dut.dmem_0.mem
`endif
module tb_fibonacci;
    reg clk=0, reset=1;
    wire uart_en, trap;
    wire [7:0] uart_tx_data;
    wire [3:0] trap_cause;
`ifdef CPU11_LAYOUT
    top #(.AXI_MMIO(1'b0), .IMEM_FILE(""),.DMEM_FILE("")) dut (.clk(clk), .reset(reset),
        .uart_en(uart_en), .uart_tx_data(uart_tx_data));
    assign trap = dut.riscv_0.is_exception;
    assign trap_cause = dut.riscv_0.exception_code[3:0];
`elsif NATIVE_EXCEPTIONS
    top #(.AXI_MMIO(1'b0), .MEM_FILE("")) dut (.clk(clk), .reset(reset),
        .uart_en(uart_en), .uart_tx_data(uart_tx_data));
    assign trap = dut.riscv_0.is_exception;
    assign trap_cause = dut.riscv_0.exception_code[3:0];
`elsif UNIFIED_MEMORY
    top #(.AXI_MMIO(1'b0), .MEM_FILE("")) dut (.clk(clk), .reset(reset), .uart_en(uart_en), .uart_tx_data(uart_tx_data), .trap(trap), .trap_cause(trap_cause));
`else
    top #(.AXI_MMIO(1'b0), .IMEM_FILE(""),.DMEM_FILE("")) dut (.clk(clk), .reset(reset), .uart_en(uart_en), .uart_tx_data(uart_tx_data), .trap(trap), .trap_cause(trap_cause));
`endif
    wire [31:0] observed_pc=dut.riscv_0.pc;
    always #5 clk=~clk;
    reg [31:0] program_words [0:4095];
    reg [31:0] expected [0:12];
    string program_path;
    integer result_addr, done_addr, cycles;
    initial begin
        expected[0]=0; expected[1]=1;
        for (integer j=2;j<=12;j=j+1) expected[j]=expected[j-1]+expected[j-2];
        if (!$value$plusargs("HEX=%s",program_path) ||
            !$value$plusargs("RESULT=%h",result_addr) ||
            !$value$plusargs("DONE=%h",done_addr)) $fatal(1,"missing program arguments");
        $readmemh(program_path,program_words);
        for (integer j=0;j<4096;j=j+1) begin
`ifdef UNIFIED_MEMORY
            dut.mem0.mem[j]=program_words[j];
`else
            dut.imem_0.mem[j]=program_words[j];
`ifndef CPU11_LAYOUT
            dut.dmem_0.mem[j]=program_words[j];
`endif
`endif
        end
        repeat (3) @(negedge clk);
        reset=0;
        cycles=0;
        while (`DATA[done_addr/4] !== 32'h600dcafe && cycles<2000000) begin
            @(negedge clk);
            cycles=cycles+1;
            if (trap === 1) $fatal(1,"CPU%s trap=%0d pc=%h cycle=%0d",`CPU_LABEL,trap_cause,observed_pc,cycles);
        end
        if (cycles==2000000) $fatal(1,"CPU%s timeout pc=%h",`CPU_LABEL,observed_pc);
        for (integer j=0;j<=12;j=j+1)
            if (`DATA[result_addr/4+j] !== expected[j])
                $fatal(1,"CPU%s F(%0d) got=%h expected=%0d",`CPU_LABEL,j,`DATA[result_addr/4+j],expected[j]);
        $display("CPU%s PASS Fibonacci F(0)..F(12), F(12)=144, cycles=%0d",`CPU_LABEL,cycles);
        $finish;
    end
endmodule
