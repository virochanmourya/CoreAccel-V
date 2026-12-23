# Implementation reports

Vivado 2026.1, part xc7a35tcpg236-1, 100 MHz clock. Each report is one
`make bit` / `make bit-rom` run (synth, opt, place, phys_opt, route with
default directives), and its first lines give the build and generics. The
two runs were made with a pre-release build of the v0.8.0 RTL (the DMA
controller and the 2-master interconnect), which differs from v0.8.0 only in
the sysctl VERSION value (0.6.4). The IMEM/TCM image is the legacy demo firmware
(`make fw`). In the default build that image is synthesised into the IMEM
LUT-ROM, so a different program changes the LUT count and the timing
slightly. Local paths and the host name have been removed.

| Build | WNS | WHS | Slice LUTs | LUT as memory | Registers | Block RAM tiles | DSP48E1 | Total power |
|---|---|---|---|---|---|---|---|---|
| default (`make bit`) | +0.167 ns | +0.027 ns | 6393 (30.7%) | 24 | 4927 | 1 | 8 | 0.147 W |
| BOOT=rom (`make bit-rom`) | +0.101 ns | +0.035 ns | 7792 (37.5%) | 1432 | 5057 | 1 | 8 | 0.154 W |

## Six-run sweep

One implementation run varies by about 0.15 ns, so the results in the
[top-level README](../../README.md#results) come from six runs with different
placer and router directives on one netlist, with a fixed reference IMEM image
(`scripts/timing_sweep.sh`). They were made after the power-on strap fix and
the redirect timing fix, which the single-run reports above do not include.
All six runs of each build meet timing:

| Build | Worst WNS | Slice LUTs | LUT as memory | Registers | Block RAM tiles | DSP48E1 |
|---|---|---|---|---|---|---|
| default | +0.275 ns | 6439 | not recorded | 4932 | 1 | 8 |
| BOOT=rom | +0.142 ns | 7798 | 1432 | 5062 | 1 | 8 |

Files: `default/` and `rom/`, each with `timing_summary.txt`,
`utilization.txt` and `power.txt`.
