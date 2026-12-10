// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// hello — first program on the board. Prints one banner line on UART0 (at
// its current divisor) with the system-control registers:
//   "CoreAccel-V hello ID=<CHIP_ID> VER=<VERSION> BOOT=<BOOT> RST=<RST_CAUSE>
//    MCYCLE=<mcycle> RUN=<n>"
// RUN counts the runs since the last pin reset (SCRATCH3, which only the pin
// reset clears; the first run after configuration prints 1).
// Then: HELLO_SPIN defined (default build: the program is in the IMEM
// LUT-ROM and starts at reset) -> spin; otherwise (BOOT=rom: loaded by the
// boot ROM) -> software reset, which returns to the boot ROM's loader.
// Registers only, no stack; strings in TCM (.rodata).
// ============================================================================
#define UART0_BASE  0xC0001000
#define SYSCTL_BASE 0xC0008000

    .section .text.init, "ax", @progbits
    .globl _start
_start:
    li      s0, SYSCTL_BASE
    lw      s1, 0x2C(s0)                // SCRATCH3: run counter
    addi    s1, s1, 1
    sw      s1, 0x2C(s0)
    la      a0, s_hello
    jal     puts
    lw      a0, 0x00(s0)
    jal     puthex
    la      a0, s_ver
    jal     puts
    lw      a0, 0x04(s0)
    jal     puthex
    la      a0, s_boot
    jal     puts
    lw      a0, 0x08(s0)
    jal     puthex
    la      a0, s_rst
    jal     puts
    lw      a0, 0x0C(s0)
    jal     puthex
    la      a0, s_mcyc
    jal     puts
    csrr    a0, mcycle
    jal     puthex
    la      a0, s_run
    jal     puts
    mv      a0, s1
    jal     puthex
    la      a0, s_eol
    jal     puts
    li      t1, UART0_BASE              // wait: TX FIFO empty and transmitter idle
    li      t2, 0x1F01
1:  lw      a1, 0x08(t1)
    and     a1, a1, t2
    li      a2, 1
    bne     a1, a2, 1b
#ifndef HELLO_SPIN
    li      t2, 0x53525354              // "SRST": software reset -> boot ROM
    sw      t2, 0x10(s0)
#endif
spin:
    j       spin

putc:                                   // a0 = byte
    li      t1, UART0_BASE
1:  lw      t2, 0(t1)                   // bit 31: TX FIFO full
    bltz    t2, 1b
    sw      a0, 0(t1)
    ret
puts:                                   // a0 = string
    mv      a6, ra
    mv      a1, a0
1:  lbu     a0, 0(a1)
    beqz    a0, 2f
    jal     putc
    addi    a1, a1, 1
    j       1b
2:  mv      ra, a6
    ret
puthex:                                 // a0 = word
    mv      a7, ra
    mv      a2, a0
    li      a3, 28
1:  srl     a0, a2, a3
    andi    a0, a0, 15
    addi    a0, a0, '0'
    li      t1, '9'
    ble     a0, t1, 2f
    addi    a0, a0, 'a' - '9' - 1
2:  jal     putc
    addi    a3, a3, -4
    bgez    a3, 1b
    mv      ra, a7
    ret

    .section .rodata
s_hello: .asciz "CoreAccel-V hello ID="
s_ver:   .asciz " VER="
s_boot:  .asciz " BOOT="
s_rst:   .asciz " RST="
s_mcyc:  .asciz " MCYCLE="
s_run:   .asciz " RUN="
s_eol:   .asciz "\r\n"
