# CoreAccel-V

CoreAccel-V is a RISC-V system-on-chip written from scratch in SystemVerilog.
It pairs a five-stage RV32IM core with a custom multiply-accumulate unit for
signal processing, and adds DMA, interrupts, a UART boot loader and a set of
microcontroller peripherals. It runs at 100 MHz on a Digilent Basys 3
(Artix-7) FPGA board.

The long-term goal is to take the design to layout on the open GF180MCU
process. That work is planned in the [roadmap](ROADMAP.md).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/block-diagram-dark.svg">
  <img src="docs/images/block-diagram-light.svg" alt="Block diagram: the five-stage core with its MAC unit and tightly coupled memory shares an AXI4 bus with a two-channel DMA controller. A bridge connects the bus to the APB4 peripherals." width="100%">
</picture>

## Overview

| Part | Details |
|---|---|
| Core | RV32IM_Zicsr, machine mode, five-stage in-order pipeline with forwarding and precise traps |
| MAC unit | 32 × 32-bit signed multiply into a 72-bit saturating accumulator, with the second operand streamed from memory |
| Memory | 8 KB instruction memory and 4 KB dual-port data memory (TCM) |
| Interconnect | AXI4 bus shared by the core and the DMA, with an APB4 bridge to the peripherals |
| DMA | 2 channels, triggered by software, FIFO level or timer, with a circular mode |
| Peripherals | UART, SPI, I2C, 16 GPIO, 2 timers, 4 PWM outputs, 2 capture inputs, interrupt controller (PLIC), watchdog |
| Boot | Program built into the bitstream, or loaded over UART by a boot ROM with CRC checking |

### The MAC unit

The MAC unit is driven by custom instructions on the CUSTOM-0 opcode. Each
`MAC` multiplies a register by a word that the unit reads from TCM through
its own port, so the second operand needs no separate load. The result can be
read back with rounding, shifting and saturation in one instruction.

[`firmware/mac_intrinsics.h`](firmware/mac_intrinsics.h) wraps the instructions
for C. A Q15 dot product looks like this:

```c
#include "mac_intrinsics.h"

int32_t dot_q15(const int32_t *x, const int32_t *coeff, uint32_t n)
{
    mac_clear();
    for (uint32_t i = 0; i < n; i++)
        mac_multiply_accumulate(x[i], &coeff[i]);   /* acc += x[i] * coeff[i] */
    return mac_read_q15();                          /* round, shift by 15, saturate */
}
```

## Results

Implementation results for the Artix-7 xc7a35t at 100 MHz, using Vivado 2026.1:

| Build | Worst setup slack | LUTs | Flip-flops | Block RAM | DSP slices |
|---|---|---|---|---|---|
| Default | +0.275 ns | 6,439 (31%) | 4,932 (12%) | 1 | 8 |
| With boot ROM | +0.142 ns | 7,798 (37%) | 5,062 (12%) | 1 | 8 |

Slack is the worst of six place-and-route runs, all of which meet timing.
[How these were measured](docs/reports/README.md).

The regression has 78 tests: directed assembly programs, a random test
generator for multiply and divide, and unit testbenches. All of them pass with
SystemVerilog assertions enabled, at every combination of pipeline stalls and
bus wait states in the test plan. Verilator lint is clean.

## Status

Every block passes in simulation. Bring-up on the board is still in
progress:

| Block | Simulation | Basys 3 |
|---|---|---|
| Core, MAC unit, memories, traps and interrupts | Passing | Passing |
| DMA, UART, boot loader, watchdog, software reset | Passing | Passing |
| SPI, I2C, GPIO pins, PWM and capture | Passing | Not tested yet |
| Boot-mode and clock-select switches | Passing | Fix in RTL, not confirmed yet |

On the board, 50 self-tests pass, and they passed 500 out of 500 times in a
30-minute soak. These runs used a pre-release build of v0.8.0. The
[board results](docs/board_results.md) list every test with its cycle count
next to simulation.

Known limitations:

- The AXI4 bus carries one transaction at a time.
- There is no cache, external memory or `fence.i`.
- Booting from SPI flash is not implemented.
- Pin assignments for the untested peripherals may still change.

## Getting started

You need Vivado 2026.1, the xPack `riscv-none-elf-gcc` 15.2 toolchain and
Python 3. Docker is needed only for lint. If your tools are not in the default
locations, set the paths described in the
[getting started guide](docs/getting_started.md#tool-paths).

Run the tests:

```sh
git clone https://github.com/virochanmourya/CoreAccel-V.git
cd CoreAccel-V
make test T=alu_basic    # one test
make regress             # all tests, with a summary
```

Build the bitstream with the boot ROM, program the board over USB, and load a
program over UART:

```sh
make bit-rom
vivado -mode batch -source scripts/board_program.tcl -tclargs build/bit/rom/cpu_pipeline_top.bit
python3 scripts/load.py --port /dev/ttyUSB1 program.elf
```

The [getting started guide](docs/getting_started.md) covers the other builds,
the test options and the on-board self-test.

## Documentation

| Document | Contents |
|---|---|
| [Getting started](docs/getting_started.md) | Tools, builds, tests, loading programs |
| [Architecture](docs/current_architecture.md) | Pipeline, MAC instructions, memory map, registers, boot protocol, verification |
| [Board results](docs/board_results.md) | What has been tested on the Basys 3 |
| [Implementation reports](docs/reports/README.md) | Timing, utilisation and power |
| [Roadmap](ROADMAP.md) | Remaining bring-up, ASIC flow, later features |

## Repository layout

```
rtl/          SystemVerilog sources
tb/           Testbench, assertions, device models and unit tests
tests/        Directed assembly tests
boot/         Boot ROM loader
firmware/     Board self-test, and the original ECG demo
gui/          Desktop viewer for the ECG demo
scripts/      Program loader, test and Vivado scripts
constraints/  Basys 3 pin and timing constraints
docs/         Documentation and implementation reports
```

## License

Licensed under the [Apache License 2.0](LICENSE).
