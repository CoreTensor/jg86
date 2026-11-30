<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-P-2.0
-->

# jg86 CPU design

A multi-cycle microcoded i686-compatible CPU. The front end (fetch → decode) feeds the µop backend (`uop_core`): a ROM-driven sequencer translates decoded x86 instructions into RISC-style µops executed on a 5-stage pipeline. Instructions the sequencer does not translate are issued as a single `UOP_EXECUTOR` µop that hands the decoded instruction to the legacy `executor`, an FSM backed by a 2048-entry horizontal microcode ROM, which handles complex semantics (exception/interrupt entry, IRET, far JMP/CALL/RETF, descriptor-table and segment-validation instructions, CPUID/MSR, CMPXCHG8B). Includes an x87 FPU with pipelined/iterative arithmetic units and a CORDIC microsequencer for transcendentals, an MMU with split I/D TLBs and a page walker (2-level, 3-level under PAE), and an AXI4 memory interface with I-cache and write-through D-cache.

## A) Overview

| Item | Value |
|------|-------|
| **Source root** | `rtl/` (compile order in `sources.mk`) |
| **Top-level entity** | `cpu_core` (`rtl/cpu_core.vhd`) |
| **Language** | VHDL-2008 |
| **Target** | i686-compatible CPU (Pentium II base ISA) |

### Shared RTL

| Source | Purpose |
|--------|---------|
| `common` (`$(COMMON_PKGS)`, all compiled) | jg86 uses `axi4_pkg` (AXI4 protocol constants, imported by `jg86_axi4_pkg`) and `safe_numeric_pkg` |

`jg86_axi4_pkg` (local) defines the CPU's 32-bit-data AXI4 records. `axi4_width_32to128` (`JG86_SOC_RTL`) upsizes that bus to 128 bits for the i686 SoC (`soc` repo) and the ECP5 top; it is not part of `cpu_core`.

### Generated sources

`decode_rom.vhd` and `uop_rom.vhd` are generated from `rtl/isadata.toml` by `tools/gen_isa_rom.py`; `fpu_ucode_pkg.vhd` and `fpu_ucode_rom.vhd` by `tools/fpu_ucode/`. Make creates them; they are not tracked. Edit the sources, never the generated VHDL.

### External Interfaces

| Port Group | Signals | Direction | Protocol |
|------------|---------|-----------|----------|
| **Clock/Reset** | `clk`, `rst` | in | Single clock domain, sync active-high reset |
| **Memory** | `axi_mem_out`, `axi_mem_in` | master | AXI4 (32-bit data, single-beat transactions; line refills are sequences of single-beat reads) |
| **I/O Bus** | `io_addr`, `io_data_*`, `io_read/write`, `io_ready` | master | Simple valid/ready handshake |
| **Interrupts** | `intr`, `intr_vector`, `nmi`, `intr_ack` | in/out | Vectored INTR, edge-triggered NMI |
| **Multi-core** | `snoop_*`, `clflush_*`, `bus_lock_hold` | in/out | D-cache snoop invalidation, CLFLUSH broadcast, LOCK hold |
| **Debug** | `dbg_*` (GPRs, CR0/CR2/CR3/CR4, GDTR/IDTR), `halted`, `eip_out`, `eflags_out` | out | Direct signal observation (difftest) |
| **A20 Gate** | `a20_enable` | in | Clears AXI address bit 20 when low |

Generics: `G_CORE_ID`, `G_NUM_CORES`, and the reset vector (`G_RESET_CS_BASE`, `G_RESET_CS_SEL`, `G_RESET_EIP`; defaults are the Intel reset vector, test harnesses use 0).

---

## B) Block Diagram

