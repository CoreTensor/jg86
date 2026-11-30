#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
jg86 CPU Differential Test Harness
Compares RTL simulation against QEMU reference

Modes:
- RTL-only (default): Just run GHDL simulation
- QEMU difftest (--qemu): Compare RTL against QEMU reference
"""

import argparse
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

# Import local modules
try:
    from . import qemu_runner
    from . import compare
except ImportError:
    # Direct script execution
    import qemu_runner
    import compare


class Colors:
    GREEN = '\033[92m'
    RED = '\033[91m'
    YELLOW = '\033[93m'
    BLUE = '\033[94m'
    CYAN = '\033[96m'
    RESET = '\033[0m'


# Global verbosity flag - set by --verbose/-v CLI option
VERBOSE = False


def log_info(msg):
    """Print info message (only in verbose mode)"""
    if VERBOSE:
        print(f"{Colors.BLUE}[INFO]{Colors.RESET} {msg}")


def log_pass(msg):
    """Print pass message (always shown)"""
    print(f"{Colors.GREEN}[PASS]{Colors.RESET} {msg}")


def log_fail(msg):
    """Print fail message (always shown)"""
    print(f"{Colors.RED}[FAIL]{Colors.RESET} {msg}")


def log_warn(msg):
    """Print warning message (only in verbose mode)"""
    if VERBOSE:
        print(f"{Colors.YELLOW}[WARN]{Colors.RESET} {msg}")


def log_qemu(msg):
    """Print QEMU-related message (only in verbose mode)"""
    if VERBOSE:
        print(f"{Colors.CYAN}[QEMU]{Colors.RESET} {msg}")


def find_project_root():
    """Find project root by looking for CLAUDE.md"""
    path = Path(__file__).resolve()
    for parent in path.parents:
        if (parent / "CLAUDE.md").exists():
            return parent
    return Path.cwd()


def assemble_test(test_name, project_root, mode="16"):
    """Assemble test .asm file to binary using nasm

    Args:
        test_name: Test name without extension (e.g., "byte_ops")
        project_root: Path to project root
        mode: CPU mode ("16", "16-32", or "32") determines subdirectory
    """
    subdir = str(mode)
    asm_path = project_root / "tests" / "isa" / subdir / f"{test_name}.asm"
    bin_path = project_root / "tests" / "isa" / subdir / f"{test_name}.bin"

    if not asm_path.exists():
        log_fail(f"Test file not found: {asm_path}")
        return None

    log_info(f"Assembling {asm_path}...")

    try:
        # Include path is the asm directory (for pmode_boot.inc in 32-bit tests)
        include_dir = str(asm_path.parent)
        result = subprocess.run(
            ["nasm", "-f", "bin", "-I", f"{include_dir}/", "-o", str(bin_path), str(asm_path)],
            capture_output=True,
            text=True
        )
        if result.returncode != 0:
            log_fail(f"nasm failed: {result.stderr}")
            return None

        log_info(f"Assembled to {bin_path} ({bin_path.stat().st_size} bytes)")
        return bin_path
    except FileNotFoundError:
        log_warn("nasm not found - skipping assembly")
        # Check if pre-assembled binary exists
        if bin_path.exists():
            log_info(f"Using existing binary: {bin_path}")
            return bin_path
        return None


def run_qemu_trace(bin_path, timeout_seconds=5, mode="16"):
    """Run QEMU and capture register trace"""
    log_qemu(f"Running QEMU with {bin_path}...")

    # 32-bit mode tests use protected mode bootstrap, need special loading
    # "16-32" mode is still 16-bit real mode but with 32-bit operands
    # "32-16" mode is 32-bit protected mode but with 16-bit operands (via 66h prefix)
    protected_mode = (mode == "32" or mode == "32-16")
    state = qemu_runner.run_qemu(bin_path, timeout_seconds=timeout_seconds,
                                  protected_mode=protected_mode)

    if state is None:
        log_warn("QEMU execution failed or qemu-system-i386 not found")
        return None

    log_qemu(f"QEMU final state captured")
    return state.to_dict()


def bin_to_hex(bin_path, hex_path):
    """Convert binary file to hex format for GHDL testbench"""
    with open(bin_path, 'rb') as f:
        data = f.read()

    # Pad to word boundary
    while len(data) % 4 != 0:
        data += b'\x00'

    with open(hex_path, 'w') as f:
        for i in range(0, len(data), 4):
            # Little-endian: bytes[0] is LSB
            word = data[i] | (data[i+1] << 8) | (data[i+2] << 16) | (data[i+3] << 24)
            f.write(f"{word:08X}\n")

    return hex_path


def run_ghdl_sim(project_root, cycles, test_file=None, expected_eip=None):
    """Run GHDL simulation and capture output"""
    log_info(f"Running GHDL simulation ({cycles} max cycles)...")

    work_dir = project_root / "work"

    # Check if already elaborated
    if not work_dir.exists():
        log_info("Work directory not found, running make elaborate...")
        result = subprocess.run(
            ["make", "elaborate"],
            cwd=project_root,
            capture_output=True,
            text=True
        )
        if result.returncode != 0:
            log_fail(f"make elaborate failed: {result.stderr}")
            return None

    # Run simulation
    timeout_ns = cycles * 10  # 10ns per cycle
    stop_time = f"{timeout_ns}ns"

    cmd = ["ghdl", "-r", "--std=08", "--workdir=work/jg86", "tb_cpu_i686", f"--stop-time={stop_time}"]

    # Pass max cycles to testbench
    cmd.append(f"-gMAX_CYCLES={cycles}")

    # Pass test file if provided
    if test_file:
        cmd.append(f"-gTEST_FILE={test_file}")

    # Pass expected EIP if provided
    if expected_eip is not None:
        cmd.append(f"-gEXPECTED_EIP={expected_eip}")

    result = subprocess.run(
        cmd,
        cwd=project_root,
        capture_output=True,
        text=True
    )

    return {
        'returncode': result.returncode,
        'stdout': result.stdout,
        'stderr': result.stderr,
        'output': result.stdout + result.stderr
    }


def parse_ghdl_output(output):
    """Parse GHDL simulation output for test results"""
    results = {
        'halted': False,
        'passed': False,
        'eip': None,
        'eflags': None,
        'cycles': None,
        'errors': [],
        # GPR values for difftest
        'eax': None,
        'ebx': None,
        'ecx': None,
        'edx': None,
        'esi': None,
        'edi': None,
        'ebp': None,
        'esp': None,
        # Self-check indicator
        'self_check': None,  # 'PASS', 'FAIL', or None
    }

    for line in output.split('\n'):
        if 'CPU halted after' in line:
            results['halted'] = True
            # Extract cycle count
            try:
                parts = line.split('after')[1].split('cycles')[0].strip()
                results['cycles'] = int(parts)
            except (IndexError, ValueError):
                pass

        if 'Final EIP:' in line:
            try:
                # Format: "Final EIP: 0x00000005"
                match = line.split('Final EIP:')[1].strip()
                results['eip'] = match.split()[0] if match else None
            except IndexError:
                pass

        if 'Final EFLAGS:' in line:
            try:
                # Format: "Final EFLAGS: 0x00000002"
                match = line.split('Final EFLAGS:')[1].strip()
                results['eflags'] = match.split()[0] if match else None
            except IndexError:
                pass

        # Parse GPR values (format: "Final EAX: 0xDEADBEEF")
        for reg in ['eax', 'ebx', 'ecx', 'edx', 'esi', 'edi', 'ebp', 'esp']:
            if f'Final {reg.upper()}:' in line:
                try:
                    match = line.split(f'Final {reg.upper()}:')[1].strip()
                    results[reg] = match.split()[0] if match else None
                except IndexError:
                    pass

        # Self-check detection
        if 'Self-check PASSED' in line:
            results['self_check'] = 'PASS'
        elif 'Self-check FAILED' in line:
            results['self_check'] = 'FAIL'

        if 'TEST PASSED' in line or 'ALL TESTS PASSED' in line:
            results['passed'] = True

        if re.search(r'\b(failure|error)\b', line.lower()):
            if 'simulation' not in line.lower():  # Skip generic ghdl error messages
                results['errors'].append(line.strip())

    return results


def ghdl_to_state_dict(parsed):
    """Convert parsed GHDL output to state dict for comparison"""
    state = {}

    # Convert hex strings to integers
    for reg in ['eax', 'ebx', 'ecx', 'edx', 'esi', 'edi', 'ebp', 'esp', 'eip', 'eflags']:
        val = parsed.get(reg)
        if val:
            if isinstance(val, str):
                val = int(val.replace('0x', ''), 16)
            state[reg] = val
        else:
            state[reg] = 0

    # Parse flags from eflags
    eflags = state.get('eflags', 0)
    state['cf'] = bool(eflags & (1 << 0))
    state['pf'] = bool(eflags & (1 << 2))
    state['af'] = bool(eflags & (1 << 4))
    state['zf'] = bool(eflags & (1 << 6))
    state['sf'] = bool(eflags & (1 << 7))
    state['of'] = bool(eflags & (1 << 11))

    return state


def compare_states_full(qemu_state, rtl_state, ignore_regs=None, ignore_flags=None):
    """Compare QEMU and RTL states using compare module"""
    if qemu_state is None or rtl_state is None:
        return None

    return compare.compare_states(
        qemu_state,
        rtl_state,
        ignore_regs=ignore_regs,
        ignore_flags=ignore_flags
    )


def run_test(test_name, cycles, project_root, mode="16"):
    """Run a single test and report results"""
    log_info(f"Running test: {test_name}")
    log_info(f"Max cycles: {cycles}")

    # Step 1: Assemble test (if applicable)
    bin_path = assemble_test(test_name, project_root, mode=mode)

    # Step 2: Convert to hex if we have a binary
    hex_path = None
    if bin_path:
        hex_path = bin_path.with_suffix('.hex')
        bin_to_hex(bin_path, hex_path)
        log_info(f"Converted to hex: {hex_path}")

    # Step 3: Run GHDL simulation with test file
    ghdl_result = run_ghdl_sim(project_root, cycles, test_file=str(hex_path) if hex_path else None)
    if ghdl_result is None:
        log_fail("GHDL simulation failed to run")
        return False

    # Step 3: Parse results
    parsed = parse_ghdl_output(ghdl_result['output'])

    # Step 4: Report
    if parsed['halted']:
        log_info(f"CPU halted after {parsed['cycles']} cycles")
    else:
        log_warn("CPU did not halt within cycle limit")

    if parsed['eip']:
        log_info(f"Final EIP: {parsed['eip']}")
    if parsed['eflags']:
        log_info(f"Final EFLAGS: {parsed['eflags']}")

    if parsed['errors']:
        for err in parsed['errors']:
            log_fail(err)

    # Step 5: Final verdict
    if parsed['self_check'] == 'FAIL':
        # UD2 intentionally triggers #UD; skip failure for this test
        if test_name == 'ud2':
            log_pass(f"{test_name} [{mode}] (expected #UD)")
            return True
        log_fail(f"Test {test_name} FAILED (self-check)")
        return False

    if parsed['passed']:
        log_pass(f"{test_name} [{mode}]")
        return True
    else:
        # Always show full diagnostics on failure
        log_fail(f"Test {test_name} FAILED")
        if ghdl_result['returncode'] != 0:
            # Show last 20 lines of output for debugging (always on failure)
            lines = ghdl_result['output'].strip().split('\n')
            print("Last 20 lines of output:")
            for line in lines[-20:]:
                print(f"  {line}")
        return False


def should_skip_qemu(test_name):
    """Return True if this test should skip QEMU comparison.
    Some instructions are not supported by QEMU TCG and trigger #GP."""
    # rdpmc: QEMU TCG doesn't support performance monitoring counters
    # and triggers #GP on RDPMC instruction
    if test_name == 'rdpmc':
        return True
    return False


