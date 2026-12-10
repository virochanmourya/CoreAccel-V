// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Unit test: dbus_axi_master timeout gating (tmo_en)
// ============================================================================
// The contract (see dbus_axi_master.sv): the timeout counter counts only in
// cycles with tmo_en = 1 and restarts from 0 in any cycle with tmo_en = 0,
// both for the transaction in flight (BUSY) and for a new request waiting
// behind the master's own timed-out transaction (DRAIN). A timeout needs
// TIMEOUT consecutive enabled cycles. The arbiter drops tmo_en for single
// cycles (the cycle the other master's late response arrives), so the
// one-cycle gaps below are the case that matters in the SoC; the full SoC
// can't line such a gap up with the counter's last cycle deterministically.
//
// The TB drives tmo_en and a read slave that can withhold R (hang), and
// checks the cycle of every rsp_done against the contract:
//   S0  tmo_en = 0 for 3*TIMEOUT cycles (waiting behind a healthy master):
//       no timeout; then enabled: timeout TIMEOUT cycles later
//   S1  tmo_en = 1: timeout after TIMEOUT cycles; DRAIN until the late R,
//       which is discarded (no rsp_done)
//   S2  BUSY, a one-cycle tmo_en gap in the counter's last cycle: no
//       timeout then, TIMEOUT more enabled cycles needed
//   S3  DRAIN with a new request, same gap: the waiting request's error
//       comes TIMEOUT enabled cycles after the gap, not at it
//   S4  after the orphan drains, a normal read returns its own data
// Output ends with: RESULT PASS|FAIL test=dbus_tmo cycles=<n> checks=<n>
// ============================================================================
`timescale 1ns/1ps

module tb_dbus_tmo;
    localparam int TO = 16;

    logic clk = 1'b0, reset = 1'b1;
    always #5 clk = ~clk;
    int cyc = 0, errors = 0, checks = 0;
    always @(posedge clk) cyc <= cyc + 1;

    logic        tmo_en = 1'b1, req = 1'b0;
    logic        draining, rsp_done, rsp_err;
    logic [31:0] rsp_rdata;
    logic        awvalid, wvalid, bready, arvalid, rready, wlast;
    logic [31:0] awaddr, wdata, araddr;
    logic [7:0]  awlen, arlen;
    logic [2:0]  awsize, awprot, arsize, arprot;
    logic [1:0]  awburst, arburst;
    logic [3:0]  awid, wstrb, arid;
    logic        rvalid = 1'b0;
    logic [31:0] rdata = '0;

    dbus_axi_master #(.TIMEOUT (TO)) dut (
        .clk (clk), .reset (reset), .tmo_en (tmo_en), .draining (draining),
        .req (req), .req_write (1'b0), .req_addr (32'hC000_0010), .req_wdata ('0),
        .req_strb (4'hF), .req_size (3'd2),
        .rsp_done (rsp_done), .rsp_err (rsp_err), .rsp_rdata (rsp_rdata),
        .m_awvalid (awvalid), .m_awready (1'b1), .m_awaddr (awaddr), .m_awlen (awlen),
        .m_awsize (awsize), .m_awburst (awburst), .m_awprot (awprot), .m_awid (awid),
        .m_wvalid (wvalid), .m_wready (1'b1), .m_wdata (wdata), .m_wstrb (wstrb), .m_wlast (wlast),
        .m_bvalid (1'b0), .m_bready (bready), .m_bresp (2'b00), .m_bid (4'd0),
        .m_arvalid (arvalid), .m_arready (1'b1), .m_araddr (araddr), .m_arlen (arlen),
        .m_arsize (arsize), .m_arburst (arburst), .m_arprot (arprot), .m_arid (arid),
        .m_rvalid (rvalid), .m_rready (rready), .m_rdata (rdata), .m_rresp (2'b00),
        .m_rlast (1'b1), .m_rid (4'd0)
    );

    // Read slave: ARREADY = 1; one R per accepted AR, withheld while hung.
    // R data = 0x1000 + the AR's index, so a late (orphan) R is recognisable.
    logic hung = 1'b1;
    int   n_ar = 0, n_r = 0;
    always @(posedge clk) begin
        if (arvalid) n_ar <= n_ar + 1;          // ARREADY = 1: accepted now
        #1;
        rvalid = 1'b0;
        if (!hung && n_r < n_ar) begin
            rvalid = 1'b1;
            rdata  = 32'h1000 + n_r;
            n_r++;
        end
    end

    task automatic check(input string what, input logic ok);
        checks++;
        if (!ok) begin errors++; $display("FAIL %s (cycle %0d)", what, cyc); end
    endtask

    // Wait for the next rsp_done (sampled 1 ns after a rising edge) and
    // return the cycle it is seen in; give up after `limit` cycles.
    task automatic wait_rsp(input int limit, output int at);
        at = -1;
        for (int i = 0; i < limit; i++) begin
            @(posedge clk); #1;
            if (rsp_done) begin at = cyc; return; end
        end
    endtask

    // Drive tmo_en = 0 during one cycle, `k` cycles after the current one.
    task automatic gap_after(input int k);
        repeat (k) @(posedge clk);
        #1 tmo_en = 1'b0;
        @(posedge clk); #1 tmo_en = 1'b1;
    endtask

    int t0, at;
    initial begin
        repeat (3) @(posedge clk);
        #1 reset = 1'b0;
        @(posedge clk); #1;

        // ---- S0: waiting behind a healthy transaction never counts ----
        tmo_en = 1'b0; req = 1'b1; t0 = cyc;
        fork
            wait_rsp(3 * TO, at);
        join
        check("S0 no timeout while tmo_en = 0", at == -1);
        tmo_en = 1'b1; t0 = cyc;
        wait_rsp(4 * TO, at);
        check($sformatf("S0 timeout TO cycles after enable (got %0d)", at - t0), at - t0 == TO);
        check("S0 error", rsp_err);
        req = 1'b0;
        hung = 1'b0;                            // release: the orphan R drains
        wait_rsp(8, at);
        check("S0 orphan R not handed to the core", at == -1);
        check("S0 back to idle", !draining);
        hung = 1'b1;

        // ---- S1: a plain timeout, then DRAIN until the late response ----
        req = 1'b1; t0 = cyc;
        wait_rsp(4 * TO, at);
        check($sformatf("S1 timeout after TO + 1 cycles (got %0d)", at - t0), at - t0 == TO + 1);
        check("S1 error, rdata 0", rsp_err && rsp_rdata == '0);
        req = 1'b0;
        @(posedge clk); #1;
        check("S1 draining", draining);
        hung = 1'b0;
        wait_rsp(8, at);
        check("S1 orphan R not handed to the core", at == -1);
        check("S1 back to idle", !draining);
        hung = 1'b1;

        // ---- S2: BUSY, one-cycle gap in the counter's last cycle ----
        req = 1'b1; t0 = cyc;
        fork
            gap_after(TO);                      // tmo_en = 0 in BUSY cycle TO
            wait_rsp(6 * TO, at);
        join
        check($sformatf("S2 gap restarts the count: timeout at 2*TO + 1 (got %0d)", at - t0),
              at - t0 == 2 * TO + 1);
        req = 1'b0;

        // ---- S3: DRAIN, a new request waits behind the orphan ----
        @(posedge clk); #1;
        check("S3 draining", draining);
        req = 1'b1; t0 = cyc;
        fork
            gap_after(TO - 1);                  // tmo_en = 0 in waiting cycle TO
            wait_rsp(6 * TO, at);
        join
        check($sformatf("S3 gap restarts the count: error at 2*TO (got %0d)", at - t0),
              at - t0 == 2 * TO);
        check("S3 error", rsp_err);
        req = 1'b0;
        check("S3 request not issued", n_ar == 3);

        // ---- S4: drain the orphan, then a normal read gets its own data ----
        hung = 1'b0;
        wait_rsp(8, at);
        check("S4 orphan R not handed to the core", at == -1 && !draining);
        req = 1'b1;
        wait_rsp(8, at);
        check("S4 normal read completes", at != -1 && !rsp_err);
        check($sformatf("S4 own data (got %08h)", rsp_rdata), rsp_rdata == 32'h1003);
        req = 1'b0;

        repeat (2) @(posedge clk);
        $display("RESULT %s test=dbus_tmo cycles=%0d checks=%0d", errors == 0 ? "PASS" : "FAIL", cyc, checks);
        $finish;
    end

    initial begin
        #100000;
        $display("RESULT FAIL test=dbus_tmo cycles=%0d checks=%0d (watchdog)", cyc, checks);
        $finish;
    end
endmodule
