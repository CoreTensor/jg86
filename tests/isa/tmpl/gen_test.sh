#!/bin/bash
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# Generate 16-bit and 32-bit test variants from a template
# Usage: gen_test.sh template.asm.in
#
# Template substitutions:
#   @BITS@  -> 16 or 32
#   @IF16@  -> line included only in 16-bit version (prefix removed)
#   @IF32@  -> line included only in 32-bit version (prefix removed)

set -e

if [ $# -lt 1 ]; then
    echo "Usage: $0 template.asm.in"
    exit 1
fi

TMPL="$1"
BASENAME=$(basename "$TMPL" .asm.in)
TMPL_DIR=$(dirname "$TMPL")
OUT_DIR_16="${TMPL_DIR}/../16"
OUT_DIR_32="${TMPL_DIR}/../32"

mkdir -p "$OUT_DIR_16" "$OUT_DIR_32"

# Generate 16-bit version
sed -e 's/@BITS@/16/g' \
    -e 's/^@IF16@//' \
    -e '/@IF32@/d' \
    "$TMPL" > "${OUT_DIR_16}/${BASENAME}.asm"

# Generate 32-bit version
sed -e 's/@BITS@/32/g' \
    -e 's/^@IF32@//' \
    -e '/@IF16@/d' \
    "$TMPL" > "${OUT_DIR_32}/${BASENAME}.asm"

echo "Generated: ${OUT_DIR_16}/${BASENAME}.asm"
echo "Generated: ${OUT_DIR_32}/${BASENAME}.asm"

# Assemble if nasm is available
if command -v nasm &> /dev/null; then
    nasm -f bin -o "${OUT_DIR_16}/${BASENAME}.bin" "${OUT_DIR_16}/${BASENAME}.asm"
    nasm -f bin -o "${OUT_DIR_32}/${BASENAME}.bin" "${OUT_DIR_32}/${BASENAME}.asm"

    # Generate hex files
    xxd -p "${OUT_DIR_16}/${BASENAME}.bin" | sed 's/../& /g' | tr '[:lower:]' '[:upper:]' > "${OUT_DIR_16}/${BASENAME}.hex"
    xxd -p "${OUT_DIR_32}/${BASENAME}.bin" | sed 's/../& /g' | tr '[:lower:]' '[:upper:]' > "${OUT_DIR_32}/${BASENAME}.hex"

    echo "Assembled: ${OUT_DIR_16}/${BASENAME}.bin"
    echo "Assembled: ${OUT_DIR_32}/${BASENAME}.bin"
fi
