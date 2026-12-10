// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// dma_sva — assertions for TCM port-A sharing and the DMA engine (sim only).
// Bound into:
//   - cpu_pipeline_top: port-A owner rules, the EX-leave invariant, stall
//                       and wait bounds, the port-B collision warning
//   - apb_dma:          request stability, HT/TC only after the write,
//                       REMAINING never underflows
// Every failure calls tb_top.sva_fail(), which makes the test FAIL.
// ============================================================================
`timescale 1ns/1ps

// ---------------------------------------------------------------- port A (core)
module porta_sva #(parameter int AW = 10) (
    input logic          clk,
    input logic          reset,
    input logic          cpu_wants,       // load/store in EX
    input logic          ex_advance,      // the EX instruction leaves EX
    input logic          ex_kill,
    input logic [3:0]    cpu_we,          // CPU port-A write enables (EX)
    input logic          dma_req, dma_gnt, dma_we, cpu_stall_dma,
    input logic [AW-1:0] dma_addr, addra, addrb,
    input logic [3:0]    wea,
    input logic [3:0]    max_burst,
    input logic          is_mac_ex,       // a MAC op in EX reads port B
    input logic          ex_hold, mem_redirect, id_ex_valid,
    input logic [31:0]   id_ex_pc
);
    `define PA_FAIL(name) begin $display("SVA FAIL %s t=%0t", name, $time); tb_top.sva_fail(); end

    // A load/store leaves EX only in a cycle where the CPU owns port A, so
    // the read data in MEM is always the CPU's (also when MEM's stall ends).
    a_ls_leaves_with_port: assert property (@(posedge clk) disable iff (reset)
        (cpu_wants && ex_advance && !ex_kill) |-> !dma_gnt)
        else `PA_FAIL("a_ls_leaves_with_port")
    // Port A has one owner: the CPU never writes while the DMA owns it, and
    // the DMA's request reaches the port exactly when granted.
    a_porta_excl: assert property (@(posedge clk) disable iff (reset)
        dma_gnt |-> (cpu_we == 4'b0000 && addra == dma_addr && wea == {4{dma_we}}))
        else `PA_FAIL("a_porta_excl")
    a_porta_cpu: assert property (@(posedge clk) disable iff (reset)
        !dma_gnt |-> (wea == cpu_we))
        else `PA_FAIL("a_porta_cpu")
    a_gnt_has_req: assert property (@(posedge clk) disable iff (reset)
        dma_gnt |-> dma_req)
        else `PA_FAIL("a_porta_gnt_has_req")
    // The stall is exactly "DMA owns the port while the CPU wants it".
    a_stall_def: assert property (@(posedge clk) disable iff (reset)
        cpu_stall_dma == (dma_gnt && cpu_wants))
        else `PA_FAIL("a_porta_stall_def")
    // A held EX instruction stays in EX (nothing flushes it) unless a trap /
    // MRET in MEM kills it.
    a_hold_keeps_ex: assert property (@(posedge clk) disable iff (reset)
        (ex_hold && id_ex_valid && !mem_redirect) |=> (id_ex_valid && $stable(id_ex_pc)))
        else `PA_FAIL("a_hold_keeps_ex")
    // The DMA waits at most one cycle in a row (MAX_BURST + 1 rule).
    a_dma_wait: assert property (@(posedge clk) disable iff (reset)
        (dma_req && !dma_gnt) |=> (dma_gnt || !dma_req))
        else `PA_FAIL("a_porta_dma_wait")

    // The CPU is stalled by the DMA at most MAX_BURST cycles in a row.
    int streak = 0;
    always @(posedge clk) begin
        if (reset) streak = 0;
        else begin
            streak = cpu_stall_dma ? streak + 1 : 0;
            if (streak > max_burst) `PA_FAIL("a_porta_stall_bound")
        end
    end

    // Port B collision (DMA writes on A, the MAC reads the same word on B):
    // undefined in BRAM, software keeps them apart. Warning, not an error.
    // Cover: counted and reported at the end (xsim has no cover property).
    int n_collision = 0, n_stall = 0, n_free = 0;
    always @(posedge clk) if (!reset) begin
        if (dma_gnt && dma_we && is_mac_ex && dma_addr == addrb) begin
            n_collision++;
            $warning("TCM port-B collision: DMA writes word 0x%0h on port A while the MAC reads it on port B t=%0t",
                     dma_addr, $time);
        end
        if (cpu_stall_dma)          n_stall++;
        if (dma_gnt && !cpu_wants)  n_free++;
    end
    final if (n_stall + n_free + n_collision > 0)
        $display("COVER porta: dma_free_cycles=%0d cpu_stall_cycles=%0d portb_collisions=%0d",
                 n_free, n_stall, n_collision);
    `undef PA_FAIL
endmodule

// ---------------------------------------------------------------- DMA engine
module dma_engine_sva #(parameter int NCH = 2, parameter int CW = 1, parameter int AW = 10) (
    input logic          clk,
    input logic          reset,
    input logic [2:0]    est,
    input logic [CW-1:0] e_ch,
    input logic [1:0]    e_err,
    input logic          e_dst_tcm,
    input logic          tcm_req, tcm_we, tcm_gnt,
    input logic [AW-1:0] tcm_addr,
    input logic [31:0]   tcm_wdata,
    input logic          bus_req, bus_write, bus_rsp_done, bus_rsp_err,
    input logic [31:0]   bus_addr, bus_wdata,
    input logic [15:0]   rem   [NCH],
    input logic [3:0]    flags [NCH],
    input logic [NCH-1:0] en,
    input logic          psel, penable, pwrite,
    input logic [31:0]   paddr, prdata
);
    `define DMA_FAIL(name) begin $display("SVA FAIL %s t=%0t", name, $time); tb_top.sva_fail(); end
    localparam logic [2:0] E_WR = 3'd3, E_DONE = 3'd4;

    // Requests are held, payload stable, until granted / answered.
    a_tcm_req_stable: assert property (@(posedge clk) disable iff (reset)
        (tcm_req && !tcm_gnt) |=> (tcm_req && $stable(tcm_addr) && $stable(tcm_we) && $stable(tcm_wdata)))
        else `DMA_FAIL("a_dma_tcm_req_stable")
    a_bus_req_stable: assert property (@(posedge clk) disable iff (reset)
        (bus_req && !bus_rsp_done) |=> (bus_req && $stable(bus_addr) && $stable(bus_write) && $stable(bus_wdata)))
        else `DMA_FAIL("a_dma_bus_req_stable")
    a_one_side: assert property (@(posedge clk) disable iff (reset)
        !(tcm_req && bus_req))
        else `DMA_FAIL("a_dma_one_side")
    // The beat's update (E_DONE without error) follows a completed
    // destination write: TCM write granted, or B received without error.
    a_done_after_write: assert property (@(posedge clk) disable iff (reset)
        (est == E_DONE && e_err == 2'd0) |->
            $past(est == E_WR && (e_dst_tcm ? (tcm_gnt && tcm_we) : (bus_rsp_done && !bus_rsp_err))))
        else `DMA_FAIL("a_dma_done_after_write")
    // REMAINING never underflows: a counted beat has words left.
    a_rem_no_underflow: assert property (@(posedge clk) disable iff (reset)
        (est == E_DONE && e_err == 2'd0) |-> (rem[e_ch] != 16'd0))
        else `DMA_FAIL("a_dma_rem_no_underflow")

    // HT / TC are only set by a counted beat's update (the cycle after E_DONE).
    logic [3:0] prev_flags [NCH];
    logic       prev_done;
    logic [CW-1:0] prev_ch;
    always @(posedge clk) begin
        if (reset) begin
            for (int n = 0; n < NCH; n++) prev_flags[n] = '0;
            prev_done = 1'b0;
            prev_ch   = '0;
        end else begin
            for (int n = 0; n < NCH; n++) begin
                if ((flags[n][1:0] & ~prev_flags[n][1:0]) != 2'b00 &&
                    !(prev_done && prev_ch == CW'(n)))
                    `DMA_FAIL("a_dma_ht_tc_after_write")
                prev_flags[n] = flags[n];
            end
            prev_done = (est == E_DONE) && (e_err == 2'd0);
            prev_ch   = e_ch;
        end
    end

    // Abort contract: once software has read BUSY = 0 for channel n (global
    // STATUS bit n, or the channel's STATUS.BUSY), channel n makes no TCM
    // port-A request and no bus request until it is started again (EN 0 -> 1).
    // So after clearing EN, polling BUSY until 0 is a safe point to reprogram
    // the channel or reuse its buffers. Checked on the engine's request ports
    // (a request belongs to the channel of the beat, e_ch) and the APB read data.
    logic [NCH-1:0] quiet, prev_en;
    int             n_idle_reads = 0;   // BUSY = 0 reads (cover)
    always @(posedge clk) begin
        if (reset) begin
            quiet   = '0;
            prev_en = '0;
        end else begin
            for (int n = 0; n < NCH; n++)
                if (en[n] && !prev_en[n]) quiet[n] = 1'b0;      // started again
            if (psel && penable && !pwrite) begin
                if (paddr[11:2] == 10'h001) begin               // global STATUS
                    for (int n = 0; n < NCH; n++)
                        if (!prdata[n]) begin quiet[n] = 1'b1; n_idle_reads++; end
                end else begin
                    for (int n = 0; n < NCH; n++)
                        if (paddr[11:6] == 6'(n + 1) && paddr[5:2] == 4'd4 && !prdata[4])
                        begin quiet[n] = 1'b1; n_idle_reads++; end  // channel STATUS
                end
            end
            for (int n = 0; n < NCH; n++)
                if (quiet[n] && e_ch == CW'(n) && (tcm_req || bus_req))
                    `DMA_FAIL("a_dma_abort_contract")
            prev_en = en;
        end
    end

    // Cover: counted beats and errors, reported at the end.
    int n_beats = 0, n_errs = 0;
    always @(posedge clk) if (!reset && est == E_DONE) begin
        if (e_err == 2'd0) n_beats++;
        else               n_errs++;
    end
    final if (n_beats + n_errs > 0)
        $display("COVER dma: beats=%0d errors=%0d busy0_reads=%0d", n_beats, n_errs, n_idle_reads);
    `undef DMA_FAIL
endmodule

bind cpu_pipeline_top porta_sva #(.AW (TCM_AW)) u_porta_sva (
    .clk (clk_core), .reset (rst_sys), .cpu_wants (cpu_wants_tcm), .ex_advance (ex_advance),
    .ex_kill (ex_kill), .cpu_we (cpu_tcm_we), .dma_req (dma_tcm_req), .dma_gnt (dma_tcm_gnt),
    .dma_we (dma_tcm_we), .cpu_stall_dma (cpu_stall_dma), .dma_addr (dma_tcm_addr),
    .addra (tcm_addra), .addrb (tcm_addrb), .wea (tcm_wea), .max_burst (dma_max_burst),
    .is_mac_ex (is_mac_ex), .ex_hold (ex_hold), .mem_redirect (mem_redirect),
    .id_ex_valid (id_ex_valid), .id_ex_pc (id_ex_pc)
);

bind apb_dma dma_engine_sva #(.NCH (NCH), .CW (CW), .AW (TCM_AW)) u_dma_sva (
    .clk (clk), .reset (reset), .est (est), .e_ch (e_ch), .e_err (e_err), .e_dst_tcm (e_dst_tcm),
    .tcm_req (tcm_req), .tcm_we (tcm_we), .tcm_gnt (tcm_gnt), .tcm_addr (tcm_addr),
    .tcm_wdata (tcm_wdata), .bus_req (bus_req), .bus_write (bus_write),
    .bus_rsp_done (bus_rsp_done), .bus_rsp_err (bus_rsp_err), .bus_addr (bus_addr),
    .bus_wdata (bus_wdata), .rem (rem), .flags (flags), .en (en),
    .psel (psel), .penable (penable), .pwrite (pwrite), .paddr (paddr), .prdata (prdata)
);
