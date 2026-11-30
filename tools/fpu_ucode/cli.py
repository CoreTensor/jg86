#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
FPU Microcode Toolchain CLI

Command-line interface for assembler, disassembler, and VHDL generation.
"""

import argparse
import sys
import os

# Add parent directory for package imports
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from fpu_ucode.assembler import Assembler, AssemblerError
from fpu_ucode.disassembler import Disassembler
from fpu_ucode.generator import VHDLGenerator

def cmd_asm(args):
    """Assemble command"""
    try:
        # Read input
        if args.input == '-':
            source = sys.stdin.read()
        else:
            with open(args.input, 'r') as f:
                source = f.read()
        
        # Assemble
        asm = Assembler()
        assembled = asm.assemble(source, base_addr=args.base_addr)
        
        print(f"Assembled {len(assembled)} instructions", file=sys.stderr)
        print(f"Labels: {list(asm.labels.keys())}", file=sys.stderr)
        
        # Write output
        output_lines = []
        for op in assembled:
            # Format: address binary [label] mnemonic
            parts = [f"{op.address:04X}", f"{op.binary:08X}"]
            if op.label:
                parts.append(f"{op.label}:")
            if op.source.mnemonic:
                parts.append(op.source.mnemonic)
            output_lines.append("  ".join(parts))
        
        output_text = "\n".join(output_lines) + "\n"
        
        if args.output == '-':
            sys.stdout.write(output_text)
        else:
            with open(args.output, 'w') as f:
                f.write(output_text)
        
        print(f"Output written to {args.output}", file=sys.stderr)
        return 0
        
    except AssemblerError as e:
        print(f"Assembly error: {e}", file=sys.stderr)
        return 1
    except Exception as e:
        print(f"Error: {e}", file=sys.stderr)
        return 1

def cmd_disasm(args):
    """Disassemble command"""
    try:
        # Read binary input (hex format: ADDR BINARY per line)
        binary_ops = []
        labels = {}
        
        if args.input == '-':
            lines = sys.stdin.readlines()
        else:
            with open(args.input, 'r') as f:
                lines = f.readlines()
        
        for line in lines:
            line = line.strip()
            if not line or line.startswith('#'):
                continue
            
            parts = line.split()
            if len(parts) >= 2:
                addr = int(parts[0], 16)
                binary = int(parts[1], 16)
                binary_ops.append((addr, binary))
                
                # Check for label
                if len(parts) >= 3 and parts[2].endswith(':'):
                    label = parts[2][:-1]  # Remove trailing ':'
                    labels[addr] = label
        
        # Disassemble
        disasm = Disassembler()
        binaries = [b for _, b in binary_ops]
        base_addr = binary_ops[0][0] if binary_ops else 0
        
        disassembled = disasm.disassemble(binaries, base_addr=base_addr, labels=labels)
        
        # Format output
        output_text = disasm.format_listing(
            disassembled,
            show_addr=not args.no_addr,
            show_binary=not args.no_binary
        ) + "\n"
        
        if args.output == '-':
            sys.stdout.write(output_text)
        else:
            with open(args.output, 'w') as f:
                f.write(output_text)
        
        print(f"Disassembled {len(disassembled)} instructions", file=sys.stderr)
        return 0
        
    except Exception as e:
        print(f"Error: {e}", file=sys.stderr)
        return 1

def cmd_gen(args):
    """Generate VHDL command"""
    try:
        from fpu_ucode.programs import get_all_programs
        
        # Load microcode programs
        assembled_programs = []
        
        if args.builtin:
            # Use built-in programs from programs.py
            builtin_progs = get_all_programs()
            for name, base_addr, source in builtin_progs:
                if not source.strip():
                    continue
                asm = Assembler()
                assembled = asm.assemble(source, base_addr=base_addr)
                assembled_programs.extend(assembled)
                print(f"Assembled builtin '{name}' @ 0x{base_addr:03X}: {len(assembled)} instructions", file=sys.stderr)
        
        if args.microcode:
            for mc_file in args.microcode:
                with open(mc_file, 'r') as f:
                    source = f.read()
                
                asm = Assembler()
                assembled = asm.assemble(source, base_addr=args.base_addr)
                assembled_programs.extend(assembled)
                
                print(f"Assembled {mc_file}: {len(assembled)} instructions", file=sys.stderr)
        
        # Generate VHDL
        gen = VHDLGenerator()
        
        pkg_file = os.path.join(args.output_dir, "fpu_ucode_pkg.vhd")
        rom_file = os.path.join(args.output_dir, "fpu_ucode_rom.vhd")
        
        print(f"Generating {pkg_file}...", file=sys.stderr)
        gen.generate_package(pkg_file)
        
        print(f"Generating {rom_file}...", file=sys.stderr)
        gen.generate_rom(rom_file, assembled_programs)
        
        print("VHDL generation complete", file=sys.stderr)
        return 0
        
    except Exception as e:
        print(f"Error: {e}", file=sys.stderr)
        import traceback
        traceback.print_exc()
        return 1

def main():
    parser = argparse.ArgumentParser(
        description="FPU Microcode Toolchain",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  # Assemble source to hex
  %(prog)s asm program.asm -o program.hex
  
  # Disassemble hex to source
  %(prog)s disasm program.hex -o program.dis
  
  # Generate VHDL files
  %(prog)s gen -o rtl/ -m fsin.asm -m fcos.asm
"""
    )
    
    subparsers = parser.add_subparsers(dest='command', help='Command')
    subparsers.required = True
    
    # Assemble command
    asm_parser = subparsers.add_parser('asm', help='Assemble microcode')
    asm_parser.add_argument('input', help='Input assembly file (- for stdin)')
    asm_parser.add_argument('-o', '--output', default='-',
                           help='Output hex file (- for stdout)')
    asm_parser.add_argument('-b', '--base-addr', type=lambda x: int(x, 0), default=0,
                           help='Base address (default: 0)')
    asm_parser.set_defaults(func=cmd_asm)
    
    # Disassemble command
    disasm_parser = subparsers.add_parser('disasm', help='Disassemble microcode')
    disasm_parser.add_argument('input', help='Input hex file (- for stdin)')
    disasm_parser.add_argument('-o', '--output', default='-',
                              help='Output assembly file (- for stdout)')
    disasm_parser.add_argument('--no-addr', action='store_true',
                              help='Omit address column')
    disasm_parser.add_argument('--no-binary', action='store_true',
                              help='Omit binary hex dump')
    disasm_parser.set_defaults(func=cmd_disasm)
    
    # Generate VHDL command
    gen_parser = subparsers.add_parser('gen', help='Generate VHDL files')
    gen_parser.add_argument('-o', '--output-dir', required=True,
                           help='Output directory for VHDL files')
    gen_parser.add_argument('-m', '--microcode', action='append',
                           help='Microcode assembly file (can specify multiple)')
    gen_parser.add_argument('-B', '--builtin', action='store_true',
                           help='Include built-in programs from programs.py')
    gen_parser.add_argument('-b', '--base-addr', type=lambda x: int(x, 0), default=0,
                           help='Base address for first program (default: 0)')
    gen_parser.set_defaults(func=cmd_gen)
    
    args = parser.parse_args()
    return args.func(args)

if __name__ == '__main__':
    sys.exit(main())
