// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Module      : axi4_arb2
// File        : axi4_arb2.sv
// Description : 2:1 AXI4 arbiter in front of the 1:N demux (the "2-master
//               interconnect": a shared bus, not a crossbar).
//                 M0 = CPU data port, M1 = DMA.
//
//   - One transaction in flight in total. A master's AR or AW locks the
//     bus to it from the first cycle it is presented downstream (a VALID
//     that has been shown may not be withdrawn) until its last R beat or
//     its B response has been handed back.
//   - Round-robin: when both request in the same cycle, the one that was
//     not granted last wins; one transaction each.
//   - The grant comes from flops only (the masters' VALIDs, which are flops
//     in dbus_axi_master, and busy/owner/last here). With M1 idle the grant
//     is M0 in every cycle: no added cycle for the CPU, only a mux level.
//   - Responses are routed by the registered owner; AXI IDs pass through
//     and are not used for routing.
//   - Timeout enables (tmo_en): a master's bus timeout counts while it owns
//     the bus, or while it waits behind the other master's transaction that
//     has already timed out (draining: a wedged slave). In the cycle that
//     orphan's response arrives the enable drops for one cycle, so the
//     waiting master starts its own access with a fresh count. A healthy
//     transaction of the other master never makes a master count.
//   Kept in its own module so a later per-slave interconnect can replace it.
// ============================================================================

