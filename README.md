<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-P-2.0
-->

# i686 processor core

jg86 is the VHDL-2008 x86 CPU for the CoreTensor open-source PC. It
targets the Pentium II base instruction set, including real and protected
mode, segmentation, paging and x87 floating point. The i686 SoC
instantiates the core with the PC peripherals, interrupt routing and
memory fabric.

```mermaid
flowchart LR
    MEM["Memory fabric"] <--> CACHE["I/D caches and paging"]
    CACHE --> FETCH["Fetch and x86 decode"]
    FETCH --> UOP["Micro-op pipeline"]
    UOP <--> SEQ["Complex instruction and trap executor"]
    UOP <--> CACHE
```

| Feature | Current RTL |
| --- | --- |
| Execution | Variable-length x86 decode, a micro-op sequencer and a five-stage backend. The microcoded executor handles complex instructions, interrupts and exceptions. |
| Address translation | Segmentation, split instruction/data TLBs and a shared page walker for legacy paging and PAE. |
| Memory and I/O | Separate 4 KiB I/D caches, write-through data caching, a 32-bit AXI4 data port, a separate I/O port bus and A20 gating. |
| Platform and floating point | Vectored interrupts, NMI, snoop invalidation and lock sidebands. The x87 unit includes an 80-bit stack, arithmetic units and microcoded transcendentals. |

The generated decode and micro-op tables share an ISA description.
See [BUGS.md](BUGS.md) and [test exclusions](tests/skip.mk) for known
issues and coverage limits.

## Build and verify

```sh
git clone https://github.com/CoreTensor/jg86.git
cd jg86
make setup
make check
make unit-test MODULE=alu
```

Local validation uses GHDL, Python 3, NASM and QEMU i386. The gate
covers enabled unit and integration tests, instruction comparisons
against QEMU and the PSL smoke run. The ECP5 harness boots from local
BRAM and uses POST LEDs. The [i686 SoC](https://github.com/CoreTensor/soc)
provides the wider system integration.

See [DESIGN.md](DESIGN.md) for integration and implementation details and [CONTRIBUTING.md](CONTRIBUTING.md) for the development workflow.

## License

Copyright 2026 CoreTensor Inc.

This source describes Open Hardware and is licensed under the CERN-OHL-P v2
(CERN Open Hardware Licence Version 2 - Permissive). You may redistribute
and modify this documentation and make products using it under the terms of
the CERN-OHL-P v2 (https://cern.ch/cern-ohl). This documentation is
distributed WITHOUT ANY EXPRESS OR IMPLIED WARRANTY, INCLUDING OF
MERCHANTABILITY, SATISFACTORY QUALITY AND FITNESS FOR A PARTICULAR PURPOSE.
Please see the CERN-OHL-P v2 for applicable conditions.

Source location: https://github.com/CoreTensor/jg86

See [LICENSE](LICENSE).
