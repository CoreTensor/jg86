#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
"""
jg86 ISA Coverage Tracking Tool

Analyzes test coverage for i686 instructions across all test modes.
Parses isadata.toml and scans test directories to report coverage gaps.

Usage:
    python3 isa_coverage.py                    # Report coverage
    python3 isa_coverage.py --json             # Output JSON report
    python3 isa_coverage.py --min-coverage 80  # CI gate (exit 1 if below threshold)
"""

import argparse
import csv
import json
import os
import re
import sys
from collections import defaultdict
from pathlib import Path


class Colors:
    GREEN = '\033[92m'
    RED = '\033[91m'
    YELLOW = '\033[93m'
    BLUE = '\033[94m'
    CYAN = '\033[96m'
    RESET = '\033[0m'
    BOLD = '\033[1m'


def find_project_root():
    """Find project root by looking for CLAUDE.md"""
    path = Path(__file__).resolve()
    for parent in path.parents:
        if (parent / "CLAUDE.md").exists():
            return parent
    return Path.cwd()


def parse_x86_csv(isadata_path):
    """Parse isadata.toml and return instruction metadata.

    Returns dict: instruction -> {options: set, modes: set of applicable modes}
    """
    instructions = {}

    with open(isadata_path, 'r') as f:
        reader = csv.DictReader(f)
        for row in reader:
            instr = row['instruction'].strip()
            options = set()
            if row['options']:
                options = set(opt.strip() for opt in row['options'].split('|'))

            # Determine applicable modes based on options
            modes = set()

            # Check mode restrictions
            no16 = 'no16' in options
            no32 = 'no32' in options
            no16_32 = 'no16_32' in options
            no32_16 = 'no32_16' in options
            no_opsz = 'no_opsz' in options

            # Mode applicability:
            # - 16/: 16-bit mode, 16-bit operands (no no16)
            # - 16-32/: 16-bit mode, 32-bit operands (no no16, no no16_32, needs operand size variants)
            # - 32/: 32-bit mode, 32-bit operands (no no32)
            # - 32-16/: 32-bit mode, 16-bit operands (no no32, no no32_16, needs operand size variants)

            if not no16:
                modes.add('16')
            if not no32:
                modes.add('32')

            # Operand size override modes only apply if instruction is NOT no_opsz
            if not no_opsz:
                if not no16 and not no16_32:
                    modes.add('16-32')
                if not no32 and not no32_16:
                    modes.add('32-16')

            instructions[instr] = {
                'options': options,
                'modes': modes,
                'tested': 'tested' in options
            }

    return instructions


def scan_test_directory(test_dir, mode):
    """Scan a test directory for instruction coverage.

    Returns set of instruction names that appear to be tested.
    """
    if not test_dir.exists():
        return set()

    tested = set()

    # Scan .asm files
    for asm_file in test_dir.glob('*.asm'):
        # Parse filename to extract instruction names
        name = asm_file.stem.upper()

        # Common patterns:
        # - add.asm -> ADD
        # - mov_imm32.asm -> MOV
        # - cmovcc.asm -> CMOVxx (multiple)
        # - jcc.asm -> Jcc (multiple)

        # Handle specific patterns
        if name.startswith('CMOV'):
            tested.add(name)
        elif name.startswith('SET'):
            tested.add(name)
        elif name.startswith('J') and name not in ('JMP', 'JMP_FAR'):
            tested.add(name)
        elif '_' in name:
            # Take first part as instruction name
            base = name.split('_')[0]
            tested.add(base)
        else:
            tested.add(name)

        # Also scan file contents for instruction usage
        try:
            content = asm_file.read_text().upper()
            # Look for instruction mnemonics in the file
            tested.update(extract_instructions_from_content(content))
        except Exception:
            pass

    return tested


