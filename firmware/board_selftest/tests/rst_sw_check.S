// SPDX-License-Identifier: Apache-2.0
// rst_sw_check — board only, second half of the software-reset test (after
// rst_sw_arm): RST_CAUSE = SW only, SCRATCH2 survived, the watchdog is at its
// reset values, and the cause clears with W1C.
#include "test.h"
#define RST_CAUSE 0x0C
#define SCRATCH2  0x28
#define WDT_CTRL  0x40
#define WDT_LOAD  0x44
    TEST_BEGIN
    li      a0, SYSCTL_BASE
    lw      t0, RST_CAUSE(a0)
    CHECK   t0, 4
    lw      t0, SCRATCH2(a0)
    CHECK   t0, 0x5357A11E
    lw      t0, WDT_CTRL(a0)
    CHECK   t0, 0
    lw      t0, WDT_LOAD(a0)
    CHECK   t0, 0xFFFFFFFF
    li      t1, 4
    sw      t1, RST_CAUSE(a0)
    lw      t0, RST_CAUSE(a0)
    CHECK   t0, 0
    sw      zero, SCRATCH2(a0)
    TEST_END
