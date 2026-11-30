#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
QEMU Runner for jg86 CPU Difftest
Runs QEMU i386 and captures final CPU state
"""

import re
import subprocess
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Optional


@dataclass
class CPUState:
    """CPU register state"""
    eax: int = 0
    ecx: int = 0
    edx: int = 0
    ebx: int = 0
    esp: int = 0
    ebp: int = 0
    esi: int = 0
    edi: int = 0
    eip: int = 0
    eflags: int = 0
    # Individual flags for convenience
    cf: bool = False
    pf: bool = False
    af: bool = False
    zf: bool = False
    sf: bool = False
    of: bool = False

    def update_flags_from_eflags(self):
        """Parse individual flags from EFLAGS register"""
        self.cf = bool(self.eflags & (1 << 0))
        self.pf = bool(self.eflags & (1 << 2))
        self.af = bool(self.eflags & (1 << 4))
        self.zf = bool(self.eflags & (1 << 6))
        self.sf = bool(self.eflags & (1 << 7))
        self.of = bool(self.eflags & (1 << 11))

    def to_dict(self) -> dict:
        """Convert to dictionary for comparison"""
        return {
            'eax': self.eax,
            'ecx': self.ecx,
            'edx': self.edx,
            'ebx': self.ebx,
            'esp': self.esp,
            'ebp': self.ebp,
            'esi': self.esi,
            'edi': self.edi,
            'eip': self.eip,
            'eflags': self.eflags,
            'cf': self.cf,
            'pf': self.pf,
            'af': self.af,
            'zf': self.zf,
            'sf': self.sf,
            'of': self.of,
        }


def create_bootable_image(test_bin: Path, output_path: Path, load_at_zero: bool = False) -> bool:
    """
    Create a 64KB BIOS image for QEMU.

    All tests use load_at_zero=True:
        Creates minimal BIOS that jumps to address 0x0000.
        Test code loaded separately via -device loader at address 0.
        This ensures CS:IP starts at 0x0000:0x0000 for both 16-bit and
        32-bit tests, matching the RTL testbench behavior.
    """
    # 64KB BIOS image filled with HLT (0xF4)
    image = bytearray([0xF4] * 65536)

    if load_at_zero:
        # Protected mode: minimal BIOS, test code loaded at 0 via loader device
        # Reset vector at 0xFFF0: far jump to 0x0000:0x0000
        # EA 00 00 00 00 = jmp far 0x0000:0x0000
        image[0xFFF0:0xFFF5] = bytes([0xEA, 0x00, 0x00, 0x00, 0x00])
    else:
        # Real mode: test code embedded in BIOS image
        test_code = test_bin.read_bytes()
        image[0:len(test_code)] = test_code
        # Reset vector at offset 0xFFF0: short jump to start
        # E9 xx xx = jmp rel16, offset = target - (src + 3)
        image[0xFFF0:0xFFF3] = bytes([0xE9, 0x0D, 0x00])

    output_path.write_bytes(image)
    return True


def parse_qemu_monitor_output(output: str) -> Optional[CPUState]:
    """
    Parse QEMU monitor 'info registers' output.

    Format:
    EAX=deadbeef EBX=00000000 ECX=00000000 EDX=00000000
    ESI=00000000 EDI=00000000 EBP=00000000 ESP=00000000
    EIP=00000013 EFL=00000002 [-------] CPL=0 ...
    """
    state = CPUState()

    # Find EAX= to locate register dump
    if 'EAX=' not in output:
        return None

    # Parse general purpose registers
    for reg, attr in [('EAX', 'eax'), ('EBX', 'ebx'), ('ECX', 'ecx'), ('EDX', 'edx'),
                      ('ESI', 'esi'), ('EDI', 'edi'), ('EBP', 'ebp'), ('ESP', 'esp')]:
        m = re.search(rf'{reg}=([0-9a-fA-F]+)', output)
        if m:
            setattr(state, attr, int(m.group(1), 16))

    # Parse EIP
    m = re.search(r'EIP=([0-9a-fA-F]+)', output)
    if m:
        state.eip = int(m.group(1), 16)

    # Parse EFLAGS (monitor uses EFL=)
    m = re.search(r'EFL=([0-9a-fA-F]+)', output)
    if m:
        state.eflags = int(m.group(1), 16)
        state.update_flags_from_eflags()

    return state


def run_qemu(test_bin: Path, timeout_seconds: int = 5, protected_mode: bool = False) -> Optional[CPUState]:
    """
    Run QEMU with the test binary and capture final CPU state.

    Uses QEMU monitor interface to get state after HLT.

    Args:
        test_bin: Path to assembled test binary
        timeout_seconds: Max execution time
        protected_mode: If True, load test at address 0 for protected mode tests

    Returns:
        CPUState with final register values, or None on error
    """
    with tempfile.TemporaryDirectory() as tmpdir:
        tmpdir = Path(tmpdir)

        # Create bootable image
        boot_image = tmpdir / "boot.bin"
        if not create_bootable_image(test_bin, boot_image, load_at_zero=True):
            return None

        # Run QEMU with monitor on stdio
        cmd = [
            "qemu-system-i386",
            "-M", "isapc",
            "-cpu", "pentium2",
            "-bios", str(boot_image),
            "-display", "none",
            "-no-reboot",
            "-monitor", "stdio",
        ]

        if protected_mode:
            cmd[cmd.index("-cpu") + 1] = "pentium2,vendor=CoreTensor86,model-id=CoreTensor86"

        # Load test binary at address 0 for all modes
        cmd.extend(["-device", f"loader,file={test_bin},addr=0x0,force-raw=on"])

        proc = None
        try:
            # Send monitor commands after brief delay for execution
            # "info registers" dumps CPU state, "quit" exits
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )

            # Small delay to let test code execute before querying
            time.sleep(0.3 if not protected_mode else 0.5)

            # Send monitor commands (continue execution before dumping regs)
            stdout, stderr = proc.communicate(
                input="c\ninfo registers\nquit\n",
                timeout=timeout_seconds
            )

            # Normalize monitor output: strip control chars and backspaces
            combined_output = stdout + stderr
            # Remove ANSI escape sequences and backspace artifacts
            combined_output = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", combined_output)
            combined_output = combined_output.replace("\x08", "")
            combined_output = combined_output.replace("\x1b", "")
            combined_output = combined_output.replace("\x0c", "")
            combined_output = combined_output.replace("\r", "")

            return parse_qemu_monitor_output(combined_output)

        except subprocess.TimeoutExpired:
            if proc is not None:
                proc.kill()
            return None
        except FileNotFoundError:
            print("[WARN] qemu-system-i386 not found")
            return None


if __name__ == "__main__":
    # Simple test
    import sys
    if len(sys.argv) < 2:
        print("Usage: qemu_runner.py <test.bin>")
        sys.exit(1)

    test_bin = Path(sys.argv[1])
    if not test_bin.exists():
        print(f"File not found: {test_bin}")
        sys.exit(1)

    print(f"Running QEMU with {test_bin}...")
    state = run_qemu(test_bin)

    if state:
        print(f"Final state:")
        print(f"  EAX={state.eax:08X}  EBX={state.ebx:08X}  ECX={state.ecx:08X}  EDX={state.edx:08X}")
        print(f"  ESI={state.esi:08X}  EDI={state.edi:08X}  EBP={state.ebp:08X}  ESP={state.esp:08X}")
        print(f"  EIP={state.eip:08X}  EFLAGS={state.eflags:08X}")
        print(f"  Flags: CF={int(state.cf)} PF={int(state.pf)} ZF={int(state.zf)} SF={int(state.sf)} OF={int(state.of)}")
    else:
        print("Failed to get CPU state from QEMU")
        sys.exit(1)
