// SPDX-License-Identifier: Apache-2.0
// dma_pingpong_board — board version of tests/dma_pingpong.S: the same flow
// (timer 0 match every 200 cycles -> ch0 dummy byte -> SPI TXDATA; SPI RX not
// empty -> ch1 -> 16-word circular TCM ring, HT/TC interrupts via PLIC
// source 6, two laps), but with nothing on the SPI pins the samples are
// meaningless (MISO has only the pad pull-up), so the handler does not check
// sample values or MAC sums. It records, per interrupt, which half finished
// (1 = HT, 2 = TC) and ch1's REMAINING at that moment, and the test checks
// the order HT, TC, HT, TC, the count (4), the REMAINING values, no stray
// trap, no DMA error/overrun, no SPI RX overrun and a clean stop.
// The xsim SPI-ADC hook stores stay (the RTL ignores them; in xsim they keep
// the SPI echo model, which checks other SCK settings, off CS1).
#include "test.h"
// REMAINING of ch1 when the handler reads it: deterministic, measured in xsim
// (and the same on the board): 8 at HT, 16 at TC (the circular reload)
#define PP_REM_HT 8
#define PP_REM_TC 16

#define PLIC_CLAIM  (PLIC_BASE + 0x200004)

    EXPECT_OTHER_TRAPS 4                // one DMA interrupt per finished half

// Record one finished half: code \code (1 HT, 2 TC) and ch1 REMAINING
// (a6 = ch1 base) at pp_log[pp_halves]; uses t3, t4, a7.
.macro PP_EVENT code
    LA_ABS  t3, pp_halves
    lw      t4, 0(t3)
    addi    a7, t4, 1
    sw      a7, 0(t3)
    andi    t4, t4, 7
    slli    t4, t4, 3
    LA_ABS  t3, pp_log
    add     t3, t3, t4
    li      a7, \code
    sw      a7, 0(t3)
    lw      a7, DMA_REM(a6)
    sw      a7, 4(t3)
.endm
    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    addi    a2, a0, DMA_CH(1)
    li      a3, SPI_BASE
    li      t1, 1
    sw      t1, 0x10(a3)                // DIV 1: SCK = clk / 4
    sw      t1, 0x0C(a3)                // EN, mode 0, manual CS
    li      t1, 2
    sw      t1, 0x14(a3)                // CS1 asserted
    li      t1, HALT_ADDR
    li      t2, SIM_SPI_ADC_ON
    sw      t2, 0(t1)

    // ch1: SPI RXDATA -> ring (16 words, circular), HT + TC interrupts
    addi    t1, a3, 4
    sw      t1, DMA_SRC(a2)
    LA_ABS  t1, ring
    sw      t1, DMA_DST(a2)
    li      t1, 16
    sw      t1, DMA_COUNT(a2)
    li      t1, DMA_EN | DMA_DINC | DMA_CIRC | DMA_REQ(1) | DMA_IE_HT | DMA_IE_TC
    sw      t1, DMA_CCTRL(a2)
    // ch0: dummy -> SPI TXDATA on each timer-0 match (circular, 1 word)
    LA_ABS  t1, dummy
    sw      t1, DMA_SRC(a1)
    sw      a3, DMA_DST(a1)
    li      t1, 1
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_CIRC | DMA_REQ(5)
    sw      t1, DMA_CCTRL(a1)

    // PLIC: source 6 priority 1, enabled, threshold 0; MEIE + MIE
    li      t1, PLIC_BASE
    li      t2, 1
    sw      t2, 4 * 6(t1)
    li      t1, PLIC_BASE + 0x2000
    li      t2, 1 << 6
    sw      t2, 0(t1)
    LA_ABS  t1, pp_handler
    csrw    mtvec, t1
    li      t1, 0x800
    csrw    mie, t1
    csrsi   mstatus, 8
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN
    li      a4, TIMER_BASE
    li      t1, 199
    sw      t1, 0x18(a4)                // timer 0 CMP: a match every 200 cycles
    li      t1, 1
    sw      t1, 0x10(a4)                // timer 0 EN (periodic)

    // wait for 4 halves (s-registers only while interrupts are on)
