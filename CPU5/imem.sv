`default_nettype none

module imem #(
    parameter MEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/code.hex",
    parameter addr_width = 12
)(
   clk,
    pc,
    inst
    );
    
    input wire clk;
    input wire [31:0] pc;
    output reg [31:0] inst;

    // Distributed RAM
    localparam data_width = 32;

     
    reg [data_width-1:0] mem [2**addr_width-1:0];  // instruction melmory
    
    initial begin
        if (MEM_FILE != "") $readmemh(MEM_FILE, mem);
    end
    
    assign inst = ((pc[31:addr_width+2] == 0) && (pc[1:0] == 0))
        ? mem[pc[addr_width+1:2]] : 32'h00000013;
    
endmodule