```
 FRONT END                         µOP BACKEND (uop_core)                  LEGACY EXECUTOR
 ---------                         ----------------------                  ---------------
 fetch_ctrl                        decoded_fifo                            executor (FSM)
 icache (+ itlb_refill_ctrl)  -->  uop_sequencer <-- uop_rom               microcode_rom
 ifetch_buffer                     uop_queue (16)                          exception entry,
 smc_detector                      uop_pipeline                            IRET, far JMP/CALL,
 decoder <-- decode_rom              uop_hazard, uop_bypass,  --UOP_EXECUTOR-->  CPUID/MSR,
                                     uop_temp_rf, fpu_pipe,  <--- resp ---  LGDT, ...
                                     uop_mem_iface
                                   exec_fifo (decoded_instr payload)

 EXECUTION UNITS (shared)          MEMORY                                  MMU
 ------------------------          ------                                  ---
 alu (alu_arith/logic/shift)       mem_align_ctrl (unaligned split)        mmu
 jg86_mul, jg86_div                dcache_ctrl, dcache (2-way 4 KB)          tlb x2 (I/D, 32 entries)
 fpu, fpu_alu, fpu_addsub,         write_buffer (4-entry)                    tlb_fsm x2
 fpu_mul, fpu_div, fpu_sqrt,       cache_arbiter --> AXI4 master             tlb_arbiter (D > I)
 fpu_sequencer (+ fpu_ucode_rom)     (walker, I$, D$, WB drain, uncached)    page_walker

 ARCHITECTURAL STATE: regfile, segfile, control_regs, descriptor_regs, debug_regs, exception_ctrl
```

All blocks are local (`rtl/`); `common` provides packages only.

---

## C) Major Blocks Table

