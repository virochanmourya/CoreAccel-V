// SPDX-License-Identifier: Apache-2.0
// dma_timeout — bus timeouts with two masters. The harness holds every bus
// access to 0xC000_000C for 400 cycles (past the 256-cycle timeout).
// A: the DMA's access hangs. Its timeout counts only while it owns the
//    bus: it ends in ERR (source access, ERR_ADDR = the address), and its
//    late response is drained by the DMA's master. A CPU access issued
//    behind it waits (longer than the CPU's own timeout) and completes
//    normally: DMA contention never makes a good CPU access fault.
// B: the CPU's access hangs: load access fault after 256 cycles (as in
//    bus_timeout). A DMA access (triggered by a timer match once the
//    CPU's access owns the bus) waits behind it and completes without
//    error once the late response has been drained.
#include "test.h"

    EXPECT_DBUS_ERRORS 1
    BUS_HANG_ADDR 0xC000000C

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN
    li      a5, 0xC0000000
    li      s0, 0x5A
    sw      s0, 8(a5)                   // 7-segment register = 0x5A

    // ---- A: DMA reads 0xC000_000C (hangs) ----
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
    csrr    s1, mcycle
    lw      t2, 8(a5)                   // behind the hung DMA access
    csrr    s2, mcycle
    CHECK   t2, 0x5A                    // completed, no fault
    sub     s2, s2, s1
    sltiu   t0, s2, 300
    CHECK   t0, 0                       // it waited past its own timeout
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x204                   // ERR, ERRSRC 2 (source), not busy
    lw      t0, DMA_ERRADDR(a1)
    CHECK   t0, 0xC000000C
    lw      t0, DMA_REM(a1)
    CHECK   t0, 1                       // the failed beat is not counted
    LA_ABS  t1, buf
    lw      t0, 0(t1)
    CHECK   t0, 0                       // nothing written
    li      t1, DMA_ERR
    sw      t1, DMA_CSTAT(a1)

    // ---- B: the CPU's access hangs; a timer-0 match (one-shot, ~30 cycles
    //      later) triggers a DMA read of CHIP_ID, which waits behind it ----
    li      t1, SYSCTL_BASE
    sw      t1, DMA_SRC(a1)             // CHIP_ID
    LA_ABS  t1, buf
    sw      t1, DMA_DST(a1)
    li      t1, 1
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_REQ(5)     // timer 0 match
    sw      t1, DMA_CCTRL(a1)
    li      a3, TIMER_BASE
    li      t1, 30
    sw      t1, 0x18(a3)                // timer 0 CMP
    li      t1, 3
    li      t2, 0x77
    sw      t1, 0x10(a3)                // timer 0 EN + ONESHOT: one match
e1: lw      t2, 12(a5)                  // hangs: access fault after 256 cycles
    CHECK   t2, 0x77                    // rd not written
    CHECK_TRAP 5, e1, 0xC000000C
1:  lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 1b
    lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, 0xF
    CHECK   t0, 0x3                     // HT + TC, no ERR, no OVR
    LA_ABS  t1, buf
    lw      t0, 0(t1)
    CHECK   t0, 0x43415631              // CHIP_ID
    lw      t0, 8(a5)
    CHECK   t0, 0x5A                    // the bus works after both
    TRAP_FIELD t0, TR_COUNT
    CHECK   t0, 1
    TEST_END

    .bss
    .balign 4
buf:    .space 16
