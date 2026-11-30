#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""Test VHDL generator"""

import sys
import os
import tempfile

# Add parent directory for imports
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from fpu_ucode.generator import VHDLGenerator
from fpu_ucode.assembler import Assembler

def main():
    """Test VHDL generation with stub microcode"""
    
    # Create stub microcode program
    stub_program = """
; Stub microcode - returns input unchanged
STUB_ENTRY:
    LOAD R0, A
    LOAD OUT, R0
    DONE
"""
    
    asm = Assembler()
    assembled = asm.assemble(stub_program, base_addr=0)
    
    # Generate files to temporary directory
    gen = VHDLGenerator()
    
    with tempfile.TemporaryDirectory() as tmpdir:
        pkg_file = os.path.join(tmpdir, "fpu_ucode_pkg.vhd")
        rom_file = os.path.join(tmpdir, "fpu_ucode_rom.vhd")
        
        print(f"Generating {pkg_file}...")
        gen.generate_package(pkg_file)
        
        print(f"Generating {rom_file}...")
        gen.generate_rom(rom_file, assembled)
        
        print("\n=== Generated Package (first 60 lines) ===")
        with open(pkg_file, 'r') as f:
            for i, line in enumerate(f):
                if i >= 60:
                    print("...")
                    break
                print(line, end='')
        
        print("\n=== Generated ROM (first 60 lines) ===")
        with open(rom_file, 'r') as f:
            for i, line in enumerate(f):
                if i >= 60:
                    print("...")
                    break
                print(line, end='')
        
        print("\n✓ VHDL generation successful")

if __name__ == "__main__":
    main()