def extract_instructions_from_content(content):
    """Extract instruction mnemonics from assembly content."""
    instructions = set()

    # Simple pattern matching for common instructions
    # This is heuristic, not exhaustive
    patterns = [
        r'\bADD\b', r'\bADC\b', r'\bSUB\b', r'\bSBB\b', r'\bAND\b', r'\bOR\b', r'\bXOR\b',
        r'\bMOV\b', r'\bMOVSX\b', r'\bMOVZX\b',
        r'\bPUSH\b', r'\bPOP\b', r'\bPUSHA\b', r'\bPOPA\b', r'\bPUSHAD\b', r'\bPOPAD\b',
        r'\bPUSHF\b', r'\bPOPF\b', r'\bPUSHFD\b', r'\bPOPFD\b',
        r'\bCALL\b', r'\bRET\b', r'\bJMP\b',
        r'\bCMP\b', r'\bTEST\b',
        r'\bINC\b', r'\bDEC\b', r'\bNEG\b', r'\bNOT\b',
        r'\bSHL\b', r'\bSHR\b', r'\bSAR\b', r'\bROL\b', r'\bROR\b', r'\bRCL\b', r'\bRCR\b',
        r'\bSHLD\b', r'\bSHRD\b',
        r'\bMUL\b', r'\bIMUL\b', r'\bDIV\b', r'\bIDIV\b',
        r'\bLEA\b', r'\bXCHG\b', r'\bXLAT\b', r'\bXLATB\b',
        r'\bCBW\b', r'\bCWDE\b', r'\bCWD\b', r'\bCDQ\b',
        r'\bLOOP\b', r'\bLOOPE\b', r'\bLOOPZ\b', r'\bLOOPNE\b', r'\bLOOPNZ\b',
        r'\bENTER\b', r'\bLEAVE\b',
        r'\bCLI\b', r'\bSTI\b', r'\bCLC\b', r'\bSTC\b', r'\bCLD\b', r'\bSTD\b', r'\bCMC\b',
        r'\bHLT\b', r'\bNOP\b',
        r'\bLGDT\b', r'\bSGDT\b', r'\bLIDT\b', r'\bSIDT\b',
        r'\bLLDT\b', r'\bSLDT\b', r'\bLTR\b', r'\bSTR\b',
        r'\bLMSW\b', r'\bSMSW\b',
        r'\bINVLPG\b', r'\bWBINVD\b', r'\bINVD\b', r'\bCLTS\b',
        r'\bRDTSC\b', r'\bRDMSR\b', r'\bWRMSR\b', r'\bCPUID\b',
        r'\bLOCK\b',
        # BCD instructions
        r'\bAAA\b', r'\bAAS\b', r'\bAAD\b', r'\bAAM\b', r'\bDAA\b', r'\bDAS\b',
        # I/O instructions
        r'\bIN\b', r'\bOUT\b', r'\bINSB\b', r'\bINSW\b', r'\bINSD\b',
        r'\bOUTSB\b', r'\bOUTSW\b', r'\bOUTSD\b',
        # Descriptor access instructions
        r'\bLAR\b', r'\bLSL\b', r'\bVERR\b', r'\bVERW\b', r'\bARPL\b',
        # Load far pointer instructions
        r'\bLDS\b', r'\bLES\b', r'\bLFS\b', r'\bLGS\b', r'\bLSS\b',
        # Interrupt instructions
        r'\bINT\b', r'\bINT3\b', r'\bINTO\b', r'\bIRET\b', r'\bIRETD\b',
        # Undocumented
        r'\bSALC\b',
        # BOUND
        r'\bBOUND\b',
        # String ops
        r'\bMOVSB\b', r'\bMOVSW\b', r'\bMOVSD\b',
        r'\bSTOSB\b', r'\bSTOSW\b', r'\bSTOSD\b',
        r'\bLODSB\b', r'\bLODSW\b', r'\bLODSD\b',
        r'\bCMPSB\b', r'\bCMPSW\b', r'\bCMPSD\b',
        r'\bSCASB\b', r'\bSCASW\b', r'\bSCASD\b',
        # Jcc
        r'\bJA\b', r'\bJAE\b', r'\bJB\b', r'\bJBE\b', r'\bJC\b',
        r'\bJE\b', r'\bJG\b', r'\bJGE\b', r'\bJL\b', r'\bJLE\b',
        r'\bJNA\b', r'\bJNAE\b', r'\bJNB\b', r'\bJNBE\b', r'\bJNC\b',
        r'\bJNE\b', r'\bJNG\b', r'\bJNGE\b', r'\bJNL\b', r'\bJNLE\b',
        r'\bJNO\b', r'\bJNP\b', r'\bJNS\b', r'\bJNZ\b',
        r'\bJO\b', r'\bJP\b', r'\bJPE\b', r'\bJPO\b', r'\bJS\b', r'\bJZ\b',
        r'\bJECXZ\b', r'\bJCXZ\b',
        # CMOVcc
        r'\bCMOVA\b', r'\bCMOVAE\b', r'\bCMOVB\b', r'\bCMOVBE\b',
        r'\bCMOVE\b', r'\bCMOVG\b', r'\bCMOVGE\b', r'\bCMOVL\b', r'\bCMOVLE\b',
        r'\bCMOVNA\b', r'\bCMOVNAE\b', r'\bCMOVNB\b', r'\bCMOVNBE\b',
        r'\bCMOVNE\b', r'\bCMOVNG\b', r'\bCMOVNGE\b', r'\bCMOVNL\b', r'\bCMOVNLE\b',
        r'\bCMOVNO\b', r'\bCMOVNP\b', r'\bCMOVNS\b', r'\bCMOVNZ\b',
        r'\bCMOVO\b', r'\bCMOVP\b', r'\bCMOVS\b', r'\bCMOVZ\b',
        # SETcc
        r'\bSETA\b', r'\bSETAE\b', r'\bSETB\b', r'\bSETBE\b',
        r'\bSETE\b', r'\bSETG\b', r'\bSETGE\b', r'\bSETL\b', r'\bSETLE\b',
        r'\bSETNA\b', r'\bSETNAE\b', r'\bSETNB\b', r'\bSETNBE\b',
        r'\bSETNE\b', r'\bSETNG\b', r'\bSETNGE\b', r'\bSETNL\b', r'\bSETNLE\b',
        r'\bSETNO\b', r'\bSETNP\b', r'\bSETNS\b', r'\bSETNZ\b',
        r'\bSETO\b', r'\bSETP\b', r'\bSETS\b', r'\bSETZ\b',
        # BT/BTS/BTR/BTC
        r'\bBT\b', r'\bBTS\b', r'\bBTR\b', r'\bBTC\b',
        r'\bBSF\b', r'\bBSR\b', r'\bBSWAP\b',
        # CMPXCHG
        r'\bCMPXCHG\b', r'\bCMPXCHG8B\b', r'\bXADD\b',
        # FPU - Load/Store
        r'\bFINIT\b', r'\bFNINIT\b', r'\bFLD\b', r'\bFST\b', r'\bFSTP\b',
        r'\bFILD\b', r'\bFIST\b', r'\bFISTP\b', r'\bFBLD\b', r'\bFBSTP\b',
        r'\bFLD1\b', r'\bFLDZ\b', r'\bFLDPI\b', r'\bFLDL2E\b', r'\bFLDL2T\b',
        r'\bFLDLG2\b', r'\bFLDLN2\b',
        # FPU - Arithmetic
        r'\bFADD\b', r'\bFADDP\b', r'\bFIADD\b',
        r'\bFSUB\b', r'\bFSUBP\b', r'\bFSUBR\b', r'\bFSUBRP\b', r'\bFISUB\b', r'\bFISUBR\b',
        r'\bFMUL\b', r'\bFMULP\b', r'\bFIMUL\b',
        r'\bFDIV\b', r'\bFDIVP\b', r'\bFDIVR\b', r'\bFDIVRP\b', r'\bFIDIV\b', r'\bFIDIVR\b',
        r'\bFABS\b', r'\bFCHS\b', r'\bFSQRT\b', r'\bFRNDINT\b',
        r'\bFPREM\b', r'\bFPREM1\b', r'\bFSCALE\b', r'\bFXTRACT\b',
        # FPU - Comparison
        r'\bFCOM\b', r'\bFCOMP\b', r'\bFCOMPP\b', r'\bFCOMI\b', r'\bFCOMIP\b',
        r'\bFUCOM\b', r'\bFUCOMP\b', r'\bFUCOMPP\b', r'\bFUCOMI\b', r'\bFUCOMIP\b',
        r'\bFICOM\b', r'\bFICOMP\b', r'\bFTST\b', r'\bFXAM\b',
        # FPU - Conditional move
        r'\bFCMOVB\b', r'\bFCMOVE\b', r'\bFCMOVBE\b', r'\bFCMOVU\b',
        r'\bFCMOVNB\b', r'\bFCMOVNE\b', r'\bFCMOVNBE\b', r'\bFCMOVNU\b',
        # FPU - Transcendental
        r'\bFSIN\b', r'\bFCOS\b', r'\bFSINCOS\b', r'\bFPTAN\b', r'\bFPATAN\b',
        r'\bF2XM1\b', r'\bFYL2X\b', r'\bFYL2XP1\b',
        # FPU - Control
        r'\bFLDCW\b', r'\bFSTCW\b', r'\bFNSTCW\b',
        r'\bFSTSW\b', r'\bFNSTSW\b', r'\bFCLEX\b', r'\bFNCLEX\b',
        r'\bFLDENV\b', r'\bFSTENV\b', r'\bFNSTENV\b',
        r'\bFSAVE\b', r'\bFNSAVE\b', r'\bFRSTOR\b',
        r'\bFWAIT\b',
        # FPU - Misc
        r'\bFXCH\b', r'\bFFREE\b', r'\bFNOP\b',
        r'\bFDECSTP\b', r'\bFINCSTP\b',
    ]

    for pattern in patterns:
        if re.search(pattern, content):
            # Extract instruction name from pattern
            instr = pattern.strip(r'\b').strip()
            instructions.add(instr)

    return instructions


