`default_nettype none
`include "define.sv"

// 単一hart用Sv32。TLBを持たず、ページテーブルを物理DDRから毎回読む。
module mmu (
    input wire clk, reset,
    input wire req_valid,
    input wire [31:0] vaddr,
    input wire [21:0] root_ppn,
    input wire user_mode, sum, mxr,
    input wire fetch, store,
    output wire busy, ready,
    output reg [31:0] paddr,
    output reg page_fault, access_fault,

    output wire walk_valid, walk_write,
    output wire [31:0] walk_addr, walk_wdata,
    input wire walk_ready, walk_error,
    input wire [31:0] walk_rdata
);
    typedef enum logic [1:0] {IDLE, READ_PTE, UPDATE_PTE, REPLY} state_t;
    state_t state;
    reg level_one;
    reg [33:0] pte_addr;
    reg [31:0] updated_pte;

    wire in_ddr = pte_addr >= {2'b0, DDR_BASE} && pte_addr < {2'b0, DDR_END};
    assign busy = state != IDLE;
    assign ready = state == REPLY;
    assign walk_valid = !reset && in_ddr && (state == READ_PTE || state == UPDATE_PTE);
    assign walk_write = state == UPDATE_PTE;
    assign walk_addr = pte_addr[31:0];
    assign walk_wdata = updated_pte;

    wire [31:0] pte = walk_rdata;
    wire leaf = pte[1] || pte[3];
    wire valid_pte = pte[0] && (pte[1] || !pte[2]);
    wire privilege_ok = user_mode ? pte[4] : (!pte[4] || (!fetch && sum));
    wire access_ok = fetch ? pte[3] : store ? pte[2] : (pte[1] || (mxr && pte[3]));
    wire [33:0] physical = level_one ? {pte[31:20], vaddr[21:0]} :
                                        {pte[31:10], vaddr[11:0]};

    // CPUはreadyまで要求内容を保持する。A/D更新も応答前に完了させる。
    // この構成ではCPUとページウォーカーが同時にDDRへ書き込むことはない。
    always_ff @(posedge clk) begin
        if (reset) begin
            state <= IDLE;
            paddr <= 0;
            page_fault <= 0;
            access_fault <= 0;
        end else begin
            case (state)
                IDLE: if (req_valid) begin
                    level_one <= 1;
                    pte_addr <= {root_ppn, vaddr[31:22], 2'b00};
                    page_fault <= 0;
                    access_fault <= 0;
                    state <= READ_PTE;
                end
                READ_PTE: if (!in_ddr || walk_ready) begin
                    if (!in_ddr || walk_error) begin
                        access_fault <= 1;
                        state <= REPLY;
                    end else if (!valid_pte) begin
                        page_fault <= 1;
                        state <= REPLY;
                    end else if (!leaf) begin
                        if (!level_one || pte[7:6] != 0 || pte[4]) begin
                            page_fault <= 1;
                            state <= REPLY;
                        end else begin
                            level_one <= 0;
                            pte_addr <= {pte[31:10], vaddr[21:12], 2'b00};
                        end
                    end else if (!privilege_ok || !access_ok ||
                                 (level_one && pte[19:10] != 0)) begin
                        page_fault <= 1;
                        state <= REPLY;
                    end else if (physical[33:32] != 0) begin
                        access_fault <= 1;
                        state <= REPLY;
                    end else begin
                        paddr <= physical[31:0];
                        if (!pte[6] || (store && !pte[7])) begin
                            updated_pte <= pte | (store ? 32'hc0 : 32'h40);
                            state <= UPDATE_PTE;
                        end else state <= REPLY;
                    end
                end
                UPDATE_PTE: if (walk_ready) begin
                    access_fault <= walk_error;
                    state <= REPLY;
                end
                REPLY: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
