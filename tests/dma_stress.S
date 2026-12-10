// SPDX-License-Identifier: Apache-2.0
// dma_stress — everything at once on the shared resources.
//   DMA ch0: TCM -> TCM copy, circular (re-copies the same 64 words until
//            stopped), so it asks for TCM port A all the time.
//   DMA ch1: SPI RX -> TCM ring (REQSEL 1), 16 samples from the harness's
//            ramp "ADC" on CS1 (sample k = 0x30 + k).
//   CPU, 16 rounds, each: one SPI TX byte (clocks one ADC sample; the CPU
//   polls TX full), a GPIO OUT write + read-back, a UART0 TX byte (first 8
//   rounds), 8 TCM stores + loads, and a MAC pass (TCM port B) over the
//   words it just stored. All CPU regions are disjoint from the DMA's.
// Checked: every CPU load / GPIO read-back / MAC sum, the DMA copy, the
// ring, the UART0 bytes (harness), no SPI RX overrun, ch0 stops cleanly
// (BUSY 0 after EN clear) and ch1 ends with TC.
#include "test.h"
#define N    16
#define NC   64
    UART0_EXPECT msg, 8
    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    addi    a2, a0, DMA_CH(1)
    li      a3, SPI_BASE
    li      a4, UART0_BASE
    li      a5, GPIO_BASE
    // source pattern for ch0: A[i] = 3 * i + 7
    LA_ABS  t2, buf_a
    li      t1, 0
1:  slli    t3, t1, 1
    add     t3, t3, t1
    addi    t3, t3, 7
    slli    t4, t1, 2
    add     t4, t4, t2
    sw      t3, 0(t4)
    addi    t1, t1, 1
    li      t4, NC
    bne     t1, t4, 1b
    // peripherals
    li      t1, 16
    sw      t1, 0x10(a4)                // UART0: 16 clocks per bit
    li      t1, 7
    sw      t1, 0x10(a3)                // SPI DIV 7
    li      t1, 1
    sw      t1, 0x0C(a3)                // EN, mode 0, manual CS
    li      t1, 2
    sw      t1, 0x14(a3)                // CS1 asserted
    li      t1, HALT_ADDR
    li      t2, SIM_SPI_ADC_ON
    sw      t2, 0(t1)
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN, MAX_BURST 4
    // ch1: SPI RXDATA -> ring (RX not empty)
    addi    t1, a3, 4
    sw      t1, DMA_SRC(a2)
    LA_ABS  t1, ring
    sw      t1, DMA_DST(a2)
    li      t1, N
    sw      t1, DMA_COUNT(a2)
    li      t1, DMA_EN | DMA_DINC | DMA_REQ(1)
    sw      t1, DMA_CCTRL(a2)
    // ch0: buf_a -> buf_b, circular, free-running
    LA_ABS  t1, buf_a
    sw      t1, DMA_SRC(a1)
    LA_ABS  t1, buf_b
    sw      t1, DMA_DST(a1)
    li      t1, NC
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_SINC | DMA_DINC | DMA_CIRC
    sw      t1, DMA_CCTRL(a1)

    // ---- CPU rounds (s0 = round, s1 = error count) ----
    li      s0, 0
    li      s1, 0
    LA_ABS  s2, work
    LA_ABS  s3, msg
round:
2:  lw      t0, 0x08(a3)                // SPI STATUS: wait while TX full
    andi    t0, t0, 2
    bnez    t0, 2b
    li      t0, 0xFF
    sw      t0, 0(a3)                   // SPI TX: one frame = one ADC sample
    slli    t1, s0, 4
    xori    t1, t1, 0x5A5
    sw      t1, 0x00(a5)                // GPIO OUT
    lw      t2, 0x00(a5)
    beq     t1, t2, 3f
    addi    s1, s1, 1
3:  li      t0, 8
    bge     s0, t0, 4f
    slli    t1, s0, 2
    add     t1, t1, s3
    lw      t1, 0(t1)
    sw      t1, 0(a4)                   // UART0 TX (8 bytes < the 16-entry FIFO)
