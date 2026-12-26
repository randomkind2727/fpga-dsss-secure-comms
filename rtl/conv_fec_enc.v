// =============================================================================
// Module:  conv_fec_enc
// Project: fpga-dsss-secure-comms
// Desc:    Rate-1/2, constraint length K=3 convolutional encoder with
//          autonomous 2-bit zero tail flushing.
//          Generator polynomials: G0 = 3'b111 (7 octal), G1 = 3'b101 (5 octal).
//          Output ordering: out_bits = {g0, g1}.
//          State convention: sr = {u[n-1], u[n-2]}.
// Std:     Strictly synthesizable Verilog-2001
// =============================================================================
`timescale 1ns / 1ps

module conv_fec_enc (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       init,
    input  wire       in_valid,
    input  wire       in_bit,
    input  wire       flush_tail,
    output reg        out_valid,
    output reg  [1:0] out_bits,
    output reg        flushing,
    output reg        tail_done
);

    localparam [2:0] G0 = 3'b111; // 7 octal: u[n] ^ u[n-1] ^ u[n-2]
    localparam [2:0] G1 = 3'b101; // 5 octal: u[n] ^ u[n-2]

    reg [1:0] sr;
    reg       tail_cnt;

    wire       eff_bit;
    wire [2:0] win;
    wire       g0;
    wire       g1;

    assign eff_bit = flushing ? 1'b0 : in_bit;
    assign win     = {eff_bit, sr[1], sr[0]};
    assign g0      = ^(win & G0);
    assign g1      = ^(win & G1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sr        <= 2'b00;
            out_valid <= 1'b0;
            out_bits  <= 2'b00;
            flushing  <= 1'b0;
            tail_cnt  <= 1'b0;
            tail_done <= 1'b0;
        end else if (init) begin
            sr        <= 2'b00;
            out_valid <= 1'b0;
            out_bits  <= 2'b00;
            flushing  <= 1'b0;
            tail_cnt  <= 1'b0;
            tail_done <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            tail_done <= 1'b0;

            if (flushing) begin
                // Emit zero tail symbols to drive encoder back to state 2'b00
                out_valid <= 1'b1;
                out_bits  <= {g0, g1};
                sr        <= {1'b0, sr[1]};
                if (tail_cnt == 1'b1) begin
                    flushing  <= 1'b0;
                    tail_cnt  <= 1'b0;
                    tail_done <= 1'b1;
                end else begin
                    tail_cnt <= 1'b1;
                end
            end else if (flush_tail) begin
                // Start 2-cycle tail flush immediately (first zero emitted now)
                out_valid <= 1'b1;
                out_bits  <= {g0, g1};
                sr        <= {1'b0, sr[1]};
                flushing  <= 1'b1;
                tail_cnt  <= 1'b1;
            end else if (in_valid) begin
                out_valid <= 1'b1;
                out_bits  <= {g0, g1};
                sr        <= {in_bit, sr[1]};
            end
        end
    end

endmodule
