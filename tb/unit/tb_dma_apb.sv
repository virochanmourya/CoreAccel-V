// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Unit test: apb_dma abort contract (BUSY after clearing EN)
// ============================================================================
// Contract: after software clears a channel's EN, BUSY (global STATUS bit n
// and the channel's STATUS.BUSY) stays 1 until the beat in progress has
// finished, and once BUSY reads 0 the channel makes no further TCM port-A
// or bus request until it is started again. Software that polls BUSY and
// then reprograms the channel or reuses its buffers relies on this.
//
// In the SoC the DMA's beat holds the shared bus that the CPU's STATUS read
// needs, so a read can only land in the few bus-free cycles of a beat. Here
// the TB drives APB directly and its bus slave stretches every DMA access
// (LAT cycles), so BUSY is polled while the beat is still waiting:
//   A  bus -> TCM, EN cleared while the source read is outstanding
//   B  TCM -> bus, EN cleared while the destination write is outstanding
//   C  a new start after an abort runs from SRC/DST/COUNT again to TC
// Every APB read of global STATUS / channel STATUS is checked: BUSY must be
// 1 while the channel has a request outstanding, and after BUSY = 0 the
// channel must stay quiet until it is started again. The test also checks
// that BUSY was read as 1 after the EN clear (the window was exercised).
// Output ends with: RESULT PASS|FAIL test=dma_apb cycles=<n> checks=<n>
// ============================================================================
`timescale 1ns/1ps

module tb_dma_apb;
    localparam int LAT = 24;                    // bus slave latency (cycles)
    localparam logic [31:0] DMA = 32'h0;        // register offsets only
    localparam logic [31:0] CH0 = 32'h040, CH1 = 32'h080;
    localparam logic [31:0] SRC = 32'h00, DST = 32'h04, CNT = 32'h08, CTL = 32'h0C,
                            CST = 32'h10, REM = 32'h1C;

    logic clk = 1'b0, reset = 1'b1;
    always #5 clk = ~clk;
    int cyc = 0, errors = 0, checks = 0;
    always @(posedge clk) cyc <= cyc + 1;

    logic        psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    logic [31:0] paddr = '0, pwdata = '0, prdata;
    logic        pready, pslverr;
    logic        tcm_req, tcm_we, bus_req, bus_write, irq;
    logic [9:0]  tcm_addr;
    logic [31:0] tcm_wdata, bus_addr, bus_wdata;
    logic [31:0] tcm_rdata = '0, bus_rsp_rdata = '0;
    logic        bus_rsp_done = 1'b0;
    logic [3:0]  max_burst;

    apb_dma #(.NCH (2), .MAX_BURST (4), .TCM_BASE (32'h8000_0000), .TCM_AW (10)) dut (
        .clk (clk), .reset (reset),
        .psel (psel), .penable (penable), .pwrite (pwrite), .paddr (paddr), .pwdata (pwdata),
        .prdata (prdata), .pready (pready), .pslverr (pslverr),
        .req_lvl (4'b0), .req_pulse (2'b0),
        .tcm_req (tcm_req), .tcm_we (tcm_we), .tcm_addr (tcm_addr), .tcm_wdata (tcm_wdata),
        .tcm_gnt (tcm_req), .tcm_rdata (tcm_rdata),
        .bus_req (bus_req), .bus_write (bus_write), .bus_addr (bus_addr), .bus_wdata (bus_wdata),
        .bus_rsp_done (bus_rsp_done), .bus_rsp_err (1'b0), .bus_rsp_rdata (bus_rsp_rdata),
        .max_burst (max_burst), .irq (irq)
    );

    // ---- TCM: granted at once, read data the cycle after; a word array ----
    logic [31:0] tcm [1024];
    int          n_tcm_wr = 0;
    always @(posedge clk) begin
        if (tcm_req && tcm_we) begin tcm[tcm_addr] <= tcm_wdata; n_tcm_wr <= n_tcm_wr + 1; end
        tcm_rdata <= tcm[tcm_addr];
    end

    // ---- Bus slave: answers each request LAT cycles after it appears ----
    // (bus_rsp_done is a one-cycle pulse; the engine drops bus_req after it)
    int          wait_n = 0, n_bus_wr = 0;
    logic [31:0] bus_last_wdata = '0;
    always @(posedge clk) begin
        bus_rsp_done <= 1'b0;
        if (bus_req && !bus_rsp_done) begin
            if (wait_n == LAT) begin
                bus_rsp_done  <= 1'b1;
                bus_rsp_rdata <= bus_addr ^ 32'h5A5A_0000;
                if (bus_write) begin n_bus_wr <= n_bus_wr + 1; bus_last_wdata <= bus_wdata; end
                wait_n <= 0;
            end else wait_n <= wait_n + 1;
        end
    end

    task automatic check(input string what, input logic ok);
        checks++;
        if (!ok) begin errors++; $display("FAIL %s (cycle %0d)", what, cyc); end
    endtask

    // ---- APB master (SETUP, ACCESS; PREADY is always 1) ----
    task automatic apb_wr(input logic [31:0] a, input logic [31:0] d);
        @(posedge clk); #1 psel = 1'b1; pwrite = 1'b1; paddr = a; pwdata = d;
        @(posedge clk); #1 penable = 1'b1;
        @(posedge clk); #1 psel = 1'b0; penable = 1'b0;
    endtask
    task automatic apb_rd(input logic [31:0] a, output logic [31:0] d);
        @(posedge clk); #1 psel = 1'b1; pwrite = 1'b0; paddr = a;
        @(posedge clk); #1 penable = 1'b1;
        @(posedge clk); d = prdata; #1 psel = 1'b0; penable = 1'b0;
    endtask

    // ---- Contract monitor on every APB read of a BUSY bit ----
    logic [1:0] quiet = '0, en_q = '0;
    always @(posedge clk) if (!reset) begin
        for (int n = 0; n < 2; n++) begin
            logic busy_rd, is_rd;
            is_rd = 1'b0;
            if (psel && penable && !pwrite) begin
                if (paddr[11:0] == 12'h004) begin is_rd = 1'b1; busy_rd = prdata[n]; end
                if (paddr[11:0] == 12'(32'h040 * (n + 1) + 32'h10)) begin is_rd = 1'b1; busy_rd = prdata[4]; end
            end
            if (dut.en[n] && !en_q[n]) quiet[n] = 1'b0;                  // started again
            if (is_rd) begin
                checks++;
                if (!busy_rd && dut.e_ch == 1'(n) && (tcm_req || bus_req)) begin
                    errors++; $display("FAIL ch%0d BUSY read 0 with a request outstanding (cycle %0d)", n, cyc);
                end
                if (!busy_rd) quiet[n] = 1'b1;
            end
            if (quiet[n] && dut.e_ch == 1'(n) && (tcm_req || bus_req)) begin
                errors++; $display("FAIL ch%0d request after BUSY read 0 (cycle %0d)", n, cyc);
                quiet[n] = 1'b0;
            end
        end
        en_q = dut.en;
    end

    // Clear EN once the channel's bus request has been waiting `k` cycles,
    // then poll global STATUS and channel STATUS (alternately) until both
    // read BUSY = 0; count the reads that returned BUSY = 1.
    task automatic abort_and_poll(input int n, input logic [31:0] ch, input logic [31:0] ctl,
                                  output int busy1_glob, output int busy1_ch);
        logic [31:0] d;
        logic        gb, cb;
        while (!bus_req) @(posedge clk);
        repeat (4) @(posedge clk);
        apb_wr(ch + CTL, ctl & ~32'h1);                 // EN = 0
        busy1_glob = 0; busy1_ch = 0; gb = 1'b1; cb = 1'b1;
        for (int i = 0; i < 200 && (gb || cb); i++) begin
            apb_rd(DMA + 32'h004, d); gb = d[n];   if (gb) busy1_glob++;
            apb_rd(ch + CST, d);      cb = d[4];   if (cb) busy1_ch++;
        end
        check($sformatf("ch%0d BUSY falls after the abort", n), !gb && !cb);
    endtask

    logic [31:0] d;
    int bg, bc, wr0, rem_a;
    initial begin
        for (int i = 0; i < 1024; i++) tcm[i] = 32'h1000_0000 + i;
        repeat (3) @(posedge clk);
        #1 reset = 1'b0;
        apb_wr(DMA + 32'h000, 32'h0000_0401);           // GEN, MAX_BURST 4

        // ---- A: bus -> TCM, abort while a source read is outstanding ----
        apb_wr(CH0 + SRC, 32'hC000_0100);
        apb_wr(CH0 + DST, 32'h8000_0200);               // TCM word 0x80
        apb_wr(CH0 + CNT, 32'd8);
        apb_wr(CH0 + CTL, 32'h7);                       // EN, SINC, DINC
        while (n_tcm_wr < 2) @(posedge clk);            // two beats done
        abort_and_poll(0, CH0, 32'h7, bg, bc);
        check($sformatf("A global BUSY read 1 after EN clear (%0d reads)", bg), bg > 0);
        check($sformatf("A channel BUSY read 1 after EN clear (%0d reads)", bc), bc > 0);
        wr0 = n_tcm_wr;
        apb_rd(CH0 + REM, d); rem_a = d;
        check($sformatf("A REMAINING = 8 - words written (%0d, %0d)", rem_a, wr0), rem_a == 8 - wr0);
        repeat (3 * LAT) @(posedge clk);
        check("A no write after BUSY 0", n_tcm_wr == wr0);
        apb_rd(CH0 + CST, d);
        check($sformatf("A STATUS: no TC, no ERR (%08h)", d), d[2:1] == 2'b00);
        for (int i = 0; i < wr0; i++)
            check($sformatf("A word %0d", i), tcm[10'h80 + i] == ((32'hC000_0100 + 4 * i) ^ 32'h5A5A_0000));

        // ---- B: TCM -> bus, abort while a destination write is outstanding ----
        apb_wr(CH1 + SRC, 32'h8000_0000);               // TCM word 0
        apb_wr(CH1 + DST, 32'hC000_0300);
        apb_wr(CH1 + CNT, 32'd8);
        apb_wr(CH1 + CTL, 32'h7);
        while (n_bus_wr < 1) @(posedge clk);
        abort_and_poll(1, CH1, 32'h7, bg, bc);
        check($sformatf("B global BUSY read 1 after EN clear (%0d reads)", bg), bg > 0);
        check($sformatf("B channel BUSY read 1 after EN clear (%0d reads)", bc), bc > 0);
        wr0 = n_bus_wr;
        apb_rd(CH1 + REM, d);
        check($sformatf("B REMAINING = 8 - words written (%0d, %0d)", d, wr0), d == 8 - wr0);
        check($sformatf("B last word written (%08h)", bus_last_wdata),
              bus_last_wdata == 32'h1000_0000 + wr0 - 1);
        repeat (3 * LAT) @(posedge clk);
        check("B no write after BUSY 0", n_bus_wr == wr0);

        // ---- C: a new start after the abort runs SRC/DST/COUNT again ----
        apb_wr(CH0 + CNT, 32'd3);
        apb_wr(CH0 + CTL, 32'h7);
        wr0 = n_tcm_wr;
        for (int i = 0; i < 100; i++) begin
            apb_rd(CH0 + CST, d);
            if (d[1]) break;                             // TC
        end
        check($sformatf("C TC, not busy (%08h)", d), d[1] && !d[4]);
        check("C three words", n_tcm_wr == wr0 + 3);
        for (int i = 0; i < 3; i++)
            check($sformatf("C word %0d", i), tcm[10'h80 + i] == ((32'hC000_0100 + 4 * i) ^ 32'h5A5A_0000));

        repeat (2) @(posedge clk);
        $display("RESULT %s test=dma_apb cycles=%0d checks=%0d", errors == 0 ? "PASS" : "FAIL", cyc, checks);
        $finish;
    end

    initial begin
        #500000;
        $display("RESULT FAIL test=dma_apb cycles=%0d checks=%0d (watchdog)", cyc, checks);
        $finish;
    end
endmodule
