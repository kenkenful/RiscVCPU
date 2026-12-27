`default_nettype none

module mem #(
    parameter MEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/test.hex"
)(
    clk,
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
    input wire [31:0] pc;
    output reg [31:0] inst;
    input wire is_store;
    input wire [3:0] wmem;
    input wire is_load;
    input wire [31:0] mem_addr;
    input wire [31:0] store_data;
    output reg [31:0] load_data;
    
    // Distributed RAM
    localparam data_width = 32;
    localparam addr_width = 12;
     
    reg [data_width-1:0] mem [2**addr_width-1:0];  // instruction and data melmory
        
    initial begin
        if (MEM_FILE != "") $readmemh(MEM_FILE, mem);
    end
    
    assign inst = ((pc[31:14] == 0 && pc[1:0] == 0) ? mem[pc[13:2]] : 32'h00000013);
    
    // load
    // Asynchronous read; no latch and no control/data combinational feedback.
    always_comb begin
        load_data = (mem_addr < 4096) ? mem[mem_addr] : 32'b0;
    end

    // store
    always_ff@(posedge clk)begin
        if (is_store && mem_addr >= 0 && mem_addr < 4096) begin
          for (integer lane=0; lane<4; lane=lane+1)
            if (wmem[lane]) mem[mem_addr][8*lane +: 8] <= store_data[8*lane +: 8];
        end
    end
    
endmodule
