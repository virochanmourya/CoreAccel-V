# CoreAccel-V

CoreAccel-V is a small RISC-V SoC written in SystemVerilog: a 5-stage
RV32IM_Zicsr core with a custom multiply-accumulate (MAC) unit, tightly
coupled data memory, an AXI4 / APB4 peripheral bus shared with a DMA
controller, the usual microcontroller peripherals and a UART boot loader. It targets the Digilent
Basys 3 (Xilinx Artix-7) at 100 MHz today. The goal is to take a single core
to GDS on the GF180MCU open PDK. See [ROADMAP.md](ROADMAP.md).

Details: [docs/current_architecture.md](docs/current_architecture.md).

## Block diagram

```mermaid
flowchart TB
  pins["clk · reset · straps"] --> clkrst["clk_gen + rst_gen"]
  clkrst --> CORE

  subgraph CORE["CoreAccel-V core · RV32IM + Zicsr · 5-stage pipeline"]
    direction LR
    ROM["Boot ROM 4 KB"] --> IF
    IMEM["IMEM 8 KB"] --> IF
    IF --> ID --> EX --> MEM --> WB
    EX --- MD["MUL / DIV"]
    EX --- MAC["MAC unit<br/>72-bit accumulator"]
    EX <-->|"port A"| PA["port-A arbiter<br/>CPU / DMA"]
    PA <--> TCM["TCM 4 KB<br/>dual-port"]
    TCM -->|"port B"| MAC
    MEM --- CSR["CSRs · traps<br/>mtimer"]
  end

  CORE -->|"AXI4 master 0"| ARB["AXI4 2:1 arbiter<br/>shared bus · one transaction"]
  DMA["DMA · 2 channels"] -->|"AXI4 master 1"| ARB
  DMA <-->|"TCM port A"| PA
  ARB --> DEMUX["AXI4 demux"]
  DEMUX --> DEF["Default slave<br/>(DECERR)"]
  DEMUX --> WIN["IMEM write window"]
  WIN -->|"program load"| CORE
  DEMUX --> BR["AXI4 → APB4 bridge"]
  BR --> APB

  subgraph APB["APB4 peripherals · 4 KB slots"]
    direction LR
    LEG["Legacy page"]
    UART["UART0"]
    SPI["SPI master"]
    I2C["I2C master"]
    GPIO["GPIO ×16"]
    TMR["Timers · PWM · capture"]
    DMAR["DMA registers"]
    SYS["Sysctl + watchdog"]
    PLIC["PLIC"]
  end

  PLIC -->|"external IRQ"| CORE
  DMAR --- DMA
  UART -->|"FIFO requests"| DMA
  SPI -->|"FIFO requests"| DMA
  TMR -->|"match pulses"| DMA

  classDef bootrom fill:#fde2c4,stroke:#d9822b,color:#000
  class ROM,WIN bootrom
```

Orange blocks: BOOT=rom build only.

## Features

- **Core:** RV32I + M + Zicsr, machine mode, 5-stage in-order pipeline.
  Forwarding to EX, a one-bubble load-use stall, branches resolved in EX
  (2-cycle penalty), precise traps taken in MEM, MRET, and timer and
  external (PLIC) interrupts.
- **MAC unit (CUSTOM-0):** `acc += rs1 x TCM[rs2]` into a 72-bit
  saturating accumulator. The second operand streams from the TCM's second
  port. There are saturating and rounding/shifting reads and a sticky
  overflow flag.
- **Memory:** Harvard. 8 KB IMEM for code, and a 4 KB TCM (block RAM, dual
  port) for all data and the stack.