def normalize_instruction_name(name):
    """Normalize instruction name for comparison.

    Maps aliases to canonical names.
    """
    aliases = {
        # Jcc aliases (map to CSV names)
        'JA': 'JNBE', 'JAE': 'JNB', 'JC': 'JB', 'JE': 'JZ',
        'JG': 'JNLE', 'JGE': 'JNL', 'JNA': 'JBE', 'JNAE': 'JB',
        'JNC': 'JNB', 'JNE': 'JNZ', 'JNG': 'JLE', 'JNGE': 'JL',
        'JPE': 'JP', 'JPO': 'JNP',
        # CMOVcc aliases
        'CMOVA': 'CMOVNBE', 'CMOVAE': 'CMOVNB', 'CMOVC': 'CMOVB',
        'CMOVE': 'CMOVZ', 'CMOVG': 'CMOVNLE', 'CMOVGE': 'CMOVNL',
        'CMOVNA': 'CMOVBE', 'CMOVNAE': 'CMOVB', 'CMOVNC': 'CMOVNB',
        'CMOVNE': 'CMOVNZ', 'CMOVNG': 'CMOVLE', 'CMOVNGE': 'CMOVL',
        # SETcc aliases
        'SETA': 'SETNBE', 'SETAE': 'SETNB', 'SETC': 'SETB',
        'SETE': 'SETZ', 'SETG': 'SETNLE', 'SETGE': 'SETNL',
        'SETNA': 'SETBE', 'SETNAE': 'SETB', 'SETNC': 'SETNB',
        'SETNE': 'SETNZ', 'SETNG': 'SETLE', 'SETNGE': 'SETL',
        # Other aliases
        'CALL_FAR': 'CALL', 'CALL_NEAR': 'CALL',
        'JMP_FAR': 'JMP',
        'RET_FAR': 'RET',
    }
    return aliases.get(name, name)


