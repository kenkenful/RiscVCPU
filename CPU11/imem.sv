`default_nettype none
`include "define.sv"

module imem #(
    parameter MEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/code.hex"
) (
    clk,
    reset,
    is_interrupt,
    is_jump,
    is_stoll,
    pc,
    inst
);

    input wire clk;
    input wire reset;
    input wire is_interrupt;
    input wire is_jump;
    input wire is_stoll;
    input wire [31:0] pc;
    output reg [31:0] inst;

    // Block RAM
    reg [data_width-1:0] mem[2**inst_addr_width-1:0];  // instruction melmory

    initial begin
        if (MEM_FILE != "") $readmemh(MEM_FILE, mem);
    end

    always_ff @(posedge clk) begin
        if (reset) inst <= 32'h00000013;
        else if (is_stoll) inst <= inst;
        else if (is_jump || is_interrupt) inst <= 32'h00000013;
        else if (pc < INST_BYTE_END && pc[1:0] == 0) inst <= mem[pc[inst_addr_width+1:2]];
        else inst <= 32'h00000013;
    end

endmodule
