#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
"""
State Comparison for jg86 CPU Difftest
Compares QEMU reference state against RTL simulation state
"""

from dataclasses import dataclass, field
from typing import List, Optional


@dataclass
class RegDiff:
    """Single register difference"""
    name: str
    expected: int
    actual: int

    def __str__(self) -> str:
        return f"{self.name}: expected 0x{self.expected:08X}, got 0x{self.actual:08X}"


@dataclass
class FlagDiff:
    """Single flag difference"""
    name: str
    expected: bool
    actual: bool

    def __str__(self) -> str:
        return f"{self.name}: expected {int(self.expected)}, got {int(self.actual)}"


@dataclass
class DiffResult:
    """Result of state comparison"""
    passed: bool
    reg_diffs: List[RegDiff] = field(default_factory=list)
    flag_diffs: List[FlagDiff] = field(default_factory=list)
    notes: List[str] = field(default_factory=list)

    def __str__(self) -> str:
        if self.passed:
            return "MATCH: All registers and flags match"

        lines = ["MISMATCH:"]
        for diff in self.reg_diffs:
            lines.append(f"  {diff}")
        for diff in self.flag_diffs:
            lines.append(f"  {diff}")
        for note in self.notes:
            lines.append(f"  Note: {note}")
        return "\n".join(lines)


def compare_states(
    qemu_state: dict,
    rtl_state: dict,
    compare_regs: Optional[List[str]] = None,
    compare_flags: Optional[List[str]] = None,
    ignore_regs: Optional[List[str]] = None,
    ignore_flags: Optional[List[str]] = None,
) -> DiffResult:
    """
    Compare QEMU reference state against RTL simulation state.

    Args:
        qemu_state: Dict with register values from QEMU
        rtl_state: Dict with register values from RTL simulation
        compare_regs: List of registers to compare (default: all GPRs + EIP)
        compare_flags: List of flags to compare (default: CF, ZF, SF, OF, PF)
        ignore_regs: List of registers to skip
        ignore_flags: List of flags to skip

    Returns:
        DiffResult with comparison results
    """
    result = DiffResult(passed=True)

    # Default registers to compare
    if compare_regs is None:
        compare_regs = ['eax', 'ebx', 'ecx', 'edx', 'esi', 'edi', 'ebp', 'esp', 'eip']

    # Default flags to compare
    if compare_flags is None:
        compare_flags = ['cf', 'zf', 'sf', 'of', 'pf']

    # Apply ignores
    if ignore_regs:
        compare_regs = [r for r in compare_regs if r not in ignore_regs]
    if ignore_flags:
        compare_flags = [f for f in compare_flags if f not in ignore_flags]

    # Compare registers
    for reg in compare_regs:
        qemu_val = qemu_state.get(reg, 0)
        rtl_val = rtl_state.get(reg, 0)

        # Handle both int and string hex values
        if isinstance(qemu_val, str):
            qemu_val = int(qemu_val.replace('0x', ''), 16)
        if isinstance(rtl_val, str):
            rtl_val = int(rtl_val.replace('0x', ''), 16)

        # Mask to 32 bits for comparison
        qemu_val &= 0xFFFFFFFF
        rtl_val &= 0xFFFFFFFF

        if qemu_val != rtl_val:
            result.passed = False
            result.reg_diffs.append(RegDiff(
                name=reg.upper(),
                expected=qemu_val,
                actual=rtl_val
            ))

    # Compare flags
    for flag in compare_flags:
        qemu_flag = qemu_state.get(flag, False)
        rtl_flag = rtl_state.get(flag, False)

        # Convert to bool
        if isinstance(qemu_flag, int):
            qemu_flag = bool(qemu_flag)
        if isinstance(rtl_flag, int):
            rtl_flag = bool(rtl_flag)

        if qemu_flag != rtl_flag:
            result.passed = False
            result.flag_diffs.append(FlagDiff(
                name=flag.upper(),
                expected=qemu_flag,
                actual=rtl_flag
            ))

    return result


def compare_eflags_detailed(qemu_eflags: int, rtl_eflags: int) -> DiffResult:
    """
    Detailed EFLAGS comparison with bit-by-bit breakdown.

    Args:
        qemu_eflags: EFLAGS value from QEMU
        rtl_eflags: EFLAGS value from RTL

    Returns:
        DiffResult with detailed flag comparison
    """
    result = DiffResult(passed=True)

    # Flag bit positions
    flag_bits = {
        'CF': 0,
        'PF': 2,
        'AF': 4,
        'ZF': 6,
        'SF': 7,
        'TF': 8,
        'IF': 9,
        'DF': 10,
        'OF': 11,
    }

    for name, bit in flag_bits.items():
        qemu_flag = bool(qemu_eflags & (1 << bit))
        rtl_flag = bool(rtl_eflags & (1 << bit))

        if qemu_flag != rtl_flag:
            result.passed = False
            result.flag_diffs.append(FlagDiff(
                name=name,
                expected=qemu_flag,
                actual=rtl_flag
            ))

    return result


def format_state(state: dict, title: str = "CPU State") -> str:
    """Format a CPU state dict for display."""
    lines = [f"=== {title} ==="]

    # GPRs
    lines.append(f"EAX={state.get('eax', 0):08X}  EBX={state.get('ebx', 0):08X}  "
                 f"ECX={state.get('ecx', 0):08X}  EDX={state.get('edx', 0):08X}")
    lines.append(f"ESI={state.get('esi', 0):08X}  EDI={state.get('edi', 0):08X}  "
                 f"EBP={state.get('ebp', 0):08X}  ESP={state.get('esp', 0):08X}")
    lines.append(f"EIP={state.get('eip', 0):08X}  EFLAGS={state.get('eflags', 0):08X}")

    # Flags
    flags = []
    for flag in ['cf', 'pf', 'af', 'zf', 'sf', 'of']:
        val = state.get(flag, False)
        if isinstance(val, bool):
            val = int(val)
        flags.append(f"{flag.upper()}={val}")
    lines.append("Flags: " + " ".join(flags))

    return "\n".join(lines)


if __name__ == "__main__":
    # Test comparison
    qemu = {
        'eax': 0xDEADBEEF,
        'ebx': 0x00000000,
        'ecx': 0x00000000,
        'edx': 0x00000000,
        'esi': 0x00000000,
        'edi': 0x00000000,
        'ebp': 0x00000000,
        'esp': 0x00000000,
        'eip': 0x00000005,
        'eflags': 0x00000002,
        'cf': False,
        'zf': False,
        'sf': False,
        'of': False,
        'pf': True,
    }

    rtl = {
        'eax': 0xDEADBEEF,
        'ebx': 0x00000000,
        'ecx': 0x00000000,
        'edx': 0x00000000,
        'esi': 0x00000000,
        'edi': 0x00000000,
        'ebp': 0x00000000,
        'esp': 0x00000000,
        'eip': 0x00000005,
        'eflags': 0x00000002,
        'cf': False,
        'zf': False,
        'sf': False,
        'of': False,
        'pf': True,
    }

    print(format_state(qemu, "QEMU State"))
    print()
    print(format_state(rtl, "RTL State"))
    print()

    result = compare_states(qemu, rtl)
    print(result)