- **Bus:** a shared AXI4 bus with two masters, the core and the DMA. A 2:1
  round-robin arbiter passes one transaction at a time. Each master has a
  256-cycle timeout, which counts only while that master owns the bus (or
  waits behind the other master's timed-out transaction). The AXI4
  demultiplexer has a decode-error default slave, and an AXI4-to-APB4
  bridge feeds 4 KB peripheral slots. Every CPU bus error becomes a precise
  access fault.
- **DMA:** 2 channels, one word per beat, between any two word addresses
  (TCM through a shared TCM port A, everything else over the bus).
  Software, FIFO-level (SPI, UART0) and timer-match triggers, circular
  mode, half/full-transfer, error and overrun flags with interrupts
  (PLIC source 6). The CPU is stalled for at most MAX_BURST cycles in a
  row when both want TCM port A.
- **Peripherals:** UART0 (FIFOs, interrupts), SPI master (modes 0-3, 2 chip
  selects), I2C master, 16 GPIO with edge and level interrupts, two 32-bit
  timers, 4 PWM outputs, 2 capture inputs, a PLIC, system control (IDs,
  straps, reset cause, software reset, watchdog), and the original legacy
  page (bit-bang I2C, telemetry UART, 7-segment display).
- **Clock, reset, boot:** clock-select strap, reset generator with reset
  causes, and two builds. The default build runs from IMEM. The BOOT=rom
  build adds a boot ROM with a CRC-checked UART loader, a writable IMEM and
  a host script (`scripts/load.py`).

## Memory map

| Address | What |
|---|---|
| 0x0000_0000 | IMEM, 8 KB (instruction fetch only) |
| 0x0001_0000 | boot ROM, 4 KB (BOOT=rom build) |
| 0x1000_0000 | IMEM write window, 8 KB, word writes only (BOOT=rom build) |
| 0x8000_0000 | TCM, 4 KB (data, stack) |
| 0xC000_0000 | legacy page; mtime/mtimecmp at 0xC000_0100 (core-local) |
| 0xC000_1000 | UART0 |
| 0xC000_2000 | SPI |
| 0xC000_3000 | I2C |
| 0xC000_4000 | GPIO |
| 0xC000_5000 | timers, PWM, capture |
| 0xC000_6000 | DMA controller |
| 0xC000_8000 | system control and watchdog |
| 0xC400_0000 | PLIC |
| other | access fault |

Register maps: [docs/current_architecture.md](docs/current_architecture.md#6-peripherals-and-register-maps).

## Tools

| Tool | Used for |
|---|---|
| Vivado 2026.1 (xsim) | simulation, synthesis, implementation |
| Verilator (in the LibreLane container `ghcr.io/librelane/librelane:3.0.17`, via Docker) | lint only |
| xPack `riscv-none-elf-gcc` 15.2 | tests, boot ROM, firmware (`RISCV_PREFIX` in the Makefile) |
| Python 3 | hex conversion, test generator, loader (`pyserial` for `load.py --port`) |

### Toolchain paths

The install paths in the `Makefile` and the scripts are examples from one
machine. Override them for yours; the defaults need not exist:

| Variable | Default | Read by | If it does not exist |
|---|---|---|---|
| `RISCV_PREFIX` | `/opt/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-` | `Makefile` | set it (for example `RISCV_PREFIX=riscv-none-elf-` for a toolchain on `PATH`) |
| `GCC` | the same toolchain's `riscv-none-elf-gcc` | `scripts/board_selftest.py` | `riscv-none-elf-gcc` on `PATH` |
| `VIVADO_SETTINGS` | `/tools/Xilinx/2026.1/Vivado/settings64.sh` | `Makefile`, `scripts/board_selftest.py`, `scripts/timing_sweep.sh` | skipped; the `vivado` / `xsim` on `PATH` are used |
| `LIBRELANE_IMAGE` | `ghcr.io/librelane/librelane:3.0.17` | `Makefile` (`make lint`) | pulled by Docker |

For example: `make regress VIVADO_SETTINGS=/opt/Xilinx/2026.1/Vivado/settings64.sh`,
or `GCC=riscv-none-elf-gcc python3 scripts/board_selftest.py build`.

## Commands

```
make regress                 # build and run every test, print a summary
HOLD=2 WAIT=rand make regress  # the same with stores held in EX and random bus wait states
make test T=boot_uart        # one test (tests/<name>.S, or a unit test tb/unit/tb_<name>.sv)
make lint                    # Verilator -Wall, five configurations: default, BOOT=rom, DMA_NCH=1, DMA_NCH=4, ASIC clock mux
make bootrom                 # boot/loader.S -> build/boot/bootrom.hex
make bit                     # default bitstream + reports -> build/bit/default/
make bit-rom                 # BOOT=rom bitstream (115200 baud loader) -> build/bit/rom/
make fw                      # legacy demo firmware -> build/fw/
scripts/timing_sweep.sh <out_dir> <imem_hex>   # several implementation runs on one netlist
```

Loading a program on a BOOT=rom board (boot-mode switches SW13/SW14 at 0,
the UART loader; the straps are read at JTAG configuration and on every
BTNC press, see [docs/board_results.md](docs/board_results.md)):

```
python3 scripts/load.py --port /dev/ttyUSB1 program.elf
```

On-board self-test (directed tests on the board through the loader, each
compared with the same image in xsim):

```
python3 scripts/board_selftest.py build                # images -> build/board/
python3 scripts/board_selftest.py sim                  # same images in xsim
python3 scripts/board_selftest.py run --port /dev/ttyUSB1
```

## Status

| Item | Result |
|---|---|
| Tests | 78 (directed, unit and generated). All pass at HOLD = 0..3 with WAIT = 0, rand and 3 |
| Lint | Verilator `-Wall`: 0 warnings in all five configurations (default, BOOT=rom, DMA_NCH=1, DMA_NCH=4, ASIC clock mux) |
| Timing, default build | closed at 100 MHz: 6 of 6 implementation runs pass, worst WNS +0.225 ns |
| Timing, BOOT=rom build | closed at 100 MHz: 6 of 6 runs pass, worst WNS +0.019 ns (the other five +0.101 or more) |
| Utilisation (timing runs) | default 6436 LUTs, 4928 FFs, 1 BRAM tile, 8 DSP48E1; BOOT=rom 7792 LUTs (1432 as LUTRAM), 5057 FFs |
| Sweep vs single run | The timing and utilisation rows above are the worst of the six-run sweep (`scripts/timing_sweep.sh`, fixed reference IMEM image): default 6436 LUTs, BOOT=rom WNS +0.019 ns. [docs/reports/](docs/reports/) holds one `make bit` / `make bit-rom` run of a pre-release build of the v0.8.0 RTL (only the sysctl VERSION value differs) with default directives and the legacy demo firmware: default 6393 LUTs, BOOT=rom WNS +0.101 ns. The default build synthesises its IMEM image into LUT-ROM, so the LUT count follows the image, and WNS moves by about 0.15 ns between runs |
| On the board (Basys 3) | BOOT=rom bitstream: the UART loader and 50 directed tests on silicon (see [docs/board_results.md](docs/board_results.md)); 44 of the 46 that also run in xsim take exactly the same number of cycles (the other two depend on the start value of mcycle or on host timing); 10-loop soak, 500 of 500 passed |

Timing is checked with six implementation runs (different placer and router
directives) on the same netlist, because one run moves by about 0.15 ns.

## Known limitations / not done yet

- **Board testing so far is the CPU, memories, interrupts, system control,
  DMA and UART0 only.** Nothing was wired to the board: I2C, SPI data,
  PWM/capture, GPIO pins, the strap switches and the LEDs/7-segment display
  are not tested on the board yet (see
  [docs/board_results.md](docs/board_results.md)).
- **Provisional pins:** the strap, SPI, GPIO, PWM and capture pins in
  `constraints/cpu_pipeline_top.xdc` are placeholders until the board
  bring-up.
- **No cache, no external memory.** These are later stages; see
  [ROADMAP.md](ROADMAP.md).
- **Shared bus:** the interconnect is a 2-master shared bus. It carries one
  transaction at a time: no per-slave arbitration and no outstanding
  transactions, so a DMA transfer to one slave also holds the bus for the
  other. Because both masters are single-outstanding, a fault that lets
  two transactions overlap shows only in the arbiter's unit test
  (`axi_ic`), not in the system tests.
- **DMA is not pipelined:** each beat reads, then writes, and asks for TCM
  port A for single cycles. So in the SoC the CPU is never stalled two
  cycles in a row by the DMA, and the MAX_BURST bound is reached only in
  the port-A unit test (`porta`).
- No `fence.i`. IMEM is writable only in the BOOT=rom build, through the
  window.
- The SPI-flash boot modes (2 and 3) fall back to the UART loader.
- **ASIC items:** the IMEM and boot ROM need SRAM/ROM macros, and their
  synchronous read needs a re-pipelined fetch stage. Also open: register
  file reset, reset style and reset tree, a CDC review of the synchronisers,
  and the pads. A pre-layout synthesis and timing study on GF180MCU has been
  done; place and route has not.
- `firmware/` is a legacy demo for the original peripheral page. It is not
  part of the verification flow. See [firmware/README.md](firmware/README.md).

## Repository layout

```
rtl/          SystemVerilog sources (rtl/rtl.f is the file list)
tb/           testbench: harness, monitors, SVA, bus and device models, unit tests
tests/        directed assembly tests (tests/common: harness macros, linker script)
boot/         boot ROM loader and its linker script
scripts/      hex conversion, test generator, loader, Vivado scripts
constraints/  Basys 3 XDC
docs/         architecture, future-scope study, implementation reports
firmware/     legacy ECG demo firmware
gui/          host GUI for the legacy demo's telemetry stream
```
