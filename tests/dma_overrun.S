// SPDX-License-Identifier: Apache-2.0
// dma_overrun — a timer paced faster than the DMA -> SPI path can serve:
// timer 0 matches every 4 cycles, ch0 (REQSEL 5, circular) writes a dummy
// byte to SPI TXDATA per match, but one beat takes longer than 4 cycles,
// so a match arrives while the previous one is still pending: OVR (a lost
// sample). First with IE_OVR = 0 (flag set, no irq pending), then with
// IE_OVR set: the irq goes through PLIC source 6 and the handler stops the
// timer, records the status and clears OVR. OVR does not stop the channel.
#include "test.h"

#define PLIC_CLAIM  (PLIC_BASE + 0x200004)

    EXPECT_OTHER_TRAPS 1

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    li      a3, SPI_BASE
    li      t1, 15
    sw      t1, 0x10(a3)                // DIV 15: slow SPI
    li      t1, 1
    sw      t1, 0x0C(a3)                // EN
    LA_ABS  t1, dummy
    sw      t1, DMA_SRC(a1)
    sw      a3, DMA_DST(a1)
    li      t1, 1
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_CIRC | DMA_REQ(5)
    sw      t1, DMA_CCTRL(a1)
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN
    li      a4, TIMER_BASE
    li      t1, 3
    sw      t1, 0x18(a4)                // timer 0 CMP 3: a match every 4 cycles
    li      t1, 1
    sw      t1, 0x10(a4)                // EN
    li      t1, 50
1:  addi    t1, t1, -1
    bnez    t1, 1b
    lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_OVR | DMA_ERR
    CHECK   t0, DMA_OVR                 // overrun flagged, no error
    lw      t0, DMA_STATUS(a0)
    li      t1, 0x10000
    and     t0, t0, t1
    CHECK   t0, 0                       // IE_OVR = 0: no irq pending

    // now with IE_OVR (a CTRL write while running: no restart)
    li      t1, PLIC_BASE
    li      t2, 1
    sw      t2, 4 * 6(t1)
    li      t1, PLIC_BASE + 0x2000
    li      t2, 1 << 6
    sw      t2, 0(t1)
    LA_ABS  t1, ov_handler
    csrw    mtvec, t1
    li      t1, 0x800
    csrw    mie, t1
    li      t1, DMA_EN | DMA_CIRC | DMA_REQ(5) | DMA_IE_OVR
    sw      t1, DMA_CCTRL(a1)
    csrsi   mstatus, 8
2:  LA_ABS  s1, ov_cnt
    lw      s1, 0(s1)
    beqz    s1, 2b
    li      s1, 100                     // nothing more after the timer stopped
3:  addi    s1, s1, -1
    bnez    s1, 3b
    csrci   mstatus, 8
    LA_ABS  t1, _trap_entry
    csrw    mtvec, t1

    LA_ABS  t1, ov_cnt
    lw      t0, 0(t1)
    CHECK   t0, 1                       // exactly one interrupt
    LA_ABS  t1, ov_stat
    lw      t0, 0(t1)
    andi    t0, t0, DMA_OVR | DMA_ERR | DMA_BUSY
    CHECK   t0, DMA_OVR | DMA_BUSY      // seen by the handler; channel still running
    lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_OVR | DMA_ERR | DMA_BUSY
    CHECK   t0, DMA_BUSY                // OVR cleared (W1C), EN still set
    sw      zero, DMA_CCTRL(a1)
4:  lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 4b
    TEST_END

// ---- interrupt handler (t0-t4, a4-a7 only) ----
    .text
    .balign 4
ov_handler:
    li      a4, PLIC_CLAIM
    lw      a5, 0(a4)                   // claim (6)
    li      a6, TIMER_BASE
    sw      zero, 0x10(a6)              // stop the timer
    li      a6, DMA_BASE + DMA_CH(0)
    lw      t0, DMA_CSTAT(a6)
    LA_ABS  t1, ov_stat
    sw      t0, 0(t1)
    li      t0, DMA_OVR
    sw      t0, DMA_CSTAT(a6)           // W1C
    LA_ABS  t1, ov_cnt
    lw      t0, 0(t1)
    addi    t0, t0, 1
    sw      t0, 0(t1)
    sw      a5, 0(a4)                   // complete
    mret

    .data
    .balign 4
dummy:      .word 0xFF
ov_cnt:     .word 0
ov_stat:    .word 0
