// =============================================================================
// Testbench: tb_fec_dsss
// Desc:      Self-checking verification of:
//              A) conv_fec_enc (K=3, R=1/2, tail flush) + viterbi_dec_hard:
//                 clean frame + 1, 2, 3, and 5 spread coded-bit errors!
//              B) 15-chip DSSS spreader/despreader (x^4+x+1): blind sync lock,
//                 5-chip & 6-chip burst jamming per 15-chip symbol, and
//                 high-amplitude pulsed jamming with HARD_CLIP=1!
//              C) 31-chip DSSS spreader/despreader (x^5+x^2+1): blind sync lock
//                 + 12-chip burst jamming per 31-chip symbol!
// =============================================================================
`timescale 1ns / 1ps

module tb_fec_dsss;

    reg clk;
    reg rst_n;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer pass_cnt;
    integer fail_cnt;

    // -------------------------------------------------------------------------
    // Part A: Convolutional Encoder + Hard Viterbi Decoder
    // -------------------------------------------------------------------------
    reg        enc_init, enc_in_valid, enc_in_bit, enc_flush_tail;
    wire       enc_out_valid, enc_flushing, enc_tail_done;
    wire [1:0] enc_out_bits;

    reg        vit_init, vit_in_valid, vit_flush_start;
    reg  [1:0] vit_in_bits;
    wire       vit_out_valid, vit_out_bit, vit_flushing, vit_flush_done;

    conv_fec_enc u_enc (
        .clk        (clk),
        .rst_n      (rst_n),
        .init       (enc_init),
        .in_valid   (enc_in_valid),
        .in_bit     (enc_in_bit),
        .flush_tail (enc_flush_tail),
        .out_valid  (enc_out_valid),
        .out_bits   (enc_out_bits),
        .flushing   (enc_flushing),
        .tail_done  (enc_tail_done)
    );

    viterbi_dec_hard #(.TB_DEPTH(16), .PM_WIDTH(8)) u_vit (
        .clk         (clk),
        .rst_n       (rst_n),
        .init        (vit_init),
        .in_valid    (vit_in_valid),
        .in_bits     (vit_in_bits),
        .flush_start (vit_flush_start),
        .tail_term   (1'b1),
        .out_valid   (vit_out_valid),
        .out_bit     (vit_out_bit),
        .flushing    (vit_flushing),
        .flush_done  (vit_flush_done)
    );

    task test_fec_case;
        input integer num_errs;
        input [255:0] label;
        reg [63:0] tx_bits;
        reg [1:0]  coded [0:65];
        reg [65:0] rx_bits;
        integer    i, c_idx, d_idx, bit_errs;
        begin
            tx_bits = 64'hC3A5_963C_F00D_7E5A;
            c_idx   = 0;
            d_idx   = 0;
            rx_bits = 66'd0;

            @(negedge clk);
            enc_init = 1'b1; vit_init = 1'b1;
            @(negedge clk);
            enc_init = 1'b0; vit_init = 1'b0;

            // Encode 64 payload bits
            for (i = 63; i >= 0; i = i - 1) begin
                enc_in_valid = 1'b1;
                enc_in_bit   = tx_bits[i];
                @(negedge clk);
                if (enc_out_valid) begin
                    coded[c_idx] = enc_out_bits;
                    c_idx = c_idx + 1;
                end
            end
            // Flush 2 zero tail bits via autonomous flush_tail
            enc_in_valid   = 1'b0;
            enc_flush_tail = 1'b1;
            @(negedge clk);
            enc_flush_tail = 1'b0;
            if (enc_out_valid) begin
                coded[c_idx] = enc_out_bits;
                c_idx = c_idx + 1;
            end
            // Collect remaining tail outputs
            while (c_idx < 66) begin
                @(negedge clk);
                if (enc_out_valid) begin
                    coded[c_idx] = enc_out_bits;
                    c_idx = c_idx + 1;
                end
            end

            // Inject spread coded-bit errors
            if (num_errs >= 1) coded[10] = coded[10] ^ 2'b10;
            if (num_errs >= 2) coded[25] = coded[25] ^ 2'b01;
            if (num_errs >= 3) coded[38] = coded[38] ^ 2'b10;
            if (num_errs >= 4) coded[50] = coded[50] ^ 2'b01;
            if (num_errs >= 5) coded[58] = coded[58] ^ 2'b10;

            // Feed 66 dibits into Viterbi decoder
            for (i = 0; i < 66; i = i + 1) begin
                vit_in_valid = 1'b1;
                vit_in_bits  = coded[i];
                @(negedge clk);
                if (vit_out_valid && d_idx < 66) begin
                    rx_bits[65 - d_idx] = vit_out_bit;
                    d_idx = d_idx + 1;
                end
            end
            vit_in_valid    = 1'b0;
            vit_flush_start = 1'b1;
            @(negedge clk);
            vit_flush_start = 1'b0;
            if (vit_out_valid && d_idx < 66) begin
                rx_bits[65 - d_idx] = vit_out_bit;
                d_idx = d_idx + 1;
            end

            while (d_idx < 66) begin
                @(negedge clk);
                if (vit_out_valid && d_idx < 66) begin
                    rx_bits[65 - d_idx] = vit_out_bit;
                    d_idx = d_idx + 1;
                end
            end

            bit_errs = 0;
            for (i = 0; i < 64; i = i + 1) begin
                if (rx_bits[65 - i] !== tx_bits[63 - i]) bit_errs = bit_errs + 1;
            end
            if (bit_errs == 0 && rx_bits[1:0] == 2'b00) begin
                $display("[PASS] %0s | injected=%0d errors | decoded_errs=0 | tail=%b",
                         label, num_errs, rx_bits[1:0]);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] %0s | injected=%0d | errs=%0d | tx=%016x rx=%016x tail=%b",
                         label, num_errs, bit_errs, tx_bits, rx_bits[65:2], rx_bits[1:0]);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // Part B: 15-chip DSSS (Linear + Hard-Clipped)
    // -------------------------------------------------------------------------
    reg               sp15_init, sp15_sv, sp15_si;
    wire              sp15_sr, sp15_cv, sp15_cb, sp15_pn, sp15_last;
    wire signed [1:0] sp15_cs;
    wire [3:0]        sp15_idx;

    reg               ds15_init, ds15_reacq, ds15_cv;
    reg  signed [3:0] ds15_ci;
    wire              ds15_lock, ds15_sync, ds15_sv, ds15_so;
    wire signed [8:0] ds15_corr;

    wire              dh15_lock, dh15_sync, dh15_sv, dh15_so;
    wire signed [8:0] dh15_corr;

    dsss_spreader #(
        .PN_BITS(4), .PN_LEN(15), .PN_TAPS(4'b1001), .PN_SEED(4'b0001)
    ) u_sp15 (
        .clk(clk), .rst_n(rst_n), .init(sp15_init),
        .sym_valid(sp15_sv), .sym_in(sp15_si), .sym_ready(sp15_sr),
        .chip_valid(sp15_cv), .chip_bit(sp15_cb), .chip_signed(sp15_cs),
        .pn_chip(sp15_pn), .chip_idx(sp15_idx), .sym_last_chip(sp15_last)
    );

    dsss_despreader #(
        .PN_BITS(4), .PN_LEN(15), .PN_TAPS(4'b1001), .PN_SEED(4'b0001),
        .CHIP_WIDTH(4), .SYNC_THRESH(10), .HARD_CLIP(0)
    ) u_ds15 (
        .clk(clk), .rst_n(rst_n), .init(ds15_init), .reacq(ds15_reacq),
        .chip_valid(ds15_cv), .chip_in(ds15_ci),
        .locked(ds15_lock), .sync_pulse(ds15_sync),
        .sym_valid(ds15_sv), .sym_out(ds15_so), .corr_out(ds15_corr)
    );

    dsss_despreader #(
        .PN_BITS(4), .PN_LEN(15), .PN_TAPS(4'b1001), .PN_SEED(4'b0001),
        .CHIP_WIDTH(4), .SYNC_THRESH(10), .HARD_CLIP(1)
    ) u_ds15_clip (
        .clk(clk), .rst_n(rst_n), .init(ds15_init), .reacq(ds15_reacq),
        .chip_valid(ds15_cv), .chip_in(ds15_ci),
        .locked(dh15_lock), .sync_pulse(dh15_sync),
        .sym_valid(dh15_sv), .sym_out(dh15_so), .corr_out(dh15_corr)
    );

    task test_dsss15_jam;
        input integer flip_per_sym;
        input integer use_high_amp;
        input [255:0] label;
        reg [19:0] syms; // 4 clean preamble bits (0101) + 16 payload bits
        reg signed [1:0] chips_buf [0:299];
        integer    s_idx, c_idx, total_ch, rx_cnt, errs, min_abs_c, abs_c;
        reg        got_lock;
        reg signed [3:0] ch_val;
        begin
            syms      = 20'b0101_1011001011100101;
            total_ch  = 0;
            rx_cnt    = 0;
            errs      = 0;
            min_abs_c = 999;
            got_lock  = 1'b0;

            @(negedge clk);
            sp15_init = 1'b1; ds15_init = 1'b1;
            @(negedge clk);
            sp15_init = 1'b0; ds15_init = 1'b0;

            // Launch 20 symbols back-to-back into spreader and capture all 300 chips
            fork
                begin : drv15
                    integer k;
                    for (k = 19; k >= 0; k = k - 1) begin
                        @(negedge clk);
                        while (!sp15_sr) @(negedge clk);
                        sp15_sv = 1'b1;
                        sp15_si = syms[k];
                    end
                    @(negedge clk);
                    while (!sp15_sr) @(negedge clk);
                    sp15_sv = 1'b0;
                end
                begin : cap15
                    while (total_ch < 300) begin
                        @(posedge clk); #1;
                        if (sp15_cv) begin
                            chips_buf[total_ch] = sp15_cs;
                            total_ch = total_ch + 1;
                        end
                    end
                end
            join

            // Stream 300 chips (with optional jamming on payload symbols 4..19) to despreader
            for (total_ch = 0; total_ch < 300; total_ch = total_ch + 1) begin
                s_idx = total_ch / 15; // 0..3 preamble, 4..19 payload
                c_idx = total_ch % 15;
                ch_val = {{2{chips_buf[total_ch][1]}}, chips_buf[total_ch]};
                if (s_idx >= 4 && c_idx < flip_per_sym) begin
                    if (use_high_amp) begin
                        ch_val = (chips_buf[total_ch] > 0) ? -4'sd7 : 4'sd7;
                    end else begin
                        ch_val = -ch_val;
                    end
                end

                @(negedge clk);
                ds15_cv = 1'b1;
                ds15_ci = ch_val;
                @(posedge clk); #1;
                if (use_high_amp ? dh15_sv : ds15_sv) begin
                    got_lock = 1'b1;
                    if (rx_cnt >= 4) begin
                        abs_c = use_high_amp ? (dh15_corr < 0 ? -dh15_corr : dh15_corr)
                                             : (ds15_corr < 0 ? -ds15_corr : ds15_corr);
                        if (abs_c < min_abs_c) min_abs_c = abs_c;
                    end
                    if ((use_high_amp ? dh15_so : ds15_so) !== syms[19 - rx_cnt]) begin
                        errs = errs + 1;
                    end
                    rx_cnt = rx_cnt + 1;
                end
            end
            @(negedge clk);
            ds15_cv = 1'b0;

            if (errs == 0 && rx_cnt == 20 && got_lock) begin
                $display("[PASS] %0s | syms=%0d | flips=%0d/15 | min|corr|=%0d | errs=0",
                         label, rx_cnt, flip_per_sym, min_abs_c);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] %0s | lock=%b rx_cnt=%0d errs=%0d min|corr|=%0d",
                         label, got_lock, rx_cnt, errs, min_abs_c);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // Part C: 31-chip DSSS (x^5 + x^2 + 1)
    // -------------------------------------------------------------------------
    reg               sp31_init, sp31_sv, sp31_si;
    wire              sp31_sr, sp31_cv, sp31_cb, sp31_pn, sp31_last;
    wire signed [1:0] sp31_cs;
    wire [4:0]        sp31_idx;

    reg               ds31_init, ds31_reacq, ds31_cv;
    reg  signed [3:0] ds31_ci;
    wire              ds31_lock, ds31_sync, ds31_sv, ds31_so;
    wire signed [9:0] ds31_corr;

    dsss_spreader #(
        .PN_BITS(5), .PN_LEN(31), .PN_TAPS(5'b10010), .PN_SEED(5'b00001)
    ) u_sp31 (
        .clk(clk), .rst_n(rst_n), .init(sp31_init),
        .sym_valid(sp31_sv), .sym_in(sp31_si), .sym_ready(sp31_sr),
        .chip_valid(sp31_cv), .chip_bit(sp31_cb), .chip_signed(sp31_cs),
        .pn_chip(sp31_pn), .chip_idx(sp31_idx), .sym_last_chip(sp31_last)
    );

    dsss_despreader #(
        .PN_BITS(5), .PN_LEN(31), .PN_TAPS(5'b10010), .PN_SEED(5'b00001),
        .CHIP_WIDTH(4), .SYNC_THRESH(20), .HARD_CLIP(0)
    ) u_ds31 (
        .clk(clk), .rst_n(rst_n), .init(ds31_init), .reacq(ds31_reacq),
        .chip_valid(ds31_cv), .chip_in(ds31_ci),
        .locked(ds31_lock), .sync_pulse(ds31_sync),
        .sym_valid(ds31_sv), .sym_out(ds31_so), .corr_out(ds31_corr)
    );

    task test_dsss31_jam;
        input integer flip_per_sym;
        reg [15:0] syms; // 4 preamble + 12 data
        reg signed [1:0] chips_buf [0:495];
        integer    s_idx, c_idx, total_ch, rx_cnt, errs, min_abs_c, abs_c;
        reg signed [3:0] ch_val;
        begin
            syms      = 16'b0101_110100101001;
            total_ch  = 0;
            rx_cnt    = 0;
            errs      = 0;
            min_abs_c = 999;

            @(negedge clk);
            sp31_init = 1'b1; ds31_init = 1'b1;
            @(negedge clk);
            sp31_init = 1'b0; ds31_init = 1'b0;

            fork
                begin : drv31
                    integer k;
                    for (k = 15; k >= 0; k = k - 1) begin
                        @(negedge clk);
                        while (!sp31_sr) @(negedge clk);
                        sp31_sv = 1'b1;
                        sp31_si = syms[k];
                    end
                    @(negedge clk);
                    while (!sp31_sr) @(negedge clk);
                    sp31_sv = 1'b0;
                end
                begin : cap31
                    while (total_ch < 496) begin
                        @(posedge clk); #1;
                        if (sp31_cv) begin
                            chips_buf[total_ch] = sp31_cs;
                            total_ch = total_ch + 1;
                        end
                    end
                end
            join

            for (total_ch = 0; total_ch < 496; total_ch = total_ch + 1) begin
                s_idx = total_ch / 31;
                c_idx = total_ch % 31;
                ch_val = {{2{chips_buf[total_ch][1]}}, chips_buf[total_ch]};
                if (s_idx >= 4 && c_idx < flip_per_sym) ch_val = -ch_val;

                @(negedge clk);
                ds31_cv = 1'b1;
                ds31_ci = ch_val;
                @(posedge clk); #1;
                if (ds31_sv) begin
                    if (rx_cnt >= 4) begin
                        abs_c = ds31_corr < 0 ? -ds31_corr : ds31_corr;
                        if (abs_c < min_abs_c) min_abs_c = abs_c;
                    end
                    if (ds31_so !== syms[15 - rx_cnt]) errs = errs + 1;
                    rx_cnt = rx_cnt + 1;
                end
            end
            @(negedge clk);
            ds31_cv = 1'b0;

            if (errs == 0 && rx_cnt == 16 && ds31_lock) begin
                $display("[PASS] DSSS31_BurstJam | syms=%0d | flips=%0d/31 | min|corr|=%0d | errs=0",
                         rx_cnt, flip_per_sym, min_abs_c);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] DSSS31_BurstJam | lock=%b rx_cnt=%0d errs=%0d min|corr|=%0d",
                         ds31_lock, rx_cnt, errs, min_abs_c);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    initial begin
        pass_cnt        = 0;
        fail_cnt        = 0;
        rst_n           = 1'b0;
        enc_init        = 1'b0; enc_in_valid = 1'b0; enc_in_bit = 1'b0; enc_flush_tail = 1'b0;
        vit_init        = 1'b0; vit_in_valid = 1'b0; vit_in_bits = 2'b00; vit_flush_start = 1'b0;
        sp15_init       = 1'b0; sp15_sv = 1'b0; sp15_si = 1'b0;
        ds15_init       = 1'b0; ds15_reacq = 1'b0; ds15_cv = 1'b0; ds15_ci = 4'sd0;
        sp31_init       = 1'b0; sp31_sv = 1'b0; sp31_si = 1'b0;
        ds31_init       = 1'b0; ds31_reacq = 1'b0; ds31_cv = 1'b0; ds31_ci = 4'sd0;

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        $display("=== Part A: Conv FEC (K=3, R=1/2) + Hard Viterbi ===");
        test_fec_case(0, "FEC_Clean_0err");
        test_fec_case(1, "FEC_Recover_1err");
        test_fec_case(2, "FEC_Recover_2err");
        test_fec_case(3, "FEC_Recover_3err");
        test_fec_case(5, "FEC_Recover_5err");

        $display("=== Part B: 15-Chip DSSS (x^4+x+1, ~11.8 dB PG) ===");
        test_dsss15_jam(0, 0, "DSSS15_Clean");
        test_dsss15_jam(5, 0, "DSSS15_BurstFlip_5chips");
        test_dsss15_jam(6, 0, "DSSS15_BurstFlip_6chips");
        test_dsss15_jam(5, 1, "DSSS15_PulsedAmp7_HardClip");

        $display("=== Part C: 31-Chip DSSS (x^5+x^2+1, ~14.9 dB PG) ===");
        test_dsss31_jam(12);

        $display("=== SUMMARY: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "tb_fec_dsss FAILED");
        $finish;
    end

endmodule
