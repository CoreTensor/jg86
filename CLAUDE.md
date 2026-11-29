<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# CLAUDE.md

## Project Overview

jg86: i686-compatible CPU (microcoded, x87 FPU, MMU, caches, AXI4). See
README.md and docs/architecture.md.

**Language constraint:** VHDL-2008 only. No Verilog, SystemVerilog, or Migen
(Verilog only for the ECP5 PLL wrapper).

## Layout

```
rtl/            CPU sources + isadata.toml (decode/µop/FPU ROMs are generated)
sim/            tb_cpu_i686
tests/vunit/    unit testbenches; tests/integration/ integration testbenches
tests/isa/tmpl/ ISA test templates (expanded to 16, 16-32, 32, 32-16)
tools/          difftest harness, ROM generators, FPU microassembler, coverage
fpga/ecp5/      ECP5 top, firmware, ecp5.mk
jg86.mk         project rules; sources.mk manifest; Makefile thin entry point
rtl-build/ common/   pinned submodules
```

Tools find the repository root by looking for this CLAUDE.md; keep it at
the root.

## Build

```bash
make fast                              # quick gate (~1 min) during development
make check                             # full validation (~5 min) before commit
make lint                              # syntax check
make unit-test MODULE=alu              # single unit test
make difftest-jg86 TEST=add_flags      # compare against QEMU i386 (MODE=16|16-32|32|32-16)
make waves-jg86 TEST=jmp               # waveform for GTKWave
make check RTL_BUILD=../rtl-build COMMON=../common   # live dependency checkouts
```

## ECP5 FPGA Synthesis

**Always use Docker**: `make docker-synth-jg86-ecp5`, never `make jg86-ecp5`
on the host. Run synthesis in the background and poll every 60s
(`docker logs --tail 5 <id>`). After every synthesis report Fmax, LUTs,
FFs, BRAMs, the bitstream path and its SHA256.

## Policies

- Known bugs are listed in BUGS.md. Record a bug you find but do not fix
  there; the commit that fixes a bug deletes its entry.
- If the test is correct, fix the RTL.
- Never commit code that breaks `make fast`; run `make check` before committing.
- Edit `rtl/isadata.toml` / `tools/fpu_ucode`, never the generated ROM VHDL.

## Debugging Sequence

1. `make lint`
2. `make fast`
3. Isolate: `make difftest-jg86 TEST=<test>`, `make unit-test MODULE=<mod>`,
   `make waves-jg86 TEST=<test>`
4. `make check`

New files carry the SPDX header (copyright CoreTensor Inc., license
CERN-OHL-S-2.0).
