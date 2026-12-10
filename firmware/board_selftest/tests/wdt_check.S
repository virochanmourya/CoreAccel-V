// SPDX-License-Identifier: Apache-2.0
// wdt_check — board only, second half of the watchdog test (after wdt_arm):
// RST_CAUSE = WDT only, SCRATCH2 survived, the reset cleared EN and LOCK.
#include "test.h"
#define RST_CAUSE 0x0C
#define SCRATCH2  0x28
#define WDT_CTRL  0x40
    TEST_BEGIN
    li      a0, SYSCTL_BASE
    lw      t0, RST_CAUSE(a0)
    CHECK   t0, 2
    lw      t0, SCRATCH2(a0)
    CHECK   t0, 0x5744A11E
    lw      t0, WDT_CTRL(a0)
    CHECK   t0, 0
    li      t1, 2
    sw      t1, RST_CAUSE(a0)
    lw      t0, RST_CAUSE(a0)
    CHECK   t0, 0
    sw      zero, SCRATCH2(a0)
    TEST_END
