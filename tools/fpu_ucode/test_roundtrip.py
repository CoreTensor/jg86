#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
Test roundtrip: assembly -> binary -> disassembly

Validates that assembler and disassembler are consistent.
"""

import sys
import os
# Add parent directory to path so we can import the package
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from fpu_ucode.assembler import Assembler
from fpu_ucode.disassembler import Disassembler

def test_roundtrip():
    """Test basic assembly/disassembly roundtrip"""
    
    # Test program covering all major instruction types
    test_source = """
; Test program for FPU microsequencer
ENTRY:
    NOP                     ; No operation
    LOAD R0, A              ; Load input A
    LOAD R1, B              ; Load input B
    ADD  R2, R0, R1         ; R2 = R0 + R1
    SUB  R3, R2, ONE        ; R3 = R2 - 1.0
    SHR  R4, R2, 0x05       ; Shift right 5
    SHL  R5, R3, 0x03       ; Shift left 3
    ADDSHR R2, R0, R1, 0x02 ; R2 = R0 + (R1 >> 2)
    SUBSHR R3, R1, R0, 0x01 ; R3 = R1 - (R0 >> 1)
    CONST R4, 0x10          ; Load constant from ROM[16]
    NEG R5, R4              ; R5 = -R4
    ABS R6, R5              ; R6 = |R5|
    CMP R2, R3              ; Compare R2 - R3
    BR.LT ENTRY             ; Branch if negative
    LOOP ENTRY              ; Decrement R6, branch if nonzero
    LOAD OUT, R2            ; Output result
    DONE                    ; Complete
"""
    
    print("=== Assembling test program ===")
    asm = Assembler()
    assembled = asm.assemble(test_source, base_addr=0x000)
    
    print(f"Assembled {len(assembled)} instructions")
    print(f"Found labels: {asm.labels}")
    print()
    
    # Show assembly output
    print("=== Assembly output (hex) ===")
    for op in assembled:
        label_str = f"{op.label}:" if op.label else ""
        print(f"{op.address:04X}  {op.binary:08X}  {label_str:12} {op.source.mnemonic}")
    print()
    
    # Extract binary
    binary_ops = [op.binary for op in assembled]
    
    # Disassemble
    print("=== Disassembling ===")
    disasm = Disassembler()
    # Invert label dictionary: name->addr to addr->name
    labels_inv = {addr: name for name, addr in asm.labels.items()}
    disassembled = disasm.disassemble(binary_ops, base_addr=0x000, labels=labels_inv)
    
    print(disasm.format_listing(disassembled))
    print()
    
    # Validate: check critical fields
    print("=== Validation ===")
    errors = 0
    for i, (orig, disasm_op) in enumerate(zip(assembled, disassembled)):
        if orig.binary != disasm_op.binary:
            print(f"ERROR: Address {orig.address:04X} - binary mismatch!")
            print(f"  Expected: {orig.binary:08X}")
            print(f"  Got:      {disasm_op.binary:08X}")
            errors += 1
    
    if errors == 0:
        print("✓ All instructions disassemble correctly")
        print("✓ Roundtrip test PASSED")
        return True
    else:
        print(f"✗ {errors} errors found")
        return False

if __name__ == "__main__":
    import sys
    success = test_roundtrip()
    sys.exit(0 if success else 1)
