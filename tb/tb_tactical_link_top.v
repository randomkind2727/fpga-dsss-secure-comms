// =============================================================================
// Testbench: tb_tactical_link_top
// Desc:      Full end-to-end multi-clock link verification across 3 async clocks:
//              tx_clk   = 50.0 MHz (period = 20.000 ns)
//              chip_clk = 100.0 MHz (period = 10.000 ns, phase offset)
//              rx_clk   = 73.0 MHz (period = 13.699 ns, phase offset)
//            Tests:
//              1) Clean encrypted FIPS-197 App C.1 packet
//              2) Jammed channel (5/15 chips flipped on EVERY payload symbol
//                 + 2 full symbol inversions corrected by Viterbi FEC!)
//              3) Tampered / heavy jamming burst -> CRC-16 failure (crc_ok=0)
//              4) Clean recovery packet immediately after tampered packet
// =============================================================================
`timescale 1ns / 1ps

module tb_tactical_link_top;

    reg arst_n;
    reg tx_clk;
    reg chip_clk;
    reg rx_clk;

    // 3 asynchronous, phase-offset clocks
    initial tx_clk = 1'b0;
    always #10.000 tx_clk = ~tx_clk;

    initial begin
        chip_clk = 1'b0;
        #1.7;
        forever #5.000 chip_clk = ~chip_clk;
    end

    initial begin
        rx_clk = 1'b0;
        #0.5;
        forever #6.849 rx_clk = ~rx_clk;
    end

    reg          tx_start;
    reg  [127:0] tx_key;
    reg  [127:0] tx_plaintext;
    wire         tx_ready;
    wire         tx_busy;
    wire         tx_done;

    wire              tx_chip_valid;
    wire signed [1:0] tx_chip_signed;
    reg               rx_chip_valid;
    reg  signed [3:0] rx_chip_signed;
    wire              desp_locked;
    wire              rx_sfd_pulse;

    reg  [127:0] rx_key;
    wire         rx_valid;
    wire [127:0] rx_plaintext;
    wire         rx_crc_ok;

    tactical_link_top #(
        .PN_BITS     (4),
        .PN_LEN      (15),
        .PN_TAPS     (4'b1001),
        .PN_SEED     (4'b0001),
        .CHIP_WIDTH  (4),
        .SYNC_THRESH (10),
        .HARD_CLIP   (0),
        .TB_DEPTH    (16),
        .FIFO_AW     (4)
    ) dut (
        .arst_n         (arst_n),
        .tx_clk         (tx_clk),
        .tx_start       (tx_start),
        .tx_key         (tx_key),
        .tx_plaintext   (tx_plaintext),
        .tx_ready       (tx_ready),
        .tx_busy        (tx_busy),
        .tx_done        (tx_done),
        .chip_clk       (chip_clk),
        .tx_chip_valid  (tx_chip_valid),
        .tx_chip_signed (tx_chip_signed),
        .rx_chip_valid  (rx_chip_valid),
        .rx_chip_signed (rx_chip_signed),
        .desp_locked    (desp_locked),
        .rx_sfd_pulse   (rx_sfd_pulse),
        .rx_clk         (rx_clk),
        .rx_key         (rx_key),
        .rx_valid       (rx_valid),
        .rx_plaintext   (rx_plaintext),
        .rx_crc_ok      (rx_crc_ok)
    );

    // -------------------------------------------------------------------------
    // Programmable RF Channel Model (in chip_clk domain)
    //   mode 0: clean pass-through
    //   mode 1: anti-jam + FEC test (flip 5/15 chips on every payload symbol,
    //           plus force 2 isolated coded-bit inversions at sym 40 & sym 120!)
    //   mode 2: tamper/heavy jam (invert 40 consecutive coded symbols -> CRC fail)
    // -------------------------------------------------------------------------
    integer ch_mode;
    integer ch_chip_cnt;
    integer sym_idx;
    integer chip_in_sym;
    integer flipped_total;
    reg     flip_chip;

    always @(posedge chip_clk or negedge arst_n) begin
        if (!arst_n) begin
            rx_chip_valid  <= 1'b0;
            rx_chip_signed <= 4'sd0;
            ch_chip_cnt    <= 0;
            flipped_total  <= 0;
        end else begin
            rx_chip_valid <= tx_chip_valid;
            if (tx_chip_valid) begin
                sym_idx     = ch_chip_cnt / 15;
                chip_in_sym = ch_chip_cnt % 15;
                flip_chip   = 1'b0;

                if (ch_mode == 1 && sym_idx >= 16) begin
                    // Flip 5 out of 15 chips on EVERY payload symbol (33.3% BER!)
                    if (chip_in_sym < 5) flip_chip = 1'b1;
                    // Plus force 2 full coded-bit errors for Viterbi to fix!
                    if (sym_idx == 40 || sym_idx == 120) flip_chip = 1'b1;
                end else if (ch_mode == 2 && sym_idx >= 60 && sym_idx < 100) begin
                    // Heavy jamming burst: 40 consecutive inverted symbols
                    flip_chip = 1'b1;
                end

                if (flip_chip) begin
                    rx_chip_signed <= -{{2{tx_chip_signed[1]}}, tx_chip_signed};
                    flipped_total  <= flipped_total + 1;
                end else begin
                    rx_chip_signed <= {{2{tx_chip_signed[1]}}, tx_chip_signed};
                end
                ch_chip_cnt <= ch_chip_cnt + 1;
            end else begin
                rx_chip_signed <= 4'sd0;
            end
        end
    end

    integer pass_cnt;
    integer fail_cnt;

    task send_and_check;
        input integer mode;
        input [127:0] key;
        input [127:0] pt;
        input         exp_crc_ok;
        input [319:0] label;
        integer timeout_cnt;
        reg     sfd_seen;
        begin
            // Wait until TX ready and chip channel quiet
            while (!tx_ready) @(posedge tx_clk);
            repeat (10) @(posedge chip_clk);

            @(negedge chip_clk);
            ch_mode       = mode;
            ch_chip_cnt   = 0;
            flipped_total = 0;

            @(negedge tx_clk);
            tx_key       = key;
            rx_key       = key;
            tx_plaintext = pt;
            tx_start     = 1'b1;
            @(negedge tx_clk);
            tx_start     = 1'b0;

            sfd_seen    = 1'b0;
            timeout_cnt = 0;
            fork
                begin : wait_rx
                    while (!rx_valid && timeout_cnt < 20000) begin
                        @(posedge rx_clk);
                        if (rx_sfd_pulse) sfd_seen = 1'b1;
                        timeout_cnt = timeout_cnt + 1;
                    end
                end
            join

            if (!rx_valid) begin
                $display("[FAIL] %0s | TIMEOUT! (desp_locked=%b sfd=%b chips=%0d)",
                         label, desp_locked, sfd_seen, ch_chip_cnt);
                fail_cnt = fail_cnt + 1;
            end else if (exp_crc_ok) begin
                if (rx_crc_ok === 1'b1 && rx_plaintext === pt) begin
                    $display("[PASS] %0s | crc_ok=1 | flipped_chips=%0d | pt=%032x",
                             label, flipped_total, rx_plaintext);
                    pass_cnt = pass_cnt + 1;
                end else begin
                    $display("[FAIL] %0s | crc_ok=%b | exp=%032x got=%032x",
                             label, rx_crc_ok, pt, rx_plaintext);
                    fail_cnt = fail_cnt + 1;
                end
            end else begin
                if (rx_crc_ok === 1'b0) begin
                    $display("[PASS] %0s | Tamper detected! crc_ok=0 | flipped_chips=%0d",
                             label, flipped_total);
                    pass_cnt = pass_cnt + 1;
                end else begin
                    $display("[FAIL] %0s | Expected crc_ok=0 on tampered frame!", label);
                    fail_cnt = fail_cnt + 1;
                end
            end

            repeat (20) @(posedge chip_clk);
        end
    endtask

    initial begin
        pass_cnt     = 0;
        fail_cnt     = 0;
        arst_n       = 1'b0;
        tx_start     = 1'b0;
        tx_key       = 128'd0;
        rx_key       = 128'd0;
        tx_plaintext = 128'd0;
        ch_mode      = 0;

        repeat (10) @(posedge tx_clk);
        arst_n = 1'b1;
        repeat (10) @(posedge tx_clk);

        $display("=== End-to-End Multi-Clock Tactical Link Verification ===");
        send_and_check(0,
            128'h000102030405060708090a0b0c0d0e0f,
            128'h00112233445566778899aabbccddeeff,
            1'b1,
            "E2E_Clean_AppC1");

        send_and_check(1,
            128'h2b7e151628aed2a6abf7158809cf4f3c,
            128'h3243f6a8885a308d313198a2e0370734,
            1'b1,
            "E2E_Jammed_5of15Chips_Plus2SymErr");

        send_and_check(2,
            128'h000102030405060708090a0b0c0d0e0f,
            128'hdeadbeefcafebabe0123456789abcdef,
            1'b0,
            "E2E_Tampered_40SymBurst_CRCFail");

        send_and_check(0,
            128'hdeadbeefcafebabe0123456789abcdef,
            128'h55aa1234fedcba9876543210a5a55a5a,
            1'b1,
            "E2E_Recovery_Clean");

        $display("=== SUMMARY: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "tb_tactical_link_top FAILED");
        $finish;
    end

endmodule
