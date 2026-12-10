// SPDX-License-Identifier: Apache-2.0
// dma_spi_rx — SPI -> TCM by DMA, paced by the SPI FIFO levels. The
// harness's ramp "ADC" answers on CS1 (sample k = 0x30 + k). ch0 writes a
// dummy byte to SPI TXDATA whenever the TX FIFO has room (REQSEL 2, fixed
// source and destination); every byte sent clocks one sample in, and ch1
// moves it from SPI RXDATA to a TCM buffer whenever the RX FIFO is not
// empty (REQSEL 1, fixed source). The CPU checks the buffer, that the RX
// FIFO never overran and is empty, and the channels' end state.
#include "test.h"

#define N 32

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    addi    a2, a0, DMA_CH(1)
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN
    li      a3, SPI_BASE
    li      t1, 7
    sw      t1, 0x10(a3)                // DIV 7: SCK = clk / 16
    li      t1, 1
    sw      t1, 0x0C(a3)                // EN, mode 0, MSB first, manual CS
    li      t1, 2
    sw      t1, 0x14(a3)                // CS1 asserted
    li      t1, HALT_ADDR
    li      t2, SIM_SPI_ADC_ON
    sw      t2, 0(t1)

    // ch1: SPI RXDATA -> buf (REQSEL 1: RX not empty)
    addi    t1, a3, 4
    sw      t1, DMA_SRC(a2)
    LA_ABS  t1, buf
    sw      t1, DMA_DST(a2)
    li      t1, N
    sw      t1, DMA_COUNT(a2)
    li      t1, DMA_EN | DMA_DINC | DMA_REQ(1)
    sw      t1, DMA_CCTRL(a2)
    // ch0: dummy -> SPI TXDATA (REQSEL 2: TX not full)
    LA_ABS  t1, dummy
    sw      t1, DMA_SRC(a1)
    sw      a3, DMA_DST(a1)
    li      t1, N
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_REQ(2)
    sw      t1, DMA_CCTRL(a1)

1:  lw      t0, DMA_CSTAT(a2)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 1b

    // buf[i] = 0x30 + i
    LA_ABS  t2, buf
    li      t1, 0
    li      s0, 0
2:  slli    t3, t1, 2
    add     t3, t3, t2
    lw      t4, 0(t3)
    addi    t0, t1, 0x30
    beq     t4, t0, 3f
    addi    s0, s0, 1
3:  addi    t1, t1, 1
    li      t0, N
    bne     t1, t0, 2b
    CHECK   s0, 0
    lw      t0, 0(t2)
    CHECK   t0, 0x30
    lw      t0, 4 * (N - 1)(t2)
    CHECK   t0, 0x30 + N - 1
    lw      t0, 0x08(a3)                // SPI STATUS
    andi    t0, t0, 0x38                // RX overrun, RX full, RX not empty
    CHECK   t0, 0
    lw      t0, DMA_REM(a1)
    lw      t1, DMA_REM(a2)
    or      t0, t0, t1
    CHECK   t0, 0
    lw      t0, DMA_CSTAT(a1)
    lw      t1, DMA_CSTAT(a2)
    slli    t1, t1, 8
    or      t0, t0, t1
    CHECK   t0, 0x0303                  // both HT + TC, idle
    lw      t0, DMA_CUR_SRC(a2)
    addi    t1, a3, 4
    sub     t0, t0, t1
    CHECK   t0, 0                       // fixed source
    lw      t0, DMA_CUR_DST(a1)
    sub     t0, t0, a3
    CHECK   t0, 0                       // fixed destination

    sw      zero, 0x14(a3)              // CS off
    li      t1, HALT_ADDR
    li      t2, SIM_SPI_ADC_OFF
    sw      t2, 0(t1)
    TEST_END

    .data
    .balign 4
dummy:  .word 0xFF
    .bss
    .balign 4
buf:    .space 4 * N
