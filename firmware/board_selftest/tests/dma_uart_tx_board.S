// SPDX-License-Identifier: Apache-2.0
// dma_uart_tx_board — board version of tests/dma_uart_tx.S. TCM -> UART0 TX
// by DMA (REQSEL 4: TX not full), then UART0 RX -> TCM (REQSEL 3) with 4
// bytes 0xA1..0xA4. Differences from the xsim test:
// - UART0 keeps its reset divisor (the loader's baud rate): the host reads
//   the 24 DMA bytes on the USB-UART and checks them (board_selftest.py, from
//   the UART0_EXPECT symbol), so this checks DMA -> UART0 TX on silicon.
// - The host sends 0xA1..0xA4 after it has the 24 bytes. The xsim hook
//   stores (SIM_UART0_SEND) stay, so the same image also runs in xsim; the
//   RTL ignores them on the board. The wait after each byte is "REMAINING <=
//   expected" instead of "==", because on the board the 4 bytes can all be in
//   the RX FIFO before the channel starts. A ~1-bit-time pause comes before
//   each hook store (in xsim the harness's send of the previous byte is still
//   driving its stop bit when REMAINING drops).
#include "test.h"

    UART0_EXPECT msg, 24

    TEST_BEGIN
    li      a0, DMA_BASE
    addi    a1, a0, DMA_CH(0)
    li      t1, 0x401
    sw      t1, DMA_CTRL(a0)            // GEN
    li      a3, UART0_BASE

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
3:  li      t1, 300                     // ~1 bit time: in xsim the harness's
5:  addi    t1, t1, -1                  //  previous stop bit must end before the
    bnez    t1, 5b                      //  next byte's start bit
    li      t1, HALT_ADDR
    ori     t2, s1, SIM_UART0_SEND
    sw      t2, 0(t1)
    addi    s2, s2, -1
4:  lw      t0, DMA_REM(a2)             // wait until the DMA has moved it
    bgtu    t0, s2, 4b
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
