// =============================================================================
// Module:  rst_sync
// Project: fpga-dsss-secure-comms
// Desc:    Asynchronous-assert, synchronous-deassert reset synchronizer.
//          Safe for multi-clock FPGA domains (Vivado ASYNC_REG tagged).
// Std:     Strictly synthesizable Verilog-2001
// =============================================================================
`timescale 1ns / 1ps

module rst_sync #(
    parameter STAGES = 2
) (
    input  wire clk,
    input  wire arst_n,
    output wire srst_n
);

    (* ASYNC_REG = "TRUE" *) reg [STAGES-1:0] sync_ff;

    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) begin
            sync_ff <= {STAGES{1'b0}};
        end else begin
            sync_ff <= {sync_ff[STAGES-2:0], 1'b1};
        end
    end

    assign srst_n = sync_ff[STAGES-1];

endmodule
