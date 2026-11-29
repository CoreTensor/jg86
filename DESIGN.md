<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# RTL Group Architecture Inventory: jg86

> Note: written against the g6 monorepo. Dependencies are now only the
> `common` repository (AXI packages); the SoC glue and PCI sources listed
> under "Included Shared RTL" are no longer compiled with jg86, and some
> file names (e.g. decode_rom16/32) have since been consolidated. See
> `sources.mk` for the current file list.

A multi-cycle microcoded i686-compatible CPU. The architecture uses a 2048×64-bit horizontal microcode ROM rather than hardwired control, simplifying complex x86 instruction semantics (string ops, protected mode transitions, TSS switching) at the cost of single-instruction throughput. The three-stage pipeline (fetch → decode → execute) feeds a legacy microcoded backend or an optional Phase 4+ µop RISC backend for higher IPC. Includes x87 FPU with CORDIC transcendentals, MMU with split I/D TLBs and 2-level page walker, and AXI4 memory interface with write-through D-cache.

## A) RTL Group Overview

| Item | Value |
|------|-------|
| **Group root** | `rtl/` |
| **Top-level entity** | `cpu_core` (`cpu_core.vhd`) |
| **Language** | VHDL-2008 |
| **Target** | i686-compatible CPU (Pentium II base ISA) |

### Included Shared RTL

| Directory | Evidence | Purpose |
|-----------|----------|---------|
| `common/rtl/` | `Makefile` includes `common/sources.mk`; `cpu_core.vhd` uses `work.pkg_axi4` | AXI4 bus packages |
| `soc/rtl/` | `Makefile` includes `soc/sources.mk`; CLONE_I686_VHDL_ALL includes SOC_RTL | AXI4 BRAM stub, SoC glue |

### External Interfaces

| Port Group | Signals | Direction | Protocol |
|------------|---------|-----------|----------|
| **Clock/Reset** | `clk`, `rst` | in | Single clock domain, sync active-high reset |
| **Memory** | `axi_mem_out`, `axi_mem_in` | master | AXI4 (32-bit data, burst capable) |
| **I/O Bus** | `io_addr`, `io_data_*`, `io_read/write`, `io_ready` | master | Simple valid/ready handshake |
| **Debug** | `dbg_*_out`, `halted`, `eip_out`, `eflags_out` | out | Direct signal observation |
| **A20 Gate** | `a20_enable` | in | Real mode address wrap control |

---

## B) Group Block Diagram (ASCII)

