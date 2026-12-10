// SPDX-License-Identifier: Apache-2.0
// wdt_arm — board only, first half of the watchdog test: clear RST_CAUSE,
// mark SCRATCH2, start the watchdog with a 30,000,000-cycle (0.3 s) timeout
// and LOCK it, report, then spin without the software reset
// (board_no_reset): the watchdog resets the chip back into the boot ROM.
// wdt_check, loaded next, checks the cause.
#include "test.h"
#define RST_CAUSE 0x0C
#define SCRATCH2  0x28
#define WDT_CTRL  0x40
#define WDT_LOAD  0x44
    .set    board_no_reset, 1
    TEST_BEGIN
    li      a0, SYSCTL_BASE
    li      t1, 7
    sw      t1, RST_CAUSE(a0)
    lw      t0, RST_CAUSE(a0)
    CHECK   t0, 0
    li      t1, 0x5744A11E
    sw      t1, SCRATCH2(a0)
    li      t1, 30000000
    sw      t1, WDT_LOAD(a0)
    li      t1, 3                       // EN + LOCK
    sw      t1, WDT_CTRL(a0)
    lw      t0, WDT_CTRL(a0)
    CHECK   t0, 3
    sw      zero, WDT_CTRL(a0)          // locked: ignored
    lw      t0, WDT_CTRL(a0)
    CHECK   t0, 3
    TEST_END
