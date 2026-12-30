`default_nettype none
`include "define.sv"

// 命令ポートAとデータポートBを持つ、共有の同期BRAMです。
module mem #(
    parameter MEM_FILE = ""
) (
    input wire clk,
    input wire inst_enable,
    inst_nop,
    input wire [inst_addr_width-1:0] inst_address,
    output reg [31:0] inst,
    input wire data_read_enable,
    data_write_enable,
    input wire [inst_addr_width-1:0] data_address,
    input wire [31:0] data_write,
    input wire [3:0] data_mask,
    output reg [31:0] data_read
);
    (* ram_style = "block" *) reg [data_width-1:0] mem[0:DATA_WORD_END-1];
    initial begin
        if (MEM_FILE != "") begin
            $readmemh(MEM_FILE, mem);
        end
    end

    always_ff @(posedge clk) begin
        if (inst_enable) begin
            inst <= inst_nop ? 32'h13 : mem[inst_address];
        end
    end

    always_ff @(posedge clk) begin
        if (data_read_enable) begin
            data_read <= mem[data_address];
        end
        if (data_write_enable) begin
            for (integer lane = 0; lane < 4; lane = lane + 1) begin
                if (data_mask[lane]) begin
                    mem[data_address][8*lane+:8] <= data_write[8*lane+:8];
                end
            end
        end
    end
endmodule
