// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Module      : apb_dma
// File        : apb_dma.sv
// Description : DMA controller: NCH channels, one shared beat engine,
//               APB4 register block (slot 6, 0xC000_6000).
//
//   Transfers: 32-bit words, word-aligned addresses. Each beat reads the
//   source, then writes the destination (not pipelined). An address in the
//   TCM goes to TCM port A (tcm_* request, shared with the CPU through
//   tcm_porta_arb), anything else to the DMA's AXI master (bus_* request,
//   same interface as the core's dbus_axi_master). Channels take turns per
//   beat (round-robin among the ready ones).
//
//   Registers (unmapped offsets: PSLVERR; writes to read-only fields ignored)
//     0x000 CTRL    [0] GEN global enable, [11:8] MAX_BURST (TCM port A:
//                   max consecutive CPU stall cycles, 1..15, a 0 writes 1)
//     0x004 STATUS  R [NCH-1:0] channel busy, [16+NCH-1:16] channel irq pending
//     0x008 ID      R [7:0] NCH, [15:8] revision 1, [31:16] 0x444D
//   Channel n at 0x040 + 0x40*n:
//     +0x00 SRC        RW  source address
//     +0x04 DST        RW  destination address
//     +0x08 COUNT      RW  [15:0] words per transfer
//     +0x0C CTRL       RW  [0] EN, [1] SRC_INC, [2] DST_INC, [3] CIRC,
//                          [7:4] REQSEL, [8] IE_HT, [9] IE_TC, [10] IE_ERR,
//                          [11] IE_OVR, [13:12] SIZE (reserved, reads 0)
//     +0x10 STATUS     [0] HT, [1] TC, [2] ERR, [3] OVR: sticky, W1C (an
//                      event wins over a clear in the same cycle);
//                      R [4] BUSY, [5] PEND, [9:8] ERRSRC (1 config,
//                      2 source access, 3 destination access)
//     +0x14 CUR_SRC    R   next source address
//     +0x18 CUR_DST    R   next destination address
//     +0x1C REMAINING  R   [15:0] words left
//     +0x20 ERR_ADDR   R   address of the last error (0: COUNT / REQSEL)
//
//   Start: a CTRL write with EN = 1 to a channel that is not busy loads
//   CUR_SRC / CUR_DST / REMAINING from SRC / DST / COUNT. A config error
//   (SRC or DST not word-aligned, COUNT = 0, REQSEL reserved) sets ERR
//   instead and EN stays 0. Clearing EN stops the channel after the beat
//   in progress (which completes and is counted). Software restarts a
//   channel only after STATUS.BUSY reads 0.
//   REQSEL (trigger): 0 free-run (memory to memory); level requests 1 SPI
//   RX not empty, 2 SPI TX not full, 3 UART0 RX not empty, 4 UART0 TX not
//   full, sampled (registered) only while the engine is idle and not in the
//   cycle right after the channel's own beat, so one FIFO entry is never
//   moved twice; pulse requests 5 timer 0 match, 6 timer 1 match set PEND,
//   and a pulse while PEND is already set raises OVR (a lost sample).
//   After the destination write has completed (TCM write done or AXI B
//   received): REMAINING - 1, CUR_* + 4 if *_INC, HT when REMAINING
//   reaches COUNT / 2, TC when it reaches 0. At TC a circular channel
//   reloads CUR_* / REMAINING from SRC / DST / COUNT (checked again) and
//   keeps running; otherwise EN clears.
//   An error response (or bus timeout) on either side: ERR, ERRSRC,
//   ERR_ADDR = the failing address, EN clears; the beat is not counted.
//   irq = OR over channels of (STATUS[3:0] & CTRL[11:8]), a level (PLIC 6).
// ============================================================================