| Block | Entity | File | Interfaces | Notes |
|-------|--------|------|------------|-------|
| **CPU Top** | `cpu_core` | cpu_core.vhd | AXI4 master, I/O bus, interrupts, debug | Integrator |
| **Fetch Controller** | `fetch_ctrl` | fetch_ctrl.vhd | icache req/resp, ifetch_buffer fill | Generation counter discards stale responses |
| **I-Cache** | `icache` | icache.vhd | fetch req/resp, arbiter refill | 4 KB 2-way, 32 B lines, registered hit |
| **I-TLB Refill** | `itlb_refill_ctrl` | itlb_refill_ctrl.vhd | icache refill → I-TLB | Bypass when paging is off |
| **Instruction Buffer** | `ifetch_buffer` | ifetch_buffer.vhd | decoder consume, fetch fill | 32-byte stream buffer |
| **SMC Detector** | `smc_detector` | smc_detector.vhd | store snoop, pipeline flush | i686 SMC compliance |
| **Decoder** | `decoder` | decoder.vhd | ifetch consume, FIFO write (with ack) | 11-state FSM |
| **Decode ROM** | `decode_rom` | decode_rom.vhd (generated) | opcode, `mode_16` → decode_entry | 512 entries (one-byte + 0F xx); separate 16/32-bit tables |
| **Decoded FIFO** | `decoded_fifo` | decoded_fifo.vhd | decoder → uop_core | `DECODED_FIFO_DEPTH` = 4 entries |
| **µop Core** | `uop_core` | uop_core.vhd | decoded FIFO in, regfile, memory, executor req/resp | Backend integrator |
| **µop Sequencer** | `uop_sequencer` | uop_sequencer.vhd | decoded_instr → uop_queue | x86 → µop translation FSM |
| **µop ROM** | `uop_rom` | uop_rom.vhd (generated) | opcode → template | 1024 × 128-bit, up to 5 µops per entry |
| **µop Queue** | `uop_queue` | uop_queue.vhd | sequencer → pipeline | 16-entry FIFO |
| **µop Pipeline** | `uop_pipeline` | uop_pipeline.vhd | queue, ALU, memory, regfile | dispatch/read/execute/memory/writeback |
| **µop Hazard** | `uop_hazard` | uop_hazard.vhd | stage state → stall | Read-stage and load-use stalls |
| **µop Bypass** | `uop_bypass` | uop_bypass.vhd | EX/MEM/WB → operands | Forwarding mux network |
| **µop Temp RF** | `uop_temp_rf` | uop_temp_rf.vhd | 2R2W t0-t7 | 8×32-bit temps |
| **µop Memory I/F** | `uop_mem_iface` | uop_mem_iface.vhd | pipeline → memory requests | AXI4 request generation |
| **FPU Pipe** | `fpu_pipe` | fpu_pipe.vhd | pipeline → FPU units | FPU execution FSM for the µop pipeline |
| **Executor** | `executor` | executor.vhd | executor req/resp, ALU, memory, regfile | Legacy backend (~113 states) |
| **Microcode ROM** | `microcode_rom` | microcode.vhd | upc → uinstr | 2048 × 48-bit (`uinstr_t`) horizontal |
| **ALU** | `alu` | alu.vhd (+ alu_arith/alu_logic/alu_shift) | a,b,op → result,flags | Combinational |
| **Multiplier** | `jg86_mul` | mul.vhd | start/done | Registered, DSP inference, 8/16/32-bit |
| **Divider** | `jg86_div` | div.vhd | start/done | Iterative restoring, ~34 cycles |
| **FPU** | `fpu` | fpu.vhd | x87 state | Register stack, CW/SW/TW, FNINIT/FNSAVE/FRSTOR |
| **FPU ALU** | `fpu_alu` | fpu_alu.vhd | comb | Single-cycle ops (ABS, NEG, XEXAM); other ops pass A through |
| **FPU Add/Sub** | `fpu_addsub` | fpu_addsub.vhd | start/done | ADD/SUB/FRNDINT 3 cycles, CMP 1 cycle |
| **FPU Mul/Div/Sqrt** | `fpu_mul`, `fpu_div`, `fpu_sqrt` | fpu_mul/div/sqrt.vhd | start/done | 3 / 69 / 70 cycles |
| **FPU Sequencer** | `fpu_sequencer` | fpu_sequencer.vhd | micro-programs | CORDIC transcendentals |
| **FPU Microcode ROM** | `fpu_ucode_rom` | fpu_ucode_rom.vhd (generated) | upc → ucode | CORDIC programs and constants |
| **Exception Ctrl** | `exception_ctrl` | exception_ctrl.vhd | exception inputs → vector | Priority encoder; #DF/triple-fault detection |
| **Register File** | `regfile` | regfile.vhd | 2R/2W GPR + EIP + EFLAGS | Port 2 for ESP updates; defined priority on dual write |
| **Segment File** | `segfile` | segfile.vhd | segment cache | 6 segments + descriptor cache |
| **Control Regs** | `control_regs` | control_regs.vhd | CR0/CR2/CR3/CR4 | Mode control |
| **Descriptor Regs** | `descriptor_regs` | descriptor_regs.vhd | GDTR/IDTR/LDTR/TR | Protected mode tables |
| **Debug Regs** | `debug_regs` | debug_regs.vhd | DR0-DR7 | Hardware breakpoints |
| **Mem Align Ctrl** | `mem_align_ctrl` | mem_align_ctrl.vhd | backends → dcache_ctrl | Unaligned split FSM |
| **D-Cache Controller** | `dcache_ctrl` | dcache_ctrl.vhd | requests, cache, arbiter, snoop | Write-through; LOCK and snoop handling |
| **D-Cache** | `dcache` | dcache.vhd | ctrl interface | 2-way, 4 KB, 32 B lines |
| **Write Buffer** | `write_buffer` | write_buffer.vhd | store coalescing, forwarding | 4 entries; forwarding merges oldest → newest |
| **Cache Arbiter** | `cache_arbiter` | cache_arbiter.vhd | walker/I$/D$/WB/uncached → AXI4 | Fixed priority in that order; bus-lock aware |
| **MMU** | `mmu` | mmu.vhd | VA → PA, TLBs, walker | INVLPG, CR3 flush |
| **TLB** | `tlb` | tlb.vhd | lookup, fill, invalidate | Fully associative; instantiated as I-TLB and D-TLB (32 entries each) |
| **TLB FSM** | `tlb_fsm` | tlb_fsm.vhd | translation FSM | Per TLB; D: RW/dirty checks, I: NX check |
| **TLB Arbiter** | `tlb_arbiter` | tlb_arbiter.vhd | I-TLB/D-TLB → walker | D > I priority |
| **Page Walker** | `page_walker` | page_walker.vhd | 2-level walk via arbiter | 4 KB and 4 MB (PSE) pages; 3-level PAE walk (2 MB pages) |
| **Memory Align** | `mem_align` | mem_align.vhd | byte lane steering | Compiled but not instantiated |

---

## D) Per-Block Briefs

### cpu_core (Top-Level)

