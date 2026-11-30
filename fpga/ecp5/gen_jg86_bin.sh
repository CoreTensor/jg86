#!/bin/bash
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
# Build jg86 (i686) test program for BRAM boot
# Output: raw binary suitable for gen_boot_rom_synth.py
#
# Usage: ./gen_jg86_bin.sh <source.S> [output.bin]
#   Default output: same basename as source with .bin extension
set -euo pipefail

cd "$(dirname "$0")"

SRC="${1:?Usage: gen_jg86_bin.sh <source.S> [output.bin]}"
BASE="${SRC%.S}"
OUT="${2:-${BASE}.bin}"

echo "=== Assembling ${SRC} (i686, 16-bit real mode) ==="
i686-linux-gnu-as --32 -o "${BASE}.o" "${SRC}"

echo "=== Linking (raw ROM at 0x0000) ==="
i686-linux-gnu-ld -m elf_i386 -T jg86_boot.ld -o "${BASE}.elf" "${BASE}.o"

echo "=== Extracting binary ==="
i686-linux-gnu-objcopy -O binary "${BASE}.elf" "${OUT}"

echo "=== Disassembly ==="
i686-linux-gnu-objdump -d -m i8086 "${BASE}.elf"

echo "=== Done ==="
ls -la "${OUT}"
