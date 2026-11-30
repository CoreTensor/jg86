#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
jg86 Decode ROM Validation Script

Validates isadata.toml against the generated decode_rom.vhd for opcode coverage.
Catches missing ROM entries that cause silent catastrophic decode failures.

Performs two checks:
  1. Coverage validation (isadata.toml instructions -> ROM entries)
  2. Orphan detection (ROM entries -> isadata.toml instructions)

Usage:
    python3 tools/validate_decode.py
"""

import re
import sys
import tomllib
from pathlib import Path


def find_project_root():
    """Find project root by looking for CLAUDE.md."""
    path = Path(__file__).resolve()
    for parent in path.parents:
        if (parent / "CLAUDE.md").exists():
            return parent
    return Path.cwd()


# ---------------------------------------------------------------------------
# Step 1: Parse generated decode_rom.vhd for defined addresses
# ---------------------------------------------------------------------------

def parse_rom_addresses(rom_path):
    """Parse the generated decode_rom.vhd and extract all defined ROM addresses.

    Looks for r(16#XX#) := and r(16#XXX#) := patterns.
    Returns set of int addresses.
    """
    text = rom_path.read_text()
    addresses = set()

    # Match r(16#XX#) or r(16#XXX#) assignments
    pat = re.compile(r'r\(16#([0-9A-Fa-f]+)#\)\s*:=')
    for m in pat.finditer(text):
        addr = int(m.group(1), 16)
        addresses.add(addr)

    return addresses


# ---------------------------------------------------------------------------
# Step 2: Parse isadata.toml
# ---------------------------------------------------------------------------

def parse_single_addr(s):
    """Parse a single address like '01', '0F02', etc."""
    s = s.strip().upper()
    if len(s) > 2 and s.startswith('0F'):
        return 0x100 + int(s[2:], 16)
    else:
        return int(s, 16)


def parse_addr(addr_str):
    """Parse addr field into set of int addresses."""
    addr_str = addr_str.strip()
    if '-' in addr_str:
        parts = addr_str.split('-')
        lo = parse_single_addr(parts[0])
        hi = parse_single_addr(parts[1])
        return set(range(lo, hi + 1))
    else:
        return {parse_single_addr(addr_str)}


def parse_isadata_toml(toml_path):
    """Parse isadata.toml and extract instruction address sets.

    Returns list of (mnemonic, address_set) tuples.
    """
    with open(toml_path, 'rb') as f:
        data = tomllib.load(f)

    instructions = []
    for item in data.get('instr', []):
        mnemonic = item['mnemonic']
        addrs = parse_addr(item['addr'])
        # Skip UOP-only entries (addr >= 0x200, e.g. group dispatch)
        addrs = {a for a in addrs if a < 0x200}
        if addrs:
            instructions.append((mnemonic, addrs))

    return instructions


# ---------------------------------------------------------------------------
# Format helpers
# ---------------------------------------------------------------------------

def fmt_addr(addr):
    """Format a ROM address for display."""
    if addr >= 0x100:
        return f"0F {addr - 0x100:02X} (0x{addr:03X})"
    else:
        return f"{addr:02X} (0x{addr:03X})"


# ---------------------------------------------------------------------------
# Known exceptions
# ---------------------------------------------------------------------------

KNOWN_ROM_EXCEPTIONS = {
    0x0F,   # OP_TWOBYTE: 0F prefix escape, not an instruction
}


# ---------------------------------------------------------------------------
# Main validation
# ---------------------------------------------------------------------------

def main():
    root = find_project_root()

    rom_path = root / 'rtl' / 'decode_rom.vhd'
    toml_path = root / 'rtl' / 'isadata.toml'

    for p in [rom_path, toml_path]:
        if not p.exists():
            print(f"ERROR: {p} not found", file=sys.stderr)
            sys.exit(1)

    # Parse ROM
    rom_addrs = parse_rom_addresses(rom_path)

    # Parse TOML
    toml_entries = parse_isadata_toml(toml_path)

    fail_count = 0

    # =====================================================================
    # Check 1: Coverage Validation (isadata.toml -> ROM)
    # =====================================================================
    print("=== Coverage Validation (isadata.toml -> ROM) ===")

    covered = 0
    total = 0
    uncovered_list = []

    for mnemonic, addrs in toml_entries:
        if not addrs:
            continue

        total += 1
        all_covered = True

        for addr in sorted(addrs):
            if addr not in rom_addrs:
                uncovered_list.append(
                    f"  UNCOVERED: {mnemonic} -- expected at {fmt_addr(addr)}, "
                    f"not found in ROM"
                )
                all_covered = False

        if all_covered:
            covered += 1

    print(f"OK: {covered}/{total} instructions covered")
    for msg in uncovered_list:
        print(msg)
        fail_count += 1

    print()

    # =====================================================================
    # Check 2: Orphan Detection (ROM -> isadata.toml)
    # =====================================================================
    print("=== Orphan Detection (ROM -> isadata.toml) ===")

    all_toml_addrs = set()
    for _, addrs in toml_entries:
        all_toml_addrs.update(addrs)

    orphans = []
    for addr in sorted(rom_addrs):
        if addr in all_toml_addrs:
            continue
        if addr in KNOWN_ROM_EXCEPTIONS:
            continue
        orphans.append(addr)

    if orphans:
        print(f"ORPHAN: {len(orphans)} ROM entries with no isadata.toml instruction")
        for addr in orphans:
            print(f"  ORPHAN: {fmt_addr(addr)}")
            fail_count += 1
    else:
        print("OK: 0 orphan entries")

    print()

    # =====================================================================
    # Summary
    # =====================================================================
    print("=== Summary ===")
    if fail_count == 0:
        print("PASS")
    else:
        print(f"FAIL ({fail_count} issues)")

    sys.exit(0 if fail_count == 0 else 1)


if __name__ == '__main__':
    main()
