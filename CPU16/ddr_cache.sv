`default_nettype none
`include "define.sv"

// DDR命令・データ共用のダイレクトマップキャッシュ。1エントリは32ビットの1ワード。
module ddr_cache (
    input wire clk, reset, invalidate,
    input wire req_valid, req_write,
    input wire [31:0] req_addr, req_wdata,
    input wire [3:0] req_wstrb,
    output wire req_ready,
    output reg req_error,
    output reg [31:0] req_rdata,

    output wire bus_valid,
    output reg bus_write,
    output reg [31:0] bus_addr, bus_wdata,
    output reg [3:0] bus_wstrb,
    input wire bus_ready, bus_error,
    input wire [31:0] bus_rdata
);
    localparam INDEX_WIDTH = 10;
    localparam ENTRY_COUNT = 2 ** INDEX_WIDTH;
    // DDR窓は容量境界に整列する。窓内のアドレスからタグを取り出す。
    localparam DDR_ADDR_WIDTH = $clog2(DDR_END - DDR_BASE);
    localparam TAG_WIDTH = DDR_ADDR_WIDTH - 2 - INDEX_WIDTH;
    (* ram_style = "block" *) reg [32+TAG_WIDTH-1:0] entries [0:ENTRY_COUNT-1];
    reg [ENTRY_COUNT-1:0] valid;

    typedef enum logic [1:0] {IDLE, LOOKUP, BUS_ACCESS, REPLY} state_t;
    state_t state;
    reg cached;
    reg [32+TAG_WIDTH-1:0] entry;

    wire ddr_request = req_addr >= DDR_BASE && req_addr < DDR_END;
    wire [INDEX_WIDTH-1:0] req_index = req_addr[INDEX_WIDTH+1:2];
    wire [INDEX_WIDTH-1:0] bus_index = bus_addr[INDEX_WIDTH+1:2];
    wire [TAG_WIDTH-1:0] bus_tag = bus_addr[DDR_ADDR_WIDTH-1:INDEX_WIDTH+2];
    wire lookup_read = !reset && state == IDLE && req_valid && ddr_request && !req_write;
    wire refill = bus_valid && bus_ready && !bus_error && cached && !bus_write && !invalidate;
    wire [INDEX_WIDTH-1:0] entry_addr = refill ? bus_index : req_index;

    assign req_ready = !reset && state == REPLY;
    assign bus_valid = !reset && state == BUS_ACCESS;

    // タグとデータを同じ同期BRAMに格納する。有効ビットだけをリセットする。
    always_ff @(posedge clk) begin
        if (refill)
            entries[entry_addr] <= {bus_tag, bus_rdata};
        else if (lookup_read)
            entry <= entries[entry_addr];
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            state <= IDLE;
            valid <= '0;
        end else begin
            if (invalidate)
                valid <= '0;
            else if (refill)
                valid[bus_index] <= 1;
            else if (state == IDLE && req_valid && ddr_request && req_write)
                valid[req_index] <= 0;

            case (state)
                IDLE: if (req_valid) begin
                    cached <= ddr_request;
                    bus_addr <= req_addr;
                    bus_write <= req_write;
                    bus_wdata <= req_wdata;
                    bus_wstrb <= req_wstrb;
                    state <= lookup_read ? LOOKUP : BUS_ACCESS;
                end
                LOOKUP: begin
                    if (!invalidate && valid[bus_index] && entry[32+:TAG_WIDTH] == bus_tag) begin
                        req_rdata <= entry[31:0];
                        req_error <= 0;
                        state <= REPLY;
                    end else begin
                        state <= BUS_ACCESS;
                    end
                end
                BUS_ACCESS: if (bus_ready) begin
                    // ストアは常にDDRへ送り、B応答を受け取ってからCPUへ完了を通知する。
                    req_error <= bus_error;
                    req_rdata <= bus_rdata;
                    state <= REPLY;
                end
                REPLY: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