def calculate_coverage(instructions, test_dirs):
    """Calculate coverage per instruction per mode.

    Returns dict: instruction -> {mode -> bool}
    """
    coverage = {}

    # Scan each mode's test directory
    mode_coverage = {}
    for mode, test_dir in test_dirs.items():
        mode_coverage[mode] = scan_test_directory(test_dir, mode)

    # Calculate per-instruction coverage
    for instr, meta in instructions.items():
        coverage[instr] = {}
        for mode in meta['modes']:
            # Check if instruction (or alias) is tested in this mode
            tested = False
            normalized = normalize_instruction_name(instr)
            if instr in mode_coverage.get(mode, set()):
                tested = True
            elif normalized in mode_coverage.get(mode, set()):
                tested = True
            # Also check for partial name matches (e.g., ADD in add.asm)
            for test_instr in mode_coverage.get(mode, set()):
                if instr == normalize_instruction_name(test_instr):
                    tested = True
                    break
            coverage[instr][mode] = tested

    return coverage


def generate_report(instructions, coverage, verbose=False):
    """Generate coverage report."""
    total_instructions = len(instructions)
    total_tests = 0
    total_possible = 0

    # Group by coverage status
    fully_covered = []
    partially_covered = []
    not_covered = []

    for instr, meta in instructions.items():
        modes = meta['modes']
        if not modes:
            continue

        covered_modes = [m for m in modes if coverage.get(instr, {}).get(m, False)]
        total_tests += len(covered_modes)
        total_possible += len(modes)

        coverage_pct = len(covered_modes) / len(modes) * 100 if modes else 0

        if coverage_pct == 100:
            fully_covered.append(instr)
        elif coverage_pct > 0:
            partially_covered.append((instr, covered_modes, modes))
        else:
            not_covered.append((instr, modes))

    overall_pct = total_tests / total_possible * 100 if total_possible > 0 else 0

    # Print report
    print(f"{Colors.BOLD}jg86 ISA Coverage Report{Colors.RESET}")
    print("=" * 60)
    print()

    print(f"Total Instructions: {total_instructions}")
    print(f"Total Test Points:  {total_tests}/{total_possible} ({overall_pct:.1f}%)")
    print()

    # Summary by category
    fpu_count = sum(1 for i in instructions if i.startswith('F') and i not in ('FAR_CALL', 'FAR_JMP'))
    integer_count = total_instructions - fpu_count

    print(f"Integer Instructions: {integer_count}")
    print(f"FPU Instructions:     {fpu_count}")
    print()

    # Coverage by mode
    print(f"{Colors.BOLD}Coverage by Mode:{Colors.RESET}")
    for mode in ['16', '16-32', '32', '32-16']:
        mode_total = sum(1 for i, m in instructions.items() if mode in m['modes'])
        mode_covered = sum(1 for i in instructions if coverage.get(i, {}).get(mode, False))
        pct = mode_covered / mode_total * 100 if mode_total > 0 else 0
        bar = "█" * int(pct / 5) + "░" * (20 - int(pct / 5))
        color = Colors.GREEN if pct >= 80 else Colors.YELLOW if pct >= 50 else Colors.RED
        print(f"  {mode:>6}: {color}{bar}{Colors.RESET} {mode_covered:3}/{mode_total:3} ({pct:5.1f}%)")
    print()

    # Detailed gaps
    if not_covered:
        print(f"{Colors.BOLD}{Colors.RED}Not Covered ({len(not_covered)}):{Colors.RESET}")
        for instr, modes in sorted(not_covered):
            modes_str = ','.join(sorted(modes))
            print(f"  {instr:<20} modes: {modes_str}")
        print()

    if partially_covered and verbose:
        print(f"{Colors.BOLD}{Colors.YELLOW}Partially Covered ({len(partially_covered)}):{Colors.RESET}")
        for instr, covered, all_modes in sorted(partially_covered, key=lambda x: x[0]):
            missing = set(all_modes) - set(covered)
            print(f"  {instr:<20} missing: {','.join(sorted(missing))}")
        print()

    if fully_covered and verbose:
        print(f"{Colors.BOLD}{Colors.GREEN}Fully Covered ({len(fully_covered)}):{Colors.RESET}")
        for instr in sorted(fully_covered):
            print(f"  {instr}")
        print()

    return overall_pct