```
                                   ┌─────────────────────────────────────────────────────────┐
                                   │                   cpu_core [local]                       │
                                   │                   (cpu_core.vhd)                         │
                                   └───────────────────────┬─────────────────────────────────┘
                                                           │
        ┌──────────────────────────────────────────────────┼──────────────────────────────────────────────────┐
        │                                                  │                                                   │
        ▼                                                  ▼                                                   ▼
┌───────────────────┐                           ┌──────────────────┐                             ┌─────────────────────┐
│ FETCH STAGE [local]                           │ DECODE STAGE [local]                          │ EXECUTE STAGE [local]
├───────────────────┤                           ├──────────────────┤                             ├─────────────────────┤
│ fetch_ctrl        │◄──────────────────────────│ decoder          │───────decoded_fifo────────►│ executor (legacy)   │
│ icache            │                           │ decode_rom16     │                             │ microcode           │
│ ifetch_buffer     │                           │ decode_rom32     │                             │ alu                 │
│ smc_detector      │                           │ decoded_fifo     │                             │ fpu + fpu_alu       │
└────────┬──────────┘                           └──────────────────┘                             │ fpu_sequencer       │
         │                                                                                       │ exception_ctrl      │
         │                                                                                       └──────────┬──────────┘
         │                                                                                                  │
         │              ┌────────────────────────────────────────────────────────────────────────────────────┘
         │              │
         │              │     ┌───────────────────────────────────────────────┐
         │              │     │       µOP BACKEND (Phase 4+) [local]          │
         │              │     ├───────────────────────────────────────────────┤
         │              │     │ uop_core (integrator)                         │
         │              │     │   ├─ uop_rom (opcode→template)                │
         │              │     │   ├─ uop_sequencer (FSM)                      │
         │              │     │   ├─ uop_queue (16-entry FIFO)                │
         │              │     │   ├─ uop_pipeline (5-stage)                   │
         │              │     │   ├─ uop_hazard (RAW/WAW detection)           │
         │              │     │   ├─ uop_bypass (forwarding network)          │
         │              │     │   └─ uop_temp_rf (t0-t7)                      │
         │              │     └───────────────────────────────────────────────┘
         │              │
         ▼              ▼
┌──────────────────────────────────────┐         ┌───────────────────────────────────────────────┐
│    MEMORY SUBSYSTEM [local]          │         │         REGISTER FILES [local]                │
├──────────────────────────────────────┤         ├───────────────────────────────────────────────┤
│ cache_arbiter  ◄────► AXI4 Memory    │         │ regfile       : 8x32 GPR + EIP + EFLAGS       │
│   ├─ icache refill                   │         │ segfile       : 6 segment registers + cache   │
│   ├─ dcache refill                   │         │ control_regs  : CR0/CR2/CR3/CR4               │
│   ├─ page_walker                     │         │ descriptor_regs: GDTR/IDTR/LDTR/TR            │
│   └─ uncached I/O                    │         │ debug_regs    : DR0-DR7 (hw breakpoints)      │
│ mem_align_ctrl  (unaligned FSM)      │         └───────────────────────────────────────────────┘
│ dcache_ctrl                          │
│ dcache           (2-way, 4KB)        │         ┌───────────────────────────────────────────────┐
│ write_buffer     (4-entry coalesce)  │         │           MMU / PAGING [local]                │
│ mem_align        (byte lane steering)│         ├───────────────────────────────────────────────┤
└──────────────────────────────────────┘         │ mmu           : TLB lookup + page walk ctrl   │
                                                 │ itlb          : 32-entry I-TLB                │
                                                 │ dtlb          : 32-entry D-TLB                │
                                                 │ tlb_arbiter   : D>I priority to walker        │
                                                 │ tlb           : base 16-entry fully-assoc     │
                                                 │ page_walker   : 2-level page table walk       │
                                                 │ paging        : VA→PA translation (comb.)     │
                                                 └───────────────────────────────────────────────┘

                                                 ┌───────────────────────────────────────────────┐
                                                 │            SUPPORT [local]                    │
                                                 ├───────────────────────────────────────────────┤
                                                 │ addr_calc      : Effective address generation │
                                                 └───────────────────────────────────────────────┘
```

**Legend:** `[local]` = `rtl/`, `[shared]` = `common/rtl/` or `soc/rtl/`. All blocks above are local; shared RTL provides only packages (`pkg_axi4`, etc.).

---

## C) Major Blocks Table