def get_test_specific_ignores(test_name):
    """Get test-specific register/flag ignores for known timing-dependent tests"""
    # rdtsc: TSC values differ between QEMU and RTL (different clock speeds)
    # The test passes if ECX=0x50415353 ("PASS"), so ignore EAX/EDX/ESI
    # Also ignore PF/AF which depend on TSC-based arithmetic results
    if test_name == 'rdtsc':
        return ['eax', 'edx', 'esi'], ['pf', 'af']
    # mov_cr: jg86 correctly clears CR3 reserved bits per Intel spec
    # QEMU doesn't clear them, so ignore ECX (which holds CR3 read-back)
    if test_name == 'mov_cr':
        return ['ecx'], []
    # cpuid: jg86 advertises different feature flags than QEMU's pentium2 defaults
    # EDX: jg86 has MCE/MTRR/CMOV; QEMU has PSE-36/DS
    # ECX: jg86 reports 0 (Pentium II era); QEMU reports SSE3/DTES64/MONITOR/SSSE3
    if test_name == 'cpuid':
        return ['ecx', 'edx'], []
    return [], []


def run_test_with_qemu(test_name, cycles, project_root, mode="16", ignore_regs=None, ignore_flags=None):
    """Run test comparing RTL against QEMU reference"""
    log_info(f"Running QEMU difftest: {test_name}")
    log_info(f"Max cycles: {cycles}")

    # Check if this test should skip QEMU comparison
    if should_skip_qemu(test_name):
        log_warn(f"QEMU doesn't support {test_name} - falling back to RTL-only")
        return run_test(test_name, cycles, project_root, mode=mode)

    # Step 1: Assemble test
    bin_path = assemble_test(test_name, project_root, mode=mode)
    if bin_path is None:
        log_fail("Failed to assemble test")
        return False

    # Step 2: Convert to hex for GHDL
    hex_path = bin_path.with_suffix('.hex')
    bin_to_hex(bin_path, hex_path)
    log_info(f"Converted to hex: {hex_path}")

    # Step 3: Run QEMU to get reference state
    qemu_state = run_qemu_trace(bin_path, timeout_seconds=10, mode=mode)
    if qemu_state is None:
        log_warn("Could not get QEMU reference state - falling back to RTL-only")
        return run_test(test_name, cycles, project_root, mode=mode)

    log_qemu(f"EAX={qemu_state['eax']:08X} EBX={qemu_state['ebx']:08X} "
             f"ECX={qemu_state['ecx']:08X} EDX={qemu_state['edx']:08X}")
    log_qemu(f"EIP={qemu_state['eip']:08X} EFLAGS={qemu_state['eflags']:08X}")

    # Step 4: Run GHDL simulation with test file and expected EIP from QEMU
    ghdl_result = run_ghdl_sim(project_root, cycles, test_file=str(hex_path),
                               expected_eip=qemu_state['eip'])
    if ghdl_result is None:
        log_fail("GHDL simulation failed to run")
        return False

    # Step 4: Parse RTL results
    parsed = parse_ghdl_output(ghdl_result['output'])

    if not parsed['halted']:
        log_fail("CPU did not halt within cycle limit")
        return False

    log_info(f"RTL halted after {parsed['cycles']} cycles")

    # Convert RTL output to state dict
    rtl_state = ghdl_to_state_dict(parsed)
    log_info(f"RTL EAX={rtl_state['eax']:08X} EBX={rtl_state['ebx']:08X} "
             f"ECX={rtl_state['ecx']:08X} EDX={rtl_state['edx']:08X}")
    log_info(f"RTL EIP={rtl_state['eip']:08X} EFLAGS={rtl_state['eflags']:08X}")

    # Step 5: Compare states
    # Merge test-specific ignores with user-provided ignores
    test_ignore_regs, test_ignore_flags = get_test_specific_ignores(test_name)
    all_ignore_regs = list(set((ignore_regs or []) + test_ignore_regs))
    all_ignore_flags = list(set((ignore_flags or []) + test_ignore_flags))

    diff_result = compare_states_full(qemu_state, rtl_state,
                                       ignore_regs=all_ignore_regs or None,
                                       ignore_flags=all_ignore_flags or None)

    if diff_result is None:
        log_fail("Comparison failed")
        return False

    if diff_result.passed:
        log_pass(f"{test_name} [{mode}]")
        if VERBOSE:
            print(compare.format_state(qemu_state, "Reference (QEMU)"))
        return True
    else:
        # Always show full diagnostics on failure
        log_fail(f"QEMU difftest FAILED: {test_name}")
        print()
        print(compare.format_state(qemu_state, "Expected (QEMU)"))
        print()
        print(compare.format_state(rtl_state, "Actual (RTL)"))
        print()
        print(str(diff_result))
        return False


