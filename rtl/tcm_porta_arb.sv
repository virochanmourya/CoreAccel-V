// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Module      : tcm_porta_arb
// File        : tcm_porta_arb.sv
// Description : TCM port A owner, CPU (EX stage) or DMA, decided every cycle
//               from flops only (port B stays MAC-only).
//
//     cpu_wants: a load/store is in EX (any address, TCM or not: conservative)
//     if (!dma_req)                    owner = CPU
//     else if (!cpu_wants)             owner = DMA   free cycle, the CPU loses nothing
//     else if (streak_q < max_burst)   owner = DMA   DMA priority, the CPU stalls
//     else                             owner = CPU   the CPU's turn, streak resets
//     cpu_stall_dma = (owner == DMA) & cpu_wants
//
//   streak_q counts consecutive cycles in which the DMA stalled the CPU and
//   restarts when it does not, so the CPU is stalled at most max_burst
//   cycles in a row and the DMA waits at most one cycle in max_burst + 1.
//   cpu_stall_dma is an EX-hold source (ORed into ex_hold_src in the core,
//   like a multi-cycle MUL/DIV): a load/store leaves EX only in a cycle
//   where the CPU owns port A, so the read data in MEM is always the CPU's.
//   The DMA's request (address, data, write enable) comes from its flops;
//   the only cost on the CPU path is this mux on the AGU -> TCM address.
//   A granted DMA read returns its data on douta in the next cycle.
// ============================================================================

module tcm_porta_arb #(
    parameter int AW = 10                 // TCM word-address bits
)(
    input  logic          clk,
    input  logic          reset,
    // CPU (EX stage)
    input  logic          cpu_wants,      // load/store in EX (from ID/EX flops)
    input  logic [3:0]    cpu_we,
    input  logic [AW-1:0] cpu_addr,
    input  logic [31:0]   cpu_wdata,
    // DMA (all flops)
    input  logic          dma_req,
    input  logic          dma_we,         // word write
    input  logic [AW-1:0] dma_addr,
    input  logic [31:0]   dma_wdata,
    input  logic [3:0]    max_burst,      // 1..15 (DMA CTRL register)
    output logic          dma_gnt,        // the DMA owns port A this cycle
    output logic          cpu_stall_dma,  // EX-hold source
    // TCM port A
    output logic [3:0]    wea,
    output logic [AW-1:0] addra,
    output logic [31:0]   dina
);

    logic [3:0] streak_q;

    assign dma_gnt       = dma_req & (~cpu_wants | (streak_q < max_burst));
    assign cpu_stall_dma = dma_gnt & cpu_wants;

    always_ff @(posedge clk) begin
        if (reset)              streak_q <= '0;
        else if (cpu_stall_dma) streak_q <= streak_q + 1'b1;
        else                    streak_q <= '0;
    end

    assign wea   = dma_gnt ? {4{dma_we}} : cpu_we;
    assign addra = dma_gnt ? dma_addr    : cpu_addr;
    assign dina  = dma_gnt ? dma_wdata   : cpu_wdata;

endmodule
