// =============================================================================
// Module:  crc16_ccitt
// Project: fpga-dsss-secure-comms
// Desc:    CRC-16-CCITT-FALSE generator & checker
//          Polynomial: x^16 + x^12 + x^5 + 1 (0x1021), Init: 0xFFFF,
//          MSB-first, no reflection, xorout = 0x0000.
//          Supports bit-stream (DATA_WIDTH=1) or byte-stream (DATA_WIDTH=8).
//          Feeding message followed by {crc[15:8], crc[7:0]} sets crc_ok = 1.
// Std:     Strictly synthesizable Verilog-2001
// =============================================================================
`timescale 1ns / 1ps

module crc16_ccitt #(
    parameter DATA_WIDTH = 8
) (
    input  wire                  clk,
    input  wire                  rst_n,
    input  wire                  init,
    input  wire                  data_valid,
    input  wire [DATA_WIDTH-1:0] data_in,
    output reg  [15:0]           crc_out,
    output wire                  crc_ok
);

    localparam [15:0] POLY = 16'h1021;
    localparam [15:0] SEED = 16'hFFFF;

    function [15:0] crc_step;
        input [15:0]           crc_curr;
        input [DATA_WIDTH-1:0] d_in;
        reg   [15:0]           c;
        reg                    fb;
        integer                i;
        begin
            c = crc_curr;
            for (i = DATA_WIDTH - 1; i >= 0; i = i - 1) begin
                fb = c[15] ^ d_in[i];
                if (fb) begin
                    c = {c[14:0], 1'b0} ^ POLY;
                end else begin
                    c = {c[14:0], 1'b0};
                end
            end
            crc_step = c;
        end
    endfunction

    wire [15:0] next_crc;
    assign next_crc = crc_step(crc_out, data_in);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            crc_out <= SEED;
        end else if (init) begin
            crc_out <= SEED;
        end else if (data_valid) begin
            crc_out <= next_crc;
        end
    end

    assign crc_ok = (crc_out == 16'h0000);

endmodule
