// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// tb_porta — unit test of tcm_porta_arb (TCM port-A owner, CPU vs DMA).
// In the SoC the DMA engine requests port A for single cycles with gaps
// (read, capture, write, update), so the CPU is never stalled two cycles in
// a row and MAX_BURST is never reached there. This test drives the rule
// directly: DMA requests held until granted and re-raised back to back,
// random CPU load/store presence, random MAX_BURST 1..15. Checked every
// cycle against a reference model: owner, stall, port mux (write enable,
// address, data), the CPU stall bound (<= MAX_BURST in a row) and the DMA
// wait bound (<= 1 cycle in a row).
// Output ends with: RESULT PASS|FAIL test=porta cycles=<n> checks=<n>
// ============================================================================
`timescale 1ns/1ps

module tb_porta;

    localparam int AW = 10;
    logic   clk = 1'b0, reset = 1'b1;
    always #5 clk = ~clk;
    int     errors = 0, checks = 0, cpu_turns = 0, stall_runs_max = 0;
    longint cycles = 0;

    task automatic check(input bit cond, input string what);
        checks++;
        if (!cond) begin
            errors++;
            if (errors <= 20) $display("CHECK FAIL: %s t=%0t", what, $time);
        end
    endtask

    logic          cpu_wants = 1'b0, dma_req = 1'b0, dma_we = 1'b0, cpu_store = 1'b0;
    logic [AW-1:0] cpu_addr = '0, dma_addr = '0;
    logic [31:0]   cpu_wdata = '0, dma_wdata = '0;
    logic [3:0]    cpu_be = 4'hF, max_burst = 4'd4, cpu_we;
    logic          dma_gnt, cpu_stall_dma;
    logic [3:0]    wea;
    logic [AW-1:0] addra;
    logic [31:0]   dina;

    // The core's store enable is gated by ex_advance (no write while held).
    assign cpu_we = (cpu_wants & cpu_store & ~cpu_stall_dma) ? cpu_be : 4'b0000;

    tcm_porta_arb #(.AW (AW)) dut (
        .clk (clk), .reset (reset),
        .cpu_wants (cpu_wants), .cpu_we (cpu_we), .cpu_addr (cpu_addr), .cpu_wdata (cpu_wdata),
        .dma_req (dma_req), .dma_we (dma_we), .dma_addr (dma_addr), .dma_wdata (dma_wdata),
        .max_burst (max_burst), .dma_gnt (dma_gnt), .cpu_stall_dma (cpu_stall_dma),
        .wea (wea), .addra (addra), .dina (dina)
    );

    // ---- reference model and checks (sampled at the edge) ----
    int  streak_m = 0, stall_run = 0, wait_run = 0;
    logic exp_gnt;
    always @(posedge clk) if (!reset) begin
        cycles++;
        exp_gnt = dma_req & (~cpu_wants | (streak_m < max_burst));
        check(dma_gnt == exp_gnt, $sformatf("dma_gnt=%b exp=%b streak=%0d max=%0d", dma_gnt, exp_gnt, streak_m, max_burst));
        check(cpu_stall_dma == (exp_gnt & cpu_wants), "cpu_stall_dma");
        if (exp_gnt) check(wea == {4{dma_we}} && addra == dma_addr && dina == dma_wdata, "port A = DMA");
        else         check(wea == cpu_we && addra == cpu_addr && dina == cpu_wdata, "port A = CPU");
        if (dma_req && cpu_wants && !exp_gnt) cpu_turns++;
        streak_m  = (exp_gnt & cpu_wants) ? streak_m + 1 : 0;
        stall_run = cpu_stall_dma ? stall_run + 1 : 0;
        if (stall_run > stall_runs_max) stall_runs_max = stall_run;
        check(stall_run <= max_burst, $sformatf("CPU stalled %0d > MAX_BURST %0d in a row", stall_run, max_burst));
        wait_run  = (dma_req && !dma_gnt) ? wait_run + 1 : 0;
        check(wait_run <= 1, "DMA waits at most one cycle in a row");
    end

    // ---- stimulus (changes just after the edge) ----
    initial begin
        process::self().srandom(20261126);
        repeat (3) @(posedge clk);
        #1 reset = 1'b0;
        for (int phase = 0; phase < 6; phase++) begin
            // phase 0..1: CPU wants every cycle (load/store loop); 2..5: random
            for (int i = 0; i < 2000; i++) begin
                @(posedge clk);
                // DMA: hold a request until granted; re-raise back to back
                // (mostly), so long runs of requests exist
                if (!dma_req || dma_gnt) begin
                    dma_req   <= ($urandom_range(9) < 8);
                    dma_we    <= $urandom_range(1);
                    dma_addr  <= AW'($urandom());
                    dma_wdata <= $urandom();
                end
                // CPU: a held load/store stays while stalled
                if (!(cpu_wants && cpu_stall_dma)) begin
                    cpu_wants <= (phase < 2) ? 1'b1 : ($urandom_range(3) != 0);
                    cpu_store <= $urandom_range(1);
                    cpu_be    <= 4'($urandom_range(15)) | 4'b0001;
                    cpu_addr  <= AW'($urandom());
                    cpu_wdata <= $urandom();
                end
                if ($urandom_range(199) == 0) max_burst <= 4'($urandom_range(14) + 1);
            end
        end
        check(cpu_turns > 100, $sformatf("CPU turns seen (%0d)", cpu_turns));
        check(stall_runs_max >= 4, $sformatf("long stall runs seen (max %0d)", stall_runs_max));
        $display("TB: cpu_turns=%0d longest_stall_run=%0d", cpu_turns, stall_runs_max);
        $display("RESULT %s test=porta cycles=%0d checks=%0d", errors == 0 ? "PASS" : "FAIL", cycles, checks);
        $finish;
    end

endmodule
