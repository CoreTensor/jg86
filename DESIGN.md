<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-P-2.0
-->

# i686 core microarchitecture

The core translates variable-length x86 instructions into a stream of
micro-operations. A pipelined backend handles the ordinary data path.
A serialized executor handles operations with multi-step architectural
side effects, including interrupt entry and protected-mode transitions.
Instruction and data accesses use separate caches and TLBs, sharing
the physical memory interface.

```mermaid
flowchart TB
    IBUS["Instruction cache and I-TLB"] --> FRONT["Fetch buffer and x86 decoder"]
    FRONT --> SEQ["Decoded FIFO and micro-op sequencer"]
    SEQ --> PIPE["Micro-op queue and five-stage backend"]
    PIPE <--> EXE["Complex executor and exception entry"]
    PIPE <--> ALU["Integer and x87 units"]
    EXE & PIPE <--> STATE["Architectural state"]
    EXE & PIPE <--> DATA["Alignment, D-cache and D-TLB"]
    DATA --> WB["Write buffer"]
    IBUS & DATA --> PTW["Shared page walker"]
    IBUS & DATA & PTW & WB <--> AXI["Memory arbiter and AXI4"]
```

## System integration

[CPU top](rtl/cpu_core.vhd) uses a single clock and synchronous
active-high reset. The default reset CS base, CS selector and EIP
form the x86 reset fetch at `0xFFFFFFF0`. Test harnesses can configure
a zero reset vector.

| Boundary | Contract |
| --- | --- |
| Physical memory | AXI4 with 64-bit address fields and a 32-bit data bus. The core issues single-beat transactions, including the beats of a line refill. The SoC width adapter connects it to a 128-bit fabric. |
| Port I/O | Explicit address, data and read/write strobes with a ready response. |
| Interrupts | Vectored INTR, acknowledge and edge-triggered NMI. |
| Multicore | D-cache snoop invalidation, CLFLUSH broadcast and bus-lock hold. The system supplies broadcast and arbitration. |
| Debug and address gate | Direct observation of architected registers and execution state. Deasserting A20 clears physical address bit 20 on the AXI port. |

## Instruction flow and state ownership

1. Fetch forms a linear address from the cached CS base and IP/EIP
   semantics. The 32-byte instruction buffer decouples the decoder
   from the I-cache. Fetch tracks generations so it can discard
   stale responses following a redirect. Stores that overlap the
   prefetched window can trigger a flush.
2. Decode determines operand and address size, then consumes prefixes,
   opcode, ModR/M, SIB, displacement and immediate as required.
   The decoded FIFO hands the complete instruction to the sequencer.
3. The sequencer expands templates from a 1,024-entry micro-op ROM,
   with separate sequencing for operations such as REP string moves.
   A 16-entry FIFO feeds dispatch, operand read, execute, memory
   and writeback. The hazard and bypass paths govern operand availability.
4. For operations without a native translation the sequencer emits
   `UOP_EXECUTOR`, with the decoded instruction carried in a separate
   FIFO. That micro-op hands ownership to the executor at execute and
   waits for the response. At most one executor request is in flight.
   The executor uses direct FSM paths and a 2,048-entry horizontal ROM.

The architectural files hold GPRs, EIP and EFLAGS, segment selectors and
cached descriptors, control/debug registers, and GDTR/IDTR/LDTR/TR.
Exception logic prioritizes pending faults and tracks nested faults.
The executor reads the IDT and performs frame pushes and TSS stack
switching for exception entry. See [backend](rtl/uop_core.vhd),
[executor](rtl/executor.vhd) and [exception control](rtl/exception_ctrl.vhd).

## Address translation and memory ordering

Both caches are 4 KiB, two-way set-associative, with 32-byte lines.
The instruction-side refill translates through the I-TLB. The data
alignment controller divides accesses that cross a dword boundary into
aligned transactions. The data cache is write-through; a four-entry
store buffer coalesces writes and merges forwarding bytes with the
youngest match taking precedence.

The MMU has two fully associative 32-entry TLBs and a shared walker.
D-side misses have priority. The walker follows two levels for legacy
paging or three for PAE, supports large pages, and writes back accessed
and dirty bits under a page-walk lock. INVLPG applies to both TLBs.
A CR3 write flushes entries, with global handling when PGE is set.

The memory arbiter orders page walks, instruction and data refills,
write-buffer drain and uncached operations. A pending refill can
interrupt repeated walker grants after four beats. During bus lock,
the arbiter selects uncached operations. The SoC uses the lock and
snoop sidebands to coordinate multiple instances. See [MMU](rtl/mmu.vhd),
[cache arbiter](rtl/cache_arbiter.vhd) and [data cache controller](rtl/dcache_ctrl.vhd).

## Arithmetic and x87

The integer path has a combinational ALU, registered multiply and
iterative restoring divide. The x87 state includes eight 80-bit
registers, TOP and the control, status and tag words. Dedicated units
perform add/subtract, multiply, divide and square root. A CORDIC
microsequencer runs transcendental programs from its generated ROM.
The top level takes #NM for x87 instructions when CR0.EM or CR0.TS
requires it. Advanced x87 and transcendentals have known comparison
and test exclusions. See [FPU](rtl/fpu.vhd) and [BUGS.md](BUGS.md).

## Decode ROM operand sizes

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


## Source and verification

[isadata.toml](rtl/isadata.toml) feeds the decode and micro-op ROM
generator. The [FPU microassembler](tools/fpu_ucode) generates the x87
microcode. Build targets generate the ROM sources before HDL analysis.
[sources.mk](sources.mk) defines the integration file groups.

```sh
make fast
make check
make difftest-jg86 TEST=mov_imm32 MODE=32
make waves-jg86 TEST=jmp
```

The standard gate compares enabled ISA programs against QEMU across four
operand-size/mode combinations, alongside component and integration tests
and a PSL smoke run. See [test exclusions](tests/skip.mk). The
[ECP5 wrapper](fpga/ecp5/jg86_ecp5_top.vhd) widens the memory port
and maps a 4 KiB reset ROM at `0xFFFF0000`. Port `0x80` writes
expose POST codes on the LEDs. Build it with
`make docker-synth-jg86-ecp5`.
