#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
jg86 Opcode Coverage Matrix

Reads rtl/isadata.toml and prints 16x16 grids showing:
  1. One-byte opcodes (0x00-0xFF)
  2. Two-byte opcodes (0x0F00-0x0FFF)

Each cell shows the mnemonic if implemented, '--' if unimplemented.

Usage:
    python3 tools/opcode_matrix.py [rtl/isadata.toml]
"""

import sys
import os
import tomllib


def parse_addr(addr_str):
    """Parse addr field into list of int addresses."""
    addr_str = addr_str.strip()
    if '-' in addr_str:
        lo, hi = addr_str.split('-')
        return list(range(_parse_single(lo), _parse_single(hi) + 1))
    return [_parse_single(addr_str)]


def _parse_single(s):
    s = s.strip().upper()
    if len(s) > 2 and s.startswith('0F'):
        return 0x100 + int(s[2:], 16)
    return int(s, 16)


def load_entries(toml_path):
    """Load TOML and return {addr: mnemonic} map."""
    with open(toml_path, 'rb') as f:
        data = tomllib.load(f)

    profiles = data.get('profile', {})
    addr_map = {}

    # Process [[instr]] entries
    for item in data.get('instr', []):
        # Resolve profile
        if 'profile' in item:
            pname = item['profile']
            if pname in profiles:
                base = dict(profiles[pname])
                base.update({k: v for k, v in item.items() if k != 'profile'})
                item = base

        mnemonic = item.get('mnemonic', '???')
        for addr in parse_addr(item['addr']):
            # Shorten mnemonic to fit grid cell
            short = mnemonic.split()[0] if ' ' in mnemonic else mnemonic
            if len(short) > 8:
                short = short[:8]
            addr_map[addr] = short

    # Process [[expand]] entries
    for exp in data.get('expand', []):
        var = exp['var']
        values = exp['values']
        addrs = exp['addrs']
        for value, base_addr_str in zip(values, addrs):
            base_addr = _parse_single(base_addr_str)
            for sub in exp['instr']:
                offset = sub.get('addr_offset', 0)
                addr = base_addr + offset
                mnemonic = sub.get('mnemonic', '???').replace(f'{{{var}}}', value)
                short = mnemonic.split()[0] if ' ' in mnemonic else mnemonic
                if len(short) > 8:
                    short = short[:8]
                addr_map[addr] = short

    return addr_map


def print_matrix(title, addr_map, base):
    """Print a 16x16 opcode matrix."""
    print(f"\n{title}")
    print("=" * (10 * 16 + 6))

    # Column headers
    header = "     "
    for col in range(16):
        header += f"  x{col:X}      "
    print(header)
    print("-" * (10 * 16 + 6))

    for row in range(16):
        line = f"{row:X}x | "
        for col in range(16):
            addr = base + row * 16 + col
            mnem = addr_map.get(addr, '--')
            line += f"{mnem:<9}"
        print(line)


def main():
    # Find TOML path
    if len(sys.argv) > 1:
        toml_path = sys.argv[1]
    else:
        # Auto-detect from repo root
        script_dir = os.path.dirname(os.path.abspath(__file__))
        toml_path = os.path.join(script_dir, '..', 'rtl', 'isadata.toml')

    if not os.path.exists(toml_path):
        print(f"Error: {toml_path} not found", file=sys.stderr)
        sys.exit(1)

    addr_map = load_entries(toml_path)

    # Count implemented
    one_byte = sum(1 for a in addr_map if a < 0x100)
    two_byte = sum(1 for a in addr_map if 0x100 <= a < 0x200)

    print_matrix("One-Byte Opcodes (00-FF)", addr_map, 0x000)
    print_matrix("Two-Byte Opcodes (0F 00 - 0F FF)", addr_map, 0x100)

    print(f"\nSummary: {one_byte}/256 one-byte, {two_byte}/256 two-byte implemented")
    print(f"Total: {one_byte + two_byte}/512 opcodes defined")


if __name__ == '__main__':
    main()