1:  LA_ABS  s1, pp_halves
    lw      s1, 0(s1)
    li      s2, 4
    blt     s1, s2, 1b

    li      a4, TIMER_BASE
    sw      zero, 0x10(a4)              // stop the timer
    csrci   mstatus, 8
    sw      zero, DMA_CCTRL(a1)         // stop both channels
    sw      zero, DMA_CCTRL(a2)
2:  lw      t0, DMA_STATUS(a0)
    andi    t0, t0, 3
    bnez    t0, 2b
    LA_ABS  t1, _trap_entry
    csrw    mtvec, t1

    LA_ABS  t1, pp_halves
    lw      t0, 0(t1)
    CHECK   t0, 4
    LA_ABS  t1, pp_bad
    lw      t0, 0(t1)
    CHECK   t0, 0                       // no stray trap / source
    LA_ABS  t1, pp_log                  // order HT, TC, HT, TC and REMAINING
    lw      t0, 0(t1)
    CHECK   t0, 1
    lw      t0, 4(t1)
    CHECK   t0, PP_REM_HT
    lw      t0, 8(t1)
    CHECK   t0, 2
    lw      t0, 12(t1)
    CHECK   t0, PP_REM_TC
    lw      t0, 16(t1)
    CHECK   t0, 1
    lw      t0, 20(t1)
    CHECK   t0, PP_REM_HT
    lw      t0, 24(t1)
    CHECK   t0, 2
    lw      t0, 28(t1)
    CHECK   t0, PP_REM_TC
    lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_ERR | DMA_OVR
    lw      t1, DMA_CSTAT(a2)
    andi    t1, t1, DMA_ERR | DMA_OVR
    or      t0, t0, t1
    CHECK   t0, 0                       // no overrun, no error
    lw      t0, 0x08(a3)
    andi    t0, t0, 0x20
    CHECK   t0, 0                       // no SPI RX overrun
    sw      zero, 0x14(a3)              // CS off
    li      t1, HALT_ADDR
    li      t2, SIM_SPI_ADC_OFF
    sw      t2, 0(t1)
    TEST_END

// ---- interrupt handler (t0-t4, a4-a7 only) ----
    .text
    .balign 4
pp_handler:
    csrr    t0, mcause
    bltz    t0, 81f
    LA_ABS  t1, pp_bad                  // an exception: count it, skip it
    lw      t2, 0(t1)
    addi    t2, t2, 1
    sw      t2, 0(t1)
    csrr    t0, mepc
    addi    t0, t0, 4
    csrw    mepc, t0
    mret
81: li      a4, PLIC_CLAIM
    lw      a5, 0(a4)                   // claim
    li      t1, 6
    beq     a5, t1, 82f
    LA_ABS  t1, pp_bad                  // not the DMA
    lw      t2, 0(t1)
    addi    t2, t2, 1
    sw      t2, 0(t1)
    j       85f
82: li      a6, DMA_BASE + DMA_CH(1)
    lw      t1, DMA_CSTAT(a6)
    andi    t1, t1, DMA_HT
    beqz    t1, 83f
    PP_EVENT 1
    li      t1, DMA_HT
    sw      t1, DMA_CSTAT(a6)
83: lw      t1, DMA_CSTAT(a6)
    andi    t1, t1, DMA_TC
    beqz    t1, 85f
    PP_EVENT 2
    li      t1, DMA_TC
    sw      t1, DMA_CSTAT(a6)
85: beqz    a5, 86f
    sw      a5, 0(a4)                   // complete
86: mret

    .data
    .balign 4
dummy:      .word 0xFF
pp_halves:  .word 0
pp_bad:     .word 0
pp_log:     .fill 16, 4, 0xFFFFFFFF
    .bss
    .balign 64
ring:       .space 64
