# Getting started

How to simulate CoreAccel-V, build it for the Basys 3, and run programs on the
board. Run every command from the repository root.

## Tools

| Tool | Used for |
|---|---|
| Vivado 2026.1 (with xsim) | Simulation, synthesis, implementation, programming the board |
| xPack `riscv-none-elf-gcc` 15.2 | Tests, boot ROM, firmware |
| Python 3 | Image conversion, test generation, program loader |
| `pyserial` | Talking to the board (`load.py --port`, `board_selftest.py`) |
| Docker | Lint only. Verilator runs in the LibreLane container |

### Tool paths

The default paths are examples from one machine. Override them with these
variables if your tools are elsewhere:

| Variable | Default | Used by | If the default does not exist |
|---|---|---|---|
| `RISCV_PREFIX` | `/opt/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-` | `Makefile` | Set it. For a toolchain on `PATH`, use `riscv-none-elf-` |
| `GCC` | `riscv-none-elf-gcc` in the same directory | `board_selftest.py` | Falls back to `riscv-none-elf-gcc` on `PATH` |
| `VIVADO_SETTINGS` | `/tools/Xilinx/2026.1/Vivado/settings64.sh` | `Makefile`, `board_selftest.py`, `timing_sweep.sh` | Falls back to the Vivado tools on `PATH` |
| `LIBRELANE_IMAGE` | `ghcr.io/librelane/librelane:3.0.17` | `make lint` | Docker pulls the image |

For example:

```sh
make regress RISCV_PREFIX=riscv-none-elf- VIVADO_SETTINGS=/opt/Xilinx/2026.1/Vivado/settings64.sh
```

## Simulation and lint

```sh
make regress              # build and run every test, then print a summary
make test T=boot_uart     # run one test
make lint                 # Verilator -Wall, five configurations
```

`T` is the name of a file in `tests/` without `.S`, a unit testbench from
`tb/unit/` without the `tb_` prefix, or `mext_random`, the generated multiply
and divide test.

Two options stress the pipeline and the bus. They work with `regress` and
`test`:

| Option | Effect |
|---|---|
| `HOLD=n` | Holds every TCM store in the EX stage for `n` cycles |
| `WAIT=n` or `WAIT=rand` | Adds wait states to every bus access |

The full test plan runs `HOLD` from 0 to 3 with `WAIT` set to 0, `rand` and 3,
which is 12 combinations.

Lint covers the default build, the boot ROM build, the DMA with 1 and with 4
channels, and the ASIC clock multiplexer.

## Bitstreams

There are two builds:

| Command | Program comes from | Output |
|---|---|---|
| `make bit` | The bitstream. Changing the program means rebuilding | `build/bit/default/` |
| `make bit-rom` | UART, through the boot ROM, at 115200 baud | `build/bit/rom/` |

By default both start with the original ECG demo from `firmware/` in memory.
Set `BIT_IMEM` and `BIT_TCM` to the hex files of another program to change
that. `make fw` builds the demo alone, and `make bootrom` builds the boot ROM
alone.

To program the board over USB:

```sh
vivado -mode batch -nojournal -nolog -source scripts/board_program.tcl \
    -tclargs build/bit/rom/cpu_pipeline_top.bit
```

This does not write the flash, so the design is lost when the board is powered
off.

## Loading a program

With the boot ROM bitstream on the board, set switches SW13 and SW14 to 0 to
select the UART loader. The switches are read after the board is programmed
and each time the centre button (BTNC) is pressed. Reading them without a
button press is a recent fix that has not been confirmed on the board yet. See
[board results](board_results.md#not-tested-on-the-board).

```sh
python3 scripts/load.py --port /dev/ttyUSB1 program.elf
```

Link the program with code in instruction memory at `0x0000_0000` (8 KB) and
all data in TCM at `0x8000_0000` (4 KB).
[`firmware/coreaccel_v.ld`](../firmware/coreaccel_v.ld) is a linker script for
C programs. The [architecture page](current_architecture.md#8-boot) describes
the loader protocol.

## On-board self-test

The self-test loads the directed tests onto the board one at a time and checks
the result of each. The `sim` step runs the same images in xsim, so the cycle
counts can be compared.

```sh
python3 scripts/board_selftest.py build
python3 scripts/board_selftest.py sim
python3 scripts/board_selftest.py run --port /dev/ttyUSB1
```

[Board results](board_results.md) has the latest run and the full procedure.

## Timing sweep

Slack moves by about 0.15 ns between implementation runs, so timing is checked
over several runs with different placer and router directives:

```sh
scripts/timing_sweep.sh <out_dir> <imem_hex>
```

The script does three runs by default. Set `RUNS` to a list of
`place:route` directive pairs to change them. The published results use six
runs. Keep the memory image fixed when comparing results, because the default
build turns it into logic.
