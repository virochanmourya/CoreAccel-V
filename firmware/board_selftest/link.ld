/* SPDX-License-Identifier: Apache-2.0 */
/* CoreAccel-V on-board self-test link script: tests/common/link.ld, except
 * that .expected is loaded into TCM (board_exp_begin..board_exp_end), so the
 * board can compare the signature itself (see test.h here).
 * Harvard map
 *   IMEM 0x0000_0000  8 KB  .text only
 *   TCM  0x8000_0000  4 KB  .rodata, .data, .bss, stack (VMA = LMA)
 */
OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
    IMEM (rx)  : ORIGIN = 0x00000000, LENGTH = 8K
    TCM  (rwx) : ORIGIN = 0x80000000, LENGTH = 4K
}

SECTIONS
{
    .text : {
        *(.text.init)
        *(.text .text.*)
    } > IMEM

    .rodata : {
        *(.rodata .rodata.* .srodata .srodata.*)
    } > TCM

    .data : {
        *(.data .data.* .sdata .sdata.*)
    } > TCM

    .expected : {
        board_exp_begin = .;
        KEEP(*(.expected))
        board_exp_end = .;
    } > TCM

    .bss (NOLOAD) : {
        *(.bss .bss.* .sbss .sbss.* COMMON)
    } > TCM

    _stack_top = ORIGIN(TCM) + LENGTH(TCM);

}