| Block | Entity/Module | Location | Domain | Interfaces | Notes/Risks |
|-------|---------------|----------|--------|------------|-------------|
| **CPU Top** | `cpu_core` | cpu_core.vhd | clk/rst | AXI4 master, I/O bus, debug | Integrator; orchestrates all modules |
| **Fetch Controller** | `fetch_ctrl` | fetch_ctrl.vhd | clk/rst | icache req/resp, ifetch_buffer fill | 4-bit gen counter may wrap (LOW) |
| **I-Cache** | `icache` | icache.vhd | clk/rst | fetch req/resp, arbiter refill | Combinational hit path (HIGH) |
| **Instruction Buffer** | `ifetch_buffer` | ifetch_buffer.vhd | clk/rst | decoder consume, cache fill | 32-byte stream buffer |
| **SMC Detector** | `smc_detector` | smc_detector.vhd | clk/rst | store snoop, pipeline flush | i686 SMC compliance |
| **Decoder** | `decoder` | decoder.vhd | clk/rst | ifetch consume, FIFO write | Missing backpressure ack (HIGH) |
| **Decode ROM 16** | `decode_rom16` | decode16.vhd | clk (ROM) | opcode→decode_entry | 16-bit operand size mode |
| **Decode ROM 32** | `decode_rom32` | decode32.vhd | clk (ROM) | opcode→decode_entry | 32-bit operand size mode |
| **Decoded FIFO** | `decoded_fifo` | decoded_fifo.vhd | clk/rst | decoder→executor | 2-entry queue, flow-through |
| **Executor** | `executor` | executor.vhd | clk/rst | FIFO read, ALU, memory, regfile | Legacy backend; TSS stack switch |
| **Microcode ROM** | `microcode` | microcode.vhd | clk (ROM) | upc→uinstr | 2048×64-bit horizontal |
| **ALU** | `alu` | alu.vhd | comb | a,b,op→result,flags | BSF/BSR long path (LOW) |
| **FPU** | `fpu` | fpu.vhd | clk/rst | x87 ops, ST stack | Minimal for context switch |
| **FPU ALU** | `fpu_alu` | fpu_alu.vhd | comb | 80-bit arithmetic | Addition, comparison |
| **FPU Sequencer** | `fpu_sequencer` | fpu_sequencer.vhd | clk/rst | CORDIC micro-ops | Transcendentals via micro-ROM |
| **FPU Microcode ROM** | `fpu_ucode_rom` | fpu_ucode_rom.vhd | clk (ROM) | opcode→ucode | Auto-generated CORDIC programs |
| **Exception Ctrl** | `exception_ctrl` | exception_ctrl.vhd | clk/rst | exception inputs→vector | Missing nesting mask (MEDIUM) |
| **µop Core** | `uop_core` | uop_core.vhd | clk/rst | decoded_fifo→regfile, AXI4 | Phase 4+ RISC backend integrator |
| **µop Sequencer** | `uop_sequencer` | uop_sequencer.vhd | clk/rst | decoded_instr→µop_queue | x86→µop translation FSM |
| **µop ROM** | `uop_rom` | uop_rom.vhd | clk (ROM) | opcode→template | 1024×128b µop templates |
| **µop Queue** | `uop_queue` | uop_queue.vhd | clk/rst | sequencer→pipeline | 16-entry FIFO |
| **µop Pipeline** | `uop_pipeline` | uop_pipeline.vhd | clk/rst | queue, ALU, memory, regfile | 5-stage: RD/EX/MEM/WB1/WB2 |
| **µop Hazard** | `uop_hazard` | uop_hazard.vhd | comb | pipeline stages→stall/fwd | RAW/WAW detection |
| **µop Bypass** | `uop_bypass` | uop_bypass.vhd | comb | EX/MEM/WB→operands | Forwarding mux network |
| **µop Temp RF** | `uop_temp_rf` | uop_temp_rf.vhd | clk/rst | 2R2W t0-t7 | 8×32-bit temps |
| **Register File** | `regfile` | regfile.vhd | clk/rst | 2R/2W GPR + EIP + EFLAGS | Dual-write race (HIGH) |
| **Segment File** | `segfile` | segfile.vhd | clk/rst | segment cache | 6 segments + descriptor cache |
| **Control Regs** | `control_regs` | control_regs.vhd | clk/rst | CR0/CR2/CR3/CR4 | Mode control |
| **Descriptor Regs** | `descriptor_regs` | descriptor_regs.vhd | clk/rst | GDTR/IDTR/LDTR/TR | Protected mode tables |
| **Debug Regs** | `debug_regs` | debug_regs.vhd | clk/rst | DR0-DR7 | Hardware breakpoints |
| **Mem Align Ctrl** | `mem_align_ctrl` | mem_align_ctrl.vhd | clk/rst | executor→dcache_ctrl | Unaligned split FSM |
| **D-Cache Controller** | `dcache_ctrl` | dcache_ctrl.vhd | clk/rst | exec req, cache, arbiter | Refill beat strobe (MEDIUM) |
| **D-Cache** | `dcache` | dcache.vhd | clk/rst | ctrl interface | 2-way, 4KB, write-through |
| **Write Buffer** | `write_buffer` | write_buffer.vhd | clk/rst | store coalescing, fwd | TSO ordering (MEDIUM) |
| **Cache Arbiter** | `cache_arbiter` | cache_arbiter.vhd | clk/rst | I$/D$/walker → AXI4 | Round-robin, burst |
| **MMU** | `mmu` | mmu.vhd | clk/rst | VA→PA, TLB, walker | Paging control |
| **I-TLB** | `itlb` | itlb.vhd | clk/rst | fetch VA→PA | 32-entry fully-assoc |
| **D-TLB** | `dtlb` | dtlb.vhd | clk/rst | data VA→PA | 32-entry fully-assoc |
| **TLB Arbiter** | `tlb_arbiter` | tlb_arbiter.vhd | clk/rst | I-TLB/D-TLB→walker | D>I priority |
| **TLB** | `tlb` | tlb.vhd | clk/rst | lookup, invalidate | Base 16-entry fully-assoc |
| **Page Walker** | `page_walker` | page_walker.vhd | clk/rst | 2-level walk, arbiter | 4KB pages only |
| **Paging** | `paging` | paging.vhd | comb | VA→PA translation | Permission checks |
| **Address Calc** | `addr_calc` | addr_calc.vhd | comb | base+index*scale+disp | ModR/M effective address |
| **Memory Align** | `mem_align` | mem_align.vhd | comb | byte lane steering | Unaligned access support |

