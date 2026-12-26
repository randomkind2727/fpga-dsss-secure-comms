// =============================================================================
// Module:  dsss_despreader
// Project: fpga-dsss-secure-comms
// Desc:    Coherent sliding matched-filter DSSS despreader with acquisition
//          correlation-peak sync detection, tracking phase lock, and optional
//          hard-clipper for pulsed high-amplitude jamming immunity.
//          Accepts signed baseband chips so noise/jamming can be injected.
// Std:     Strictly synthesizable Verilog-2001
// =============================================================================
`timescale 1ns / 1ps

module dsss_despreader #(
    parameter PN_BITS     = 4,
    parameter PN_LEN      = 15,
    parameter [PN_BITS-1:0] PN_TAPS = 4'b1001,
    parameter [PN_BITS-1:0] PN_SEED = 4'b0001,
    parameter CHIP_WIDTH  = 4,
    parameter SYNC_THRESH = 10,
    parameter HARD_CLIP   = 0,
    parameter CORR_WIDTH  = CHIP_WIDTH + PN_BITS + 1
) (
    input  wire                          clk,
    input  wire                          rst_n,
    input  wire                          init,
    input  wire                          reacq,       // Force drop lock & re-acquire
    input  wire                          chip_valid,
    input  wire signed [CHIP_WIDTH-1:0]  chip_in,
    output reg                           locked,
    output reg                           sync_pulse,
    output reg                           sym_valid,
    output reg                           sym_out,     // 0 -> +1, 1 -> -1
    output reg  signed [CORR_WIDTH-1:0]  corr_out
);

    localparam [PN_BITS-1:0] LAST_CHIP = PN_LEN[PN_BITS-1:0] - {{(PN_BITS-1){1'b0}}, 1'b1};
    localparam signed [CORR_WIDTH-1:0] THRESH_S = SYNC_THRESH[CORR_WIDTH-1:0];

    // Constant function generating exact m-sequence matching dsss_spreader
    function [PN_LEN-1:0] gen_pn_seq;
        input [PN_BITS-1:0] seed;
        reg   [PN_BITS-1:0] st;
        reg                 fb;
        integer             idx;
        begin
            st = seed;
            gen_pn_seq = {PN_LEN{1'b0}};
            for (idx = 0; idx < PN_LEN; idx = idx + 1) begin
                gen_pn_seq[idx] = st[0];
                fb = ^(st & PN_TAPS);
                st = {st[PN_BITS-2:0], fb};
            end
        end
    endfunction

    localparam [PN_LEN-1:0] PN_SEQ = gen_pn_seq(PN_SEED);

    // Optional sign hard-limiter to bound high-power pulsed jamming chips
    wire signed [CHIP_WIDTH-1:0] chip_eff;
    generate
        if (HARD_CLIP != 0) begin : gen_clip
            assign chip_eff = (chip_in < 0) ? -{{(CHIP_WIDTH-1){1'b0}}, 1'b1} :
                              (chip_in > 0) ?  {{(CHIP_WIDTH-1){1'b0}}, 1'b1} :
                                               {CHIP_WIDTH{1'b0}};
        end else begin : gen_linear
            assign chip_eff = chip_in;
        end
    endgenerate

    // Sliding chip buffer: chip_buf[0] holds previous chip, chip_eff is newest
    reg signed [CHIP_WIDTH-1:0] chip_buf [0:PN_LEN-2];
    reg [PN_BITS-1:0]           fill_cnt;
    reg [PN_BITS-1:0]           phase_cnt;

    // Combinational matched-filter correlation over {chip_buf[PN_LEN-2:0], chip_eff}
    // Oldest chip (chip 0 of symbol) is chip_buf[PN_LEN-2]; newest (PN_LEN-1) is chip_eff.
    reg signed [CORR_WIDTH-1:0] corr_sum;
    reg signed [CORR_WIDTH-1:0] chip_ext;
    reg signed [CORR_WIDTH-1:0] abs_corr;
    integer k;

    always @(*) begin
        corr_sum = {CORR_WIDTH{1'b0}};
        for (k = 0; k < PN_LEN - 1; k = k + 1) begin
            chip_ext = {{(CORR_WIDTH-CHIP_WIDTH){chip_buf[k][CHIP_WIDTH-1]}}, chip_buf[k]};
            // pn_seq index: k=0 corresponds to PN_LEN-2, k=PN_LEN-2 corresponds to 0
            if (PN_SEQ[PN_LEN - 2 - k]) begin
                corr_sum = corr_sum - chip_ext;
            end else begin
                corr_sum = corr_sum + chip_ext;
            end
        end
        // Newest chip corresponds to PN_SEQ[PN_LEN-1]
        chip_ext = {{(CORR_WIDTH-CHIP_WIDTH){chip_eff[CHIP_WIDTH-1]}}, chip_eff};
        if (PN_SEQ[PN_LEN - 1]) begin
            corr_sum = corr_sum - chip_ext;
        end else begin
            corr_sum = corr_sum + chip_ext;
        end

        if (corr_sum < 0) begin
            abs_corr = -corr_sum;
        end else begin
            abs_corr = corr_sum;
        end
    end

    integer j;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            locked     <= 1'b0;
            sync_pulse <= 1'b0;
            sym_valid  <= 1'b0;
            sym_out    <= 1'b0;
            corr_out   <= {CORR_WIDTH{1'b0}};
            fill_cnt   <= {PN_BITS{1'b0}};
            phase_cnt  <= {PN_BITS{1'b0}};
            for (j = 0; j < PN_LEN - 1; j = j + 1) begin
                chip_buf[j] <= {CHIP_WIDTH{1'b0}};
            end
        end else if (init) begin
            locked     <= 1'b0;
            sync_pulse <= 1'b0;
            sym_valid  <= 1'b0;
            sym_out    <= 1'b0;
            corr_out   <= {CORR_WIDTH{1'b0}};
            fill_cnt   <= {PN_BITS{1'b0}};
            phase_cnt  <= {PN_BITS{1'b0}};
            for (j = 0; j < PN_LEN - 1; j = j + 1) begin
                chip_buf[j] <= {CHIP_WIDTH{1'b0}};
            end
        end else begin
            sync_pulse <= 1'b0;
            sym_valid  <= 1'b0;

            if (reacq) begin
                locked    <= 1'b0;
                phase_cnt <= {PN_BITS{1'b0}};
                fill_cnt  <= {PN_BITS{1'b0}};
            end else if (chip_valid) begin
                // Shift chip buffer
                chip_buf[0] <= chip_eff;
                for (j = 1; j < PN_LEN - 1; j = j + 1) begin
                    chip_buf[j] <= chip_buf[j-1];
                end

                if (!locked) begin
                    if (fill_cnt < LAST_CHIP) begin
                        fill_cnt <= fill_cnt + {{(PN_BITS-1){1'b0}}, 1'b1};
                    end else if (abs_corr >= THRESH_S) begin
                        // Correlation peak detected -> lock onto exact symbol boundary
                        locked     <= 1'b1;
                        sync_pulse <= 1'b1;
                        sym_valid  <= 1'b1;
                        sym_out    <= corr_sum[CORR_WIDTH-1]; // negative -> bit 1
                        corr_out   <= corr_sum;
                        phase_cnt  <= {PN_BITS{1'b0}};
                    end
                end else begin
                    // Tracking mode: evaluate correlator strictly every PN_LEN chips
                    if (phase_cnt == LAST_CHIP) begin
                        sym_valid <= 1'b1;
                        sym_out   <= corr_sum[CORR_WIDTH-1];
                        corr_out  <= corr_sum;
                        phase_cnt <= {PN_BITS{1'b0}};
                    end else begin
                        phase_cnt <= phase_cnt + {{(PN_BITS-1){1'b0}}, 1'b1};
                    end
                end
            end
        end
    end

endmodule
