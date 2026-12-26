// =============================================================================
// Module:  async_fifo_cdc
// Project: fpga-dsss-secure-comms
// Desc:    Parameterized dual-clock asynchronous FIFO using Gray-code pointers
//          and 2-FF CDC synchronizers (Cummings SNUG-2002 architecture).
//          Provides exact full/empty generation and FWFT read data output.
//          NOTE: Caller must provide domain-synchronized active-low resets
//          (e.g., via rst_sync) for wr_rst_n and rd_rst_n.
//          ADDR_WIDTH must be >= 2 (depth = 2**ADDR_WIDTH).
// Std:     Strictly synthesizable Verilog-2001
// =============================================================================
`timescale 1ns / 1ps

module async_fifo_cdc #(
    parameter DATA_WIDTH = 8,
    parameter ADDR_WIDTH = 4
) (
    // Write clock domain
    input  wire                  wr_clk,
    input  wire                  wr_rst_n,
    input  wire                  wr_en,
    input  wire [DATA_WIDTH-1:0] wr_data,
    output reg                   wr_full,

    // Read clock domain
    input  wire                  rd_clk,
    input  wire                  rd_rst_n,
    input  wire                  rd_en,
    output wire [DATA_WIDTH-1:0] rd_data,
    output reg                   rd_empty
);

    localparam DEPTH = (1 << ADDR_WIDTH);
    localparam PTR_W = ADDR_WIDTH + 1;

    // Dual-port memory array (inferred as distributed RAM / LUTRAM on FPGA)
    reg [DATA_WIDTH-1:0] mem [0:DEPTH-1];

    // Binary and Gray-coded pointers
    reg  [PTR_W-1:0] wr_bin;
    reg  [PTR_W-1:0] wr_gray;
    wire [PTR_W-1:0] wr_bin_next;
    wire [PTR_W-1:0] wr_gray_next;
    wire             wr_inc;
    wire             wr_full_next;

    reg  [PTR_W-1:0] rd_bin;
    reg  [PTR_W-1:0] rd_gray;
    wire [PTR_W-1:0] rd_bin_next;
    wire [PTR_W-1:0] rd_gray_next;
    wire             rd_inc;
    wire             rd_empty_next;

    // 2-FF CDC synchronizers (marked ASYNC_REG for Vivado placement)
    (* ASYNC_REG = "TRUE" *) reg [PTR_W-1:0] rd_gray_sync1;
    (* ASYNC_REG = "TRUE" *) reg [PTR_W-1:0] rd_gray_sync2;
    (* ASYNC_REG = "TRUE" *) reg [PTR_W-1:0] wr_gray_sync1;
    (* ASYNC_REG = "TRUE" *) reg [PTR_W-1:0] wr_gray_sync2;

    // -------------------------------------------------------------------------
    // Write Clock Domain
    // -------------------------------------------------------------------------
    assign wr_inc       = wr_en && !wr_full;
    assign wr_bin_next  = wr_bin + {{(PTR_W-1){1'b0}}, wr_inc};
    assign wr_gray_next = (wr_bin_next >> 1) ^ wr_bin_next;

    // Exact full condition in Gray space: top 2 MSBs inverted, remaining equal
    assign wr_full_next = (wr_gray_next == {~rd_gray_sync2[PTR_W-1:PTR_W-2],
                                             rd_gray_sync2[PTR_W-3:0]});

    always @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            wr_bin  <= {PTR_W{1'b0}};
            wr_gray <= {PTR_W{1'b0}};
            wr_full <= 1'b0;
        end else begin
            wr_bin  <= wr_bin_next;
            wr_gray <= wr_gray_next;
            wr_full <= wr_full_next;
        end
    end

    always @(posedge wr_clk) begin
        if (wr_inc) begin
            mem[wr_bin[ADDR_WIDTH-1:0]] <= wr_data;
        end
    end

    // Synchronize read Gray pointer into write clock domain
    always @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            rd_gray_sync1 <= {PTR_W{1'b0}};
            rd_gray_sync2 <= {PTR_W{1'b0}};
        end else begin
            rd_gray_sync1 <= rd_gray;
            rd_gray_sync2 <= rd_gray_sync1;
        end
    end

    // -------------------------------------------------------------------------
    // Read Clock Domain
    // -------------------------------------------------------------------------
    assign rd_inc        = rd_en && !rd_empty;
    assign rd_bin_next   = rd_bin + {{(PTR_W-1){1'b0}}, rd_inc};
    assign rd_gray_next  = (rd_bin_next >> 1) ^ rd_bin_next;
    assign rd_empty_next = (rd_gray_next == wr_gray_sync2);

    // FWFT read port: valid whenever !rd_empty
    assign rd_data = mem[rd_bin[ADDR_WIDTH-1:0]];

    always @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            rd_bin   <= {PTR_W{1'b0}};
            rd_gray  <= {PTR_W{1'b0}};
            rd_empty <= 1'b1;
        end else begin
            rd_bin   <= rd_bin_next;
            rd_gray  <= rd_gray_next;
            rd_empty <= rd_empty_next;
        end
    end

    // Synchronize write Gray pointer into read clock domain
    always @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            wr_gray_sync1 <= {PTR_W{1'b0}};
            wr_gray_sync2 <= {PTR_W{1'b0}};
        end else begin
            wr_gray_sync1 <= wr_gray;
            wr_gray_sync2 <= wr_gray_sync1;
        end
    end

endmodule