---

## D) Per-Block Briefs

### cpu_core (Top-Level)

Instantiates all CPU subsystems and wires them together. Exposes AXI4 master for memory, simple I/O bus for peripherals. Debug ports expose all GPRs, control registers, and GDTR/IDTR for difftest validation. Single clock domain with synchronous reset.

### Fetch Stage (fetch_ctrl, icache, ifetch_buffer, smc_detector)

`fetch_ctrl` manages the instruction stream: issues I-cache requests, tracks generation counters for flush/redirect, and fills the 32-byte `ifetch_buffer`. `icache` is 4KB direct-mapped with 32B lines; on miss, requests refill via arbiter. `smc_detector` snoops committed stores and triggers pipeline flush when stores overlap the prefetch buffer range (i686 SMC compliance). **Known issue:** `fetch_hit` is combinational—should be registered.

### Decode Stage (decoder, decode_rom16/32, decoded_fifo)

`decoder` is a 10-state FSM that parses x86 instruction stream, handling prefixes, ModR/M, SIB, and immediates. Two parallel decode ROMs (16-bit and 32-bit operand size) are indexed by opcode; selection is `(CS.D XOR 66h prefix)`. The ROMs differ only in `instr_len` and `imm_size` for mode-dependent instructions. Decoded instructions flow through `decoded_fifo` (2-entry, flow-through) to executor. **Known issue:** No backpressure ack from FIFO.

### Execute Stage (executor, microcode, alu)

`executor` is the legacy backend FSM (~97 states). Simple ALU ops execute in 1-3 cycles via direct FSM paths ("hot path"). Complex instructions (string ops, LGDT, etc.) use `microcode` ROM (2048×64-bit horizontal). `alu` is purely combinational, supporting ADD/SUB/AND/OR/XOR/shifts/MUL/DIV. Exception entry (BE_EXC_ENTRY) handles IDT lookup, stack frame push, and TSS stack switching.

### FPU (fpu, fpu_alu, fpu_sequencer, fpu_ucode_rom)

