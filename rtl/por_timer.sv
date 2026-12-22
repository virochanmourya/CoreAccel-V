// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Module      : por_timer
// File        : por_timer.sv
// Description : Power-on / pin reset: asynchronous assert, synchronous
//               release, held CYCLES clock edges after the pin releases.
//
//   The reset pin sets the output asynchronously. After the pin releases,
//   a 2-flop synchroniser and a counter hold the output for CYCLES clock
//   edges: released before clock edge 1, rst_out falls after edge CYCLES.
//
//   Why the length matters: strap pins go through a 2-flop synchroniser and
//   are latched while this reset is high. After FPGA configuration no reset
//   pin is pressed, so this hold is the only time the latch sees the
//   synchronised strap; it needs at least 2 edges for the synchroniser plus
//   1 for the latch. CYCLES >= 4 is enforced; the default 16 leaves margin.
//
//   Power-up state: every flop here has an asynchronous reset to the same
//   value the reset pin gives it (rst_out and the synchroniser set, the
//   counter clear), so a design that starts at those values (FPGA
//   configuration INIT, or a pin held at power-up) starts in reset.
// ============================================================================

module por_timer #(
    parameter int CYCLES = 16             // clock edges rst_out stays high after the pin releases
)(
    input  logic clk,
    input  logic rst_pin,                 // reset pin, active high, asynchronous
    output logic rst_out
);

    localparam int CW = $clog2(CYCLES);

    generate
        if (CYCLES < 4) begin : g_bad_cycles
            $error("por_timer: CYCLES (%0d) must be at least 4 (2-flop synchroniser + latch + margin)",
                   CYCLES);
        end
    endgenerate

    // ---- Pin synchroniser ----
    (* ASYNC_REG = "TRUE" *) logic [1:0] sync_ff;
    always_ff @(posedge clk or posedge rst_pin) begin
        if (rst_pin) sync_ff <= 2'b11;
        else         sync_ff <= {sync_ff[0], 1'b0};
    end

    // ---- Hold counter ----
    // Edges 1 and 2 after the release: the synchroniser still reads 1. From
    // edge 3 the counter runs; rst_out falls at edge CYCLES (count CYCLES-3).
    logic [CW-1:0] cnt;
    always_ff @(posedge clk or posedge rst_pin) begin
        if (rst_pin) begin
            cnt     <= '0;
            rst_out <= 1'b1;
        end else if (sync_ff[1]) begin
            cnt     <= '0;
            rst_out <= 1'b1;
        end else if (rst_out) begin
            cnt     <= cnt + 1'b1;
            if (cnt == CW'(CYCLES - 3)) rst_out <= 1'b0;
        end
    end

endmodule
