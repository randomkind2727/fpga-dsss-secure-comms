// =============================================================================
// Module:  tactical_link_top
// Project: fpga-dsss-secure-comms
// Desc:    End-to-end multi-clock tactical baseband communications link:
//            [tx_clk]   AES-128 Encrypt -> CRC-16-CCITT -> Conv FEC (K=3, R=1/2)
//              -> async_fifo_cdc (Gray-code CDC)
//            [chip_clk] Preamble (0x55) + SFD (0xD3) + DSSS Spreader
//              -> Exposed signed chip-level RF channel interface
//              -> DSSS Despreader (matched filter + peak sync) + SFD Hunter
//              -> async_fifo_cdc (Gray-code CDC)
//            [rx_clk]   Hard Viterbi Decoder -> CRC-16 Verify -> AES-128 Decrypt
//          Frame format over air:
//            8-bit preamble (0x55) + 8-bit SFD (0xD3) + 292 coded bits
//            (128-bit ciphertext + 16-bit CRC-16 + 2 zero tail bits = 146 dibits)
// Std:     Strictly synthesizable Verilog-2001
// =============================================================================
`timescale 1ns / 1ps

module tactical_link_top #(
    parameter PN_BITS     = 4,
    parameter PN_LEN      = 15,
    parameter [PN_BITS-1:0] PN_TAPS = 4'b1001,
    parameter [PN_BITS-1:0] PN_SEED = 4'b0001,
    parameter CHIP_WIDTH  = 4,
    parameter SYNC_THRESH = 10,
    parameter HARD_CLIP   = 0,
    parameter TB_DEPTH    = 16,
    parameter FIFO_AW     = 4
) (
    // Asynchronous global active-low reset (synchronized per clock domain)
    input  wire                          arst_n,

    // Clock Domain 1: TX Baseband (nominal 50 MHz)
    input  wire                          tx_clk,
    input  wire                          tx_start,
    input  wire [127:0]                  tx_key,
    input  wire [127:0]                  tx_plaintext,
    output wire                          tx_ready,
    output reg                           tx_busy,
    output reg                           tx_done,

    // Clock Domain 2: Chip-Rate Spread Spectrum / RF Channel (nominal 100 MHz)
    input  wire                          chip_clk,
    output wire                          tx_chip_valid,
    output wire signed [1:0]             tx_chip_signed,
    input  wire                          rx_chip_valid,
    input  wire signed [CHIP_WIDTH-1:0]  rx_chip_signed,
    output wire                          desp_locked,
    output reg                           rx_sfd_pulse,

    // Clock Domain 3: RX Baseband (nominal 73 MHz)
    input  wire                          rx_clk,
    input  wire [127:0]                  rx_key,
    output reg                           rx_valid,
    output reg  [127:0]                  rx_plaintext,
    output reg                           rx_crc_ok
);

    localparam [15:0] HDR_PAT = 16'h55D3; // 0x55 preamble + 0xD3 SFD
    localparam [11:0] SFD_PAT = 12'h5D3;  // Last 4 bits of preamble + 8-bit SFD

    // -------------------------------------------------------------------------
    // Independent Reset Synchronizers (one per clock domain)
    // -------------------------------------------------------------------------
    wire tx_rst_n;
    wire chip_rst_n;
    wire rx_rst_n;

    rst_sync #(.STAGES(2)) u_tx_rst_sync (
        .clk    (tx_clk),
        .arst_n (arst_n),
        .srst_n (tx_rst_n)
    );

    rst_sync #(.STAGES(2)) u_chip_rst_sync (
        .clk    (chip_clk),
        .arst_n (arst_n),
        .srst_n (chip_rst_n)
    );

    rst_sync #(.STAGES(2)) u_rx_rst_sync (
        .clk    (rx_clk),
        .arst_n (arst_n),
        .srst_n (rx_rst_n)
    );

    // =========================================================================
    // DOMAIN 1: TX Baseband (tx_clk)
    // =========================================================================
    localparam [2:0] TX_IDLE     = 3'd0;
    localparam [2:0] TX_AES      = 3'd1;
    localparam [2:0] TX_CRC      = 3'd2;
    localparam [2:0] TX_CRC_WAIT = 3'd3;
    localparam [2:0] TX_FEC_FEED = 3'd4;
    localparam [2:0] TX_FEC_WAIT = 3'd5;
    localparam [2:0] TX_FEC_NEXT = 3'd6;

    reg [2:0]   tx_state;
    reg [127:0] tx_pt_lat;
    reg [127:0] tx_key_lat;
    reg [127:0] tx_ct_lat;
    reg [143:0] tx_frame_sr;
    reg [4:0]   tx_byte_idx;
    reg [7:0]   tx_bit_idx;

    reg         tx_aes_start;
    wire [127:0] tx_aes_out;
    wire        tx_aes_busy;
    wire        tx_aes_done;

    reg         tx_crc_init;
    reg         tx_crc_valid;
    reg  [7:0]  tx_crc_byte;
    wire [15:0] tx_crc_out;
    wire        tx_crc_ok_unused;

    reg         tx_enc_init;
    reg         tx_enc_in_valid;
    reg         tx_enc_in_bit;
    wire        tx_enc_out_valid;
    wire [1:0]  tx_enc_out_bits;
    wire        tx_enc_flushing_unused;
    wire        tx_enc_tail_done_unused;

    wire        tx_fifo_full;
    wire        tx_fifo_empty;
    wire [1:0]  tx_fifo_rd_data;
    wire        tx_fifo_rd_en;

    aes128_core u_tx_aes (
        .clk      (tx_clk),
        .rst_n    (tx_rst_n),
        .start    (tx_aes_start),
        .enc_dec  (1'b0),
        .key_in   (tx_key_lat),
        .data_in  (tx_pt_lat),
        .data_out (tx_aes_out),
        .busy     (tx_aes_busy),
        .done     (tx_aes_done)
    );

    crc16_ccitt #(.DATA_WIDTH(8)) u_tx_crc (
        .clk        (tx_clk),
        .rst_n      (tx_rst_n),
        .init       (tx_crc_init),
        .data_valid (tx_crc_valid),
        .data_in    (tx_crc_byte),
        .crc_out    (tx_crc_out),
        .crc_ok     (tx_crc_ok_unused)
    );

    conv_fec_enc u_tx_fec (
        .clk        (tx_clk),
        .rst_n      (tx_rst_n),
        .init       (tx_enc_init),
        .in_valid   (tx_enc_in_valid),
        .in_bit     (tx_enc_in_bit),
        .flush_tail (1'b0),
        .out_valid  (tx_enc_out_valid),
        .out_bits   (tx_enc_out_bits),
        .flushing   (tx_enc_flushing_unused),
        .tail_done  (tx_enc_tail_done_unused)
    );

    assign tx_ready = (tx_state == TX_IDLE) && !tx_aes_busy;

    always @(posedge tx_clk or negedge tx_rst_n) begin
        if (!tx_rst_n) begin
            tx_state        <= TX_IDLE;
            tx_pt_lat       <= 128'd0;
            tx_key_lat      <= 128'd0;
            tx_ct_lat       <= 128'd0;
            tx_frame_sr     <= 144'd0;
            tx_byte_idx     <= 5'd0;
            tx_bit_idx      <= 8'd0;
            tx_aes_start    <= 1'b0;
            tx_crc_init     <= 1'b0;
            tx_crc_valid    <= 1'b0;
            tx_crc_byte     <= 8'd0;
            tx_enc_init     <= 1'b0;
            tx_enc_in_valid <= 1'b0;
            tx_enc_in_bit   <= 1'b0;
            tx_busy         <= 1'b0;
            tx_done         <= 1'b0;
        end else begin
            tx_aes_start    <= 1'b0;
            tx_crc_init     <= 1'b0;
            tx_crc_valid    <= 1'b0;
            tx_enc_init     <= 1'b0;
            tx_enc_in_valid <= 1'b0;
            tx_done         <= 1'b0;

            case (tx_state)
                TX_IDLE: begin
                    tx_busy <= 1'b0;
                    if (tx_start && !tx_aes_busy) begin
                        tx_pt_lat    <= tx_plaintext;
                        tx_key_lat   <= tx_key;
                        tx_aes_start <= 1'b1;
                        tx_crc_init  <= 1'b1;
                        tx_busy      <= 1'b1;
                        tx_state     <= TX_AES;
                    end
                end

                TX_AES: begin
                    if (tx_aes_done) begin
                        tx_ct_lat   <= tx_aes_out;
                        tx_byte_idx <= 5'd0;
                        tx_state    <= TX_CRC;
                    end
                end

                TX_CRC: begin
                    tx_crc_valid <= 1'b1;
                    tx_crc_byte  <= tx_ct_lat[127 - (tx_byte_idx * 8) -: 8];
                    if (tx_byte_idx == 5'd15) begin
                        tx_state <= TX_CRC_WAIT;
                    end else begin
                        tx_byte_idx <= tx_byte_idx + 5'd1;
                    end
                end

                TX_CRC_WAIT: begin
                    // Wait until registered byte 15 has updated tx_crc_out
                    if (!tx_crc_valid) begin
                        tx_frame_sr <= {tx_ct_lat, tx_crc_out};
                        tx_enc_init <= 1'b1;
                        tx_bit_idx  <= 8'd0;
                        tx_state    <= TX_FEC_FEED;
                    end
                end

                TX_FEC_FEED: begin
                    // Backpressure cleanly against async FIFO full flag
                    if (!tx_fifo_full) begin
                        tx_enc_in_valid <= 1'b1;
                        if (tx_bit_idx < 8'd144) begin
                            tx_enc_in_bit <= tx_frame_sr[143 - tx_bit_idx];
                        end else begin
                            // 2 zero tail bits flush K=3 encoder back to state 00
                            tx_enc_in_bit <= 1'b0;
                        end
                        tx_state <= TX_FEC_WAIT;
                    end
                end

                TX_FEC_WAIT: begin
                    // Wait for conv_fec_enc output valid to write into async FIFO
                    if (tx_enc_out_valid) begin
                        tx_state <= TX_FEC_NEXT;
                    end
                end

                TX_FEC_NEXT: begin
                    if (tx_bit_idx == 8'd145) begin
                        tx_busy  <= 1'b0;
                        tx_done  <= 1'b1;
                        tx_state <= TX_IDLE;
                    end else begin
                        tx_bit_idx <= tx_bit_idx + 8'd1;
                        tx_state   <= TX_FEC_FEED;
                    end
                end

                default: begin
                    tx_state <= TX_IDLE;
                    tx_busy  <= 1'b0;
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // CDC FIFO 1: tx_clk -> chip_clk (2-bit coded dibits {g0, g1})
    // -------------------------------------------------------------------------
    async_fifo_cdc #(
        .DATA_WIDTH (2),
        .ADDR_WIDTH (FIFO_AW)
    ) u_tx_to_chip_fifo (
        .wr_clk   (tx_clk),
        .wr_rst_n (tx_rst_n),
        .wr_en    (tx_enc_out_valid),
        .wr_data  (tx_enc_out_bits),
        .wr_full  (tx_fifo_full),
        .rd_clk   (chip_clk),
        .rd_rst_n (chip_rst_n),
        .rd_en    (tx_fifo_rd_en),
        .rd_data  (tx_fifo_rd_data),
        .rd_empty (tx_fifo_empty)
    );

    // =========================================================================
    // DOMAIN 2: Chip-Rate Spread Spectrum (chip_clk)
    // =========================================================================
    // -- TX Spreader FSM --
    localparam [2:0] CTX_IDLE   = 3'd0;
    localparam [2:0] CTX_HDR    = 3'd1;
    localparam [2:0] CTX_BODY_A = 3'd2;
    localparam [2:0] CTX_BODY_B = 3'd3;
    localparam [2:0] CTX_TAIL   = 3'd4;

    reg [2:0] ctx_state;
    reg [3:0] hdr_idx;
    reg [7:0] ctx_dibit_cnt;
    reg       g1_lat;

    wire      sp_sym_ready;
    reg       sp_sym_valid;
    reg       sp_sym_in;
    wire      sp_chip_bit_unused;
    wire      sp_pn_chip_unused;
    wire [PN_BITS-1:0] sp_chip_idx_unused;
    wire      sp_sym_last_chip;

    assign tx_fifo_rd_en = (ctx_state == CTX_BODY_A) && !tx_fifo_empty && sp_sym_ready;

    always @(*) begin
        sp_sym_valid = 1'b0;
        sp_sym_in    = 1'b0;
        case (ctx_state)
            CTX_HDR: begin
                sp_sym_valid = 1'b1;
                sp_sym_in    = HDR_PAT[15 - hdr_idx];
            end
            CTX_BODY_A: begin
                if (!tx_fifo_empty) begin
                    sp_sym_valid = 1'b1;
                    sp_sym_in    = tx_fifo_rd_data[1]; // g0
                end
            end
            CTX_BODY_B: begin
                sp_sym_valid = 1'b1;
                sp_sym_in    = g1_lat; // g1
            end
            default: begin
                sp_sym_valid = 1'b0;
                sp_sym_in    = 1'b0;
            end
        endcase
    end

    always @(posedge chip_clk or negedge chip_rst_n) begin
        if (!chip_rst_n) begin
            ctx_state     <= CTX_IDLE;
            hdr_idx       <= 4'd0;
            ctx_dibit_cnt <= 8'd0;
            g1_lat        <= 1'b0;
        end else begin
            case (ctx_state)
                CTX_IDLE: begin
                    if (!tx_fifo_empty) begin
                        hdr_idx       <= 4'd0;
                        ctx_dibit_cnt <= 8'd0;
                        ctx_state     <= CTX_HDR;
                    end
                end

                CTX_HDR: begin
                    if (sp_sym_ready) begin
                        if (hdr_idx == 4'd15) begin
                            ctx_state <= CTX_BODY_A;
                        end else begin
                            hdr_idx <= hdr_idx + 4'd1;
                        end
                    end
                end

                CTX_BODY_A: begin
                    if (!tx_fifo_empty && sp_sym_ready) begin
                        g1_lat    <= tx_fifo_rd_data[0];
                        ctx_state <= CTX_BODY_B;
                    end
                end

                CTX_BODY_B: begin
                    if (sp_sym_ready) begin
                        if (ctx_dibit_cnt == 8'd145) begin
                            ctx_dibit_cnt <= 8'd0;
                            ctx_state     <= CTX_TAIL;
                        end else begin
                            ctx_dibit_cnt <= ctx_dibit_cnt + 8'd1;
                            ctx_state     <= CTX_BODY_A;
                        end
                    end
                end

                CTX_TAIL: begin
                    if (sp_sym_last_chip) begin
                        ctx_state <= CTX_IDLE;
                    end
                end

                default: ctx_state <= CTX_IDLE;
            endcase
        end
    end

    dsss_spreader #(
        .PN_BITS (PN_BITS),
        .PN_LEN  (PN_LEN),
        .PN_TAPS (PN_TAPS),
        .PN_SEED (PN_SEED)
    ) u_dsss_spreader (
        .clk           (chip_clk),
        .rst_n         (chip_rst_n),
        .init          (1'b0),
        .sym_valid     (sp_sym_valid),
        .sym_in        (sp_sym_in),
        .sym_ready     (sp_sym_ready),
        .chip_valid    (tx_chip_valid),
        .chip_bit      (sp_chip_bit_unused),
        .chip_signed   (tx_chip_signed),
        .pn_chip       (sp_pn_chip_unused),
        .chip_idx      (sp_chip_idx_unused),
        .sym_last_chip (sp_sym_last_chip)
    );

    // -- RX Despreader & SFD Hunter --
    localparam [1:0] CRX_HUNT   = 2'd0;
    localparam [1:0] CRX_DATA_A = 2'd1;
    localparam [1:0] CRX_DATA_B = 2'd2;

    reg [1:0]  crx_state;
    reg [10:0] sfd_sr;
    reg [7:0]  crx_dibit_cnt;
    reg        crx_g0_lat;
    reg        desp_reacq;

    wire       desp_sync_pulse_unused;
    wire       desp_sym_valid;
    wire       desp_sym_out;
    wire signed [CHIP_WIDTH+PN_BITS:0] desp_corr_unused;

    reg        rx_fifo_wr_en;
    reg [1:0]  rx_fifo_wr_data;
    wire       rx_fifo_full;
    wire       rx_fifo_empty;
    wire [1:0] rx_fifo_rd_data;
    wire       rx_fifo_rd_en;

    dsss_despreader #(
        .PN_BITS     (PN_BITS),
        .PN_LEN      (PN_LEN),
        .PN_TAPS     (PN_TAPS),
        .PN_SEED     (PN_SEED),
        .CHIP_WIDTH  (CHIP_WIDTH),
        .SYNC_THRESH (SYNC_THRESH),
        .HARD_CLIP   (HARD_CLIP)
    ) u_dsss_despreader (
        .clk        (chip_clk),
        .rst_n      (chip_rst_n),
        .init       (1'b0),
        .reacq      (desp_reacq),
        .chip_valid (rx_chip_valid),
        .chip_in    (rx_chip_signed),
        .locked     (desp_locked),
        .sync_pulse (desp_sync_pulse_unused),
        .sym_valid  (desp_sym_valid),
        .sym_out    (desp_sym_out),
        .corr_out   (desp_corr_unused)
    );

    always @(posedge chip_clk or negedge chip_rst_n) begin
        if (!chip_rst_n) begin
            crx_state       <= CRX_HUNT;
            sfd_sr          <= 11'd0;
            crx_dibit_cnt   <= 8'd0;
            crx_g0_lat      <= 1'b0;
            desp_reacq      <= 1'b0;
            rx_sfd_pulse    <= 1'b0;
            rx_fifo_wr_en   <= 1'b0;
            rx_fifo_wr_data <= 2'b00;
        end else begin
            desp_reacq    <= 1'b0;
            rx_sfd_pulse  <= 1'b0;
            rx_fifo_wr_en <= 1'b0;

            if (desp_sym_valid) begin
                case (crx_state)
                    CRX_HUNT: begin
                        sfd_sr <= {sfd_sr[9:0], desp_sym_out};
                        if ({sfd_sr, desp_sym_out} == SFD_PAT) begin
                            sfd_sr        <= 11'd0;
                            crx_dibit_cnt <= 8'd0;
                            rx_sfd_pulse  <= 1'b1;
                            crx_state     <= CRX_DATA_A;
                        end
                    end

                    CRX_DATA_A: begin
                        crx_g0_lat <= desp_sym_out;
                        crx_state  <= CRX_DATA_B;
                    end

                    CRX_DATA_B: begin
                        if (!rx_fifo_full) begin
                            rx_fifo_wr_en   <= 1'b1;
                            rx_fifo_wr_data <= {crx_g0_lat, desp_sym_out};
                        end
                        if (crx_dibit_cnt == 8'd145) begin
                            crx_dibit_cnt <= 8'd0;
                            desp_reacq    <= 1'b1;
                            crx_state     <= CRX_HUNT;
                        end else begin
                            crx_dibit_cnt <= crx_dibit_cnt + 8'd1;
                            crx_state     <= CRX_DATA_A;
                        end
                    end

                    default: crx_state <= CRX_HUNT;
                endcase
            end
        end
    end

    // -------------------------------------------------------------------------
    // CDC FIFO 2: chip_clk -> rx_clk (2-bit received hard dibits {g0, g1})
    // -------------------------------------------------------------------------
    async_fifo_cdc #(
        .DATA_WIDTH (2),
        .ADDR_WIDTH (FIFO_AW)
    ) u_chip_to_rx_fifo (
        .wr_clk   (chip_clk),
        .wr_rst_n (chip_rst_n),
        .wr_en    (rx_fifo_wr_en),
        .wr_data  (rx_fifo_wr_data),
        .wr_full  (rx_fifo_full),
        .rd_clk   (rx_clk),
        .rd_rst_n (rx_rst_n),
        .rd_en    (rx_fifo_rd_en),
        .rd_data  (rx_fifo_rd_data),
        .rd_empty (rx_fifo_empty)
    );

    // =========================================================================
    // DOMAIN 3: RX Baseband (rx_clk)
    // =========================================================================
    localparam [2:0] RX_RECV      = 3'd0;
    localparam [2:0] RX_DRAIN_REQ = 3'd1;
    localparam [2:0] RX_DRAIN     = 3'd2;
    localparam [2:0] RX_CRC       = 3'd3;
    localparam [2:0] RX_CRC_WAIT  = 3'd4;
    localparam [2:0] RX_AES       = 3'd5;

    reg [2:0]   rx_state;
    reg [7:0]   rx_dibit_cnt;
    reg [7:0]   rx_dec_cnt;
    reg [143:0] rx_frame_sr;
    reg [4:0]   rx_byte_idx;
    reg         rx_crc_ok_lat;

    reg         vit_init;
    wire        vit_in_valid;
    reg         vit_flush_start;
    wire        vit_out_valid;
    wire        vit_out_bit;
    wire        vit_flushing_unused;
    wire        vit_flush_done;

    reg         rx_crc_init;
    reg         rx_crc_valid;
    reg  [7:0]  rx_crc_byte;
    wire [15:0] rx_crc_out_unused;
    wire        rx_crc_ok_w;

    reg         rx_aes_start;
    wire [127:0] rx_aes_out;
    wire        rx_aes_busy_unused;
    wire        rx_aes_done;

    assign rx_fifo_rd_en = (rx_state == RX_RECV) && !rx_fifo_empty;
    assign vit_in_valid  = rx_fifo_rd_en;

    viterbi_dec_hard #(
        .TB_DEPTH (TB_DEPTH),
        .PM_WIDTH (8)
    ) u_rx_viterbi (
        .clk         (rx_clk),
        .rst_n       (rx_rst_n),
        .init        (vit_init),
        .in_valid    (vit_in_valid),
        .in_bits     (rx_fifo_rd_data),
        .flush_start (vit_flush_start),
        .tail_term   (1'b1),
        .out_valid   (vit_out_valid),
        .out_bit     (vit_out_bit),
        .flushing    (vit_flushing_unused),
        .flush_done  (vit_flush_done)
    );

    crc16_ccitt #(.DATA_WIDTH(8)) u_rx_crc (
        .clk        (rx_clk),
        .rst_n      (rx_rst_n),
        .init       (rx_crc_init),
        .data_valid (rx_crc_valid),
        .data_in    (rx_crc_byte),
        .crc_out    (rx_crc_out_unused),
        .crc_ok     (rx_crc_ok_w)
    );

    aes128_core u_rx_aes (
        .clk      (rx_clk),
        .rst_n    (rx_rst_n),
        .start    (rx_aes_start),
        .enc_dec  (1'b1),
        .key_in   (rx_key),
        .data_in  (rx_frame_sr[143:16]),
        .data_out (rx_aes_out),
        .busy     (rx_aes_busy_unused),
        .done     (rx_aes_done)
    );

    always @(posedge rx_clk or negedge rx_rst_n) begin
        if (!rx_rst_n) begin
            rx_state        <= RX_RECV;
            rx_dibit_cnt    <= 8'd0;
            rx_dec_cnt      <= 8'd0;
            rx_frame_sr     <= 144'd0;
            rx_byte_idx     <= 5'd0;
            rx_crc_ok_lat   <= 1'b0;
            vit_init        <= 1'b0;
            vit_flush_start <= 1'b0;
            rx_crc_init     <= 1'b0;
            rx_crc_valid    <= 1'b0;
            rx_crc_byte     <= 8'd0;
            rx_aes_start    <= 1'b0;
            rx_valid        <= 1'b0;
            rx_plaintext    <= 128'd0;
            rx_crc_ok       <= 1'b0;
        end else begin
            vit_init        <= 1'b0;
            vit_flush_start <= 1'b0;
            rx_crc_init     <= 1'b0;
            rx_crc_valid    <= 1'b0;
            rx_aes_start    <= 1'b0;
            rx_valid        <= 1'b0;

            // Collect first 144 decoded bits (ignore 2 trailing zero tail bits)
            if (vit_out_valid && (rx_dec_cnt < 8'd144)) begin
                rx_frame_sr <= {rx_frame_sr[142:0], vit_out_bit};
                rx_dec_cnt  <= rx_dec_cnt + 8'd1;
            end

            case (rx_state)
                RX_RECV: begin
                    if (rx_fifo_rd_en) begin
                        if (rx_dibit_cnt == 8'd145) begin
                            rx_dibit_cnt <= 8'd0;
                            rx_state     <= RX_DRAIN_REQ;
                        end else begin
                            rx_dibit_cnt <= rx_dibit_cnt + 8'd1;
                        end
                    end
                end

                RX_DRAIN_REQ: begin
                    // Last dibit registered into Viterbi on prior edge; trigger drain
                    vit_flush_start <= 1'b1;
                    rx_state        <= RX_DRAIN;
                end

                RX_DRAIN: begin
                    if (vit_flush_done) begin
                        rx_crc_init <= 1'b1;
                        rx_byte_idx <= 5'd0;
                        rx_state    <= RX_CRC;
                    end
                end

                RX_CRC: begin
                    rx_crc_valid <= 1'b1;
                    rx_crc_byte  <= rx_frame_sr[143 - (rx_byte_idx * 8) -: 8];
                    if (rx_byte_idx == 5'd17) begin
                        rx_state <= RX_CRC_WAIT;
                    end else begin
                        rx_byte_idx <= rx_byte_idx + 5'd1;
                    end
                end

                RX_CRC_WAIT: begin
                    // Wait until registered byte 17 has settled rx_crc_ok_w
                    if (!rx_crc_valid) begin
                        rx_crc_ok_lat <= rx_crc_ok_w;
                        rx_aes_start  <= 1'b1;
                        rx_state      <= RX_AES;
                    end
                end

                RX_AES: begin
                    if (rx_aes_done) begin
                        rx_plaintext <= rx_aes_out;
                        rx_crc_ok    <= rx_crc_ok_lat;
                        rx_valid     <= 1'b1;
                        vit_init     <= 1'b1;
                        rx_dec_cnt   <= 8'd0;
                        rx_state     <= RX_RECV;
                    end
                end

                default: rx_state <= RX_RECV;
            endcase
        end
    end

endmodule
