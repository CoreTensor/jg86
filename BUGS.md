<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-S-2.0
-->

# Known bugs

Open bugs only. The commit that fixes a bug deletes its entry; git history
records the fix.

## ISA coverage gate crashes

- **Symptom:** `make coverage-gate-jg86` (and `coverage-report-jg86`) fails
  with `KeyError: 'instruction'` in `tools/coverage/isa_coverage.py`.
- **Cause:** `parse_x86_csv()` reads `rtl/isadata.toml` with
  `csv.DictReader`; the ISA data moved from CSV to TOML and the script was not
  updated.
- **Origin:** g6.

## FPU microcode round-trip test uses an unknown mnemonic

- **Symptom:** `python3 tools/fpu_ucode/test_roundtrip.py` fails:
  `AssemblerError: Line 14: Unknown mnemonic: NEG`.
- **Cause:** the test source uses an integer `NEG`; the microcode assembler
  only knows `FPNEG` (FPALU sub-op) and `NEG` as a branch-condition alias.
  Either the test or the assembler is out of date.
- **Origin:** g6.

## FPU and micro-op sequencer testbenches fail their assertions

- **Symptom:** these unit testbenches fail `severity error` assertions and
  are listed in `BROKEN_UNIT` (`tests/skip.mk`), so `make check` skips them
  until fixed:
  - `tb_fpu_sequencer`: tests 1-3 time out ("Timeout waiting for done",
    "Expected output = input_a, got 0...", "Expected 0x30, got 0000",
    "Expected sum=55 (0x37), got 00").
  - `tb_fpu_pipe`: "Test 1: Expected 2.0, got 3FFF8000000000000000",
    "Test 2: Expected TOP=1 after push, got 2", "Expected 1.0 ext80 at
    ST(0), got 0", "Test 4: Expected ST(0)=ZERO after FXCH, got 1.0".
  - `tb_uop_sequencer`: "Test 4 FAIL: Microcode escape not triggered",
    "Test 6b FAIL: Expected 3 uops for large imm, got 1".
- **Cause:** not yet known (RTL or testbench). They went unnoticed because
  GHDL used to fail a run only on `severity failure`; rtl-build now also
  fails on `severity error`.
- **Origin:** g6.

## Standalone fpu_pipe unit test does not elaborate

- **Symptom:** `make unit-test MODULE=fpu_pipe` on a clean `work/` fails:
  `entity "fpu_addsub" is obsoleted by package "pkg_types"`. Inside
  `make check` it passes because the full source set is analyzed first.
- **Cause:** `JG86_UNIT_DEPS_fpu_pipe` in `jg86.mk` lists only
  `rtl/fpu_pipe.vhd`; the testbench also instantiates `fpu_addsub` (and its
  dependencies).
- **Origin:** g6.
