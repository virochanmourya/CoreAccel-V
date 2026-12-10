// SPDX-License-Identifier: Apache-2.0
// dma_copy — DMA TCM -> TCM copies (free-run channels) while the CPU uses
// TCM port A: the CPU's loads/stores on another region must give the same
// results, the copies must be exact. Covers SRC_INC / DST_INC (copy, fixed
// destination, fill), two channels at once (round-robin per beat), live
// state after the transfer (REMAINING, CUR_SRC / CUR_DST, HT / TC, EN
// cleared), and MAX_BURST 1 and 15 under a CPU load loop.
#include "test.h"

#define N 64

// a3 = channel base, a4 = src, a5 = dst, a6 = count, a7 = CTRL value
.macro DMA_GO
    sw      a4, DMA_SRC(a3)
    sw      a5, DMA_DST(a3)
    sw      a6, DMA_COUNT(a3)
    sw      a7, DMA_CCTRL(a3)
.endm
.macro DMA_WAIT ch
1:  lw      t0, DMA_CSTAT(\ch)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 1b
.endm

// One copy A -> B with DMA CTRL = \ctrl under back-to-back CPU loads on port A.
.macro MB_RUN ctrl
    li      t1, \ctrl
    sw      t1, DMA_CTRL(a0)
    LA_ABS  t3, buf_b                   // clear B
    li      t1, N
1:  sw      zero, 0(t3)
    addi    t3, t3, 4
    addi    t1, t1, -1
    bnez    t1, 1b
    mv      a3, a1
    LA_ABS  a4, buf_a
    LA_ABS  a5, buf_b
    li      a6, N
    li      a7, DMA_EN | DMA_SINC | DMA_DINC
    DMA_GO
    LA_ABS  t2, buf_c
    li      s0, 0
    li      t1, 200
2:  lw      t4, 0(t2)
    lw      t3, 4(t2)
    add     s0, s0, t4
    add     s0, s0, t3
    addi    t1, t1, -1
    bnez    t1, 2b
    li      t1, 200 * 3                 // buf_c[0] + buf_c[1] = 1 + 2
    sub     s0, s0, t1
    CHECK   s0, 0
    DMA_WAIT a1
    LA_ABS  t2, buf_a
    LA_ABS  t3, buf_b
    li      t1, N
    li      s0, 0
3:  lw      t4, 0(t2)
    lw      t0, 0(t3)
    beq     t4, t0, 4f
    addi    s0, s0, 1
4:  addi    t2, t2, 4
    addi    t3, t3, 4
    addi    t1, t1, -1
    bnez    t1, 3b
    CHECK   s0, 0
.endm

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    addi    a2, a0, DMA_CH(1)
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN, MAX_BURST 4

    // source pattern A[i] = 0x01010101 * i + 0x11 (i = 0..N-1)
    LA_ABS  t2, buf_a
    li      t3, 0x11
    li      t4, 0x01010101
    li      t1, N
1:  sw      t3, 0(t2)
    add     t3, t3, t4
    addi    t2, t2, 4
    addi    t1, t1, -1
    bnez    t1, 1b

    // ---- copy A -> B (64 words) while the CPU sums and rewrites buf_c ----
    mv      a3, a1
    LA_ABS  a4, buf_a
    LA_ABS  a5, buf_b
    li      a6, N
    li      a7, DMA_EN | DMA_SINC | DMA_DINC
    DMA_GO
    LA_ABS  t2, buf_c                   // buf_c[i] = i, then sum, then += 1
    li      t1, 0
2:  slli    t3, t1, 2
    add     t3, t3, t2
    sw      t1, 0(t3)
    addi    t1, t1, 1
    li      t4, 32
    bne     t1, t4, 2b
    li      t1, 0
    li      s0, 0
3:  slli    t3, t1, 2
    add     t3, t3, t2
    lw      t4, 0(t3)
    add     s0, s0, t4
    addi    t4, t4, 1
    sw      t4, 0(t3)
    addi    t1, t1, 1
    li      t4, 32
    bne     t1, t4, 3b
    CHECK   s0, 496                     // 0 + 1 + ... + 31
    lw      t0, 124(t2)
    CHECK   t0, 32                      // buf_c[31] = 31 + 1
    DMA_WAIT a1
    // compare B with A
    LA_ABS  t2, buf_a
    LA_ABS  t3, buf_b
    li      t1, N
    li      s0, 0                       // mismatches
4:  lw      t4, 0(t2)
    lw      t0, 0(t3)
    beq     t4, t0, 5f
    addi    s0, s0, 1
