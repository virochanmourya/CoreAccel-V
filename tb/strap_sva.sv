// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// strap_sva — the boot-mode and clock-select strap latches (sim only).
// Bound into cpu_pipeline_top; every failure calls tb_top.sva_fail(), which
// forces the test result to FAIL.
//
//   a_strap_at_release: when rst_sys releases at the end of a power-on / pin
//     reset (rst_por was high since the previous release) and the strap pins
//     did not move during that reset, the latched straps equal the pins. This
//     is what fails when the power-on reset is shorter than the strap
//     synchroniser (after FPGA configuration with no press of the reset pin).
//   a_strap_frozen: the latched straps do not change while rst_sys is low.
// ============================================================================
`timescale 1ns/1ps
module strap_sva (
    input logic       clk,
    input logic       rst_por,
    input logic       rst_sys,
    input logic [1:0] boot_strap,      // boot-mode strap pins
    input logic       clk_sel_strap,   // clock-select strap pin
    input logic [1:0] boot_q,          // latched boot mode (apb_sysctl)
    input logic       clk_sel_q        // latched clock select (clk_gen)
);
    logic [2:0] pins, pins_d;
    logic       por_seen = 1'b0;       // rst_por seen since the last rst_sys release
    logic       moved    = 1'b0;       // ... and the strap pins changed since then
    assign pins = {clk_sel_strap, boot_strap};

    always @(posedge clk) begin
        pins_d <= pins;
        if (rst_sys === 1'b0) begin
            por_seen <= 1'b0;
            moved    <= 1'b0;
        end else begin
            if (rst_por === 1'b1) por_seen <= 1'b1;
            if (!$isunknown(pins_d) && pins_d !== pins) moved <= 1'b1;
        end
    end

    a_strap_at_release: assert property (
        @(posedge clk)
        $fell(rst_sys) && por_seen && !moved |-> (boot_q === boot_strap && clk_sel_q === clk_sel_strap)
    ) else begin
        $display("SVA FAIL a_strap_at_release boot_q=%b pins=%b clk_sel_q=%b pin=%b t=%0t",
                 boot_q, boot_strap, clk_sel_q, clk_sel_strap, $time);
        tb_top.sva_fail();
    end

    a_strap_frozen: assert property (
        @(posedge clk)
        (rst_sys === 1'b0 && $past(rst_sys) === 1'b0) |-> ($stable(boot_q) && $stable(clk_sel_q))
    ) else begin
        $display("SVA FAIL a_strap_frozen t=%0t", $time);
        tb_top.sva_fail();
    end
endmodule

bind cpu_pipeline_top strap_sva u_strap_sva (
    .clk           (clk_core),
    .rst_por       (rst_por),
    .rst_sys       (rst_sys),
    .boot_strap    (boot_mode_strap),
    .clk_sel_strap (clk_sel_strap),
    .boot_q        (u_periph.u_sysctl.boot_q),
    .clk_sel_q     (clk_sel_q)
);
