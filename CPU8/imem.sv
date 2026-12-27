`default_nettype none

module imem #(
    parameter MEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/code.hex"
)(
   clk,
   reset,
   is_jump,
   is_stoll,
    pc,
    inst
);
    
    input wire clk;
    input wire reset;
    input wire is_jump;
    input wire is_stoll;
    input wire [31:0] pc;
    output reg [31:0] inst;

    localparam data_width = 32;
    localparam addr_width = 12;
    
    // Block RAM
    (* ram_style = "block" *)reg [data_width-1:0] mem [2**addr_width-1:0];  // instruction melmory
    
    initial begin
        if (MEM_FILE != "") $readmemh(MEM_FILE, mem);
    end

    always_ff @(posedge clk) begin
        if (reset) inst <= 32'h00000013;
        else if (is_stoll) inst <= inst;
        else if (is_jump) inst <= 32'h00000013;
        else if (pc[31:14] == 0 && pc[1:0] == 0) inst <= mem[pc[13:2]];
        else inst <= 32'h00000013;
    end
 
endmodule
