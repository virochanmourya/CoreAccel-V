// SPDX-License-Identifier: Apache-2.0
// imem_limit — loader check near the IMEM size limit: ~7.9 KB of straight-line
// code (IMEM is 8 KB), so the last instructions sit in the top of IMEM. Each
// block adds its index to a0; the CHECKs prove every block ran, in order.
#include "test.h"
#define BLOCKS 900
    TEST_BEGIN
    li      a0, 0
    li      a1, 0
    .set    k, 1
    .rept   BLOCKS
    addi    a0, a0, k & 0x3FF
    xori    a1, a1, k & 0x3FF
    .set    k, k + 1
    .endr
    CHECK   a0, (BLOCKS * (BLOCKS + 1)) / 2
    CHECK   a1, 900                    // XOR of 1..900 (900 = 0 mod 4)
    TEST_END
