`default_nettype none

module mdiv (
    input wire clk,
    input wire reset,
    input wire start,
    input wire signed_op,
    input wire [31:0] dividend,
    input wire [31:0] divisor,
    output logic busy,
    output logic done,
    output logic [31:0] quotient,
    output logic [31:0] remainder
);
    logic [31:0] divisor_abs;
    logic [31:0] quotient_work;
    logic [31:0] remainder_work;
    logic [5:0] bits_left;
    logic negate_quotient, negate_remainder;

    wire dividend_negative = signed_op && dividend[31];
    wire divisor_negative = signed_op && divisor[31];

    // Shift in the next dividend bit and use the subtraction's borrow
    // to decide the next quotient bit.
    wire [32:0] shifted_remainder = {remainder_work, quotient_work[31]};
    wire [33:0] difference = {1'b0, shifted_remainder} - {2'b0, divisor_abs};
    wire quotient_bit = !difference[33];

    always_ff @(posedge clk) begin
        if (reset) begin
            busy <= 0;
            done <= 0;
        end else begin
            done <= 0;
            if (busy) begin
                if (bits_left != 0) begin
                    quotient_work <= {quotient_work[30:0], quotient_bit};
                    remainder_work <= quotient_bit ? difference[31:0] : shifted_remainder[31:0];
                    bits_left <= bits_left - 6'd1;
                end else begin
                    // The 32-bit result also gives the required signed overflow
                    // behavior for INT_MIN divided by -1.
                    quotient <= negate_quotient ? -quotient_work : quotient_work;
                    remainder <= negate_remainder ? -remainder_work : remainder_work;
                    busy <= 0;
                    done <= 1;
                end
            end else if (start) begin
                if (divisor == 0) begin
                    quotient <= 32'hffffffff;
                    remainder <= dividend;
                    done <= 1;
                end else begin
                    quotient_work <= dividend_negative ? -dividend : dividend;
                    divisor_abs <= divisor_negative ? -divisor : divisor;
                    remainder_work <= 0;
                    bits_left <= 6'd32;
                    negate_quotient <= dividend_negative ^ divisor_negative;
                    negate_remainder <= dividend_negative;
                    busy <= 1;
                end
            end
        end
    end
endmodule
