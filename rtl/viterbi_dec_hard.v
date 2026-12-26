// =============================================================================
// Module:  viterbi_dec_hard
// Project: fpga-dsss-secure-comms
// Desc:    Hard-decision Viterbi decoder matching conv_fec_enc
//          (Rate-1/2, K=3, 4 states, G0=3'b111 [7 oct], G1=3'b101 [5 oct]).
//          Implements exact Hamming branch metrics, saturating ACS with
//          min-metric normalization, sliding-window traceback buffer, and
//          frame-end drain flushing (supports tail-terminated or best-state).
// Std:     Strictly synthesizable Verilog-2001
// =============================================================================
`timescale 1ns / 1ps

module viterbi_dec_hard #(
    parameter TB_DEPTH = 16,
    parameter PM_WIDTH = 8
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       init,
    input  wire       in_valid,
    input  wire [1:0] in_bits,     // {g0, g1}
    input  wire       flush_start, // Drain buffered traceback bits at frame end
    input  wire       tail_term,   // 1 = traceback from state 00 on flush
    output reg        out_valid,
    output reg        out_bit,
    output reg        flushing,
    output reg        flush_done
);

    localparam [PM_WIDTH-1:0] PM_INIT_HI = (1 << (PM_WIDTH - 1)) - 1; // e.g., 127
    localparam [PM_WIDTH-1:0] PM_MAX     = {PM_WIDTH{1'b1}};

    // -------------------------------------------------------------------------
    // Helper functions
    // -------------------------------------------------------------------------
    function [1:0] hamming2;
        input [1:0] a;
        input [1:0] b;
        reg   [1:0] d;
        begin
            d = a ^ b;
            hamming2 = {1'b0, d[0]} + {1'b0, d[1]};
        end
    endfunction

    function [PM_WIDTH-1:0] pm_add_sat;
        input [PM_WIDTH-1:0] p;
        input [1:0]          b;
        reg   [PM_WIDTH:0]   sum;
        begin
            sum = {1'b0, p} + {{(PM_WIDTH-1){1'b0}}, b};
            if (sum > {1'b0, PM_MAX}) begin
                pm_add_sat = PM_MAX;
            end else begin
                pm_add_sat = sum[PM_WIDTH-1:0];
            end
        end
    endfunction

    // -------------------------------------------------------------------------
    // State registers
    // -------------------------------------------------------------------------
    reg [PM_WIDTH-1:0] pm0, pm1, pm2, pm3;
    reg [3:0]          surv_mem [0:TB_DEPTH-1]; // surv_mem[0] = newest step
    reg [7:0]          fill_cnt;                // Number of buffered steps (0..TB_DEPTH)
    reg [7:0]          drain_idx;               // Remaining steps to trace on flush
    reg [1:0]          flush_state;

    // -------------------------------------------------------------------------
    // Branch Metric Unit (BMU) & Add-Compare-Select (ACS)
    // Trellis (state s = {u[n-1], u[n-2]}, out = {u^b1^b0, u^b0}):
    //   ns=00: ps=00 (u=0, out=00), ps=01 (u=0, out=11)
    //   ns=01: ps=10 (u=0, out=10), ps=11 (u=0, out=01)
    //   ns=10: ps=00 (u=1, out=11), ps=01 (u=1, out=00)
    //   ns=11: ps=10 (u=1, out=01), ps=11 (u=1, out=10)
    // -------------------------------------------------------------------------
    wire [PM_WIDTH-1:0] c0_a, c0_b;
    wire [PM_WIDTH-1:0] c1_a, c1_b;
    wire [PM_WIDTH-1:0] c2_a, c2_b;
    wire [PM_WIDTH-1:0] c3_a, c3_b;

    wire       s0_sel, s1_sel, s2_sel, s3_sel;
    wire [3:0] surv_new;

    wire [PM_WIDTH-1:0] raw_pm0, raw_pm1, raw_pm2, raw_pm3;
    wire [PM_WIDTH-1:0] min_01, min_23, pm_min;
    wire [PM_WIDTH-1:0] norm_pm0, norm_pm1, norm_pm2, norm_pm3;
    wire [1:0]          min_idx_01, min_idx_23, best_state;

    assign c0_a = pm_add_sat(pm0, hamming2(in_bits, 2'b00));
    assign c0_b = pm_add_sat(pm1, hamming2(in_bits, 2'b11));
    assign c1_a = pm_add_sat(pm2, hamming2(in_bits, 2'b10));
    assign c1_b = pm_add_sat(pm3, hamming2(in_bits, 2'b01));
    assign c2_a = pm_add_sat(pm0, hamming2(in_bits, 2'b11));
    assign c2_b = pm_add_sat(pm1, hamming2(in_bits, 2'b00));
    assign c3_a = pm_add_sat(pm2, hamming2(in_bits, 2'b01));
    assign c3_b = pm_add_sat(pm3, hamming2(in_bits, 2'b10));

    // Tie-break prefers branch A (0)
    assign s0_sel   = (c0_b < c0_a);
    assign s1_sel   = (c1_b < c1_a);
    assign s2_sel   = (c2_b < c2_a);
    assign s3_sel   = (c3_b < c3_a);
    assign surv_new = {s3_sel, s2_sel, s1_sel, s0_sel};

    assign raw_pm0 = s0_sel ? c0_b : c0_a;
    assign raw_pm1 = s1_sel ? c1_b : c1_a;
    assign raw_pm2 = s2_sel ? c2_b : c2_a;
    assign raw_pm3 = s3_sel ? c3_b : c3_a;

    // Minimum path metric & best state selection (for normalization and traceback)
    assign min_01     = (raw_pm1 < raw_pm0) ? raw_pm1 : raw_pm0;
    assign min_idx_01 = (raw_pm1 < raw_pm0) ? 2'd1    : 2'd0;
    assign min_23     = (raw_pm3 < raw_pm2) ? raw_pm3 : raw_pm2;
    assign min_idx_23 = (raw_pm3 < raw_pm2) ? 2'd3    : 2'd2;
    assign pm_min     = (min_23  < min_01)  ? min_23  : min_01;
    assign best_state = (min_23  < min_01)  ? min_idx_23 : min_idx_01;

    // Normalize relative to minimum to prevent overflow on arbitrarily long streams
    assign norm_pm0 = raw_pm0 - pm_min;
    assign norm_pm1 = raw_pm1 - pm_min;
    assign norm_pm2 = raw_pm2 - pm_min;
    assign norm_pm3 = raw_pm3 - pm_min;

    // Best current stored state (used if flush_start arrives with tail_term=0)
    wire [PM_WIDTH-1:0] cur_min_01 = (pm1 < pm0) ? pm1 : pm0;
    wire [1:0]          cur_idx_01 = (pm1 < pm0) ? 2'd1 : 2'd0;
    wire [PM_WIDTH-1:0] cur_min_23 = (pm3 < pm2) ? pm3 : pm2;
    wire [1:0]          cur_idx_23 = (pm3 < pm2) ? 2'd3 : 2'd2;
    wire [1:0]          cur_best_state = (cur_min_23 < cur_min_01) ? cur_idx_23 : cur_idx_01;

    // -------------------------------------------------------------------------
    // Combinational Traceback
    // Given state ns after step t and surv_mem[k], predecessor is:
    //   ps = {ns[0], surv_mem[k][ns]}
    // Decoded input bit at any step is simply state[1].
    // -------------------------------------------------------------------------
    reg tb_stream_bit;
    reg [1:0] tb_s;
    integer k;

    always @(*) begin
        // Trace back starting from best_state after current incoming symbol
        // Step 0 uses surv_new (newest step), steps 1..TB_DEPTH-2 use surv_mem[0..TB_DEPTH-3]
        tb_s = {best_state[0], surv_new[best_state]};
        for (k = 0; k < TB_DEPTH - 2; k = k + 1) begin
            tb_s = {tb_s[0], surv_mem[k][tb_s]};
        end
        tb_stream_bit = tb_s[1];
    end

    reg tb_flush_bit;
    reg [1:0] tf_s;
    integer m;

    always @(*) begin
        // During flush, trace from flush_state back drain_idx steps through surv_mem
        tf_s = flush_state;
        for (m = 0; m < TB_DEPTH - 1; m = m + 1) begin
            if (m < drain_idx) begin
                tf_s = {tf_s[0], surv_mem[m][tf_s]};
            end
        end
        tb_flush_bit = tf_s[1];
    end

    // -------------------------------------------------------------------------
    // Sequential Control & Survivor Memory Update
    // -------------------------------------------------------------------------
    integer idx;
    wire [7:0] tb_depth_w = TB_DEPTH[7:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pm0         <= {PM_WIDTH{1'b0}};
            pm1         <= PM_INIT_HI;
            pm2         <= PM_INIT_HI;
            pm3         <= PM_INIT_HI;
            fill_cnt    <= 8'd0;
            drain_idx   <= 8'd0;
            flush_state <= 2'b00;
            out_valid   <= 1'b0;
            out_bit     <= 1'b0;
            flushing    <= 1'b0;
            flush_done  <= 1'b0;
            for (idx = 0; idx < TB_DEPTH; idx = idx + 1) begin
                surv_mem[idx] <= 4'b0000;
            end
        end else if (init) begin
            pm0         <= {PM_WIDTH{1'b0}};
            pm1         <= PM_INIT_HI;
            pm2         <= PM_INIT_HI;
            pm3         <= PM_INIT_HI;
            fill_cnt    <= 8'd0;
            drain_idx   <= 8'd0;
            flush_state <= 2'b00;
            out_valid   <= 1'b0;
            out_bit     <= 1'b0;
            flushing    <= 1'b0;
            flush_done  <= 1'b0;
            for (idx = 0; idx < TB_DEPTH; idx = idx + 1) begin
                surv_mem[idx] <= 4'b0000;
            end
        end else begin
            out_valid  <= 1'b0;
            flush_done <= 1'b0;

            if (flushing) begin
                out_valid <= 1'b1;
                out_bit   <= tb_flush_bit;
                if (drain_idx == 8'd0) begin
                    flushing   <= 1'b0;
                    flush_done <= 1'b1;
                    fill_cnt   <= 8'd0;
                end else begin
                    drain_idx <= drain_idx - 8'd1;
                end
            end else if (in_valid) begin
                // Update normalized path metrics
                pm0 <= norm_pm0;
                pm1 <= norm_pm1;
                pm2 <= norm_pm2;
                pm3 <= norm_pm3;

                // Shift survivor decisions (surv_mem[0] holds newest step)
                surv_mem[0] <= surv_new;
                for (idx = 1; idx < TB_DEPTH; idx = idx + 1) begin
                    surv_mem[idx] <= surv_mem[idx-1];
                end

                if (fill_cnt >= (tb_depth_w - 8'd1)) begin
                    out_valid <= 1'b1;
                    out_bit   <= tb_stream_bit;
                    fill_cnt  <= tb_depth_w - 8'd1;
                end else begin
                    fill_cnt <= fill_cnt + 8'd1;
                end
            end else if (flush_start) begin
                if (fill_cnt == 8'd0) begin
                    flush_done <= 1'b1;
                end else begin
                    flushing    <= 1'b1;
                    drain_idx   <= fill_cnt - 8'd1;
                    flush_state <= tail_term ? 2'b00 : cur_best_state;
                end
            end
        end
    end

endmodule
