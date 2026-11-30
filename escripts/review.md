<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-P-2.0
-->

You are Claude Code acting as a *senior FPGA/ASIC RTL reviewer*.

Target: audit the VHDL RTL for my i686-clone CPU in: rtl/

Goal: produce a *prioritized, actionable audit* that goes well beyond “general review”.
Constraints:
- Read-only audit: do NOT modify files unless I explicitly ask for patches later.
- Be concrete: cite exact file paths + line numbers (or nearby identifiers) for every finding.
- Prefer issues that impact: correctness, timing closure, CDC safety, reset behavior, synth reliability, and future maintainability.

WORKFLOW (parallel subagents + aggregation)
1) Launch 4 subagents (each in its own context) and give them the tasks below. Use their results to build a single prioritized report.

Subagent A — “RTL Quality & Synthesizability”
- Check VHDL coding quality: consistent use of numeric_std, types, conversions, widths, signed/unsigned correctness.
- Identify non-synthesizable constructs, accidental latches, incomplete sensitivity lists (if any), multiple drivers, implicit tri-states, unintended inferred RAMs, combinational loops.
- Identify timing risks: long combinational paths, giant case statements, deep muxes, fanout hot-spots, excessive async logic.
- Flag style/structure improvements that reduce risk (without bikeshedding): module boundaries, naming, package usage, parameterization patterns.

Subagent B — “Clock/Reset/CDC Safety”
- Enumerate all clocks and resets; infer clock domains and crossings from code.
- Audit reset strategy (async vs sync), reset deassertion safety, reset domain consistency, and any reset-as-data hazards.
- Identify CDC hazards: unsynchronized single-bit signals, multi-bit buses without handshake, async FIFO needs, pulse crossings, clock-enable crossings.
- Recommend specific mitigations (2FF sync, handshake, toggle sync, async FIFO, gray counters, etc.) matched to each crossing.

Subagent C — “Interfaces & Signal Cleanliness”
- For every module boundary, assess interface hygiene: handshakes, valid/ready discipline, backpressure, strobes, bus timing assumptions.
- Look for “implicit protocols” (timing assumed but not encoded), ambiguous enable semantics, and unregistered outputs that should be registered.
- If there are external/peripheral interfaces (memory, ROM/RAM, AXI/Wishbone-like, UART, etc.), check for: stable signals, aligned strobes, proper reset defaulting, and clear timing ownership.

Subagent D — “Microarchitecture & Control-Plane Sanity”
- Identify the CPU’s major blocks (fetch/decode/microcode/execute/mem/MMU/interrupts) and map their control signals.
- Audit control-plane safety: illegal state handling, default assignments, microcode sequencing hazards, pipeline flush/redirect rules, and “X-propagation” sources.
- Look for high-risk correctness traps: partial assignments in FSMs, missing default cases, undefined op handling, or sequencing that can deadlock/stall forever.
- Recommend lightweight assertions/invariants to encode (even as comments if no assertion framework exists).

2) Tooling (best effort)
- First, quickly inventory the repo: top-level structure, key modules, clock/reset definitions, testbenches (if any).
- If VHDL tooling exists in the repo (Makefile/scripts), run syntax/elaboration/lint steps. If not, do manual review + grep-based evidence.

OUTPUT REQUIREMENTS
A) Executive summary (10–15 bullets)
- “Top 5 must-fix” items (highest risk) with one-line reason each.

B) Prioritized findings table (sorted by severity)
Columns:
- Severity: Blocker / High / Medium / Low
- Area: Synth / Timing / CDC / Reset / Interface / Correctness / Maintainability
- Location: file:line (or file + entity/arch/process name)
- Symptom (what you saw)
- Risk (why it matters in silicon/FPGA)
- Concrete fix (what to change)
- Effort: S/M/L
- Confidence: High/Med/Low

C) Clock-domain map
- List each clock domain and crossings. Provide recommended synchronization strategy per crossing.

D) “Verification accelerators” (small set)
- Propose 5–10 targeted tests/invariants/assertions that would catch the high-risk bugs you found (e.g., no illegal FSM states, handshake stability, no combinational loops, stable bus under strobe, etc.).

E) Scope control
- Do not expand into full ISA verification. Focus on RTL quality, correctness traps, CDC/reset, and interface cleanliness.
- If something is ambiguous, state the assumption and how to confirm it in the codebase.

Begin by launching the 4 subagents, then aggregate and prioritize their results into the required output.

