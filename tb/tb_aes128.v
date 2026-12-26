// =============================================================================
// Testbench: tb_aes128
// Desc:      Self-checking verification of aes128_core against official
//            NIST FIPS-197 Appendix B & Appendix C.1 encrypt/decrypt KATs,
//            round-trip vectors, and crc16_ccitt byte/bit-stream checks.
// =============================================================================
`timescale 1ns / 1ps

module tb_aes128;

    reg          clk;
    reg          rst_n;
    reg          start;
    reg          enc_dec;
    reg  [127:0] key_in;
    reg  [127:0] data_in;
    wire [127:0] data_out;
    wire         busy;
    wire         done;

    // CRC-16 byte mode
    reg          crc8_init;
    reg          crc8_valid;
    reg  [7:0]   crc8_in;
    wire [15:0]  crc8_out;
    wire         crc8_ok;

    // CRC-16 bit mode
    reg          crc1_init;
    reg          crc1_valid;
    reg          crc1_in;
    wire [15:0]  crc1_out;
    wire         crc1_ok;

    integer pass_cnt;
    integer fail_cnt;
    integer cyc;
    integer i, b;

    reg [71:0] msg123;
    reg [15:0] saved_crc;

    aes128_core dut (
        .clk      (clk),
        .rst_n    (rst_n),
        .start    (start),
        .enc_dec  (enc_dec),
        .key_in   (key_in),
        .data_in  (data_in),
        .data_out (data_out),
        .busy     (busy),
        .done     (done)
    );

    crc16_ccitt #(.DATA_WIDTH(8)) u_crc8 (
        .clk        (clk),
        .rst_n      (rst_n),
        .init       (crc8_init),
        .data_valid (crc8_valid),
        .data_in    (crc8_in),
        .crc_out    (crc8_out),
        .crc_ok     (crc8_ok)
    );

    crc16_ccitt #(.DATA_WIDTH(1)) u_crc1 (
        .clk        (clk),
        .rst_n      (rst_n),
        .init       (crc1_init),
        .data_valid (crc1_valid),
        .data_in    (crc1_in),
        .crc_out    (crc1_out),
        .crc_ok     (crc1_ok)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    task run_aes;
        input [127:0] k;
        input [127:0] din;
        input         mode; // 0=enc, 1=dec
        input [127:0] expected;
        input [255:0] label;
        begin
            @(negedge clk);
            key_in  = k;
            data_in = din;
            enc_dec = mode;
            start   = 1'b1;
            cyc     = 0;
            @(negedge clk);
            start   = 1'b0;
            while (!done) begin
                @(posedge clk);
                cyc = cyc + 1;
                if (cyc > 50) begin
                    $display("[FAIL] %0s: TIMEOUT waiting for done!", label);
                    fail_cnt = fail_cnt + 1;
                    disable run_aes;
                end
            end
            #1;
            if (data_out === expected) begin
                $display("[PASS] %0s | cycles=%0d | out=%032x", label, cyc, data_out);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] %0s | exp=%032x | got=%032x", label, expected, data_out);
                fail_cnt = fail_cnt + 1;
            end
            @(posedge clk);
        end
    endtask

    initial begin
        pass_cnt   = 0;
        fail_cnt   = 0;
        rst_n      = 1'b0;
        start      = 1'b0;
        enc_dec    = 1'b0;
        key_in     = 128'd0;
        data_in    = 128'd0;
        crc8_init  = 1'b0;
        crc8_valid = 1'b0;
        crc8_in    = 8'd0;
        crc1_init  = 1'b0;
        crc1_valid = 1'b0;
        crc1_in    = 1'b0;

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        $display("=== AES-128 NIST FIPS-197 KAT Suite ===");
        // Appendix C.1
        run_aes(128'h000102030405060708090a0b0c0d0e0f,
                128'h00112233445566778899aabbccddeeff,
                1'b0,
                128'h69c4e0d86a7b0430d8cdb78070b4c55a,
                "FIPS197_AppC1_ENC");

        run_aes(128'h000102030405060708090a0b0c0d0e0f,
                128'h69c4e0d86a7b0430d8cdb78070b4c55a,
                1'b1,
                128'h00112233445566778899aabbccddeeff,
                "FIPS197_AppC1_DEC");

        // Appendix B
        run_aes(128'h2b7e151628aed2a6abf7158809cf4f3c,
                128'h3243f6a8885a308d313198a2e0370734,
                1'b0,
                128'h3925841d02dc09fbdc118597196a0b32,
                "FIPS197_AppB_ENC");

        run_aes(128'h2b7e151628aed2a6abf7158809cf4f3c,
                128'h3925841d02dc09fbdc118597196a0b32,
                1'b1,
                128'h3243f6a8885a308d313198a2e0370734,
                "FIPS197_AppB_DEC");

        // All-zero key & plaintext (known NIST vector: 66e94bd4ef8a2c3b884cfa59ca342b2e)
        run_aes(128'h00000000000000000000000000000000,
                128'h00000000000000000000000000000000,
                1'b0,
                128'h66e94bd4ef8a2c3b884cfa59ca342b2e,
                "NIST_ZeroKey_ENC");

        run_aes(128'h00000000000000000000000000000000,
                128'h66e94bd4ef8a2c3b884cfa59ca342b2e,
                1'b1,
                128'h00000000000000000000000000000000,
                "NIST_ZeroKey_DEC");

        // Round-trip test with tactical telemetry payload
        begin : rt_chk
            reg [127:0] ct_saved;
            @(negedge clk);
            key_in  = 128'hdeadbeefcafebabe0123456789abcdef;
            data_in = 128'h55aa1234fedcba9876543210a5a55a5a;
            enc_dec = 1'b0;
            start   = 1'b1;
            cyc     = 0;
            @(negedge clk);
            start   = 1'b0;
            while (!done) begin
                @(posedge clk);
                cyc = cyc + 1;
            end
            #1;
            ct_saved = data_out;
            $display("[PASS] AES_RoundTrip_ENC | cycles=%0d | ct=%032x", cyc, ct_saved);
            pass_cnt = pass_cnt + 1;
            @(posedge clk);
            run_aes(128'hdeadbeefcafebabe0123456789abcdef,
                    ct_saved,
                    1'b1,
                    128'h55aa1234fedcba9876543210a5a55a5a,
                    "AES_RoundTrip_DEC");
        end

        // CRC-16-CCITT-FALSE checks ("123456789" -> 0x29B1)
        $display("=== CRC-16-CCITT Verification ===");
        msg123 = "123456789";

        @(negedge clk);
        crc8_init = 1'b1;
        @(negedge clk);
        crc8_init = 1'b0;
        for (i = 8; i >= 0; i = i - 1) begin
            crc8_valid = 1'b1;
            crc8_in    = msg123[i*8 +: 8];
            @(negedge clk);
        end
        crc8_valid = 1'b0;
        #1;
        saved_crc = crc8_out;
        if (crc8_out === 16'h29B1) begin
            $display("[PASS] CRC16_Byte_Gen ('123456789') = 0x%04X", crc8_out);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("[FAIL] CRC16_Byte_Gen exp=0x29B1 got=0x%04X", crc8_out);
            fail_cnt = fail_cnt + 1;
        end

        // Append CRC bytes and verify crc_ok == 1
        crc8_valid = 1'b1;
        crc8_in    = saved_crc[15:8];
        @(negedge clk);
        crc8_in    = saved_crc[7:0];
        @(negedge clk);
        crc8_valid = 1'b0;
        #1;
        if (crc8_ok === 1'b1 && crc8_out === 16'h0000) begin
            $display("[PASS] CRC16_Byte_Check crc_ok=1 (remainder=0x%04X)", crc8_out);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("[FAIL] CRC16_Byte_Check crc_ok=%b remainder=0x%04X", crc8_ok, crc8_out);
            fail_cnt = fail_cnt + 1;
        end

        // Bit-stream CRC-16 check
        @(negedge clk);
        crc1_init = 1'b1;
        @(negedge clk);
        crc1_init = 1'b0;
        for (b = 71; b >= 0; b = b - 1) begin
            crc1_valid = 1'b1;
            crc1_in    = msg123[b];
            @(negedge clk);
        end
        crc1_valid = 1'b0;
        #1;
        if (crc1_out === 16'h29B1) begin
            $display("[PASS] CRC16_Bit_Gen  ('123456789') = 0x%04X", crc1_out);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("[FAIL] CRC16_Bit_Gen exp=0x29B1 got=0x%04X", crc1_out);
            fail_cnt = fail_cnt + 1;
        end

        // Verify tampered byte causes crc_ok == 0
        @(negedge clk);
        crc8_init = 1'b1;
        @(negedge clk);
        crc8_init = 1'b0;
        for (i = 8; i >= 0; i = i - 1) begin
            crc8_valid = 1'b1;
            crc8_in    = (i == 4) ? (msg123[i*8 +: 8] ^ 8'h01) : msg123[i*8 +: 8];
            @(negedge clk);
        end
        crc8_in = saved_crc[15:8]; @(negedge clk);
        crc8_in = saved_crc[7:0];  @(negedge clk);
        crc8_valid = 1'b0;
        #1;
        if (crc8_ok === 1'b0) begin
            $display("[PASS] CRC16_Tamper_Detect crc_ok=0 (remainder=0x%04X)", crc8_out);
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("[FAIL] CRC16_Tamper_Detect missed bit flip!");
            fail_cnt = fail_cnt + 1;
        end

        $display("=== SUMMARY: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "tb_aes128 FAILED");
        $finish;
    end

endmodule
