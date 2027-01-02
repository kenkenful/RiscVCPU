`default_nettype none

// AXI UART Liteの立ち上がりを保留し、CPUが割り込みを受理したら消去する。
module uart_irq_gateway (
    input wire clk, reset, uart_irq, ack,
    output reg pending
);
    reg uart_irq_q;

    always_ff @(posedge clk) begin
        if (reset) begin
            uart_irq_q <= 0;
            pending <= 0;
        end else begin
            uart_irq_q <= uart_irq;
            if (uart_irq && !uart_irq_q)
                pending <= 1;
            else if (ack)
                pending <= 0;
        end
    end
endmodule

`default_nettype wire
