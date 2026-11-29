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

## tb_fpu_sequencer reports failures but passes

- **Symptom:** `make unit-test MODULE=fpu_sequencer` prints `PASSED` although
  tests 1-3 fail: "Timeout waiting for done", "Expected output = input_a,
  got 0...", "Expected 0x30, got 0000", "Expected sum=55 (0x37), got 00".
- **Cause:** the testbench asserts with `severity error`, which GHDL does not
  stop on, so the run exits 0. Whether the sequencer or the testbench is
  wrong is not yet known; `fpu_pipe` may have similar non-fatal errors.
- **Origin:** g6.

## Standalone fpu_pipe unit test does not elaborate

- **Symptom:** `make unit-test MODULE=fpu_pipe` on a clean `work/` fails:
  `entity "fpu_addsub" is obsoleted by package "pkg_types"`. Inside
  `make check` it passes because the full source set is analyzed first.
- **Cause:** `JG86_UNIT_DEPS_fpu_pipe` in `jg86.mk` lists only
  `rtl/fpu_pipe.vhd`; the testbench also instantiates `fpu_addsub` (and its
  dependencies).
- **Origin:** g6.
