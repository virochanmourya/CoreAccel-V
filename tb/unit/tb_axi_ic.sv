// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// tb_axi_ic — unit test of the 2-master interconnect: axi4_arb2 in front of
// axi4_demux, two TB masters, two TB slaves with random handshake latency
// and the demux's default slave (DECERR).
//
//   Phase 1: both masters issue random single-beat reads/writes to slave 0,
//            slave 1 and an unmapped address, one outstanding each, with
//            random gaps. Each master only uses addresses with bit 8 = its
//            index, so its reads check that responses come back to the
//            right master with the right data.
//   Phase 2: master 0 misbehaves: a second AW/W while its first B is still
//            pending (long B latency). The demux must not accept it before
//            that B (catches the injected fault "AW accepted while write busy").
//   Checked every cycle against a reference model of the arbitration rules:
//   the shared port carries only the granted master's request, the grant
//   is fixed from first presentation to the last response, round-robin on
//   contention, responses and READYs only to the owner, tmo_en as specified
//   (draining is driven at random; RREADY/BREADY too), at most one
//   transaction in flight on
//   the shared port, VALID held and payload stable until READY on it.
// Output ends with: RESULT PASS|FAIL test=axi_ic cycles=<n> checks=<n>
// ============================================================================
`timescale 1ns/1ps

module tb_axi_ic;

    logic   clk = 1'b0, reset = 1'b1;
    always #5 clk = ~clk;
    int     errors = 0, checks = 0;
    longint cycles = 0;

    task automatic check(input bit cond, input string what);
        checks++;
        if (!cond) begin
            errors++;
            if (errors <= 20) $display("CHECK FAIL: %s t=%0t", what, $time);
        end
    endtask

    // ---------------------------------------------------------------- nets
    logic [1:0]       awvalid = '0, wvalid = '0, arvalid = '0, bready = '1, rready = '1;
    logic [1:0][31:0] awaddr = '0, wdata = '0, araddr = '0;
    logic [1:0]       awready, wready, arready, bvalid, rvalid, rlast;
    logic [1:0][1:0]  bresp, rresp;
    logic [1:0][3:0]  bid, rid;
    logic [1:0][31:0] rdata;
    logic [1:0]       draining = '0, tmo_en;

    logic        m_awvalid, m_awready, m_wvalid, m_wready, m_wlast, m_bvalid, m_bready;
    logic        m_arvalid, m_arready, m_rvalid, m_rready, m_rlast;
    logic [31:0] m_awaddr, m_wdata, m_araddr, m_rdata;
    logic [7:0]  m_awlen, m_arlen;
    logic [2:0]  m_awsize, m_awprot, m_arsize, m_arprot;
    logic [1:0]  m_awburst, m_arburst, m_bresp, m_rresp;
    logic [3:0]  m_awid, m_wstrb, m_bid, m_arid, m_rid;

    localparam int NS = 2;
    logic [NS-1:0]       d_awvalid, d_awready, d_wvalid, d_wready, d_bvalid, d_bready;
    logic [NS-1:0]       d_arvalid, d_arready, d_rvalid, d_rready, d_rlast;
    logic [NS-1:0][1:0]  d_bresp, d_rresp;
    logic [NS-1:0][3:0]  d_bid, d_rid;
    logic [NS-1:0][31:0] d_rdata;
    logic [31:0]         d_awaddr, d_araddr, d_wdata;
    logic [7:0]          d_awlen, d_arlen;
    logic [2:0]          d_awsize, d_arsize, d_awprot, d_arprot;
    logic [1:0]          d_awburst, d_arburst;
    logic [3:0]          d_awid, d_arid, d_wstrb;
    logic                d_wlast;

    axi4_arb2 dut_arb (
        .clk (clk), .reset (reset),
        .s_awvalid (awvalid), .s_awready (awready), .s_awaddr (awaddr),
        .s_awlen ('0), .s_awsize ({2{3'd2}}), .s_awburst ({2{2'b01}}), .s_awprot ('0),
        .s_awid ({4'd1, 4'd0}),
        .s_wvalid (wvalid), .s_wready (wready), .s_wdata (wdata), .s_wstrb ({2{4'hF}}),
        .s_wlast (2'b11),
        .s_bvalid (bvalid), .s_bready (bready), .s_bresp (bresp), .s_bid (bid),
        .s_arvalid (arvalid), .s_arready (arready), .s_araddr (araddr),
        .s_arlen ('0), .s_arsize ({2{3'd2}}), .s_arburst ({2{2'b01}}), .s_arprot ('0),
        .s_arid ({4'd1, 4'd0}),
        .s_rvalid (rvalid), .s_rready (rready), .s_rdata (rdata), .s_rresp (rresp),
        .s_rlast (rlast), .s_rid (rid),
        .draining (draining), .tmo_en (tmo_en),
        .m_awvalid (m_awvalid), .m_awready (m_awready), .m_awaddr (m_awaddr), .m_awlen (m_awlen),
        .m_awsize (m_awsize), .m_awburst (m_awburst), .m_awprot (m_awprot), .m_awid (m_awid),
        .m_wvalid (m_wvalid), .m_wready (m_wready), .m_wdata (m_wdata), .m_wstrb (m_wstrb),
        .m_wlast (m_wlast),
        .m_bvalid (m_bvalid), .m_bready (m_bready), .m_bresp (m_bresp), .m_bid (m_bid),
        .m_arvalid (m_arvalid), .m_arready (m_arready), .m_araddr (m_araddr), .m_arlen (m_arlen),
        .m_arsize (m_arsize), .m_arburst (m_arburst), .m_arprot (m_arprot), .m_arid (m_arid),
        .m_rvalid (m_rvalid), .m_rready (m_rready), .m_rdata (m_rdata), .m_rresp (m_rresp),
        .m_rlast (m_rlast), .m_rid (m_rid)
    );

    axi4_demux #(
        .NS (NS), .NR (2),
        .REGION_BASE ({32'h0001_0000, 32'h0000_0000}),
        .REGION_MASK ({32'hFFFF_0000, 32'hFFFF_0000}),
        .REGION_SLV  ({8'd1, 8'd0})
    ) dut_dmx (
        .clk (clk), .reset (reset), .wait_inj (1'b0),
        .s_awvalid (m_awvalid), .s_awready (m_awready), .s_awaddr (m_awaddr), .s_awlen (m_awlen),
        .s_awsize (m_awsize), .s_awburst (m_awburst), .s_awprot (m_awprot), .s_awid (m_awid),
        .s_wvalid (m_wvalid), .s_wready (m_wready), .s_wdata (m_wdata), .s_wstrb (m_wstrb),
        .s_wlast (m_wlast),
        .s_bvalid (m_bvalid), .s_bready (m_bready), .s_bresp (m_bresp), .s_bid (m_bid),
        .s_arvalid (m_arvalid), .s_arready (m_arready), .s_araddr (m_araddr), .s_arlen (m_arlen),
        .s_arsize (m_arsize), .s_arburst (m_arburst), .s_arprot (m_arprot), .s_arid (m_arid),
        .s_rvalid (m_rvalid), .s_rready (m_rready), .s_rdata (m_rdata), .s_rresp (m_rresp),
        .s_rlast (m_rlast), .s_rid (m_rid),
        .m_awvalid (d_awvalid), .m_awready (d_awready), .m_awaddr (d_awaddr), .m_awlen (d_awlen),
        .m_awsize (d_awsize), .m_awburst (d_awburst), .m_awprot (d_awprot), .m_awid (d_awid),
        .m_wvalid (d_wvalid), .m_wready (d_wready), .m_wdata (d_wdata), .m_wstrb (d_wstrb),
        .m_wlast (d_wlast),
        .m_bvalid (d_bvalid), .m_bready (d_bready), .m_bresp (d_bresp), .m_bid (d_bid),
        .m_arvalid (d_arvalid), .m_arready (d_arready), .m_araddr (d_araddr), .m_arlen (d_arlen),
        .m_arsize (d_arsize), .m_arburst (d_arburst), .m_arprot (d_arprot), .m_arid (d_arid),
        .m_rvalid (d_rvalid), .m_rready (d_rready), .m_rdata (d_rdata), .m_rresp (d_rresp),
        .m_rlast (d_rlast), .m_rid (d_rid)
    );

    // ---------------------------------------------------------------- slaves
    // Word memories (shared by both masters, which use disjoint addresses),
    // random READY / response latency; slow_b stretches B (phase 2).
    logic [31:0] smem [NS][int];
    bit          slow_b = 1'b0;
    function automatic logic [31:0] init_word(int k, logic [31:0] a);
        return a ^ 32'h5A00_0000 ^ (k << 20);
    endfunction

    for (genvar k = 0; k < NS; k++) begin : g_slv
        logic        aw_got, w_got, ar_got;
        logic [31:0] aw_a, w_d, ar_a;
        int          bdly, rdly;
        always @(posedge clk) begin
            if (reset) begin
                d_awready[k] <= 1'b0; d_wready[k] <= 1'b0; d_arready[k] <= 1'b0;
                d_bvalid[k]  <= 1'b0; d_rvalid[k] <= 1'b0;
                aw_got <= 1'b0; w_got <= 1'b0; ar_got <= 1'b0; bdly <= 0; rdly <= 0;
            end else begin
                d_awready[k] <= ($urandom_range(2) != 0);
                d_wready[k]  <= ($urandom_range(2) != 0);
                d_arready[k] <= ($urandom_range(2) != 0);
                if (d_awvalid[k] && d_awready[k]) begin aw_got <= 1'b1; aw_a <= d_awaddr; end
                if (d_wvalid[k]  && d_wready[k])  begin w_got  <= 1'b1; w_d  <= d_wdata;  end
                if (aw_got && w_got && !d_bvalid[k]) begin
                    if (bdly == 0) bdly <= slow_b ? 30 : $urandom_range(4) + 1;
                    else if (bdly == 1) begin
                        d_bvalid[k] <= 1'b1;
                        smem[k][aw_a] = w_d;
                        bdly <= 0;
                    end else bdly <= bdly - 1;
                end
                if (d_bvalid[k] && d_bready[k]) begin
                    d_bvalid[k] <= 1'b0; aw_got <= 1'b0; w_got <= 1'b0;
                end
                if (d_arvalid[k] && d_arready[k]) begin ar_got <= 1'b1; ar_a <= d_araddr; rdly <= $urandom_range(4); end
                if (ar_got && !d_rvalid[k]) begin
                    if (rdly == 0) begin
                        d_rvalid[k] <= 1'b1;
                        d_rdata[k]  <= smem[k].exists(ar_a) ? smem[k][ar_a] : init_word(k, ar_a);
                    end else rdly <= rdly - 1;
                end
                if (d_rvalid[k] && d_rready[k]) begin d_rvalid[k] <= 1'b0; ar_got <= 1'b0; end
            end
        end
        assign d_bresp[k] = 2'b00;
        assign d_rresp[k] = 2'b00;
        assign d_bid[k]   = d_awid;
        assign d_rid[k]   = d_arid;
        assign d_rlast[k] = 1'b1;
    end

    // ---------------------------------------------------------------- masters
    // Master-side shadow of what each master wrote (its own address space).
    logic [31:0] shadow [2][logic [31:0]];

    function automatic logic [31:0] rand_addr(int i);
        int r = $urandom_range(9);
        logic [31:0] base = (r < 4) ? 32'h0000_0000 : (r < 8) ? 32'h0001_0000 : 32'h0040_0000;
        return base | (i << 8) | ($urandom_range(15) << 2);
    endfunction
    function automatic logic [31:0] exp_read(logic [31:0] a);
        int k = a[16];
        return shadow[a[8]].exists(a) ? shadow[a[8]][a] : init_word(k, a);
    endfunction

    task automatic do_write(int i, logic [31:0] a, logic [31:0] d);
        bit aw_done = 0, w_done = 0;
        #1;   // called at a clock edge: present right after it
        awvalid[i] = 1'b1; awaddr[i] = a; wvalid[i] = 1'b1; wdata[i] = d;
        while (!(aw_done && w_done)) begin
            @(posedge clk);
            if (awvalid[i] && awready[i]) aw_done = 1;
            if (wvalid[i]  && wready[i])  w_done  = 1;
            #1;
            if (aw_done) awvalid[i] = 1'b0;
            if (w_done)  wvalid[i]  = 1'b0;
        end
        do @(posedge clk); while (!(bvalid[i] && bready[i]));
        check(bresp[i] == ((a[22]) ? 2'b11 : 2'b00), $sformatf("m%0d write 0x%08h bresp=%0d", i, a, bresp[i]));
        check(bid[i] == 4'(i), $sformatf("m%0d write bid=%0d", i, bid[i]));
        if (!a[22]) shadow[i][a] = d;
    endtask

    task automatic do_read(int i, logic [31:0] a);
        #1;   // called at a clock edge: present right after it
        arvalid[i] = 1'b1; araddr[i] = a;
        do @(posedge clk); while (!arready[i]);
        #1 arvalid[i] = 1'b0;
        do @(posedge clk); while (!(rvalid[i] && rready[i]));
        if (a[22]) check(rresp[i] == 2'b11, $sformatf("m%0d read 0x%08h DECERR", i, a));
        else       check(rresp[i] == 2'b00 && rdata[i] == exp_read(a),
                         $sformatf("m%0d read 0x%08h got 0x%08h exp 0x%08h", i, a, rdata[i], exp_read(a)));
        check(rid[i] == 4'(i) && rlast[i], $sformatf("m%0d read rid=%0d", i, rid[i]));
    endtask

    task automatic master(int i, int n);
        for (int t = 0; t < n; t++) begin
            logic [31:0] a = rand_addr(i);
            repeat ($urandom_range(2)) @(posedge clk);
            if ($urandom_range(1)) do_write(i, a, $urandom());
            else                   do_read(i, a);
        end
    endtask

    // ---------------------------------------------------------------- reference model
    // Arbitration as specified: lock on presentation, RR on contention,
    // unlock at the final response handshake.
    logic       busy_m = 1'b0, owner_m = 1'b0, last_m = 1'b0;
    logic [1:0] req_m;
    logic       pick_m, gnt_m, rsp_last_m;
    int         inflight = 0;          // transactions accepted on the shared port, not answered
    int         rr_checks = 0, orphan_checks = 0;
    assign req_m      = arvalid | awvalid;
    assign pick_m     = (req_m[0] & req_m[1]) ? ~last_m : req_m[1];
    assign gnt_m      = busy_m ? owner_m : pick_m;
    assign rsp_last_m = (m_rvalid & m_rready & m_rlast) | (m_bvalid & m_bready);

    always @(posedge clk) if (!reset) begin
        logic exp_tmo0, exp_tmo1, orphan;
        cycles++;
        // request channels come from the model's grant
        if (m_arvalid) check(m_araddr == araddr[gnt_m] && arvalid[gnt_m], "shared AR from the granted master");
        if (m_awvalid) check(m_awaddr == awaddr[gnt_m] && awvalid[gnt_m], "shared AW from the granted master");
        if (m_wvalid)  check(m_wdata  == wdata[gnt_m]  && wvalid[gnt_m],  "shared W from the granted master");
        check(m_arvalid == arvalid[gnt_m] && m_awvalid == awvalid[gnt_m] && m_wvalid == wvalid[gnt_m],
              "granted master's VALIDs pass");
        check(arready[~gnt_m] == 1'b0 && awready[~gnt_m] == 1'b0 && wready[~gnt_m] == 1'b0,
              "no READY to the master without the grant");
        check(arready[gnt_m] == m_arready && awready[gnt_m] == m_awready && wready[gnt_m] == m_wready,
              "READYs to the granted master");
        // responses only to the owner
        check(rvalid == (busy_m ? (2'(m_rvalid) << owner_m) : 2'b00), "R VALID only to the owner");
        check(bvalid == (busy_m ? (2'(m_bvalid) << owner_m) : 2'b00), "B VALID only to the owner");
        check(m_rready == (busy_m & rready[owner_m]) && m_bready == (busy_m & bready[owner_m]),
              "R/B READY from the owner");
        // timeout enables
        orphan   = busy_m & draining[owner_m] & ~rsp_last_m;
        exp_tmo0 = (gnt_m == 1'b0) | (orphan & owner_m);
        exp_tmo1 = (gnt_m == 1'b1) | (orphan & ~owner_m);
        check(tmo_en == {exp_tmo1, exp_tmo0},
              $sformatf("tmo_en=%b exp=%b", tmo_en, {exp_tmo1, exp_tmo0}));
        if (orphan) orphan_checks++;
        // round-robin on contention
        if (!busy_m && req_m == 2'b11) begin
            rr_checks++;
            check(gnt_m == ~last_m, "round-robin");
        end
        // one transaction in flight on the shared port
        if (m_arvalid && m_arready) inflight++;
        if (m_awvalid && m_awready) inflight++;
        if (m_rvalid && m_rready && m_rlast) inflight--;
        if (m_bvalid && m_bready) inflight--;
        check(inflight <= 1, $sformatf("one transaction in flight (got %0d)", inflight));
        check(!$isunknown({m_awvalid, m_wvalid, m_arvalid, awready, wready, arready, bvalid, rvalid, tmo_en}),
              "no X");
        // model update
        if (!busy_m && req_m[gnt_m]) begin busy_m <= 1'b1; owner_m <= gnt_m; last_m <= gnt_m; end
        else if (busy_m && rsp_last_m) busy_m <= 1'b0;
    end

    // VALID held and payload stable until READY on the shared port
    logic        p_ar = 0, p_aw = 0, p_w = 0;
    logic [31:0] p_araddr, p_awaddr, p_wdata;
    always @(posedge clk) if (!reset) begin
        if (p_ar) check(m_arvalid && m_araddr == p_araddr, "shared AR held until ready");
        if (p_aw) check(m_awvalid && m_awaddr == p_awaddr, "shared AW held until ready");
        if (p_w)  check(m_wvalid  && m_wdata  == p_wdata,  "shared W held until ready");
        p_ar = m_arvalid & ~m_arready; p_araddr = m_araddr;
        p_aw = m_awvalid & ~m_awready; p_awaddr = m_awaddr;
        p_w  = m_wvalid  & ~m_wready;  p_wdata  = m_wdata;
    end

    // Masters' RREADY / BREADY: random (READYs must come from the owner)
    always @(posedge clk) begin
        #1;
        rready = 2'($urandom()) | 2'(slow_b ? 2'b11 : 2'b00);
        bready = 2'($urandom()) | 2'(slow_b ? 2'b11 : 2'b00);
    end

    // draining: random, so both tmo_en branches are exercised
    always @(posedge clk) if (!reset && $urandom_range(15) == 0) draining <= 2'($urandom());

    // ---------------------------------------------------------------- sequence
    initial begin
        process::self().srandom(20261126);
        repeat (4) @(posedge clk);
        #1 reset = 1'b0;
        @(posedge clk);

        // Phase 1: random concurrent traffic
        fork
            master(0, 400);
            master(1, 400);
        join

        // Phase 2: master 0 has a second write outstanding before its B
        draining = '0;
        slow_b   = 1'b1;
        begin
            int aw_hs = 0, b_hs = 0, early = 0;
            fork
                do_write(0, 32'h0000_0010, 32'hAAAA_0001);
                begin   // once the first AW and W have been accepted
                    #2;
                    wait (!awvalid[0] && !wvalid[0]);
                    repeat (2) @(posedge clk);
                    do_write(0, 32'h0000_0014, 32'hAAAA_0002);
                end
                begin
                    repeat (120) begin
                        @(posedge clk);
                        if (m_awvalid && m_awready) begin
                            aw_hs++;
                            if (b_hs < aw_hs - 1) early++;
                        end
                        if (m_bvalid && m_bready) b_hs++;
                    end
                end
            join
            check(aw_hs == 2 && b_hs == 2, $sformatf("phase 2: 2 AW, 2 B (got %0d, %0d)", aw_hs, b_hs));
            check(early == 0, "phase 2: second AW not accepted while the first write is busy");
        end
        slow_b = 1'b0;
        @(posedge clk);
        do_read(0, 32'h0000_0010);
        do_read(0, 32'h0000_0014);

        check(rr_checks > 20, $sformatf("contention seen (%0d)", rr_checks));
        check(orphan_checks > 20, $sformatf("orphan waits seen (%0d)", orphan_checks));
        repeat (5) @(posedge clk);
        $display("TB: rr_checks=%0d orphan_cycles=%0d", rr_checks, orphan_checks);
        $display("RESULT %s test=axi_ic cycles=%0d checks=%0d", errors == 0 ? "PASS" : "FAIL", cycles, checks);
        $finish;
    end

    initial begin
        #2_000_000;
        $display("RESULT FAIL test=axi_ic reason=timeout");
        $finish;
    end

endmodule
