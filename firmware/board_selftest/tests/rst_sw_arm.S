// SPDX-License-Identifier: Apache-2.0
// rst_sw_arm — board only, first half of the software-reset test: clear
// RST_CAUSE (W1C), leave a mark in SCRATCH2 (reset by the pin only), and end
// as every board test does: software reset -> boot ROM. rst_sw_check, loaded
// next, checks the cause and the mark.
#include "test.h"
#define RST_CAUSE 0x0C
#define SCRATCH2  0x28
    TEST_BEGIN
    li      a0, SYSCTL_BASE
    li      t1, 7
    sw      t1, RST_CAUSE(a0)
    lw      t0, RST_CAUSE(a0)
    CHECK   t0, 0
    li      t1, 0x5357A11E
    sw      t1, SCRATCH2(a0)
    lw      t0, SCRATCH2(a0)
    CHECK   t0, 0x5357A11E
    TEST_END
