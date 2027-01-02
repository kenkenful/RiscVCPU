`default_nettype none
`include "define.sv"

// 従来のMMIOアドレスを使うシングルハート用タイマー。runが有効なクロックで進む。
module clint (
    input wire clk, reset, run,
    output wire timer_pending,
    input wire req_write,
    input wire [31:0] req_addr, req_wdata,
    output reg [31:0] req_rdata
);
    reg [63:0] mtime, mtimecmp;

    assign timer_pending = mtime >= mtimecmp;

    // RV32のワードアクセスで64ビットレジスタの上位または下位を選ぶ。
    always_comb begin
        case (req_addr)
            CLINT_MTIME_ADDR:       req_rdata = mtime[31:0];
            CLINT_MTIME_ADDR + 4:   req_rdata = mtime[63:32];
            CLINT_MTIMECMP_ADDR:    req_rdata = mtimecmp[31:0];
            CLINT_MTIMECMP_ADDR + 4: req_rdata = mtimecmp[63:32];
            default:                req_rdata = 0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            mtime <= 0;
            mtimecmp <= 0;
        end else if (run) begin
            // mtimeへの書き込みを加算より優先する。
            mtime <= mtime + 1;
            if (req_write) begin
                case (req_addr)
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
