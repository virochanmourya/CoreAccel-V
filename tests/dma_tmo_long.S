// SPDX-License-Identifier: Apache-2.0
// dma_tmo_long — bus timeouts with two masters when the hung access stays
// in flight for longer than two timeouts. The harness holds every bus
// access to 0xC000_000C for 600 cycles (> 2 x 256). A master waiting for
// the bus does not count while the other master's transaction is healthy,
// but does count behind a transaction that has already timed out (an
// orphan being drained), so it gets its own timeout ~512 cycles in:
// A: the DMA's read hangs (ERR, source). A CPU load issued behind it
//    faults after waiting 256 cycles behind the DMA's orphan.
// B: the CPU's load hangs (fault after 256). A DMA read triggered behind
//    it ends in ERR (source) after 256 more cycles behind the CPU's orphan.
// C: the DMA's write hangs: ERR with ERRSRC 3 (destination), ERR_ADDR, the
//    beat not counted.
// D: a request pulse (timer 0 match) on a disabled channel is dropped: no
//    PEND, no OVR.
// After each hang the CPU stays off the bus (DELAY) until the late
// response has been drained, so no further access times out.
#include "test.h"
    EXPECT_DBUS_ERRORS 2
    BUS_HANG_ADDR 0xC000000C
    BUS_HANG_CYCLES 600

// Busy-wait without bus accesses (>= 2 cycles per iteration)
.macro DELAY n
    li      t1, \n
99: addi    t1, t1, -1
    bnez    t1, 99b
.endm

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    addi    a2, a0, DMA_CH(1)
    li      a3, TIMER_BASE
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN
    li      a5, 0xC0000000
    li      s0, 0x5A
    sw      s0, 8(a5)                   // 7-segment register = 0x5A
    // ---- A: the DMA reads 0xC000_000C (hangs); a CPU load waits behind ----
    li      t1, 0xC000000C
    sw      t1, DMA_SRC(a1)
    LA_ABS  t1, buf
    sw      t1, DMA_DST(a1)
    li      t1, 1
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN
    sw      t1, DMA_CCTRL(a1)
    li      t1, 6                       // let the DMA's access go out first
1:  addi    t1, t1, -1
    bnez    t1, 1b
    li      t2, 0x77
ea: lw      t2, 8(a5)                   // behind the DMA's access, then its orphan
    CHECK   t2, 0x77                    // faulted: rd not written
    CHECK_TRAP 5, ea, 0xC0000008
    DELAY   400                         // the DMA's late response drains
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x204                   // ERR, ERRSRC 2 (source), not busy
    lw      t0, DMA_ERRADDR(a1)
    CHECK   t0, 0xC000000C
    lw      t0, DMA_REM(a1)
    CHECK   t0, 1
    li      t1, DMA_ERR
    sw      t1, DMA_CSTAT(a1)
    // ---- B: the CPU's load hangs; a timer-0 match starts a DMA read of
    //      CHIP_ID, which waits behind the CPU's orphan and times out ----
    li      t1, SYSCTL_BASE
    sw      t1, DMA_SRC(a1)             // CHIP_ID
    LA_ABS  t1, buf
    sw      t1, DMA_DST(a1)
    li      t1, 1
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_REQ(5)     // timer 0 match
    sw      t1, DMA_CCTRL(a1)
    li      t1, 30
    sw      t1, 0x18(a3)                // timer 0 CMP
    li      t1, 3
    li      t2, 0x77
    sw      t1, 0x10(a3)                // timer 0 EN + ONESHOT: one match
eb: lw      t2, 12(a5)                  // hangs: access fault after 256 cycles
    CHECK   t2, 0x77
    CHECK_TRAP 5, eb, 0xC000000C
    DELAY   400                         // the CPU's late response drains
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x204                   // ERR, ERRSRC 2 (source), not busy
    lw      t0, DMA_ERRADDR(a1)
    CHECK   t0, SYSCTL_BASE
    LA_ABS  t1, buf
    lw      t0, 0(t1)
    CHECK   t0, 0                       // nothing written
    li      t1, DMA_ERR
    sw      t1, DMA_CSTAT(a1)
    // ---- C: the DMA's write to 0xC000_000C hangs ----
    LA_ABS  t1, buf
    sw      t1, DMA_SRC(a1)
    li      t1, 0xC000000C
    sw      t1, DMA_DST(a1)
    li      t1, 1
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN
    sw      t1, DMA_CCTRL(a1)
    DELAY   500                         // timeout at 256, drained at ~600
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x304                   // ERR, ERRSRC 3 (destination), not busy
    lw      t0, DMA_ERRADDR(a1)
    CHECK   t0, 0xC000000C
    lw      t0, DMA_REM(a1)
    CHECK   t0, 1                       // the failed beat is not counted
    li      t1, DMA_ERR
    sw      t1, DMA_CSTAT(a1)
    // ---- D: a timer pulse on a disabled channel is dropped ----
    li      t1, DMA_REQ(5)              // REQSEL 5 (timer 0 match), EN 0
    sw      t1, DMA_CCTRL(a2)
    sw      zero, 0x1C(a3)              // timer 0 COUNT = 0
    li      t1, 3
    sw      t1, 0x10(a3)                // EN + ONESHOT: one match ~30 cycles later
    DELAY   60
    lw      t0, 0x10(a3)
    andi    t0, t0, 1
    CHECK   t0, 0                       // the match happened (ONESHOT cleared EN)
    lw      t0, DMA_CSTAT(a2)
    CHECK   t0, 0                       // no PEND, no OVR
    lw      t0, 8(a5)
    CHECK   t0, 0x5A                    // the bus works after all of it
    TRAP_FIELD t0, TR_COUNT
    CHECK   t0, 2
    TEST_END

    .bss
    .balign 4
buf:    .space 16