4:  // 8 TCM stores, then loads: work[j] = 8 * round + j
    li      t1, 0
5:  slli    t2, s0, 3
    add     t2, t2, t1
    slli    t3, t1, 2
    add     t3, t3, s2
    sw      t2, 0(t3)
    addi    t1, t1, 1
    li      t0, 8
    bne     t1, t0, 5b
    li      t1, 0
    li      t4, 0                       // sum of the loads
6:  slli    t3, t1, 2
    add     t3, t3, s2
    lw      t2, 0(t3)
    slli    t0, s0, 3
    add     t0, t0, t1
    beq     t0, t2, 7f
    addi    s1, s1, 1
7:  add     t4, t4, t2
    addi    t1, t1, 1
    li      t0, 8
    bne     t1, t0, 6b
    // MAC pass over the same words (port B): acc = sum
    MAC_CLEAR
    li      t1, 0
    li      t2, 1
8:  slli    t3, t1, 2
    add     t3, t3, s2
    MAC     t2, t3
    addi    t1, t1, 1
    li      t0, 8
    bne     t1, t0, 8b
    MAC_RDLO t5
    slli    t0, s0, 6
    addi    t0, t0, 28                  // 64 * round + 28
    beq     t0, t5, 9f
    addi    s1, s1, 1
9:  beq     t4, t5, 10f
    addi    s1, s1, 1
10: addi    s0, s0, 1
    li      t0, N
    bne     s0, t0, round

    // ---- ch1 done (16 samples), then stop ch0 ----
11: lw      t0, DMA_CSTAT(a2)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 11b
    li      t1, DMA_SINC | DMA_DINC | DMA_CIRC
    sw      t1, DMA_CCTRL(a1)           // EN = 0: stops after the beat in progress
12: lw      t0, DMA_STATUS(a0)
    andi    t0, t0, 3
    bnez    t0, 12b
    CHECK   s1, 0                       // CPU loads, GPIO read-backs, MAC sums
    CHECK   s0, N
    // DMA copy: buf_b == buf_a
    LA_ABS  t2, buf_a
    LA_ABS  t3, buf_b
    li      t1, 0
    li      s4, 0
13: lw      t4, 0(t2)
    lw      t5, 0(t3)
    beq     t4, t5, 14f
    addi    s4, s4, 1
14: addi    t2, t2, 4
    addi    t3, t3, 4
    addi    t1, t1, 1
    li      t0, NC
    bne     t1, t0, 13b
    CHECK   s4, 0
    // ring[i] = 0x30 + i
    LA_ABS  t2, ring
    li      t1, 0
    li      s4, 0
15: slli    t3, t1, 2
    add     t3, t3, t2
    lw      t4, 0(t3)
    addi    t0, t1, 0x30
    beq     t4, t0, 16f
    addi    s4, s4, 1
16: addi    t1, t1, 1
    li      t0, N
    bne     t1, t0, 15b
    CHECK   s4, 0
    lw      t0, DMA_CSTAT(a2)
    CHECK   t0, 0x03                    // ch1: HT + TC, no ERR / OVR, idle
    lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_ERR | DMA_OVR | DMA_BUSY
    CHECK   t0, 0                       // ch0: stopped, no error
    lw      t0, 0x08(a3)
    andi    t0, t0, 0x38                // SPI: no RX overrun, RX FIFO empty
    CHECK   t0, 0
17: lw      t0, 0x08(a4)                // UART0: TX idle, level 0
    li      t1, 0x1F01
    and     t0, t0, t1
    li      t1, 1
    bne     t0, t1, 17b
    TEST_END

    .data
    .balign 4
msg:    .word 0x44, 0x4D, 0x41, 0x2D, 0x53, 0x54, 0x52, 0x53     // "DMA-STRS"
    .bss
    .balign 4
buf_a:  .space 4 * NC
buf_b:  .space 4 * NC
ring:   .space 4 * N
work:   .space 32