Instantiates all CPU subsystems and wires them together. Exposes an AXI4 master for memory and a simple I/O bus for peripherals. Debug ports expose all GPRs, control registers, and GDTR/IDTR for difftest validation. Raises #NM when an x87 instruction is written to the decoded FIFO while CR0.EM or CR0.TS is set. When `a20_enable` = 0 it clears address bit 20 on the AXI4 master. Single clock domain with synchronous reset.

### Fetch Stage (fetch_ctrl, icache, itlb_refill_ctrl, ifetch_buffer, smc_detector)

`fetch_ctrl` manages the instruction stream: forms the linear address (real mode `(CS << 4) + IP`, 20-bit; protected mode, or real mode with `CS.base` ≠ `selector << 4` as after reset, `CS.base + EIP`), issues I-cache requests, tracks generation counters for flush/redirect, and fills the 32-byte `ifetch_buffer`. `icache` is 4 KB 2-way set-associative with 32 B lines and pseudo-LRU; refills go through `itlb_refill_ctrl` (I-TLB translation when paging is enabled) and the cache arbiter. `smc_detector` snoops committed stores and triggers a pipeline flush when stores overlap the prefetch buffer range (i686 SMC compliance).

### Decode Stage (decoder, decode_rom, decoded_fifo)

`decoder` is an 11-state FSM that parses the x86 instruction stream, handling prefixes, ModR/M, SIB, displacement, and immediates. `decode_rom` holds separate 16-bit and 32-bit operand-size tables; the decoder's `decode_mode_16` output (effective operand size: `CS.D` XOR 66h prefix) selects between them (see section F). Decoded instructions are written into `uop_core`'s `decoded_fifo` with a write acknowledge.

### µop Backend (uop_core, uop_sequencer, uop_rom, uop_queue, uop_pipeline, uop_hazard, uop_bypass, uop_temp_rf, uop_mem_iface, fpu_pipe)

`uop_core` integrates the backend. `uop_sequencer` reads `uop_rom` (1024 × 128-bit, up to 5 µop templates per entry plus a microcode address and flags) and emits µops, with dedicated FSM paths for REP prefixes, string ops, LEA, group-1 memory forms, PUSHA/POPA, ENTER/LEAVE, CMPXCHG/XADD, segment loads/stores, and similar multi-µop instructions. `uop_queue` is a 16-entry FIFO decoupling the sequencer from `uop_pipeline`, which has dispatch, read, execute, memory and writeback stages; `uop_hazard` generates stalls, `uop_bypass` forwards results, `uop_temp_rf` holds temporaries t0-t7, `uop_mem_iface` generates memory requests, and `fpu_pipe` drives the FPU units.

Instructions without a native translation are emitted as `UOP_EXECUTOR`: the decoded instruction is pushed into a second `decoded_fifo` (`exec_fifo`) and handed to `executor` over a request/response handshake when the µop reaches the execute stage; one executor request is in flight at a time.

### Legacy Executor (executor, microcode_rom)

`executor` is the legacy backend FSM (~113 states). Simple operations use direct FSM paths; some instructions step through `microcode_rom` (2048 × 48-bit horizontal), e.g. LGDT/LIDT, protected-mode far JMP/CALL and MOV Sreg sequences. Exception entry handles IDT lookup, stack frame push, and TSS stack switching. External interrupts (`intr`, `nmi`) are taken by the executor.

### Integer Units (alu, jg86_mul, jg86_div)

`alu` is combinational: a wrapper over `alu_arith`, `alu_logic` and `alu_shift` that muxes results and computes ZF/SF/PF. Multiply is a registered unit (`jg86_mul`, one stall cycle, DSP inference); divide is iterative restoring (`jg86_div`, ~34 cycles, 2-cycle early exit for divide-by-zero/overflow).

### FPU (fpu, fpu_alu, fpu_addsub, fpu_mul, fpu_div, fpu_sqrt, fpu_sequencer, fpu_ucode_rom)

