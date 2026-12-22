// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Module      : rst_gen
// File        : rst_gen.sv
// Description : Reset synchroniser and reset sources for the core clock.
//
//   rst_por : power-on / pin reset (por_timer). The reset pin, asynchronous
//             assert, synchronous release, held POR_CYCLES clock edges after
//             the pin releases. Resets only what must survive a watchdog or
//             software reset (system control's reset cause, scratch
//             registers and strap latch). The strap latch follows its 2-flop
//             synchroniser while rst_por is high, so POR_CYCLES must cover
//             the synchroniser: after FPGA configuration nobody presses the
//             reset pin, and this hold is the latch's only chance.
//   rst_sys : system reset, used by every other block. Asserted by rst_por
//             (and asynchronously by the pin itself) or by an internal
//             request (watchdog timeout, software reset), released through
//             2 flops. An internal request is a one-cycle pulse from a flop
//             in this clock domain; it is stretched to STRETCH cycles first,
//             so every block sees a reset several clocks long.
//
//   Timing (reset pin released before clock edge 1): rst_por falls after
//   edge POR_CYCLES, rst_sys after edge POR_CYCLES + 2. An internal request
//   at edge n asserts rst_sys after edge n + 2 for STRETCH cycles.
//
//   The pin is used only as the asynchronous input of the synchroniser
//   flops (false path in the XDC). The blocks themselves keep synchronous
//   resets on rst_sys (ASIC open item: async-assert leaf flops / reset tree,
//   see the CDC/reset note in the design notes).
// ============================================================================

module rst_gen #(
    parameter int STRETCH    = 16,      // internal-request reset length (cycles)
    parameter int POR_CYCLES = 16       // rst_por hold after the pin releases (edges, >= 4)
)(
    input  logic clk,
    input  logic rst_pin,               // reset pin, active high, asynchronous
    input  logic req_wdt,               // watchdog timeout (1-cycle pulse)
    input  logic req_sw,                // software reset request (1-cycle pulse)
    output logic rst_por,
    output logic rst_sys
);

    localparam int CW = $clog2(STRETCH + 1);

    // ---- Power-on / pin reset: synchroniser and hold counter ----
    por_timer #(.CYCLES (POR_CYCLES)) u_por (
        .clk     (clk),
        .rst_pin (rst_pin),
        .rst_out (rst_por)
    );

    // ---- Internal request stretcher ----
    logic [CW-1:0] stretch_cnt;
    always_ff @(posedge clk) begin
        if (rst_por)                  stretch_cnt <= '0;
        else if (req_wdt | req_sw)    stretch_cnt <= CW'(STRETCH);
        else if (stretch_cnt != '0)   stretch_cnt <= stretch_cnt - 1'b1;
    end

    // ---- System reset synchroniser ----
    // Its D input is synchronous (rst_por, the stretcher), and it is still
    // 1 when the pin releases, so these flops cannot go metastable: no
    // ASYNC_REG. rst_sys fans out to every flop in the design, so the last
    // stage may be replicated (same cycle, no extra latency).
    logic sys_ff0;
    (* max_fanout = 256 *) logic sys_ff1;
    always_ff @(posedge clk or posedge rst_pin) begin
        if (rst_pin) begin
            sys_ff0 <= 1'b1;
            sys_ff1 <= 1'b1;
        end else begin
            sys_ff0 <= rst_por | (stretch_cnt != '0);
            sys_ff1 <= sys_ff0;
        end
    end
    assign rst_sys = sys_ff1;

endmodule
