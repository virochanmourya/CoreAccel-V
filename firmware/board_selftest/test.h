// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// CoreAccel-V on-board self-test: test.h for the directed tests on silicon
//
// The directed tests (tests/*.S) are built unchanged against this header
// (it comes first on the include path). It includes tests/common/test.h and
// replaces three macros:
//
//   TEST_BEGIN  reads mcycle into board_t0 as the very first instruction, then
//               zeroes x1..x31 (the boot ROM leaves registers set; in xsim the
//               test starts from reset), then does what the original does
//   CHECK       as the original, but .expected is an allocated section: the
//               board link script loads it into TCM, so the board compares
//               the signature itself (elf2hex still finds .expected for xsim)
//   TEST_END    reads mcycle into t0, stores to HALT_ADDR (xsim halts and
//               checks the signature there; the RTL ignores the store), then
//               runs board_report:
//                 "BT <name> PASS cyc=<hex> n=<hex>"            or
//                 "BT <name> FAIL cyc=<hex> n=<hex> i=<first bad index>
//                  got=<hex> exp=<hex> nm=<mismatches>"   (i = fffffffe: the
//                  number of CHECKs done differs from the number expected)
//               on UART0 with the CTRL and DIV values it had at _start (the
//               boot ROM's: TX/RX on, loader baud), waits for the transmitter
//               to go idle, and writes the system-control software-reset key:
//               the BOOT=rom chip is back in the boot ROM's UART loader.
//               A test that sets board_no_reset (.set board_no_reset, 1)
//               spins instead (the watchdog test).
//
// cyc = mcycle(TEST_END) - mcycle(_start). In xsim the same two mcycle reads
// are the first and the last write of x5 in the commit trace, so the board
// and the simulation measure exactly the same interval of the same image.
// board_report never writes x5.
// ============================================================================
#define TEST_END ORIG_TEST_END
#include "../../tests/common/test.h"
#undef TEST_END

#define SYSCTL_SW_RESET   0xC0008010
#define SW_RESET_KEY_VAL  0x53525354
#define BT_STR(x) #x
#define BT_XSTR(x) BT_STR(x)

.purgem TEST_BEGIN
.macro TEST_BEGIN
    .section .text.init, "ax", @progbits
    .globl _start
_start:
    csrr    t0, mcycle
    LA_ABS  t1, board_t0
    sw      t0, 0(t1)
    li      t2, UART0_BASE              // UART0 CTRL and DIV as the boot ROM left
    lw      t0, 0x0C(t2)                //  them: board_report restores them (a test
    sw      t0, 4(t1)                   //  may change the divisor or loop back)
    lw      t0, 0x10(t2)
    sw      t0, 8(t1)
    .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    li      x\r, 0
    .endr
    la      s11, begin_signature
    la      t6, _trap_entry
    csrw    mtvec, t6
.endm

.purgem CHECK
.macro CHECK reg, exp
    sw      \reg, 0(s11)
    addi    s11, s11, 4
    .pushsection .expected, "a", @progbits
    .word   \exp
    .popsection
.endm

// putc a0 (uses t1, t2); puts a0 = string (uses a0, a1, t1, t2, ra in a6);
// puthex a0 (uses a1-a3, t1, t2, ra in a7)
.macro TEST_END
    csrr    t0, mcycle
    li      t6, HALT_ADDR
    sw      zero, 0(t6)
    j       board_report
    ORIG_TEST_END

    .section .text.board, "ax", @progbits
    .balign 4
board_report:
    csrci   mstatus, 8
    csrw    mie, zero
    LA_ABS  t1, board_spin
    csrw    mtvec, t1
    LA_ABS  t1, board_t0
    lw      t2, 0(t1)
    sub     s0, t0, t2                  // s0 = cycles
    LA_ABS  a0, begin_signature
    sub     s1, s11, a0
    srli    s1, s1, 2                   // CHECKs done
    LA_ABS  a1, board_exp_begin
    LA_ABS  a2, board_exp_end
    sub     s2, a2, a1
    srli    s2, s2, 2                   // CHECKs expected
    li      s3, 0                       // mismatches
    li      s4, -1                      // first bad index
    li      s5, 0
    li      s6, 0
    beq     s1, s2, 1f
    li      s3, 1
    li      s4, -2
    j       3f
