`default_nettype none
`include "define.sv"

// CPU18のhart 0向けCLINT。CPUコアとはMMIOと割り込み要求で接続する。
module clint (
    input wire clk, reset, run,
    output wire timer_pending, software_pending,
    input wire req_valid, req_write,
    input wire [31:0] req_addr, req_wdata,
    output wire req_ready,
    output reg [31:0] req_rdata
);
    reg msip;
    reg [63:0] mtime, mtimecmp;

    assign req_ready = !reset && run;
    assign timer_pending = mtime >= mtimecmp;
    assign software_pending = msip;

    // RV32のワードアクセスで64ビットレジスタの上位または下位を選ぶ。
    always_comb begin
        case (req_addr)
            CLINT_MSIP_ADDR:        req_rdata = {31'b0, msip};
            CLINT_MTIME_ADDR:       req_rdata = mtime[31:0];
            CLINT_MTIME_ADDR + 4:   req_rdata = mtime[63:32];
            CLINT_MTIMECMP_ADDR:    req_rdata = mtimecmp[31:0];
            CLINT_MTIMECMP_ADDR + 4: req_rdata = mtimecmp[63:32];
            default:                req_rdata = 0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            msip <= 0;
            mtime <= 0;
            mtimecmp <= 0;
        end else if (run) begin
            // AXI応答を待っている間も進む。mtimeへの書き込みを加算より優先する。
            mtime <= mtime + 1;
            if (req_valid && req_write) begin
                case (req_addr)
                    CLINT_MSIP_ADDR:        msip <= req_wdata[0];
                    CLINT_MTIME_ADDR:       mtime <= {mtime[63:32], req_wdata};
                    CLINT_MTIME_ADDR + 4:   mtime <= {req_wdata, mtime[31:0]};
                    CLINT_MTIMECMP_ADDR:    mtimecmp[31:0] <= req_wdata;
                    CLINT_MTIMECMP_ADDR + 4: mtimecmp[63:32] <= req_wdata;
                    default: begin end
                endcase
            end
        end
    end
endmodule

`default_nettype wire
