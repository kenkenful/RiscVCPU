`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 02/09/2025 09:50:21 AM
// Design Name: 
// Module Name: top
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////


module top(
         clk,
         reset,
         uart_en,
         uart_tx_data,
         trap,
         trap_cause
    );
    
    input wire clk;                  // clock 
    input wire reset;                // reset
    output wire uart_en;
    output wire [7:0] uart_tx_data;
    output wire trap;
    output wire [3:0] trap_cause;
    
    riscv riscv_0(
        .clk(clk),
        .reset(reset),
        .uart_en(uart_en),
        .uart_tx_data(uart_tx_data),
        .trap(trap),
        .trap_cause(trap_cause)
    );
    
endmodule