`fpu` handles x87 state for context switching (FSAVE/FRSTOR). `fpu_alu` provides 80-bit addition and comparison. `fpu_sequencer` executes micro-programs for transcendental operations using CORDIC algorithms. It has 8 working registers and a RISC-like ISA with opcodes: NOP, LOAD, IADD, ISUB, SHR, SHL, ADDSHR/SUBSHR (CORDIC core), CONST, ICMP, BRANCH, LOOP, LOGIC, EXT80, FPALU, DONE. `fpu_ucode_rom` is auto-generated and contains CORDIC iteration programs and constant tables.

### µop Backend (uop_core, uop_sequencer, uop_rom, uop_queue, uop_pipeline, uop_hazard, uop_bypass, uop_temp_rf)

Phase 4+ RISC-style execution backend, designed to replace `executor.vhd`. `uop_core` integrates all µop components. `uop_sequencer` translates decoded x86 instructions into µop streams using a 13-state FSM (IDLE, ROM_READ, ROM_LATCH, IMM_SPLIT_*, REP_PREFIX/SUFFIX, EMIT, EMIT_STALL, GROUP_DISPATCH, UCODE_LEGACY, FPU_EMIT, FLUSH). `uop_rom` is 1024×128-bit, mapping opcodes to µop templates (up to 5 µops per entry). `uop_queue` is a 16-entry FIFO decoupling sequencer from pipeline. `uop_pipeline` is 5-stage (RD/EX/MEM/WB1/WB2). `uop_hazard` detects RAW/WAW hazards and generates stall signals. `uop_bypass` provides EX/MEM/WB forwarding. `uop_temp_rf` holds 8 temporary registers (t0-t7) with 2R2W ports.

### Register Files (regfile, segfile, control_regs, descriptor_regs, debug_regs)

`regfile`: 8×32-bit GPR array with 2 read ports and 2 write ports, plus EIP and EFLAGS. **HIGH risk:** Both write ports can target same register simultaneously. `segfile`: 6 segment registers (ES/CS/SS/DS/FS/GS) with cached descriptors. `control_regs`: CR0/CR2/CR3/CR4 for paging and mode control. `descriptor_regs`: GDTR/IDTR/LDTR/TR for protected mode. `debug_regs`: DR0-DR3 (breakpoint addresses), DR6 (status), DR7 (control) for hardware breakpoints.

### Memory Subsystem (mem_align_ctrl, dcache_ctrl, dcache, write_buffer, cache_arbiter, mem_align)

`mem_align_ctrl` is a centralized FSM handling unaligned accesses crossing dword boundaries—splits into two aligned transactions. Fast path for aligned (zero latency). `dcache_ctrl` orchestrates D-cache accesses with write-through policy. `dcache` is 2-way set-associative, 4KB. `write_buffer` is 4-entry coalescing store buffer with store-to-load forwarding. **MEDIUM risk:** Forwarding returns "last valid" entry, not most recent—TSO violation. `cache_arbiter` round-robins between I-cache, D-cache, page walker, and uncached I/O to AXI4 memory. `mem_align` handles byte lane steering for unaligned accesses.

### MMU (mmu, itlb, dtlb, tlb_arbiter, tlb, page_walker, paging)

`mmu` coordinates virtual-to-physical translation. `itlb` is 32-entry fully-associative for instruction fetches (read-only, no dirty tracking). `dtlb` is 32-entry fully-associative for data accesses (handles R/W permissions, dirty bit). `tlb_arbiter` arbitrates between I-TLB and D-TLB miss requests to the shared page walker with D>I priority. `tlb` is the base 16-entry fully-associative TLB. `page_walker` performs 2-level walks (CR3→PDE→PTE) via arbiter. `paging` is combinational address translation with permission checks.

### Support (exception_ctrl, addr_calc)

