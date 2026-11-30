<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-P-2.0
-->

# Known bugs

Open bugs only. The commit that fixes a bug deletes its entry; git history
records the fix.

## ISA coverage gate crashes

- **Symptom:** `make coverage-gate-jg86` (and `coverage-report-jg86`) fails
  with `KeyError: 'instruction'` in `tools/coverage/isa_coverage.py`.
- **Cause:** `parse_x86_csv()` (`tools/coverage/isa_coverage.py` lines
  46-56) reads `rtl/isadata.toml` with `csv.DictReader` and indexes
  `row['instruction']`; the ISA data moved from CSV to TOML and the script
  was not updated.
- **Origin:** g6.

## FPU microcode round-trip test uses an unknown mnemonic

- **Symptom:** `python3 tools/fpu_ucode/test_roundtrip.py` fails:
  `AssemblerError: Line 14: Unknown mnemonic: NEG`.
- **Cause:** the test source (`tools/fpu_ucode/test_roundtrip.py` line 36,
  `NEG R5, R4`) uses an integer `NEG`; the microcode assembler
  (`tools/fpu_ucode/assembler.py`) only knows `FPNEG` (FPALU sub-op) and
  `NEG` as a branch-condition alias (`tools/fpu_ucode/opcodes.py`).
  Either the test or the assembler is out of date.
- **Origin:** g6.

## FPU and micro-op sequencer testbenches fail their assertions

- **Symptom:** these unit testbenches fail `severity error` assertions and
  are listed in `BROKEN_UNIT` (`tests/skip.mk`), so `make check` skips them
  until fixed:
  - `tests/vunit/tb_fpu_sequencer.vhd` (lines 90-126): tests 1-3 time out
    ("Timeout waiting for done", "Expected output = input_a, got 0...",
    "Expected 0x30, got 0000", "Expected sum=55 (0x37), got 00").
  - `tests/vunit/tb_fpu_pipe.vhd` (lines 381-500): "Test 1: Expected 2.0,
    got 3FFF8000000000000000", "Test 2: Expected TOP=1 after push, got 2",
    "Expected 1.0 ext80 at ST(0), got 0...", "Test 4: Expected ST(0)=ZERO
    after FXCH, got 3FFF8000000000000000" (1.0).
  - `tests/vunit/tb_uop_sequencer.vhd` (lines 311, 423): "Test 4 FAIL:
    Microcode escape not triggered", "Test 6b FAIL: Expected 3 µops for
    large imm, got 1".
- **Reproduce:** analyze the full source set, then `ghdl -r --std=08
  tb_<name> --assert-level=none` lists every failing assertion (`make
  unit-test` has no rule for modules in `BROKEN_UNIT`).
- **Cause:** not yet known (RTL or testbench). They went unnoticed because
  GHDL used to fail a run only on `severity failure`; rtl-build now passes
  `--assert-level=error` (`GHDL_SIM` in `rtl-build/mk/ghdl.mk`).
- **Origin:** g6.

## Standalone fpu_pipe unit test rule is missing a dependency

- **Symptom:** the per-module rule `_run-jg86-unit-fpu_pipe` (used by
  `make unit-test MODULE=fpu_pipe` once `fpu_pipe` leaves `BROKEN_UNIT`)
  analyzes only the base packages plus `rtl/fpu_pipe.vhd`, so on a clean
  `work/` the testbench fails to analyze: `unit "fpu_addsub" not found in
  library "work"` (with a stale `work/`, `entity "fpu_addsub" is obsoleted
  by package "pkg_types"`). `make check` analyzes the full source set first
  and is not affected.
- **Cause:** `JG86_UNIT_DEPS_fpu_pipe` (`jg86.mk` line 144) lists only
  `rtl/fpu_pipe.vhd`; `tests/vunit/tb_fpu_pipe.vhd` line 218 also
  instantiates `fpu_addsub`.
- **Origin:** g6.
