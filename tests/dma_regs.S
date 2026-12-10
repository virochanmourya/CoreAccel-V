// SPDX-License-Identifier: Apache-2.0
// dma_regs — DMA at 0xC000_6000 (APB slot 6): reset values, read/write
// fields and reserved bits, read-only registers, PSLVERR on unmapped
// offsets, config errors (ERR / ERRSRC / ERR_ADDR, EN stays 0), the W1C
// flags (HT / TC from a one-word copy), irq-pending bits.
#include "test.h"

    EXPECT_DBUS_ERRORS 3

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    addi    a2, a0, DMA_CH(1)

    // ---- reset values ----
    lw      t0, DMA_CTRL(a0)
    CHECK   t0, 0x400                   // GEN 0, MAX_BURST 4
    lw      t0, DMA_STATUS(a0)
    CHECK   t0, 0
    lw      t0, DMA_ID(a0)
    CHECK   t0, 0x444D0102              // "DM", rev 1, 2 channels
    lw      t0, DMA_SRC(a1)
    lw      t1, DMA_DST(a1)
    or      t0, t0, t1
    lw      t1, DMA_COUNT(a1)
    or      t0, t0, t1
    lw      t1, DMA_CCTRL(a1)
    or      t0, t0, t1
    lw      t1, DMA_CSTAT(a1)
    or      t0, t0, t1
    lw      t1, DMA_CUR_SRC(a1)
    or      t0, t0, t1
    lw      t1, DMA_CUR_DST(a1)
    or      t0, t0, t1
    lw      t1, DMA_REM(a1)
    or      t0, t0, t1
    lw      t1, DMA_ERRADDR(a1)
    or      t0, t0, t1
    CHECK   t0, 0                       // channel 0 all zero
    lw      t0, DMA_SRC(a2)
    lw      t1, DMA_CCTRL(a2)
    or      t0, t0, t1
    lw      t1, DMA_ERRADDR(a2)
    or      t0, t0, t1
    CHECK   t0, 0                       // channel 1

    // ---- read/write fields ----
    li      t1, 0x12345678
    sw      t1, DMA_SRC(a1)
    lw      t0, DMA_SRC(a1)
    CHECK   t0, 0x12345678
    li      t1, 0x9ABCDEF0
    sw      t1, DMA_DST(a2)
    lw      t0, DMA_DST(a2)
    CHECK   t0, 0x9ABCDEF0
    lw      t0, DMA_DST(a1)
    CHECK   t0, 0                       // channels are separate
    li      t1, -1
    sw      t1, DMA_COUNT(a1)
    lw      t0, DMA_COUNT(a1)
    CHECK   t0, 0xFFFF                  // 16 bits
    li      t1, 0xFFFFFFFE              // everything but EN
    sw      t1, DMA_CCTRL(a2)
    lw      t0, DMA_CCTRL(a2)
    CHECK   t0, 0xFFE                   // SIZE [13:12] reads 0
    sw      zero, DMA_CCTRL(a2)
    lw      t0, DMA_CCTRL(a2)
    CHECK   t0, 0
    li      t1, 0xF01
    sw      t1, DMA_CTRL(a0)
    lw      t0, DMA_CTRL(a0)
    CHECK   t0, 0xF01
    sw      zero, DMA_CTRL(a0)
    lw      t0, DMA_CTRL(a0)
    CHECK   t0, 0x100                   // MAX_BURST 0 writes 1
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN, MAX_BURST 4
    // read-only registers ignore writes
    li      t1, 0x55
    sw      t1, DMA_STATUS(a0)
    sw      t1, DMA_ID(a0)
    sw      t1, DMA_CUR_SRC(a1)
    sw      t1, DMA_CUR_DST(a1)
    sw      t1, DMA_REM(a1)
    sw      t1, DMA_ERRADDR(a1)
    lw      t0, DMA_CUR_SRC(a1)
    lw      t1, DMA_CUR_DST(a1)
    or      t0, t0, t1
    lw      t1, DMA_REM(a1)
    or      t0, t0, t1
    lw      t1, DMA_ERRADDR(a1)
    or      t0, t0, t1
    lw      t1, DMA_STATUS(a0)
    or      t0, t0, t1
    CHECK   t0, 0
    lw      t0, DMA_ID(a0)
    CHECK   t0, 0x444D0102

    // ---- PSLVERR: unmapped offsets ----
    li      t0, 0x77
e1: lw      t0, 0x00C(a0)               // global reserved word
    CHECK   t0, 0x77
    CHECK_TRAP 5, e1, 0xC000600C
