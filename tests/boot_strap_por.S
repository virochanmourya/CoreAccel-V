// SPDX-License-Identifier: Apache-2.0
// boot_strap_por — boot ROM test: boot mode 1 on the strap pins and no press
// of the reset pin (+NO_PIN_RESET: as after FPGA configuration). The ROM must
// see mode 1 and jump to the preloaded IMEM without a UART load; if it reads
// the synchronisers' power-up value 0 instead, it waits in the UART loader
// and the test times out. BOOT and the reset cause are checked as well.
#include "test.h"

    .globl  test_boot_rom
    .set    test_boot_rom, 1
    .globl  test_boot_case
    .set    test_boot_case, 3
    .globl  test_boot_mode
    .set    test_boot_mode, 1
    .globl  test_clk_sel
    .set    test_clk_sel, 1
    .globl  test_no_pin_reset
    .set    test_no_pin_reset, 1

#define SC_BOOT  0x08
#define SC_CAUSE 0x0C

    TEST_BEGIN
    li      t0, SYSCTL_BASE
    lw      a0, SC_BOOT(t0)
    CHECK   a0, 0x00000301          // [1:0] boot mode 1, [8] clock select 1, [9] PLL lock
    lw      a1, SC_CAUSE(t0)
    CHECK   a1, 0x00000001          // PIN
    TEST_END