5:  addi    t2, t2, 4
    addi    t3, t3, 4
    addi    t1, t1, -1
    bnez    t1, 4b
    CHECK   s0, 0
    LA_ABS  t3, buf_b
    lw      t0, 252(t3)
    CHECK   t0, 0x3F3F3F50              // B[63] = 0x01010101 * 63 + 0x11
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x03                    // HT, TC; not busy
    lw      t0, DMA_REM(a1)
    CHECK   t0, 0
    lw      t0, DMA_CUR_SRC(a1)
    LA_ABS  t1, buf_a + 4 * N
    sub     t0, t0, t1
    CHECK   t0, 0
    lw      t0, DMA_CUR_DST(a1)
    LA_ABS  t1, buf_b + 4 * N
    sub     t0, t0, t1
    CHECK   t0, 0
    lw      t0, DMA_CCTRL(a1)
    CHECK   t0, 0x006                   // EN cleared
    li      t1, DMA_HT | DMA_TC
    sw      t1, DMA_CSTAT(a1)

    // ---- two channels at once: ch0 A[0..31] -> D, ch1 A[32..63] -> E ----
    mv      a3, a1
    LA_ABS  a4, buf_a
    LA_ABS  a5, buf_d
    li      a6, 32
    li      a7, DMA_EN | DMA_SINC | DMA_DINC
    DMA_GO
    mv      a3, a2
    LA_ABS  a4, buf_a + 128
    LA_ABS  a5, buf_e
    DMA_GO
    lw      t0, DMA_STATUS(a0)
    andi    t0, t0, 3
    CHECK   t0, 3                       // both busy
    DMA_WAIT a1
    lw      t0, DMA_REM(a2)             // round-robin per beat: ch1 has kept pace
    sltiu   t0, t0, 16                  // (fixed priority would leave all 32)
    CHECK   t0, 1
    DMA_WAIT a2
    LA_ABS  t2, buf_a
    LA_ABS  t3, buf_d                   // buf_d, buf_e are contiguous: compare 64 words
    li      t1, N
    li      s0, 0
6:  lw      t4, 0(t2)
    lw      t0, 0(t3)
    beq     t4, t0, 7f
    addi    s0, s0, 1
7:  addi    t2, t2, 4
    addi    t3, t3, 4
    addi    t1, t1, -1
    bnez    t1, 6b
    CHECK   s0, 0
    lw      t0, DMA_CSTAT(a1)
    lw      t1, DMA_CSTAT(a2)
    slli    t1, t1, 8
    or      t0, t0, t1
    CHECK   t0, 0x0303

    // ---- fixed destination (last word wins), fill (fixed source) ----
    mv      a3, a2
    LA_ABS  a4, buf_a
    LA_ABS  a5, buf_f
    li      a6, 8
    li      a7, DMA_EN | DMA_SINC       // DST fixed
    DMA_GO
    DMA_WAIT a2
    LA_ABS  t3, buf_f
    lw      t0, 0(t3)
    CHECK   t0, 0x07070718              // A[7]
    lw      t0, 4(t3)
    CHECK   t0, 0                       // untouched
    lw      t0, DMA_CUR_DST(a2)
    sub     t0, t0, t3
    CHECK   t0, 0
    LA_ABS  a4, buf_a + 8               // A[2]
    LA_ABS  a5, buf_f + 8
    li      a6, 6
    li      a7, DMA_EN | DMA_DINC       // SRC fixed: fill buf_f[2..7]
    DMA_GO
    DMA_WAIT a2
    LA_ABS  t3, buf_f
    lw      t0, 8(t3)
    lw      t1, 28(t3)
    xor     t0, t0, t1
    CHECK   t0, 0
    lw      t0, 28(t3)
    CHECK   t0, 0x02020213              // A[2]
    lw      t0, DMA_CUR_SRC(a2)
    LA_ABS  t1, buf_a + 8
    sub     t0, t0, t1
    CHECK   t0, 0

    // ---- MAX_BURST 1, then 15: copy A -> B again under a CPU load loop ----
    MB_RUN  0x101                       // GEN, MAX_BURST 1
    MB_RUN  0xF01                       // GEN, MAX_BURST 15
    lw      t0, DMA_CTRL(a0)
    CHECK   t0, 0xF01

    TEST_END

    .bss
    .balign 4
buf_a:  .space 4 * N
buf_b:  .space 4 * N
buf_c:  .space 4 * 32
buf_d:  .space 4 * 32
buf_e:  .space 4 * 32
buf_f:  .space 4 * 8