1:  li      s7, 0
2:  beq     s7, s2, 3f
    slli    t1, s7, 2
    add     t2, a0, t1
    lw      a3, 0(t2)
    add     t2, a1, t1
    lw      a4, 0(t2)
    beq     a3, a4, 4f
    addi    s3, s3, 1
    bgez    s4, 4f
    mv      s4, s7
    mv      s5, a3
    mv      s6, a4
4:  addi    s7, s7, 1
    j       2b
3:  li      t1, UART0_BASE              // UART0 back to the loader's settings:
    LA_ABS  t2, board_t0                //  CTRL first (TX on, no loopback), let
    lw      a3, 4(t2)                   //  the test's last bytes leave, then DIV,
    sw      a3, 0x0C(t1)                //  and clear the sticky error flags
    li      a4, 0x1F01
8:  lw      a3, 0x08(t1)
    and     a3, a3, a4
    li      a5, 1
    bne     a3, a5, 8b
    lw      a3, 8(t2)
    sw      a3, 0x10(t1)
    li      a3, 0x30
    sw      a3, 0x08(t1)
    LA_ABS  a0, board_s_bt
    jal     board_puts
    LA_ABS  a0, board_name
    jal     board_puts
    LA_ABS  a0, board_s_pass
    beqz    s3, 5f
    LA_ABS  a0, board_s_fail
5:  jal     board_puts
    LA_ABS  a0, board_s_cyc
    jal     board_puts
    mv      a0, s0
    jal     board_puthex
    LA_ABS  a0, board_s_n
    jal     board_puts
    mv      a0, s2
    jal     board_puthex
    beqz    s3, 6f
    LA_ABS  a0, board_s_i
    jal     board_puts
    mv      a0, s4
    jal     board_puthex
    LA_ABS  a0, board_s_got
    jal     board_puts
    mv      a0, s5
    jal     board_puthex
    LA_ABS  a0, board_s_exp
    jal     board_puts
    mv      a0, s6
    jal     board_puthex
    LA_ABS  a0, board_s_nm
    jal     board_puts
    mv      a0, s3
    jal     board_puthex
6:  LA_ABS  a0, board_s_eol
    jal     board_puts
    li      t1, UART0_BASE              // wait: TX FIFO empty and transmitter idle
    li      t2, 0x1F01
7:  lw      a1, 0x08(t1)
    and     a1, a1, t2
    li      a2, 1
    bne     a1, a2, 7b
    .ifdef board_no_reset
    j       board_spin
    .else
    li      t1, SYSCTL_SW_RESET
    li      t2, SW_RESET_KEY_VAL
    sw      t2, 0(t1)
    .endif
board_spin:
    j       board_spin

board_putc:                             // a0 = byte
    li      t1, UART0_BASE
1:  lw      t2, 0(t1)                   // bit 31: TX FIFO full
    bltz    t2, 1b
    sw      a0, 0(t1)
    ret
board_puts:                             // a0 = NUL-terminated string
    mv      a6, ra
    mv      a1, a0
1:  lbu     a0, 0(a1)
    beqz    a0, 2f
    jal     board_putc
    addi    a1, a1, 1
    j       1b
2:  mv      ra, a6
    ret
board_puthex:                           // a0 = word, 8 hex digits
    mv      a7, ra
    mv      a2, a0
    li      a3, 28
1:  srl     a0, a2, a3
    andi    a0, a0, 15
    addi    a0, a0, '0'
    li      t1, '9'
    ble     a0, t1, 2f
    addi    a0, a0, 'a' - '9' - 1
2:  jal     board_putc
    addi    a3, a3, -4
    bgez    a3, 1b
    mv      ra, a7
    ret

    .section .rodata.board, "a", @progbits
board_name:   .asciz BT_XSTR(BOARD_NAME)
board_s_bt:   .asciz "BT "
board_s_pass: .asciz " PASS"
board_s_fail: .asciz " FAIL"
board_s_cyc:  .asciz " cyc="
board_s_n:    .asciz " n="
board_s_i:    .asciz " i="
board_s_got:  .asciz " got="
board_s_exp:  .asciz " exp="
board_s_nm:   .asciz " nm="
board_s_eol:  .asciz "\r\n"
    .section .data.board, "aw", @progbits
    .balign 4
board_t0:     .word 0                 // mcycle at _start
board_uctl:   .word 0                 // UART0 CTRL at _start
board_udiv:   .word 0                 // UART0 DIV at _start
.endm
