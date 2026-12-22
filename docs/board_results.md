# Board results (Digilent Basys 3)

First bring-up of CoreAccel-V on the Basys 3 (xc7a35tcpg236-1), 2026-11-26.
Nothing was wired to the board: only the USB cable (JTAG and the USB-UART).
Nobody pressed a button or moved a switch during the run.

## Bitstreams

The default and BOOT=rom bitstreams were built from a pre-release build of the
v0.8.0 RTL (the DMA / 2-master interconnect design), which differs from v0.8.0
only in the sysctl VERSION value (0.6.4); their reports carry that stamp. The
hello variant was built from the same RTL with another IMEM/TCM image. All three were loaded over JTAG into the
FPGA's configuration memory only; the QSPI flash was not written.

| Bitstream | How | Timing (one run) | Used for |
|---|---|---|---|
| default | `make bit` | WNS +0.167 ns, WHS +0.027 ns | JTAG smoke test (DONE = 1) |
| default + hello image | `make bit BIT_DIR=... BIT_IMEM=... BIT_TCM=...` (no RTL change) | WNS +0.279 ns, WHS +0.030 ns | banner on UART0 |
| BOOT=rom | `make bit-rom` (loader at 115200 baud, UART0 divisor 868) | WNS +0.101 ns, WHS +0.035 ns | loader and every test below |

None had DRC errors. Pin check: every pin in `constraints/cpu_pipeline_top.xdc`
was compared with the Basys 3 reference manual and the Digilent master XDC.
UART0 TX is A18 (FPGA output) and RX is B18 (FPGA input). The only switch and
button pins in use are inputs (BTNC reset, SW13/SW14 boot straps, SW15 clock
strap), and no output or GPIO pin is on a switch or button. No XDC change was
needed.

First output, from the default build with the hello image:

```
CoreAccel-V hello ID=43415631 VER=00060004 BOOT=00000200 RST=00000001 MCYCLE=0007f2e9 RUN=00000001
```

VER is the sysctl VERSION register: 0x0006_0004 (0.6.4) in that pre-release
build. v0.8.0 reports 0x0008_0000 (0.8.0).

## Boot ROM loader (`scripts/load.py` protocol)

Each load sends the full 8 KB IMEM and 4 KB TCM in 256-byte frames, then the
jump frame. A load takes about 3.75 s, mostly waiting for each frame's ACK.

| Check | Result |
|---|---|
| Load `hello`, banner on UART0, software reset | banner received, RST_CAUSE = PIN |
| Load it again (proves the software reset returned to the boot ROM) | banner received, RST_CAUSE = PIN + SW, run counter 2 (SCRATCH3 survived) |
| Frame 3 sent once with one byte inverted | NAK (0x15), then ACK (0x06) on the resend; the program ran |
| `imem_limit`: 8173 of the 8192 IMEM bytes, straight-line code | PASS, 1863 cycles (same as xsim) |
| UART framing errors | 0 |

## Self-test

`scripts/board_selftest.py` builds the directed tests from `tests/` without
changing them, using `firmware/board_selftest/test.h`, which goes first on the
include path. That header keeps the test bodies and replaces three macros:

- `TEST_BEGIN` reads `mcycle`, then clears the registers.
- `CHECK` puts the expected values into TCM.
- `TEST_END` reads `mcycle`, compares the signature on the chip and prints
  one line on UART0, for example `BT alu_basic PASS cyc=0000009d n=0000001d`.
  Then it does a software reset back into the boot ROM.

The same ELF also runs in xsim. There, the cycle count is the difference
between the first and the last write of x5 in the commit trace. These are the
same two `mcycle` reads, so the board and xsim measure exactly the same
interval of exactly the same image.

Some tests have board versions (in `firmware/board_selftest/tests/`):

- `dma_uart_tx_board`: UART0 keeps the loader's baud rate. The host checks the
  24 bytes the DMA sends and sends the 4 bytes for the RX half.
