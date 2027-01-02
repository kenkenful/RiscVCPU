`default_nettype none
`include "define.sv"

// CPU18のhart 0（Mモード）向け外部割り込みコントローラ。
// UART Liteから届くパルスを保持し、CPUには外部割り込みをレベル信号で通知する。
// ソフトウェアはclaimでソースID（UARTは1）を取得し、処理後に同じIDを書いてcompleteする。
module plic (
    input wire clk, reset,
    input wire uart_irq,      // UART Liteからの割り込み入力。立ち上がりで検出する。
    output wire external_irq, // CPUコアのマシン外部割り込み入力へ接続する。
    // top.vから受け取るMMIO要求。req_addrはCPUのバイトアドレス。
    input wire req_valid, req_write,
    input wire [31:0] req_addr, req_wdata,
    output wire req_ready,
    output reg [31:0] req_rdata
);
    reg [2:0] uart_priority, threshold; // UART優先度とCPUへの通知しきい値。
    reg uart_enabled, uart_irq_q;      // UARTの割り込み許可と前クロックの入力値。
    reg pending, claimed;             // 未取得の要求と、取得済みで完了待ちの要求。

    wire uart_edge = uart_irq && !uart_irq_q;
    // 処理中の割り込みがcompleteされるまで、同じソースの次のclaimを待たせる。
    wire claimable = pending && !claimed && uart_enabled && uart_priority != 0;
    wire access = req_valid && req_ready;
    wire claim = access && !req_write && req_addr == PLIC_CLAIM_ADDR && claimable;

    assign req_ready = !reset;
    // CPUへの通知には、claim条件に加えて優先度がしきい値を超えていることが必要。
    assign external_irq = !reset && claimable && uart_priority > threshold;

    // MMIO読み出し。pending/enableではUARTソース1をbit 1に返す。
    always_comb begin
        case (req_addr)
            PLIC_PRIORITY_ADDR:  req_rdata = {29'b0, uart_priority};
            PLIC_PENDING_ADDR:   req_rdata = {30'b0, (pending && !claimed), 1'b0};
            PLIC_ENABLE_ADDR:    req_rdata = {30'b0, uart_enabled, 1'b0};
            PLIC_THRESHOLD_ADDR: req_rdata = {29'b0, threshold};
            // claimは通知しきい値に関係なく、保留中の有効なソースを返す。
            PLIC_CLAIM_ADDR:     req_rdata = claimable ? PLIC_UART_ID : 32'b0;
            default:             req_rdata = 0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            uart_priority <= 0;
            threshold <= 0;
            uart_enabled <= 0;
            uart_irq_q <= 0;
            pending <= 0;
            claimed <= 0;
        end else begin
            uart_irq_q <= uart_irq;
            // 処理中に到着したエッジも1件保持し、completeの後に通知する。
            if (uart_edge)
                pending <= 1;
            else if (claim)
                pending <= 0;

            if (claim)
                claimed <= 1;
            if (access && req_write) begin
                case (req_addr)
                    PLIC_PRIORITY_ADDR:  uart_priority <= req_wdata[2:0];
                    PLIC_ENABLE_ADDR:    uart_enabled <= req_wdata[1];
                    PLIC_THRESHOLD_ADDR: threshold <= req_wdata[2:0];
                    // claimと同じアドレスへの書き込みで処理完了を受け付ける。
                    PLIC_CLAIM_ADDR: if (uart_enabled && req_wdata == PLIC_UART_ID)
                        claimed <= 0;
                    default: begin end
                endcase
            end
        end
    end
endmodule

`default_nettype wire