`fpu` holds x87 state: the 8×80-bit register stack, TOP, control/status/tag words, FNINIT and FNSAVE/FRSTOR. Arithmetic is split across start/done units: `fpu_addsub` (3-stage ADD/SUB/FRNDINT, 1-cycle CMP), `fpu_mul` (3 cycles), `fpu_div` (69 cycles), `fpu_sqrt` (70 cycles); `fpu_alu` covers single-cycle operations. `fpu_sequencer` executes micro-programs for transcendental operations using CORDIC: 8 working 80-bit registers plus input/output/constant pseudo-registers, 32-bit micro-ops with opcodes NOP, LOAD, IADD, ISUB, SHR, SHL, ADDSHR/SUBSHR (CORDIC core), CONST, ICMP, BRANCH, LOOP, LOGIC, EXT80, FPALU, DONE. `fpu_ucode_rom` (generated) contains the iteration programs and constant tables.

### Register Files (regfile, segfile, control_regs, descriptor_regs, debug_regs)

`regfile`: 8×32-bit GPR array with 2 read ports and 2 write ports (port 2 is used for ESP updates), plus EIP and EFLAGS; simultaneous writes are prioritized and a same-address dual write is flagged by a simulation assertion. Optional write-through bypass for µop pipeline writes. `segfile`: 6 segment registers (ES/CS/SS/DS/FS/GS) with cached descriptors. `control_regs`: CR0/CR2/CR3/CR4. `descriptor_regs`: GDTR/IDTR/LDTR/TR. `debug_regs`: DR0-DR3 (breakpoint addresses), DR6 (status), DR7 (control).

### Memory Subsystem (mem_align_ctrl, dcache_ctrl, dcache, write_buffer, cache_arbiter)

`mem_align_ctrl` is a centralized FSM that splits accesses crossing dword boundaries into two aligned transactions; aligned accesses take a fast path. `dcache_ctrl` orchestrates D-cache lookups, misses and refills with a write-through policy, and handles snoop invalidation and LOCK reads for multi-core use. `dcache` is 2-way set-associative, 4 KB, 32 B lines. `write_buffer` is a 4-entry coalescing store buffer; store-to-load forwarding merges matching entries from oldest to newest so the youngest bytes win. `cache_arbiter` grants the AXI4 master by fixed priority: page walker, I-cache refill, D-cache refill, write buffer drain, uncached accesses (writes before reads); the walker yields to a pending I/D refill after 4 consecutive grants (`MAX_WALKER_BEATS`); while the bus lock is held only uncached operations are serviced. `mem_align.vhd` (byte-lane steering entity) is compiled but not instantiated.

### MMU (mmu, tlb, tlb_fsm, tlb_arbiter, page_walker)

`mmu` instantiates two `tlb` instances (I-TLB and D-TLB, 32 entries each, fully associative) with a `tlb_fsm` each, a shared `page_walker`, and `tlb_arbiter` (D-TLB misses take priority). INVLPG invalidates matching entries in both TLBs; a CR3 write flushes both (non-global entries only when PGE is set). `page_walker` performs 2-level walks (CR3 → PDE → PTE), with 4 MB pages under CR4.PSE, and under CR4.PAE 3-level walks (PDPTE → PDE → PTE, 2 MB large pages, 36-bit physical addresses). It writes back accessed/dirty bits, holding `ptw_bus_lock` during the update. `paging_pkg` (`paging.vhd`) supplies the entry types, address formats and permission helpers.

### Exceptions (exception_ctrl)

`exception_ctrl` is a priority encoder and latch for #DB, #OF, #BR, #UD, #NM, #DF, #TS, #NP, #SS, #GP, #PF and #MF inputs. It tracks an exception in progress (until IRET) and generates #DF when a contributory exception (#DE, #TS, #NP, #SS, #GP) or #PF arrives while handling a contributory exception or #PF, and a triple fault (reset of its state) on an exception during #DF handling.

---

## E) Navigation Appendix

### Start Here Files

| Purpose | File | Entity | Notes |
|---------|------|--------|-------|
| **Top-level** | `rtl/cpu_core.vhd` | `cpu_core` | All integration happens here |
| **Bus fabric** | `rtl/cache_arbiter.vhd` | `cache_arbiter` | AXI4 master |
| **Clock/reset** | All modules | — | Single `clk`, sync `rst` throughout |
| **Memory subsystem** | `rtl/dcache_ctrl.vhd` | `dcache_ctrl` | D-cache controller FSM |
| **µop backend** | `rtl/uop_core.vhd` | `uop_core` | Backend integrator |
| **ISA source** | `rtl/isadata.toml` | — | Decode and µop ROM source |
| **Testbench** | `sim/tb_cpu.vhd` | `tb_cpu_i686` | CPU simulation entry point (difftest, waves, PSL) |

