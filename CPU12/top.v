`default_nettype none
module top(input wire clk, reset, output wire uart_en, output wire [7:0] uart_tx_data);
    riscv riscv_0 (.clk(clk), .reset(reset), .uart_en(uart_en), .uart_tx_data(uart_tx_data));
endmodule