module axi4_arb2 (
    input  logic              clk,
    input  logic              reset,

    // ---- Upstream: two masters (index 0 = CPU, 1 = DMA) ----
    input  logic [1:0]        s_awvalid,
    output logic [1:0]        s_awready,
    input  logic [1:0][31:0]  s_awaddr,
    input  logic [1:0][7:0]   s_awlen,
    input  logic [1:0][2:0]   s_awsize,
    input  logic [1:0][1:0]   s_awburst,
    input  logic [1:0][2:0]   s_awprot,
    input  logic [1:0][3:0]   s_awid,
    input  logic [1:0]        s_wvalid,
    output logic [1:0]        s_wready,
    input  logic [1:0][31:0]  s_wdata,
    input  logic [1:0][3:0]   s_wstrb,
    input  logic [1:0]        s_wlast,
    output logic [1:0]        s_bvalid,
    input  logic [1:0]        s_bready,
    output logic [1:0][1:0]   s_bresp,
    output logic [1:0][3:0]   s_bid,
    input  logic [1:0]        s_arvalid,
    output logic [1:0]        s_arready,
    input  logic [1:0][31:0]  s_araddr,
    input  logic [1:0][7:0]   s_arlen,
    input  logic [1:0][2:0]   s_arsize,
    input  logic [1:0][1:0]   s_arburst,
    input  logic [1:0][2:0]   s_arprot,
    input  logic [1:0][3:0]   s_arid,
    output logic [1:0]        s_rvalid,
    input  logic [1:0]        s_rready,
    output logic [1:0][31:0]  s_rdata,
    output logic [1:0][1:0]   s_rresp,
    output logic [1:0]        s_rlast,
    output logic [1:0][3:0]   s_rid,

    // ---- Timeout control for the masters ----
    input  logic [1:0]        draining,     // master i is draining a timed-out transaction
    output logic [1:0]        tmo_en,       // master i's timeout counter may count

    // ---- Downstream: the shared port (to axi4_demux) ----
    output logic              m_awvalid,
    input  logic              m_awready,
    output logic [31:0]       m_awaddr,
    output logic [7:0]        m_awlen,
    output logic [2:0]        m_awsize,
    output logic [1:0]        m_awburst,
    output logic [2:0]        m_awprot,
    output logic [3:0]        m_awid,
    output logic              m_wvalid,
    input  logic              m_wready,
    output logic [31:0]       m_wdata,
    output logic [3:0]        m_wstrb,
    output logic              m_wlast,
    input  logic              m_bvalid,
    output logic              m_bready,
    input  logic [1:0]        m_bresp,
    input  logic [3:0]        m_bid,
    output logic              m_arvalid,
    input  logic              m_arready,
    output logic [31:0]       m_araddr,
    output logic [7:0]        m_arlen,
    output logic [2:0]        m_arsize,
    output logic [1:0]        m_arburst,
    output logic [2:0]        m_arprot,
    output logic [3:0]        m_arid,
    input  logic              m_rvalid,
    output logic              m_rready,
    input  logic [31:0]       m_rdata,
    input  logic [1:0]        m_rresp,
    input  logic              m_rlast,
    input  logic [3:0]        m_rid
);

    logic       busy_q;      // a transaction is locked to owner_q
    logic       owner_q;     // its master
    logic       last_q;      // master granted last (round-robin)
    logic [1:0] req;         // master i presents an AR or AW
    logic       pick;        // winner when the bus is free
    logic       gnt;         // master whose request channels reach the shared port
    logic       lock;        // the granted master's request is shown this cycle
    logic       rsp_last;    // the locked transaction's final response handshake

    assign req      = s_arvalid | s_awvalid;
    assign pick     = (req[0] & req[1]) ? ~last_q : req[1];
    assign gnt      = busy_q ? owner_q : pick;
    assign lock     = ~busy_q & req[gnt];
    assign rsp_last = (m_rvalid & m_rready & m_rlast) | (m_bvalid & m_bready);

    always_ff @(posedge clk) begin
        if (reset) begin
            busy_q  <= 1'b0;
            owner_q <= 1'b0;
            last_q  <= 1'b0;
        end else if (lock) begin
            busy_q  <= 1'b1;
            owner_q <= gnt;
            last_q  <= gnt;
        end else if (busy_q && rsp_last) begin
            busy_q  <= 1'b0;
        end
    end

    // ---- Request channels: the granted master's, payload and VALID ----
    assign m_awvalid = s_awvalid[gnt];
    assign m_awaddr  = s_awaddr[gnt];
    assign m_awlen   = s_awlen[gnt];
    assign m_awsize  = s_awsize[gnt];
    assign m_awburst = s_awburst[gnt];
    assign m_awprot  = s_awprot[gnt];
    assign m_awid    = s_awid[gnt];
    assign m_wvalid  = s_wvalid[gnt];
    assign m_wdata   = s_wdata[gnt];
    assign m_wstrb   = s_wstrb[gnt];
    assign m_wlast   = s_wlast[gnt];
    assign m_arvalid = s_arvalid[gnt];
    assign m_araddr  = s_araddr[gnt];
    assign m_arlen   = s_arlen[gnt];
    assign m_arsize  = s_arsize[gnt];
    assign m_arburst = s_arburst[gnt];
    assign m_arprot  = s_arprot[gnt];
    assign m_arid    = s_arid[gnt];

    always_comb begin
        s_awready = '0;
        s_wready  = '0;
        s_arready = '0;
        s_awready[gnt] = m_awready;
        s_wready[gnt]  = m_wready;
        s_arready[gnt] = m_arready;
    end

    // ---- Response channels: to the registered owner only ----
    always_comb begin
        s_bvalid = '0;
        s_rvalid = '0;
        s_bvalid[owner_q] = busy_q & m_bvalid;
        s_rvalid[owner_q] = busy_q & m_rvalid;
        for (int i = 0; i < 2; i++) begin
            s_bresp[i] = m_bresp;
            s_bid[i]   = m_bid;
            s_rdata[i] = m_rdata;
            s_rresp[i] = m_rresp;
            s_rlast[i] = m_rlast;
            s_rid[i]   = m_rid;
        end
    end
    assign m_bready = busy_q & s_bready[owner_q];
    assign m_rready = busy_q & s_rready[owner_q];

    // ---- Timeout enables ----
    // Master i counts while it is granted, or while it waits behind the
    // other master's timed-out transaction (except in the cycle that
    // transaction's late response arrives: fresh count for its own access).
    logic orphan_wait;
    assign orphan_wait = busy_q & draining[owner_q] & ~rsp_last;
    assign tmo_en[0] = (gnt == 1'b0) | (orphan_wait & (owner_q == 1'b1));
    assign tmo_en[1] = (gnt == 1'b1) | (orphan_wait & (owner_q == 1'b0));

endmodule
