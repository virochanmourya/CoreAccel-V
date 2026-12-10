// SPDX-License-Identifier: Apache-2.0
// dma_abort — clearing EN in the middle of a TCM -> TCM transfer: the beat
// in progress completes, then the channel stops (BUSY 0, no TC) with a
// consistent live state: REMAINING = r, CUR_SRC / CUR_DST advanced by
// 4 * (COUNT - r), exactly COUNT - r words copied, the rest untouched.
// A new start (EN 0 -> 1) begins again from SRC / DST / COUNT.
#include "test.h"

#define N 64

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN, MAX_BURST 4
    LA_ABS  t2, buf_a                   // A[i] = i + 0x100
    li      t1, 0
1:  addi    t3, t1, 0x100
    slli    t4, t1, 2
    add     t4, t4, t2
    sw      t3, 0(t4)
    addi    t1, t1, 1
    li      t4, N
    bne     t1, t4, 1b

    LA_ABS  t1, buf_a
    sw      t1, DMA_SRC(a1)
    LA_ABS  t1, buf_b
    sw      t1, DMA_DST(a1)
    li      t1, N
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_SINC | DMA_DINC
    sw      t1, DMA_CCTRL(a1)
    li      t1, 30                      // let some beats go
2:  addi    t1, t1, -1
    bnez    t1, 2b
    li      t1, 0x400
    sw      t1, DMA_CTRL(a0)            // GEN = 0: pause (no beat in progress after this)
    lw      s4, DMA_REM(a1)
    li      t1, DMA_EN | DMA_SINC | DMA_DINC | DMA_IE_TC
    sw      t1, DMA_CCTRL(a1)           // CTRL write while running: no restart
    lw      s5, DMA_REM(a1)
    sub     t0, s5, s4                  // REMAINING unchanged
    CHECK   t0, 0
    sltiu   t0, s4, N                   // and it was already running
    CHECK   t0, 1
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN = 1: resume
    li      t1, 20
2:  addi    t1, t1, -1
    bnez    t1, 2b
    li      t1, DMA_SINC | DMA_DINC     // EN = 0
    sw      t1, DMA_CCTRL(a1)
3:  lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 3b
    lw      s1, DMA_REM(a1)             // r
    sltiu   t0, s1, N                   // 1 <= r < N
    snez    t1, s1
    and     t0, t0, t1
    CHECK   t0, 1
    lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, ~DMA_HT             // HT depends on r
    CHECK   t0, 0                       // no TC, not busy, no error
    li      s2, N
    sub     s2, s2, s1                  // copied = N - r
    slli    s3, s2, 2                   // 4 * copied
    lw      t0, DMA_CUR_SRC(a1)
    LA_ABS  t1, buf_a
    add     t1, t1, s3
    sub     t0, t0, t1
    CHECK   t0, 0
    lw      t0, DMA_CUR_DST(a1)
    LA_ABS  t1, buf_b
    add     t1, t1, s3
    sub     t0, t0, t1
    CHECK   t0, 0
    lw      t0, DMA_CCTRL(a1)
    CHECK   t0, 0x006                   // EN stays 0
    // words [0, copied) copied, [copied, N) untouched (0)
    LA_ABS  t2, buf_b
    li      t1, 0
    li      s0, 0                       // errors
4:  slli    t4, t1, 2
    add     t4, t4, t2
    lw      t3, 0(t4)
    addi    t0, t1, 0x100
    bltu    t1, s2, 5f
    li      t0, 0
5:  beq     t3, t0, 6f
    addi    s0, s0, 1
6:  addi    t1, t1, 1
    li      t4, N
    bne     t1, t4, 4b
    CHECK   s0, 0

    // restart: the whole copy again from SRC / DST / COUNT
    li      t1, DMA_EN | DMA_SINC | DMA_DINC
    sw      t1, DMA_CCTRL(a1)
7:  lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 7b
    lw      t0, DMA_REM(a1)
    CHECK   t0, 0
    lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_TC
    CHECK   t0, DMA_TC
    LA_ABS  t2, buf_b
    lw      t0, 252(t2)
    CHECK   t0, 0x13F                   // B[63] = 63 + 0x100

    TEST_END

    .bss
    .balign 4
buf_a:  .space 4 * N
buf_b:  .space 4 * N