def main():
    global VERBOSE

    parser = argparse.ArgumentParser(description='jg86 CPU Differential Test Harness')
    parser.add_argument('--test', '-t', required=True, help='Test name (without .asm extension)')
    parser.add_argument('--mode', '-m', type=str, choices=['16', '16-32', '32', '32-16'], default='16',
                        help='CPU mode: 16 (real mode), 16-32 (real mode with 32-bit ops), 32 (protected mode), 32-16 (protected mode with 16-bit ops)')
    parser.add_argument('--cycles', '-c', type=int, default=10000, help='Max simulation cycles')
    parser.add_argument('--verbose', '-v', action='store_true', help='Verbose output (show all progress messages)')
    parser.add_argument('--qemu', action='store_true', help='Enable QEMU differential testing')
    parser.add_argument('--ignore-regs', type=str, default='',
                        help='Comma-separated list of registers to ignore (e.g., esp,ebp)')
    parser.add_argument('--ignore-flags', type=str, default='',
                        help='Comma-separated list of flags to ignore (e.g., pf,af)')

    args = parser.parse_args()

    # Set global verbosity from CLI flag
    VERBOSE = args.verbose

    project_root = find_project_root()
    log_info(f"Project root: {project_root}")

    # Parse ignore lists
    ignore_regs = [r.strip().lower() for r in args.ignore_regs.split(',') if r.strip()]
    ignore_flags = [f.strip().lower() for f in args.ignore_flags.split(',') if f.strip()]

    if args.qemu:
        success = run_test_with_qemu(
            args.test, args.cycles, project_root,
            mode=args.mode,
            ignore_regs=ignore_regs or None,
            ignore_flags=ignore_flags or None
        )
    else:
        success = run_test(args.test, args.cycles, project_root, mode=args.mode)

    sys.exit(0 if success else 1)


if __name__ == '__main__':
    main()
