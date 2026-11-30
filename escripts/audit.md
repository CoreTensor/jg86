<!--
SPDX-FileCopyrightText: 2026 CoreTensor Inc.
SPDX-License-Identifier: CERN-OHL-P-2.0
-->

When asked to "run an audit" or "run an ./audit.md" you should 
pick an _untested_ (NOT marked with `tested`) instruction from
rtl/isadata.csv and follow the process below, step by step:

[ ] review rtl/isadata.csv for instruction quirks and metadata
[ ] review rtl/decode_pkg.vhd for instruction-related constants and defines
[ ] review rtl/decode{16,32}.vhd for instruction decode ROM entries
[ ] Is this a fast path instruction? (executor handles directly vs microcode)
    - If fast path: review rtl/executor.vhd
    - If microcode: review rtl/microcode.vhd
[ ] review tests/vunit/* for module-level VHDL unit tests
[ ] review tests/isa/* for assembly integration tests
[ ] `make fast` lightweight validations; debug until working
[ ] `make check` heavy validations; debug until working
[ ] update rtl/isadata.csv, add `tested` to 2nd column ('|' is cell separator)
[ ] git commit all changes

Add or fix RTL, where missing or buggy.

The intent is to go from <no implemention> to <validated> or <buggy
implementation> to <validated> via this process, for ONE and only one
instruction.
