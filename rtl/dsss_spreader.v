// =============================================================================
// Module:  dsss_spreader
// Project: fpga-dsss-secure-comms
// Desc:    BPSK Direct-Sequence Spread Spectrum (DSSS) modulator using a
//          configurable Fibonacci m-sequence LFSR PN generator.
//          Defaults: 15-chip m-sequence (x^4 + x + 1, PN_TAPS=4'b1001, seed=1)
//          Parameterizable to 31-chip (x^5 + x^2 + 1, PN_TAPS=5'b10010, seed=1).
//          BPSK mapping: bit 0 -> +1 (2'sb01), bit 1 -> -1 (2'sb11).
// Std:     Strictly synthesizable Verilog-2001
// =============================================================================
`timescale 1ns / 1ps

module dsss_spreader #(
    parameter PN_BITS = 4,
    parameter PN_LEN  = 15,
    parameter [PN_BITS-1:0] PN_TAPS = 4'b1001,
    parameter [PN_BITS-1:0] PN_SEED = 4'b0001
) (
    input  wire                clk,
    input  wire                rst_n,
    input  wire                init,
    input  wire                sym_valid,
    input  wire                sym_in,
    output wire                sym_ready,
    output reg                 chip_valid,
    output reg                 chip_bit,
    output reg  signed [1:0]   chip_signed,
    output reg                 pn_chip,
    output reg  [PN_BITS-1:0]  chip_idx,
    output reg                 sym_last_chip
);

    localparam [PN_BITS-1:0] LAST_CHIP = PN_LEN[PN_BITS-1:0] - {{(PN_BITS-1){1'b0}}, 1'b1};

    reg               active;
    reg               sym_latched;
    reg [PN_BITS-1:0] lfsr;

    wire next_fb;
    wire cur_pn;
    wire cur_chip;

    assign sym_ready = (!active) || (chip_idx == LAST_CHIP);
    assign next_fb   = ^(lfsr & PN_TAPS);
    assign cur_pn    = lfsr[0];
    assign cur_chip  = sym_latched ^ cur_pn;

    // Next-symbol launch signals (clean back-to-back zero-bubble spreading)
    wire load_new   = sym_valid && sym_ready;
    wire seed_pn    = PN_SEED[0];
    wire first_chip = sym_in ^ seed_pn;
    wire seed_fb    = ^(PN_SEED & PN_TAPS);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active        <= 1'b0;
            sym_latched   <= 1'b0;
            lfsr          <= PN_SEED;
            chip_valid    <= 1'b0;
            chip_bit      <= 1'b0;
            chip_signed   <= 2'sb00;
            pn_chip       <= 1'b0;
            chip_idx      <= {PN_BITS{1'b0}};
            sym_last_chip <= 1'b0;
        end else if (init) begin
            active        <= 1'b0;
            sym_latched   <= 1'b0;
            lfsr          <= PN_SEED;
            chip_valid    <= 1'b0;
            chip_bit      <= 1'b0;
            chip_signed   <= 2'sb00;
            pn_chip       <= 1'b0;
            chip_idx      <= {PN_BITS{1'b0}};
            sym_last_chip <= 1'b0;
        end else begin
            chip_valid    <= 1'b0;
            sym_last_chip <= 1'b0;

            if (active && (chip_idx != LAST_CHIP)) begin
                // Continue spreading current symbol (chips 1..PN_LEN-1)
                chip_valid    <= 1'b1;
                chip_bit      <= cur_chip;
                chip_signed   <= cur_chip ? -2'sd1 : 2'sd1;
                pn_chip       <= cur_pn;
                chip_idx      <= chip_idx + {{(PN_BITS-1){1'b0}}, 1'b1};
                sym_last_chip <= (chip_idx == (LAST_CHIP - {{(PN_BITS-1){1'b0}}, 1'b1}));
                lfsr          <= {lfsr[PN_BITS-2:0], next_fb};
            end else if (load_new) begin
                // Emit chip 0 of newly accepted symbol immediately
                active        <= 1'b1;
                sym_latched   <= sym_in;
                chip_valid    <= 1'b1;
                chip_bit      <= first_chip;
                chip_signed   <= first_chip ? -2'sd1 : 2'sd1;
                pn_chip       <= seed_pn;
                chip_idx      <= {PN_BITS{1'b0}};
                sym_last_chip <= (LAST_CHIP == {PN_BITS{1'b0}});
                lfsr          <= {PN_SEED[PN_BITS-2:0], seed_fb};
            end else begin
                active   <= 1'b0;
                lfsr     <= PN_SEED;
                chip_idx <= {PN_BITS{1'b0}};
            end
        end
    end

endmodule