module apb_dma #(
    parameter int          NCH       = 2,
    parameter int          MAX_BURST = 4,
    parameter logic [31:0] TCM_BASE  = 32'h8000_0000,
    parameter int          TCM_AW    = 10          // TCM word-address bits
)(
    input  logic              clk,
    input  logic              reset,

    // ---- APB4 slave ----
    input  logic              psel,
    input  logic              penable,
    input  logic              pwrite,
    input  logic [31:0]       paddr,
    input  logic [31:0]       pwdata,
    output logic [31:0]       prdata,
    output logic              pready,
    output logic              pslverr,

    // ---- Peripheral requests ----
    input  logic [3:0]        req_lvl,     // REQSEL 1..4 (levels)
    input  logic [1:0]        req_pulse,   // REQSEL 5..6 (1-cycle pulses)

    // ---- TCM port A request (flops; tcm_porta_arb) ----
    output logic              tcm_req,
    output logic              tcm_we,
    output logic [TCM_AW-1:0] tcm_addr,
    output logic [31:0]       tcm_wdata,
    input  logic              tcm_gnt,
    input  logic [31:0]       tcm_rdata,   // valid the cycle after a granted read

    // ---- Bus request (flops; dbus_axi_master interface) ----
    output logic              bus_req,
    output logic              bus_write,
    output logic [31:0]       bus_addr,
    output logic [31:0]       bus_wdata,
    input  logic              bus_rsp_done,
    input  logic              bus_rsp_err,
    input  logic [31:0]       bus_rsp_rdata,

    output logic [3:0]        max_burst,
    output logic              irq
);

    localparam int CW = (NCH > 1) ? $clog2(NCH) : 1;

    initial begin
        if (NCH < 1 || NCH > 8 || MAX_BURST < 1 || MAX_BURST > 15)
            $error("apb_dma: parameter out of range");
    end

    // ------------------------------------------------------------ APB decode
    logic       access, wr, hit, glob;
    logic [5:0] blk;
    logic [3:0] wd;
    logic [CW-1:0] wch;                 // channel addressed by the access

    assign access  = psel & penable;
    assign wr      = access & pwrite;
    assign blk     = paddr[11:6];
    assign wd      = paddr[5:2];
    assign glob    = (blk == 6'd0);
    assign wch     = CW'(blk - 6'd1);
    assign hit     = glob ? (wd <= 4'd2) : ((blk <= 6'(NCH)) & (wd <= 4'd8));
    assign pready  = 1'b1;
    assign pslverr = ~hit;

    // ------------------------------------------------------------ global
    logic gen;
    always_ff @(posedge clk) begin
        if (reset) begin
            gen       <= 1'b0;
            max_burst <= 4'(MAX_BURST);
        end else if (wr && hit && glob && wd == 4'd0) begin
            gen       <= pwdata[0];
            max_burst <= (pwdata[11:8] == 4'd0) ? 4'd1 : pwdata[11:8];
        end
    end

    // Registered requests (levels sampled from these; pulses stay 1 cycle).
    logic [3:0] lvl_q;
    logic [1:0] pulse_q;
    always_ff @(posedge clk) begin
        if (reset) begin
            lvl_q   <= '0;
            pulse_q <= '0;
        end else begin
            lvl_q   <= req_lvl;
            pulse_q <= req_pulse;
        end
    end

    // ------------------------------------------------------------ engine state
    typedef enum logic [2:0] { E_IDLE, E_RD, E_RDT, E_WR, E_DONE } estate_t;
    estate_t       est;
    logic [CW-1:0] e_ch, last_ch;
    logic [31:0]   e_src, e_dst;        // beat addresses (latched at pick)
    logic          e_src_tcm, e_dst_tcm;
    logic [1:0]    e_err;               // 0 none, 2 source, 3 destination
    logic [31:0]   addr_q, wdata_q;

    // ------------------------------------------------------------ channels
    logic [31:0] src_q   [NCH];
    logic [31:0] dst_q   [NCH];
    logic [15:0] cnt_q   [NCH];
    logic [31:0] cur_src [NCH];
    logic [31:0] cur_dst [NCH];
    logic [15:0] rem     [NCH];
    logic [15:0] half    [NCH];
    logic [31:0] err_addr[NCH];
    logic [3:0]  reqsel  [NCH];
    logic [3:0]  ie      [NCH];
    logic [3:0]  flags   [NCH];         // {OVR, ERR, TC, HT}
    logic [1:0]  errsrc  [NCH];
    logic [NCH-1:0] en, sinc, dinc, circ, pend, cool, inbeat, rdy, picked, irqp;

    function automatic logic is_tcm(input logic [31:TCM_AW+2] a_hi);
        return a_hi == TCM_BASE[31:TCM_AW+2];
    endfunction

    // Config check: 0 = ok; else ERR with this address (0 for COUNT / REQSEL)
    function automatic logic cfg_bad(input logic [1:0] s_lo, input logic [1:0] d_lo,
                                     input logic [15:0] c, input logic [3:0] rs);
        return (s_lo != 2'b00) | (d_lo != 2'b00) | (c == 16'd0) | (rs > 4'd6);
    endfunction
    function automatic logic [31:0] cfg_addr(input logic [31:0] s, input logic [31:0] d);
        return (s[1:0] != 2'b00) ? s : (d[1:0] != 2'b00) ? d : 32'd0;
    endfunction

    // Pick: the first ready channel after the last one served.
    logic          any_rdy;
    logic [CW-1:0] pick;
    always_comb begin
        any_rdy = 1'b0;
        pick    = '0;
        for (int k = 1; k <= NCH; k++) begin
            int c;
            c = int'(last_ch) + k;
            if (c >= NCH) c = c - NCH;
            if (!any_rdy && rdy[c]) begin
                any_rdy = 1'b1;
                pick    = CW'(c);
            end
        end
    end
    logic e_pick;
    assign e_pick = (est == E_IDLE) & any_rdy;

    for (genvar n = 0; n < NCH; n++) begin : g_ch
        logic       trig, lvl_sel, wsel, done_me;
        logic [3:0] set, clr;
        logic [15:0] rem_n;

        assign inbeat[n] = (est != E_IDLE) & (e_ch == CW'(n));
        assign lvl_sel   = (reqsel[n] >= 4'd1) & (reqsel[n] <= 4'd4);
        always_comb begin
            case (reqsel[n])
                4'd0:    trig = 1'b1;
                4'd1:    trig = lvl_q[0];
                4'd2:    trig = lvl_q[1];
                4'd3:    trig = lvl_q[2];
                4'd4:    trig = lvl_q[3];
                default: trig = pend[n];          // 5, 6 (others never start)
            endcase
        end
        assign rdy[n]    = gen & en[n] & trig & ~(lvl_sel & cool[n]) & (rem[n] != 16'd0);
        assign picked[n] = e_pick & (pick == CW'(n));
        assign done_me   = (est == E_DONE) & (e_ch == CW'(n));
        assign wsel      = wr & hit & ~glob & (wch == CW'(n));
        assign irqp[n]   = |(flags[n] & ie[n]);
        assign rem_n     = rem[n] - 16'd1;

        // Flag events (set) and W1C (clr); an event wins over a clear.
        logic pulse;
        assign pulse = en[n] & (((reqsel[n] == 4'd5) & pulse_q[0]) | ((reqsel[n] == 4'd6) & pulse_q[1]));
        logic start, start_bad, reload_bad;
        assign start      = wsel & (wd == 4'd3) & pwdata[0] & ~en[n] & ~inbeat[n];
        assign start_bad  = cfg_bad(src_q[n][1:0], dst_q[n][1:0], cnt_q[n], pwdata[7:4]);
        assign reload_bad = cfg_bad(src_q[n][1:0], dst_q[n][1:0], cnt_q[n], reqsel[n]);
        always_comb begin
            set = '0;
            if (start && start_bad) set[2] = 1'b1;
            if (pulse && pend[n] && !picked[n]) set[3] = 1'b1;
            if (done_me) begin
                if (e_err != 2'd0) set[2] = 1'b1;
                else begin
                    if (rem_n == half[n]) set[0] = 1'b1;
                    if (rem_n == 16'd0) begin
                        set[1] = 1'b1;
                        if (circ[n] && reload_bad) set[2] = 1'b1;
                    end
                end
            end
            clr = (wsel && wd == 4'd4) ? pwdata[3:0] : 4'b0000;
        end

        always_ff @(posedge clk) begin
            if (reset) begin
                src_q[n]    <= '0;
                dst_q[n]    <= '0;
                cnt_q[n]    <= '0;
                cur_src[n]  <= '0;
                cur_dst[n]  <= '0;
                rem[n]      <= '0;
                half[n]     <= '0;
                err_addr[n] <= '0;
                reqsel[n]   <= '0;
                ie[n]       <= '0;
                flags[n]    <= '0;
                errsrc[n]   <= '0;
                en[n]       <= 1'b0;
                sinc[n]     <= 1'b0;
                dinc[n]     <= 1'b0;
                circ[n]     <= 1'b0;
                pend[n]     <= 1'b0;
                cool[n]     <= 1'b0;
            end else begin
                flags[n] <= (flags[n] & ~clr) | set;
                cool[n]  <= done_me;
                pend[n]  <= (pend[n] & ~picked[n]) | pulse;

                // ---- register writes ----
                if (wsel && wd == 4'd0) src_q[n] <= pwdata;
                if (wsel && wd == 4'd1) dst_q[n] <= pwdata;
                if (wsel && wd == 4'd2) cnt_q[n] <= pwdata[15:0];
                if (wsel && wd == 4'd3) begin
                    sinc[n]   <= pwdata[1];
                    dinc[n]   <= pwdata[2];
                    circ[n]   <= pwdata[3];
                    reqsel[n] <= pwdata[7:4];
                    ie[n]     <= pwdata[11:8];
                    if (!pwdata[0]) en[n] <= 1'b0;          // stop after the current beat
                end
                if (start) begin
                    if (start_bad) begin
                        errsrc[n]   <= 2'd1;
                        err_addr[n] <= cfg_addr(src_q[n], dst_q[n]);
                    end else begin
                        en[n]      <= 1'b1;
                        cur_src[n] <= src_q[n];
                        cur_dst[n] <= dst_q[n];
                        rem[n]     <= cnt_q[n];
                        half[n]    <= cnt_q[n] >> 1;
                        pend[n]    <= 1'b0;
                    end
                end

                // ---- end of a beat (wins over a register write) ----
                if (done_me) begin
                    if (e_err != 2'd0) begin
                        en[n]       <= 1'b0;
                        errsrc[n]   <= e_err;
                        err_addr[n] <= (e_err == 2'd2) ? e_src : e_dst;
                    end else begin
                        rem[n] <= rem_n;
                        if (sinc[n]) cur_src[n] <= cur_src[n] + 32'd4;
                        if (dinc[n]) cur_dst[n] <= cur_dst[n] + 32'd4;
                        if (rem_n == 16'd0) begin
                            if (!circ[n]) begin
                                en[n] <= 1'b0;
                            end else if (reload_bad) begin
                                en[n]       <= 1'b0;
                                errsrc[n]   <= 2'd1;
                                err_addr[n] <= cfg_addr(src_q[n], dst_q[n]);
                            end else begin
                                cur_src[n] <= src_q[n];
                                cur_dst[n] <= dst_q[n];
                                rem[n]     <= cnt_q[n];
                                half[n]    <= cnt_q[n] >> 1;
                            end
                        end
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------ beat engine
    assign tcm_addr  = addr_q[TCM_AW+1:2];
    assign tcm_wdata = wdata_q;
    assign bus_addr  = addr_q;
    assign bus_wdata = wdata_q;

    // The source data is in: start the destination write with it.
    logic        go_wr;
    logic [31:0] wr_d;
    assign go_wr = (est == E_RDT) | ((est == E_RD) & ~e_src_tcm & bus_rsp_done & ~bus_rsp_err);
    assign wr_d  = (est == E_RDT) ? tcm_rdata : bus_rsp_rdata;

    always_ff @(posedge clk) begin
        if (reset) begin
            est       <= E_IDLE;
            e_ch      <= '0;
            last_ch   <= CW'(NCH - 1);
            e_src     <= '0;
            e_dst     <= '0;
            e_src_tcm <= 1'b0;
            e_dst_tcm <= 1'b0;
            e_err     <= 2'd0;
            addr_q    <= '0;
            wdata_q   <= '0;
            tcm_req   <= 1'b0;
            tcm_we    <= 1'b0;
            bus_req   <= 1'b0;
            bus_write <= 1'b0;
        end else begin
            case (est)
                E_IDLE: begin
                    if (any_rdy) begin
                        e_ch      <= pick;
                        last_ch   <= pick;
                        e_src     <= cur_src[pick];
                        e_dst     <= cur_dst[pick];
                        e_src_tcm <= is_tcm(cur_src[pick][31:TCM_AW+2]);
                        e_dst_tcm <= is_tcm(cur_dst[pick][31:TCM_AW+2]);
                        e_err     <= 2'd0;
                        addr_q    <= cur_src[pick];
                        est       <= E_RD;
                        if (is_tcm(cur_src[pick][31:TCM_AW+2])) begin
                            tcm_req <= 1'b1;
                            tcm_we  <= 1'b0;
                        end else begin
                            bus_req   <= 1'b1;
                            bus_write <= 1'b0;
                        end
                    end
                end
                E_RD: begin
                    if (e_src_tcm) begin
                        if (tcm_gnt) begin
                            tcm_req <= 1'b0;
                            est     <= E_RDT;
                        end
                    end else if (bus_rsp_done) begin
                        bus_req <= 1'b0;
                        if (bus_rsp_err) begin
                            e_err <= 2'd2;
                            est   <= E_DONE;
                        end
                    end
                end
                E_RDT: ;                             // TCM read data valid now (go_wr)
                E_WR: begin
                    if (e_dst_tcm) begin
                        if (tcm_gnt) begin           // written at this edge
                            tcm_req <= 1'b0;
                            tcm_we  <= 1'b0;
                            est     <= E_DONE;
                        end
                    end else if (bus_rsp_done) begin // B received
                        bus_req   <= 1'b0;
                        bus_write <= 1'b0;
                        if (bus_rsp_err) e_err <= 2'd3;
                        est <= E_DONE;
                    end
                end
                default: est <= E_IDLE;              // E_DONE: channel update
            endcase
            if (go_wr) begin
                addr_q  <= e_dst;
                wdata_q <= wr_d;
                est     <= E_WR;
                if (e_dst_tcm) begin
                    tcm_req <= 1'b1;
                    tcm_we  <= 1'b1;
                end else begin
                    bus_req   <= 1'b1;
                    bus_write <= 1'b1;
                end
            end
        end
    end

    assign irq = |irqp;

    // ------------------------------------------------------------ read mux
    always_comb begin
        prdata = '0;
        if (glob) begin
            case (wd)
                4'd0: prdata = {20'b0, max_burst, 7'b0, gen};
                4'd1: prdata = {8'b0, 8'(irqp), 8'b0, 8'(en | inbeat)};
                4'd2: prdata = {16'h444D, 8'd1, 8'(NCH)};
                default: ;
            endcase
        end else begin
            for (int n = 0; n < NCH; n++) begin
                if (wch == CW'(n)) begin
                    case (wd)
                        4'd0: prdata = src_q[n];
                        4'd1: prdata = dst_q[n];
                        4'd2: prdata = {16'b0, cnt_q[n]};
                        4'd3: prdata = {20'b0, ie[n], reqsel[n], circ[n], dinc[n], sinc[n], en[n]};
                        4'd4: prdata = {22'b0, errsrc[n], 2'b0, pend[n], en[n] | inbeat[n], flags[n]};
                        4'd5: prdata = cur_src[n];
                        4'd6: prdata = cur_dst[n];
                        4'd7: prdata = {16'b0, rem[n]};
                        4'd8: prdata = err_addr[n];
                        default: ;
                    endcase
                end
            end
        end
    end

    logic unused;
    assign unused = ^{paddr[31:12], paddr[1:0]};

endmodule
