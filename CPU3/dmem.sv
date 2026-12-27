`default_nettype none

module dmem #(
    parameter MEM_FILE = "/home/ttt/Desktop/riscv/RISCV/RISCV.srcs/sources_1/new/soft/data.hex",
    parameter addr_width = 15
)(
    clk,
    is_store,
    wmem,
    is_load,
    mem_addr,
    store_data,
    load_data
    
    );
    
    input wire clk;
    input wire is_store;
    input wire [3:0] wmem;
    input wire is_load;
    input wire [31:0] mem_addr;
    input wire [31:0] store_data;
    output reg [31:0] load_data;
    
    localparam data_width = 32;

         
    // Block RAM
    (* ram_style = "block" *)reg [data_width-1:0] mem [2**addr_width-1:0];  // data memory
    
    initial begin
        if (MEM_FILE != "") $readmemh(MEM_FILE, mem);
    end
    
    // load
    always_ff@(negedge clk) begin
        if (is_load && (mem_addr < 2**addr_width))
            load_data <= mem[mem_addr[addr_width-1:0]];
    end
    
    // store
    always_ff@(negedge clk)begin
        if (is_store && (mem_addr < 2**addr_width)) begin
            for (integer lane = 0; lane < 4; lane = lane + 1)
                if (wmem[lane])
                    mem[mem_addr[addr_width-1:0]][8*lane +: 8]
                        <= store_data[8*lane +: 8];
        end
    end
    
endmodule