`exception_ctrl` is a priority encoder for 9 exception vectors (#DE, #UD, #NM, #DF, #TS, #NP, #SS, #GP, #PF). **MEDIUM risk:** No nested exception masking—#DF never triggers on recursive exceptions. `addr_calc` computes effective addresses (base + index×scale + displacement) from ModR/M/SIB.

---

## E) Navigation Appendix

### Start Here Files

| Purpose | File | Entity | Notes |
|---------|------|--------|-------|
| **Top-level** | `cpu_core.vhd` | `cpu_core` | All integration happens here |
| **Bus fabric** | `cache_arbiter.vhd` | `cache_arbiter` | AXI4 master, arbitrates I$/D$/walker |
| **Clock/reset** | All modules | — | Single `clk`, sync `rst` throughout |
| **Memory subsystem** | `dcache_ctrl.vhd` | `dcache_ctrl` | D-cache controller FSM |
| **Unaligned** | `mem_align_ctrl.vhd` | `mem_align_ctrl` | Split transaction FSM |
| **External interface** | `cpu_core.vhd:18-63` | — | Entity port declarations |
| **µop backend** | `uop_core.vhd` | `uop_core` | Phase 4+ execution integrator |
| **Testbench** | `sim/tb_cpu.vhd` | `tb_cpu` | Main simulation entry point |

### Package Dependencies

| Package | File | Provides |
|---------|------|----------|
| `pkg_types` | pkg_types.vhd | `word_t`, `reg_addr_t`, register constants, CR/exception definitions |
| `decode_pkg` | decode_pkg.vhd | `decode_entry_t`, opcode constants, encode functions |
| `paging_pkg` | paging.vhd | Paging types, permission bits |
| `frontend_pkg` | frontend_pkg.vhd | `decoded_instr_t`, frontend types |
| `cache_pkg` | cache_pkg.vhd | Cache line types, constants |
| `uop_pkg` | uop_pkg.vhd | `uop_t`, µop opcodes, register encoding |
| `uop_rom_pkg` | uop_rom_pkg.vhd | `rom_entry_t`, template helpers |
| `fpu_ucode_pkg` | fpu_ucode_pkg.vhd | FPU microcode types, opcodes |
| `pkg_axi4` | common/rtl/pkg_axi4.vhd | AXI4 record types [shared] |

### Build Entry Points

```bash
# Analyze all jg86 sources
make analyze-jg86

# Run unit tests
make unit-tests-jg86

# Run full validation (lint + unit + integration + PSL)
make check-jg86

# Differential test vs QEMU
make difftest-jg86 TEST=mov_imm32 CYCLES=10000

# Waveform dump
make waves-jg86 TEST=mov_basic CYCLES=100
```

---

## F) Decode ROM Architecture

Two parallel decode ROMs (decode_rom16, decode_rom32) are queried simultaneously with the same opcode address. Selection mux chooses based on effective operand size:

```vhdl
-- cpu_core.vhd:809-810
decode_data <= decode_data_16 when decode_mode_16 = '1' else decode_data_32;
```

**Why two ROMs?** x86 instruction length depends on operand size mode:

| Instruction | 16-bit Mode (CS.D=0) | 32-bit Mode (CS.D=1) |
|-------------|----------------------|----------------------|
| `MOV eAX, imm` | 3 bytes (op + imm16) | 5 bytes (op + imm32) |
| `CALL rel` | 3 bytes (op + rel16) | 5 bytes (op + rel32) |
| `PUSH imm` | 3 bytes (op + imm16) | 5 bytes (op + imm32) |

The ROMs contain identical opcode mappings but differ in `instr_len` and `imm_size` fields for mode-dependent instructions. This allows the decoder to correctly consume the right number of bytes from the instruction stream.

**Selection logic:** `decode_mode_16 = (NOT CS.D) XOR (66h prefix present)`
- In 32-bit protected mode (CS.D=1): default to decode_rom32, 66h prefix switches to decode_rom16
- In real mode (CS.D=0): default to decode_rom16, 66h prefix switches to decode_rom32

