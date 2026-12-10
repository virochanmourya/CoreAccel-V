// SPDX-License-Identifier: Apache-2.0
// dma_arb_slow — a slow access that does not time out must not make the
// other master time out. The harness holds every bus access to
// 0xC000_000C for 200 cycles (< 256). A master waiting for the bus counts
// nothing while the other master's transaction is healthy, so its own
// 200-cycle access starts a fresh count, although wait + own access is
// well over 256 cycles.
// A: the DMA reads 0xC000_000C; the CPU's load of the same address waits
//    behind it (~190 cycles) and then takes 200 itself: no fault, the
//    value is right, the load took more than 256 cycles.
// B: the CPU loads 0xC000_000C; a timer-0 match ~30 cycles in starts a DMA
//    read of the same address, which waits behind the CPU's access and
//    then takes 200 itself: TC without ERR, the value is right.
#include "test.h"
    BUS_HANG_ADDR 0xC000000C
    BUS_HANG_CYCLES 200
    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    li      a3, TIMER_BASE
    li      a5, 0xC0000000
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN
    lw      s0, 12(a5)                  // reference value (alone: 200 cycles, no fault)
    // ---- A: CPU behind the DMA ----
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
    lw      t2, 12(a5)                  // waits behind the DMA, then 200 itself
    csrr    s2, mcycle
    sub     t0, t2, s0
    CHECK   t0, 0                       // the value, no fault
    sub     s2, s2, s1
    sltiu   t0, s2, 300
    CHECK   t0, 0                       // it took > 300 cycles (wait + own access)
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x003                   // HT + TC, no ERR, not busy
    LA_ABS  t1, buf
    lw      t0, 0(t1)
    sub     t0, t0, s0
    CHECK   t0, 0                       // the DMA's copy
    li      t1, DMA_HT | DMA_TC
    sw      t1, DMA_CSTAT(a1)
    // ---- B: the DMA behind the CPU ----
    LA_ABS  t1, buf
    sw      zero, 4(t1)
    addi    t1, t1, 4
    sw      t1, DMA_DST(a1)
    li      t1, 0xC000000C
    sw      t1, DMA_SRC(a1)
    li      t1, 1
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_REQ(5)     // timer 0 match
    sw      t1, DMA_CCTRL(a1)
    li      t1, 30
    sw      t1, 0x18(a3)                // timer 0 CMP
    li      t1, 3
    csrr    s1, mcycle
    sw      t1, 0x10(a3)                // timer 0 EN + ONESHOT: one match
    lw      t2, 12(a5)                  // 200 cycles; the DMA's read waits behind it
    sub     t0, t2, s0
    CHECK   t0, 0
2:  lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_BUSY | DMA_TC
    li      t1, DMA_TC
    bne     t0, t1, 2b                  // until TC and not busy
    csrr    s2, mcycle
    sub     s2, s2, s1
    sltiu   t0, s2, 350
    CHECK   t0, 0                       // the DMA finished > 350 cycles in
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x003                   // HT + TC, no ERR
    LA_ABS  t1, buf
    lw      t0, 4(t1)
    sub     t0, t0, s0
    CHECK   t0, 0                       // the DMA's copy
    TRAP_FIELD t0, TR_COUNT
    CHECK   t0, 0                       // no fault anywhere
    TEST_END

    .bss
    .balign 4
buf:    .space 8