def generate_json_report(instructions, coverage):
    """Generate JSON coverage report."""
    report = {
        'total_instructions': len(instructions),
        'coverage': {},
        'by_mode': {},
        'gaps': [],
    }

    total_tests = 0
    total_possible = 0

    for mode in ['16', '16-32', '32', '32-16']:
        mode_total = sum(1 for i, m in instructions.items() if mode in m['modes'])
        mode_covered = sum(1 for i in instructions if coverage.get(i, {}).get(mode, False))
        report['by_mode'][mode] = {
            'total': mode_total,
            'covered': mode_covered,
            'percentage': mode_covered / mode_total * 100 if mode_total > 0 else 0
        }

    for instr, meta in instructions.items():
        modes = meta['modes']
        if not modes:
            continue

        covered_modes = [m for m in modes if coverage.get(instr, {}).get(m, False)]
        total_tests += len(covered_modes)
        total_possible += len(modes)

        report['coverage'][instr] = {
            'modes': list(modes),
            'covered': covered_modes,
            'percentage': len(covered_modes) / len(modes) * 100 if modes else 0
        }

        missing = set(modes) - set(covered_modes)
        if missing:
            report['gaps'].append({
                'instruction': instr,
                'missing_modes': list(missing)
            })

    report['overall_percentage'] = total_tests / total_possible * 100 if total_possible > 0 else 0

    return report