- `dma_pingpong_board`: same timer -> SPI -> circular TCM ring flow. With
  nothing on the SPI pins it checks the interrupt order HT, TC, HT, TC, the
  count, ch1 REMAINING at each interrupt (8, 16), no overrun, no error and a
  clean stop, but not the sample values.
- `rst_sw_arm`/`rst_sw_check` and `wdt_arm`/`wdt_check`: run in pairs. The
  host loads the second program after the reset. The watchdog test locks a
  0.3 s watchdog and lets it fire.

| Group | Test | Board | Board cycles | xsim | xsim cycles | Same |
|---|---|---|---|---|---|---|
| ISA, branches, forwarding, loads/stores | alu_basic | PASS | 157 | PASS | 157 | yes |
|  | branch_all | PASS | 247 | PASS | 247 | yes |
|  | jal_jalr | PASS | 119 | PASS | 119 | yes |
|  | load_use | PASS | 132 | PASS | 132 | yes |
|  | subword | PASS | 250 | PASS | 250 | yes |
|  | misaligned | PASS | 618 | PASS | 618 | yes |
|  | store_load_ctrl | PASS | 79 | PASS | 79 | yes |
|  | store_load_tcm | PASS | 147 | PASS | 147 | yes |
|  | tcm_alias_store | PASS | 178 | PASS | 178 | yes |
|  | wb_id_bypass | PASS | 82 | PASS | 82 | yes |
|  | fwd_ex_ex | PASS | 87 | PASS | 87 | yes |
|  | fwd_mem_ex | PASS | 82 | PASS | 82 | yes |
|  | fwd_priority | PASS | 85 | PASS | 85 | yes |
|  | fwd_x0 | PASS | 88 | PASS | 88 | yes |
|  | hold_drain | PASS | 106 | PASS | 106 | yes |
| M extension | mext_mul | PASS | 873 | PASS | 873 | yes |
|  | mext_div | PASS | 4463 | PASS | 4463 | yes |
|  | mext_b2b | PASS | 806 | PASS | 806 | yes |
|  | mext_random | PASS | 8279 | PASS | 8279 | yes |
| CSRs, traps, MRET | csr_rw | PASS | 303 | PASS | 303 | yes |
|  | csr_counters | PASS | varies | PASS | 19 | no (note) |
|  | csr_illegal | PASS | 627 | PASS | 627 | yes |
|  | illegal | PASS | 719 | PASS | 719 | yes |
|  | trap_sync | PASS | 883 | PASS | 883 | yes |
|  | trap_precise | PASS | 940 | PASS | 940 | yes |
| MAC | mac_single | PASS | 136 | PASS | 136 | yes |
|  | mac_back_to_back | PASS | 94 | PASS | 94 | yes |
|  | mac_carry | PASS | 150 | PASS | 150 | yes |
|  | mac_fwd | PASS | 102 | PASS | 102 | yes |
|  | mac_readshift | PASS | 298 | PASS | 298 | yes |
|  | mac_saturation | PASS | 109 | PASS | 109 | yes |
|  | mac_status | PASS | 4852 | PASS | 4852 | yes |
|  | mac_tcm_raw | PASS | 72 | PASS | 72 | yes |
| Bus faults, MMIO | bus_err | PASS | 631 | PASS | 631 | yes |
|  | unmapped | PASS | 377 | PASS | 377 | yes |
|  | mmio | PASS | 8836 | PASS | 8836 | yes |
| Timer interrupt, PLIC | irq_timer | PASS | 619 | PASS | 619 | yes |
|  | plic | PASS | 807 | PASS | 807 | yes |
|  | plic2 | PASS | 558 | PASS | 558 | yes |
| DMA | dma_regs | PASS | 1131 | PASS | 1131 | yes |
|  | dma_copy | PASS | 9154 | PASS | 9154 | yes |
|  | dma_abort | PASS | 2290 | PASS | 2290 | yes |
|  | dma_err | PASS | 2859 | PASS | 2859 | yes |
|  | dma_overrun | PASS | 885 | PASS | 885 | yes |
|  | dma_uart_tx_board | PASS | varies | PASS | 246477 | no (note) |
|  | dma_pingpong_board | PASS | 6849 | PASS | 6849 | yes |
| Software reset, watchdog, reset cause | rst_sw_arm | PASS | 91 | not simulated | - | - |
|  | rst_sw_check | PASS | 116 | not simulated | - | - |
|  | wdt_arm | PASS | 121 | not simulated | - | - |
|  | wdt_check | PASS | 107 | not simulated | - | - |
| Loader | imem_limit | PASS | 1863 | PASS | 1863 | yes |
| Informational | gpio_loopback | FAIL | 158 | PASS | 158 | yes |
|  | gpio_loopback_slow | PASS | 20133 | PASS | 20133 | yes |

