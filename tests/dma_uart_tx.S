// SPDX-License-Identifier: Apache-2.0
// dma_uart_tx — TCM -> UART0 TX by DMA, paced by the TX FIFO level
// (REQSEL 4: TX not full, fixed destination). The harness decodes UART0's
// TX pin and checks at the end that exactly the 24 message bytes were sent
// (UART0_EXPECT). The CPU waits for the transfer and for the transmitter
// to go idle, and checks the channel's end state. Then UART0 RX -> TCM
// (REQSEL 3) with 4 bytes sent by the harness.
#include "test.h"

    UART0_EXPECT msg, 24

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN
    li      a3, UART0_BASE
    li      t1, 16
    sw      t1, 0x10(a3)                // 16 clocks per bit

    LA_ABS  t1, msg
    sw      t1, DMA_SRC(a1)
    sw      a3, DMA_DST(a1)             // TXDATA
    li      t1, 24                      // more than the 16-entry TX FIFO
    sw      t1, DMA_COUNT(a1)
    li      t1, DMA_EN | DMA_SINC | DMA_REQ(4)
    sw      t1, DMA_CCTRL(a1)
1:  lw      t0, DMA_CSTAT(a1)
    andi    t0, t0, DMA_BUSY
    bnez    t0, 1b
2:  lw      t0, 0x08(a3)                // UART0 STATUS: TX idle and TX level 0
    li      t1, 0x1F01
    and     t0, t0, t1
    li      t1, 1
    bne     t0, t1, 2b

    lw      t0, DMA_CSTAT(a1)
    CHECK   t0, 0x03
    lw      t0, DMA_REM(a1)
    CHECK   t0, 0
    lw      t0, DMA_CUR_DST(a1)
    sub     t0, t0, a3
    CHECK   t0, 0
    lw      t0, DMA_CUR_SRC(a1)
    LA_ABS  t1, msg + 96
    sub     t0, t0, t1
    CHECK   t0, 0
    lw      t0, 0x08(a3)
    andi    t0, t0, 0x10                // no RX overrun (nothing received)
    CHECK   t0, 0

    // ---- UART0 RX -> TCM (REQSEL 3: RX not empty): the harness sends
    //      0xA1..0xA4 on UART0 RX, one byte after the other ----
    addi    a2, a0, DMA_CH(1)
    addi    t1, a3, 4
    sw      t1, DMA_SRC(a2)             // RXDATA (fixed)
    LA_ABS  t1, rxbuf
    sw      t1, DMA_DST(a2)
    li      t1, 4
    sw      t1, DMA_COUNT(a2)
    li      t1, DMA_EN | DMA_DINC | DMA_REQ(3)
    sw      t1, DMA_CCTRL(a2)
    li      s1, 0xA1
    li      s2, 4                       // REMAINING expected after each byte + 1
3:  li      t1, HALT_ADDR
    ori     t2, s1, SIM_UART0_SEND
    sw      t2, 0(t1)
    addi    s2, s2, -1
4:  lw      t0, DMA_REM(a2)             // wait until the DMA has moved it
    bne     t0, s2, 4b
    addi    s1, s1, 1
    bnez    s2, 3b
    LA_ABS  t1, rxbuf
    lw      t0, 0(t1)
    lw      t2, 12(t1)
    slli    t2, t2, 8
    or      t0, t0, t2
    CHECK   t0, 0xA4A1                  // first and last byte
    lw      t0, 4(t1)
    lw      t2, 8(t1)
    slli    t2, t2, 8
    or      t0, t0, t2
    CHECK   t0, 0xA3A2
    lw      t0, DMA_CSTAT(a2)
    CHECK   t0, 0x03
    lw      t0, 0x08(a3)
    andi    t0, t0, 0x14                // RX empty again, no overrun
    CHECK   t0, 0
    TEST_END

    .bss
    .balign 4
rxbuf:  .space 16

    .data
    .balign 4
msg:    .word 'D', 'M', 'A', ' ', 't', 'o', ' ', 'U', 'A', 'R', 'T', '0', ' ', 'o', 'k', ','
        .word ' ', '2', '4', ' ', 'B', 'y', 't', '\n'