def main():
    parser = argparse.ArgumentParser(description='jg86 ISA Coverage Tracking Tool')
    parser.add_argument('--json', action='store_true', help='Output JSON report')
    parser.add_argument('--json-file', type=str, help='Write JSON report to file')
    parser.add_argument('--min-coverage', type=float, default=0,
                        help='Minimum coverage percentage (exit 1 if below)')
    parser.add_argument('--verbose', '-v', action='store_true', help='Show detailed coverage')

    args = parser.parse_args()

    project_root = find_project_root()
    isadata_path = project_root / 'rtl' / 'isadata.toml'

    if not isadata_path.exists():
        print(f"Error: {isadata_path} not found", file=sys.stderr)
        sys.exit(1)

    # Parse instruction list
    instructions = parse_x86_csv(isadata_path)

    # Define test directories
    test_base = project_root / 'tests' / 'isa'
    test_dirs = {
        '16': test_base / '16',
        '16-32': test_base / '16-32',
        '32': test_base / '32',
        '32-16': test_base / '32-16',
    }

    # Calculate coverage
    coverage = calculate_coverage(instructions, test_dirs)

    if args.json or args.json_file:
        report = generate_json_report(instructions, coverage)
        json_output = json.dumps(report, indent=2)

        if args.json_file:
            with open(args.json_file, 'w') as f:
                f.write(json_output)
            print(f"JSON report written to {args.json_file}")
        else:
            print(json_output)

        overall_pct = report['overall_percentage']
    else:
        overall_pct = generate_report(instructions, coverage, verbose=args.verbose)

    # Coverage gate
    if args.min_coverage > 0:
        if overall_pct < args.min_coverage:
            print(f"\n{Colors.RED}COVERAGE GATE FAILED: {overall_pct:.1f}% < {args.min_coverage}%{Colors.RESET}")
            sys.exit(1)
        else:
            print(f"\n{Colors.GREEN}COVERAGE GATE PASSED: {overall_pct:.1f}% >= {args.min_coverage}%{Colors.RESET}")

    sys.exit(0)


if __name__ == '__main__':
    main()
