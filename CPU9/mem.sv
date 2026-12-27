`default_nettype none

module mem #(
    parameter MEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/test.hex"
)(
    clk,
    reset,
   reset,
    is_jump,
    is_stoll,
    pc,
    inst,
    is_store,
    wmem,
    is_load,
    mem_addr,
    store_data,
    load_data
    );
    
    input wire clk;
    input wire reset;
    input wire [31:0] pc;
    input wire is_jump;
    input wire is_stoll;
    output reg [31:0] inst;
    input wire is_store;
    input wire [3:0] wmem;
    input wire is_load;
    input wire [31:0] mem_addr;
    input wire [31:0] store_data;
    output reg [31:0] load_data;
    
    localparam data_width = 32;
    localparam addr_width = 12; 
    
    // Block RAM
    (* ram_style = "block" *)reg [data_width-1:0] mem[2**addr_width-1:0];  // instruction and data melmory
    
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
    
    // load
    always_ff@(posedge clk) begin
      if (is_load && mem_addr >= 0 && mem_addr < 4096) load_data <= mem[mem_addr];
    end
    
    // store
    always_ff@(posedge clk)begin
      if (is_store && mem_addr >= 0 && mem_addr < 4096) begin
          for (integer lane=0; lane<4; lane=lane+1)
            if (wmem[lane]) mem[mem_addr][8*lane +: 8] <= store_data[8*lane +: 8];
        end
    end
    
endmodule
