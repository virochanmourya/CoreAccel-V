// SPDX-License-Identifier: Apache-2.0
// strap_por — the straps read correctly out of the power-on reset with no
// press of the reset pin (+NO_PIN_RESET: as after FPGA configuration). Boot
// mode 2 and clock select 1 on the pins: BOOT must read them back, not the
// synchronisers' power-up value 0. Reset cause: PIN (the power-on reset).
#include "test.h"

    .globl  test_no_pin_reset
    .set    test_no_pin_reset, 1
    .globl  test_boot_mode
    .set    test_boot_mode, 2
    .globl  test_clk_sel
    .set    test_clk_sel, 1

#define SC_BOOT  0x08
#define SC_CAUSE 0x0C

    TEST_BEGIN
    li      t0, SYSCTL_BASE
    lw      a0, SC_BOOT(t0)
    CHECK   a0, 0x00000302          // [1:0] boot mode 2, [8] clock select 1, [9] PLL lock
    lw      a1, SC_CAUSE(t0)
    CHECK   a1, 0x00000001          // PIN
    TEST_END