### Package Dependencies

| Package | File | Provides |
|---------|------|----------|
| `jg86_axi4_pkg` | jg86_axi4_pkg.vhd | 32-bit AXI4 record types (constants from `common`'s `axi4_pkg`) |
| `pkg_types` | pkg_types.vhd | `word_t`, `reg_addr_t`, `uinstr_t`, register constants, CR/exception definitions |
| `decode_pkg` | decode_pkg.vhd | `decode_entry_t`, opcode constants, encode functions |
| `paging_pkg` | paging.vhd | Paging types, address formats, permission bits |
| `frontend_pkg` | frontend_pkg.vhd | `decoded_instr_t`, I-cache and front-end constants |
| `cache_pkg` | cache_pkg.vhd | D-cache and write-buffer types, constants |
| `fpu_ucode_pkg` | fpu_ucode_pkg.vhd (generated) | FPU microcode types, opcodes |
| `uop_pkg` | uop_pkg.vhd | `uop_t`, µop opcodes, register encoding |
| `uop_rom_pkg` | uop_rom_pkg.vhd | `rom_entry_t`, template helpers |

### Build Entry Points

```bash
make fast                                      # quick gate: tb_cpu_i686 for 1 ms
make check                                     # lint + unit + integration + difftests + fast gate + PSL
make lint                                      # lint (--warn-error)
make unit-test MODULE=alu                      # one unit testbench (tests/vunit/)
make integration-tests-jg86                    # tests/integration/
make difftest-jg86 TEST=mov_imm32 MODE=32 CYCLES=10000   # one test vs qemu-system-i386
make difftests-jg86                            # all ISA tests in 16, 16-32, 32, 32-16 modes
make waves-jg86                                # GHW waveform of tb_cpu_i686 (TEST only names the .ghw)
make docker-synth-jg86-ecp5                    # ECP5 bitstream (fpga/ecp5/)
```

### FPGA

`fpga/ecp5/jg86_ecp5_top.vhd` wraps `cpu_core`, `axi4_width_32to128` and a 4 KB boot ROM (at 0xFFFF0000, generated from `fpga/ecp5/$(JG86_BOOT_PROG).S`, default `jg86_fpga_test_minimal`) for the ECP5-5G-EVN; there is no DRAM. Writes to I/O port 0x80 drive LED6..0 (POST code, active-low on the board); LED7 is a heartbeat.

---

## F) Decode ROM Architecture

`decode_rom` holds two tables (`ROM16`, `ROM32`) indexed by the same opcode address; the `mode_16` input selects the table on the registered read:

```vhdl
-- decoder.vhd
decode_mode_16 <= eff_op_size_16;
```

**Why two tables?** Operand size changes the operand type and, for mode-dependent immediates, the instruction length:

| Instruction | 16-bit Mode (CS.D=0) | 32-bit Mode (CS.D=1) |
|-------------|----------------------|----------------------|
| `MOV eAX, imm` | 3 bytes (op + imm16) | 5 bytes (op + imm32) |
| `CALL rel` | 3 bytes (op + rel16) | 5 bytes (op + rel32) |
| `PUSH imm` | 3 bytes (op + imm16) | 5 bytes (op + imm32) |

The tables contain the same opcode mappings; they differ only in the `op_typ` field (word vs dword operand type) of operand-size-dependent instructions. Immediates whose size depends on operand size are encoded as `IMM_MODE` (`imm_size` = 11) in both tables, and the decoder resolves them to 2 or 4 bytes from the effective operand size, so it consumes the right number of bytes from the instruction stream.

**Selection logic:** effective operand size is 16-bit when `(NOT CS.D) XOR (66h prefix present)`:
- In 32-bit protected mode (CS.D=1): default 32-bit table, 66h prefix selects the 16-bit table
- In real mode (CS.D=0): default 16-bit table, 66h prefix selects the 32-bit table
