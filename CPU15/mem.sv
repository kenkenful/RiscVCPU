`default_nettype none

module mem #(
    parameter MEM_FILE = "boot.hex",
    localparam data_width = 32,
    localparam addr_width = 12
)(
    input wire clk,
    input wire en,
    input wire [addr_width-1:0] addr,
    input wire [data_width-1:0] wdata,
    input wire [data_width/8-1:0] wstrb,
    output reg [data_width-1:0] rdata
);
    (* ram_style = "block" *) reg [data_width-1:0] mem [0:2**addr_width-1];

    initial begin
        if (MEM_FILE != "") $readmemh(MEM_FILE, mem);
    end

    // Synchronous single port with byte write enables (no change on write).
    always_ff @(posedge clk) begin
        if (en) begin
            if (|wstrb) begin
                for (integer lane = 0; lane < data_width/8; lane = lane + 1)
                    if (wstrb[lane])
                        mem[addr][8*lane +: 8] <= wdata[8*lane +: 8];
            end else begin
                rdata <= mem[addr];
            end
        end
    end
endmodule

`default_nettype wire
