// SPDX-License-Identifier: Apache-2.0
// dma_pingpong — the real-time sampling pattern. Timer 0 matches every
// 200 cycles; ch0 (REQSEL 5, circular, COUNT 1) writes a dummy byte to SPI
// TXDATA on each match, which clocks one sample out of the harness's ramp
// "ADC" on CS1 (sample k = 0x30 + k). ch1 (REQSEL 1: SPI RX not empty,
// circular, COUNT 16) fills a 16-word ring; its HT and TC interrupts go
// through PLIC source 6 to the handler, which checks the finished half
// (8 samples, consecutive) and sums it with the MAC (TCM port B) while the
// DMA fills the other half (port A). Four halves = two laps of the ring.
// Checked at the end: 4 halves, no sample or sum error, no stray trap, no
// overrun, and both channels stop cleanly.
#include "test.h"

#define PLIC_CLAIM  (PLIC_BASE + 0x200004)

    EXPECT_OTHER_TRAPS 4                // one DMA interrupt per finished half

// Check one finished half at \base (not modified): 8 consecutive samples
// from pp_next, MAC sum = 8 * first + 28; errors counted in pp_err.
// Uses t0, t1, t3, t4, a7. Labels 71-73 (the macro is expanded twice).
.macro PP_ERR
    LA_ABS  t3, pp_err
    lw      t4, 0(t3)
    addi    t4, t4, 1
    sw      t4, 0(t3)
.endm
.macro PP_HALF base
    LA_ABS  t3, pp_next
    lw      t0, 0(t3)                   // first expected sample
    MAC_CLEAR
    li      t1, 0
71: slli    t3, t1, 2
    add     t3, t3, \base               // &x[j]
    li      t4, 1
    MAC     t4, t3                      // acc += 1 * TCM[&x[j]] (port B)
    lw      t4, 0(t3)                   // x[j] (port A)
    add     a7, t0, t1
    andi    a7, a7, 0xFF
    beq     a7, t4, 72f
    PP_ERR
72: addi    t1, t1, 1
    li      t3, 8
    bne     t1, t3, 71b
    MAC_RDLO t4
    slli    t3, t0, 3
    addi    t3, t3, 28                  // 8 * first + (0 + 1 + ... + 7)
    beq     t3, t4, 73f
    PP_ERR
73: addi    t0, t0, 8
    LA_ABS  t3, pp_next
    sw      t0, 0(t3)
    LA_ABS  t3, pp_halves
    lw      t4, 0(t3)
    addi    t4, t4, 1
    sw      t4, 0(t3)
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
    LA_ABS  t1, pp_err
    lw      t0, 0(t1)
    CHECK   t0, 0                       // samples and MAC sums all right
    LA_ABS  t1, pp_bad
    lw      t0, 0(t1)
    CHECK   t0, 0                       // no stray trap / source
    LA_ABS  t1, pp_next
    lw      t0, 0(t1)
    CHECK   t0, 0x30 + 32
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
    LA_ABS  t2, ring                    // first half done
    PP_HALF t2
    li      t1, DMA_HT
    sw      t1, DMA_CSTAT(a6)
83: lw      t1, DMA_CSTAT(a6)
    andi    t1, t1, DMA_TC
    beqz    t1, 85f
    LA_ABS  t2, ring + 32               // second half done
    PP_HALF t2
    li      t1, DMA_TC
    sw      t1, DMA_CSTAT(a6)
85: beqz    a5, 86f
    sw      a5, 0(a4)                   // complete
86: mret

    .data
    .balign 4
dummy:      .word 0xFF
pp_halves:  .word 0
pp_err:     .word 0
pp_bad:     .word 0
pp_next:    .word 0x30
    .bss
    .balign 64
ring:       .space 64
