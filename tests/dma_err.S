// SPDX-License-Identifier: Apache-2.0
// dma_err — DMA bus errors. Each case runs ch0 with IE_ERR; the error
// reaches the CPU through PLIC source 6. The handler records ch0's STATUS,
// ERR_ADDR and REMAINING and the claimed source, clears ERR (W1C) and
// completes. Meanwhile the CPU runs a TCM store/load loop whose result is
// checked: a DMA error never disturbs the core.
//   A  source unmapped (0x3000_0000): DECERR -> ERR, ERRSRC 2, nothing written
//   B  destination unmapped (0x3000_0010): DECERR -> ERR, ERRSRC 3, no word counted
//   C  source a reserved APB slot (0xC000_9000): SLVERR -> ERR, ERRSRC 2
// After each case the channel is stopped (BUSY 0, EN 0), and the CPU's
// own bus accesses still work.
#include "test.h"
#define PLIC_CLAIM  (PLIC_BASE + 0x200004)
    EXPECT_OTHER_TRAPS 3                // one DMA interrupt per case

// CPU work while the DMA fails (s-registers only: the handler uses t/a):
// 64 x (store i, load it back, add) over an 8-word TCM buffer; sum 2080.
.macro CPU_WORK
    li      s3, 0
    li      s4, 1
    LA_ABS  s6, work
71: andi    s5, s4, 7
    slli    s5, s5, 2
    add     s5, s5, s6
    sw      s4, 0(s5)
    lw      s7, 0(s5)
    add     s3, s3, s7
    addi    s4, s4, 1
    li      s5, 65
    bne     s4, s5, 71b
.endm

// Wait (s-registers only) until the handler has run \n times.
.macro WAIT_IRQ n
72: LA_ABS  s5, er_cnt
    lw      s5, 0(s5)
    li      s4, \n
    blt     s5, s4, 72b
.endm

// Run one case: ch0 SRC / DST (addresses or labels) / COUNT,
// EN | SINC | DINC | IE_ERR; then check the CPU's loop result.
.macro RUN_CASE src, dst, cnt, n
    LA_ABS  t1, \src
    sw      t1, DMA_SRC(a1)
    LA_ABS  t1, \dst
    sw      t1, DMA_DST(a1)
    li      t1, \cnt
    sw      t1, DMA_COUNT(a1)
    csrsi   mstatus, 8
    li      t1, DMA_EN | DMA_SINC | DMA_DINC | DMA_IE_ERR
    sw      t1, DMA_CCTRL(a1)
    CPU_WORK
    WAIT_IRQ \n
    csrci   mstatus, 8
    li      t1, 2080
    sub     t0, s3, t1
    CHECK   t0, 0                       // the CPU's loop result
.endm

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    LA_ABS  t2, bufs                    // source words for case B
    li      t1, 0x11111111
    sw      t1, 0(t2)
    li      t1, 0x22222222
    sw      t1, 4(t2)
    // PLIC: source 6 priority 1, enabled, threshold 0; MEIE
    li      t1, PLIC_BASE
    li      t2, 1
    sw      t2, 4 * 6(t1)
    li      t1, PLIC_BASE + 0x2000
    li      t2, 1 << 6
    sw      t2, 0(t1)
    LA_ABS  t1, er_handler
    csrw    mtvec, t1
    li      t1, 0x800
    csrw    mie, t1
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN

    // ---- A: source unmapped ----
    RUN_CASE 0x30000000, bufd, 4, 1
    LA_ABS  t1, er_stat
    lw      t0, 0(t1)
    CHECK   t0, 0x204                   // ERR, ERRSRC 2 (source), not busy
    lw      t0, 4(t1)
    CHECK   t0, 0x30000000              // ERR_ADDR
    lw      t0, 8(t1)
    CHECK   t0, 4                       // REMAINING: nothing counted
    lw      t0, 12(t1)
    CHECK   t0, 6                       // claimed PLIC source
    LA_ABS  t1, bufd
    lw      t0, 0(t1)
    CHECK   t0, 0                       // nothing written

    // ---- B: destination unmapped ----
    RUN_CASE bufs, 0x30000010, 2, 2
    LA_ABS  t1, er_stat
    lw      t0, 0(t1)
    CHECK   t0, 0x304                   // ERR, ERRSRC 3 (destination)
    lw      t0, 4(t1)
    CHECK   t0, 0x30000010
    lw      t0, 8(t1)
    CHECK   t0, 2                       // the failed beat is not counted
    lw      t0, 12(t1)
    CHECK   t0, 6
    lw      t0, DMA_CUR_SRC(a1)
    LA_ABS  t1, bufs
    sub     t0, t0, t1
    CHECK   t0, 0                       // stopped at the first word

    // ---- C: source a reserved APB slot (PSLVERR -> SLVERR) ----
    RUN_CASE 0xC0009000, bufd, 1, 3
    LA_ABS  t1, er_stat
    lw      t0, 0(t1)
    CHECK   t0, 0x204
    lw      t0, 4(t1)
    CHECK   t0, 0xC0009000
    lw      t0, 8(t1)
    CHECK   t0, 1
    lw      t0, 12(t1)
    CHECK   t0, 6

    // ---- after the errors ----
    LA_ABS  t1, _trap_entry
    csrw    mtvec, t1
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x200                   // ERR cleared by the handler; ERRSRC (C: source) kept, not busy
    lw      t0, DMA_CCTRL(a1)
    andi    t0, t0, DMA_EN
    CHECK   t0, 0                       // the channel stopped itself
    lw      t0, DMA_STATUS(a0)
    CHECK   t0, 0                       // no channel busy, no interrupt pending
    li      a5, 0xC0000000
    li      t1, 0x5A
    sw      t1, 8(a5)
    lw      t0, 8(a5)
    CHECK   t0, 0x5A                    // the CPU's bus accesses still work
    LA_ABS  t1, er_bad
    lw      t0, 0(t1)
    CHECK   t0, 0                       // no stray interrupt source
    TEST_END

    .text
    .balign 4
er_handler:
    li      a4, PLIC_CLAIM
    lw      a5, 0(a4)                   // claim
    li      a6, DMA_BASE + DMA_CH(0)
    LA_ABS  t1, er_stat
    lw      t0, DMA_CSTAT(a6)
    sw      t0, 0(t1)
    lw      t0, DMA_ERRADDR(a6)
    sw      t0, 4(t1)
    lw      t0, DMA_REM(a6)
    sw      t0, 8(t1)
    sw      a5, 12(t1)
    li      t0, 6
    beq     a5, t0, 1f
    LA_ABS  t1, er_bad
    lw      t0, 0(t1)
    addi    t0, t0, 1
    sw      t0, 0(t1)
1:  li      t0, DMA_ERR
    sw      t0, DMA_CSTAT(a6)           // W1C: the interrupt line drops
    LA_ABS  t1, er_cnt
    lw      t0, 0(t1)
    addi    t0, t0, 1
    sw      t0, 0(t1)
    sw      a5, 0(a4)                   // complete
    mret

    .data
    .balign 4
er_cnt:     .word 0
er_bad:     .word 0
er_stat:    .space 16
work:       .space 32
bufs:       .space 8
bufd:       .space 8