Notes on the table:

- `csr_counters` writes `mcycle` itself, so the measured interval depends on
  the value `mcycle` starts with. That value is much larger on the board, which
  ran the boot ROM first. The test's own CHECKs compare exact cycle deltas,
  and they pass.
- `dma_uart_tx_board` waits for bytes from the host, so its length depends on
  the host's timing.
- `gpio_loopback` reads the I2C lines right after releasing them. On the board
  only the pad pull-ups pull them high, because there are no external 2.2 kOhm
  pull-ups. `gpio_loopback_slow` waits 2000 cycles before reading and passes.
  So the failure comes from the board setup, not from the logic.
- The `rst`/`wdt` pairs need the boot ROM and real resets, so they are not
  simulated. On the board, RST_CAUSE read SW only after the software reset and
  WDT only after the watchdog. SCRATCH2 survived both resets, and the reset
  cleared the watchdog's EN and LOCK bits.

## Soak

The 50 counted tests in a loop for 30 minutes (`board_selftest.py soak`):
**10 loops, 500 of 500 passed**, 0 load errors, 0 UART framing errors, and no
JTAG re-programming was needed. Every deterministic test took the same number
of cycles in all 10 loops, equal to xsim.

## Not tested on the board

These need wiring or a person at the board:

- I2C (no target, no pull-ups) and SPI data (nothing on the Pmod).
- PWM and input capture, GPIO pin input/output, the legacy telemetry UART on
  JB1.
- The boot-mode and clock-select straps. In the RTL these bitstreams were
  built from, they were latched only while the reset pin (BTNC) was held.
  After JTAG configuration alone, BOOT read 0 whatever SW13/SW14 were set
  to, because the 2-cycle power-on reset ended before the strap synchroniser
  had a sample. So the board always started in UART-loader mode here.
  **Fixed in the RTL, not yet confirmed on the board:** the power-on reset
  is now held `POR_CYCLES` (16) clock edges after the pin releases
  (`por_timer`, in `rst_gen` and `clk_gen`), so the latches see the
  synchronised straps with no BTNC press. In simulation, `strap_por` and
  `boot_strap_por` (with `+NO_PIN_RESET`) read BOOT = 0x200 and time out
  respectively on the old RTL, and pass on the new one.
- The LEDs and the 7-segment display (not looked at), the reset button.
- The tests that need testbench-only models or hooks: `uart0`, `spi`,
  `i2c_*`, `gpio`, `timers`, `irq_ext`, `sysctl` (replaced by the rst/wdt
  pairs), the bus hang/wait tests, `dma_spi_rx`, `dma_stress`, `dma_timeout`,
  `dma_tmo_long`, `dma_arb_slow`, the `boot_*` tests and the unit tests.

## Reproduce

```
make bit-rom
vivado -mode batch -nojournal -nolog -source scripts/board_program.tcl -tclargs build/bit/rom/cpu_pipeline_top.bit
python3 scripts/board_selftest.py build
python3 scripts/board_selftest.py sim
python3 scripts/board_selftest.py loader --port /dev/ttyUSB1
python3 scripts/board_selftest.py run --port /dev/ttyUSB1 --rom-bit build/bit/rom/cpu_pipeline_top.bit
python3 scripts/board_selftest.py soak --port /dev/ttyUSB1 --minutes 30
```
