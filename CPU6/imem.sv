`default_nettype none
module imem #(
    parameter MEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/code.hex"
)(input wire clk, reset, is_jump, is_stoll,
  input wire [31:0] pc, output reg [31:0] inst);
    (* ram_style = "block" *) reg [31:0] mem [4095:0];
    initial begin
        if (MEM_FILE != "") $readmemh(MEM_FILE, mem);
    end
    always_ff @(posedge clk) begin
        if (reset || is_jump) inst <= 32'h00000013;
        else if (!is_stoll) begin
            if (pc[31:14] == 0 && pc[1:0] == 0) inst <= mem[pc[13:2]];
            else inst <= 32'h00000013; // Fault is reported with the corresponding PC.
        end
    end
endmodule