e2: sw      t0, 0x24(a1)                // channel 0, past ERR_ADDR
    CHECK_TRAP 7, e2, 0xC0006064
e3: lw      t0, DMA_CH(2)(a0)           // no channel 2
    CHECK_TRAP 5, e3, 0xC00060C0

    // ---- config errors: ERR, ERRSRC = 1, ERR_ADDR, EN stays 0 ----
    li      t1, 0x80000102              // misaligned source
    sw      t1, DMA_SRC(a1)
    li      t1, 0x80000200
    sw      t1, DMA_DST(a1)
    li      t1, 4
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_SINC | DMA_DINC
    sw      t1, DMA_CCTRL(a1)
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x104                   // ERR, ERRSRC 1, not busy
    lw      t0, DMA_ERRADDR(a1)
    CHECK   t0, 0x80000102
    lw      t0, DMA_CCTRL(a1)
    CHECK   t0, 0x006                   // EN not set
    lw      t0, DMA_REM(a1)
    CHECK   t0, 0                       // nothing loaded
    lw      t0, DMA_STATUS(a0)
    CHECK   t0, 0                       // ERR without IE_ERR: no irq pending
    li      t1, DMA_ERR
    sw      t1, DMA_CSTAT(a1)           // W1C
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x100
    li      t1, 0x80000200              // misaligned destination
    sw      t1, DMA_SRC(a1)
    li      t1, 0x80000301
    sw      t1, DMA_DST(a1)
    li      t1, DMA_EN
    sw      t1, DMA_CCTRL(a1)
    lw      t0, DMA_ERRADDR(a1)
    CHECK   t0, 0x80000301
    li      t1, 0x80000300
    sw      t1, DMA_DST(a1)
    sw      zero, DMA_COUNT(a1)         // COUNT 0
    li      t1, DMA_EN
    sw      t1, DMA_CCTRL(a1)
    lw      t0, DMA_ERRADDR(a1)
    CHECK   t0, 0
    li      t1, 4
    sw      t1, DMA_COUNT(a1)
    li      t1, -1
    sw      t1, DMA_ERRADDR(a1)         // (read-only)
    li      t1, DMA_EN | DMA_REQ(7)     // reserved REQSEL
    sw      t1, DMA_CCTRL(a1)
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x104
    lw      t0, DMA_ERRADDR(a1)
    CHECK   t0, 0

    // ---- one-word copy: HT and TC (COUNT 1: half 0), W1C one at a time ----
    LA_ABS  t1, src_w
    sw      t1, DMA_SRC(a1)
    LA_ABS  t1, dst_w
    sw      t1, DMA_DST(a1)
    li      t1, 1
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_ERR
    sw      t1, DMA_CSTAT(a1)
    li      t1, 0x400
    sw      t1, DMA_CTRL(a0)            // GEN = 0: a started channel waits
    li      t1, DMA_EN | DMA_SINC | DMA_DINC | DMA_IE_TC
    sw      t1, DMA_CCTRL(a1)
    li      t1, 40
2:  addi    t1, t1, -1
    bnez    t1, 2b
    lw      t0, DMA_REM(a1)
    CHECK   t0, 1                       // nothing moved
    lw      t0, DMA_STATUS(a0)
    CHECK   t0, 1                       // ch0 busy
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN = 1
1:  lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 1b
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x103                   // HT, TC (ERRSRC keeps the last error)
    lw      t0, DMA_STATUS(a0)
    CHECK   t0, 0x10000                 // ch0 irq pending (TC & IE_TC), none busy
    LA_ABS  t1, dst_w
    lw      t0, 0(t1)
    CHECK   t0, 0xC0FFEE11
    lw      t0, DMA_REM(a1)
    CHECK   t0, 0
    lw      t0, DMA_CUR_SRC(a1)
    LA_ABS  t1, src_w + 4
    sub     t0, t0, t1
    CHECK   t0, 0
    lw      t0, DMA_CUR_DST(a1)
    LA_ABS  t1, dst_w + 4
    sub     t0, t0, t1
    CHECK   t0, 0
    lw      t0, DMA_CCTRL(a1)
    CHECK   t0, 0x206                   // EN cleared at TC
    li      t1, DMA_HT
    sw      t1, DMA_CSTAT(a1)
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x102
    li      t1, DMA_TC
    sw      t1, DMA_CSTAT(a1)
    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x100
    lw      t0, DMA_STATUS(a0)
    CHECK   t0, 0

    TEST_END

    .data
    .balign 4
src_w:  .word 0xC0FFEE11, 0
dst_w:  .word 0, 0
