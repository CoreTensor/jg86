#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
Convert x86 assembly to hex test files for jg86 CPU testbench.
Parses assembly files and generates machine code.

Since nasm may not be available, this uses a simple built-in assembler
for the subset of x86 instructions we need for testing.
"""

import re
import sys
from pathlib import Path


class SimpleX86Assembler:
    """Minimal x86 assembler for jg86 CPU tests"""

    # Register encodings
    REGS32 = {'eax': 0, 'ecx': 1, 'edx': 2, 'ebx': 3, 'esp': 4, 'ebp': 5, 'esi': 6, 'edi': 7}
    REGS16 = {'ax': 0, 'cx': 1, 'dx': 2, 'bx': 3, 'sp': 4, 'bp': 5, 'si': 6, 'di': 7}
    REGS8 = {'al': 0, 'cl': 1, 'dl': 2, 'bl': 3, 'ah': 4, 'ch': 5, 'dh': 6, 'bh': 7}
    SREGS = {'es': 0, 'cs': 1, 'ss': 2, 'ds': 3, 'fs': 4, 'gs': 5}

    def __init__(self):
        self.code = bytearray()
        self.labels = {}
        self.fixups = []  # (offset, label, size, relative)
        self.bits = 32
        self.org = 0

    def parse_number(self, s):
        """Parse a number from string"""
        s = s.strip().lower()
        if s.startswith('0x'):
            return int(s, 16)
        elif s.startswith('0b'):
            return int(s, 2)
        elif s.endswith('h'):
            return int(s[:-1], 16)
        else:
            return int(s)

    def emit_byte(self, b):
        self.code.append(b & 0xFF)

    def emit_word(self, w):
        self.code.append(w & 0xFF)
        self.code.append((w >> 8) & 0xFF)

    def emit_dword(self, d):
        self.code.append(d & 0xFF)
        self.code.append((d >> 8) & 0xFF)
        self.code.append((d >> 16) & 0xFF)
        self.code.append((d >> 24) & 0xFF)

    def assemble_line(self, line):
        """Assemble a single line"""
        # Remove comments
        if ';' in line:
            line = line[:line.index(';')]
        line = line.strip()
        if not line:
            return

        # Handle labels
        if ':' in line:
            parts = line.split(':', 1)
            label = parts[0].strip()
            self.labels[label] = len(self.code) + self.org
            line = parts[1].strip() if len(parts) > 1 else ''
            if not line:
                return

        # Handle directives
        line_lower = line.lower()
        if line_lower.startswith('bits '):
            self.bits = int(line[5:].strip())
            return
        if line_lower.startswith('org '):
            self.org = self.parse_number(line[4:].strip())
            return
        if line_lower.startswith('db '):
            # Data byte(s)
            for part in line[3:].split(','):
                part = part.strip()
                if part.startswith('"') or part.startswith("'"):
                    # String
                    for c in part[1:-1]:
                        self.emit_byte(ord(c))
                else:
                    self.emit_byte(self.parse_number(part))
            return
        if line_lower.startswith('dw '):
            for part in line[3:].split(','):
                self.emit_word(self.parse_number(part.strip()))
            return
        if line_lower.startswith('dd '):
            for part in line[3:].split(','):
                self.emit_dword(self.parse_number(part.strip()))
            return

        # Parse instruction
        parts = line.split(None, 1)
        mnemonic = parts[0].lower()
        operands = parts[1] if len(parts) > 1 else ''

        self.assemble_instruction(mnemonic, operands)

    def parse_operand(self, op):
        """Parse an operand, return (type, value)"""
        op = op.strip().lower()

        # Immediate
        if op.startswith('0x') or op.startswith('0b') or op[0].isdigit() or \
           (op.startswith('-') and len(op) > 1 and op[1].isdigit()):
            return ('imm', self.parse_number(op))
        if op.endswith('h') and op[0].isdigit():
            return ('imm', self.parse_number(op))

        # Register
        if op in self.REGS32:
            return ('r32', self.REGS32[op])
        if op in self.REGS16:
            return ('r16', self.REGS16[op])
        if op in self.REGS8:
            return ('r8', self.REGS8[op])
        if op in self.SREGS:
            return ('sreg', self.SREGS[op])

        # Memory (simplified - just handle [reg] and [reg+disp])
        if op.startswith('[') and op.endswith(']'):
            inner = op[1:-1].strip()
            if inner in self.REGS32:
                return ('mem32', (self.REGS32[inner], 0))
            # Handle [reg+offset]
            if '+' in inner:
                parts = inner.split('+')
                reg = parts[0].strip()
                disp = self.parse_number(parts[1].strip())
                if reg in self.REGS32:
                    return ('mem32', (self.REGS32[reg], disp))

        # Label
        return ('label', op)

    def assemble_instruction(self, mnemonic, operands_str):
        """Assemble a single instruction"""
        # Parse operands
        if operands_str:
            # Split by comma but handle brackets
            ops = []
            depth = 0
            current = ''
            for c in operands_str:
                if c == '[':
                    depth += 1
                elif c == ']':
                    depth -= 1
                if c == ',' and depth == 0:
                    ops.append(current.strip())
                    current = ''
                else:
                    current += c
            if current:
                ops.append(current.strip())
            operands = [self.parse_operand(op) for op in ops]
        else:
            operands = []

        # Emit prefix if needed for 32-bit in 16-bit mode or vice versa
        def needs_size_prefix():
            if self.bits == 16:
                # 32-bit operation in 16-bit mode needs prefix
                return any(t == 'r32' for t, v in operands)
            else:
                # 16-bit operation in 32-bit mode needs prefix
                return any(t == 'r16' for t, v in operands)

        # Assemble based on mnemonic
        if mnemonic == 'nop':
            self.emit_byte(0x90)

        elif mnemonic == 'hlt':
            self.emit_byte(0xF4)

        elif mnemonic == 'mov':
            if len(operands) != 2:
                raise ValueError(f"MOV requires 2 operands: {operands_str}")

            dst_type, dst_val = operands[0]
            src_type, src_val = operands[1]

            if dst_type == 'r32' and src_type == 'imm':
                if self.bits == 16:
                    self.emit_byte(0x66)  # Operand size prefix
                self.emit_byte(0xB8 + dst_val)
                self.emit_dword(src_val)

            elif dst_type == 'r16' and src_type == 'imm':
                if self.bits == 32:
                    self.emit_byte(0x66)  # Operand size prefix
                self.emit_byte(0xB8 + dst_val)
                self.emit_word(src_val)

            elif dst_type == 'r8' and src_type == 'imm':
                self.emit_byte(0xB0 + dst_val)
                self.emit_byte(src_val)

            elif dst_type == 'r32' and src_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                self.emit_byte(0x89)  # MOV r/m32, r32
                self.emit_byte(0xC0 + (src_val << 3) + dst_val)

            elif dst_type == 'r16' and src_type == 'r16':
                if self.bits == 32:
                    self.emit_byte(0x66)
                self.emit_byte(0x89)
                self.emit_byte(0xC0 + (src_val << 3) + dst_val)

            elif dst_type == 'r32' and src_type == 'mem32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                base_reg, disp = src_val
                self.emit_byte(0x8B)  # MOV r32, r/m32
                if disp == 0 and base_reg != 5:  # EBP needs disp
                    self.emit_byte((dst_val << 3) + base_reg)
                else:
                    self.emit_byte(0x40 + (dst_val << 3) + base_reg)  # disp8
                    self.emit_byte(disp & 0xFF)

            elif dst_type == 'mem32' and src_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                base_reg, disp = dst_val
                self.emit_byte(0x89)  # MOV r/m32, r32
                if disp == 0 and base_reg != 5:
                    self.emit_byte((src_val << 3) + base_reg)
                else:
                    self.emit_byte(0x40 + (src_val << 3) + base_reg)
                    self.emit_byte(disp & 0xFF)

            elif dst_type == 'sreg' and src_type == 'r16':
                self.emit_byte(0x8E)
                self.emit_byte(0xC0 + (dst_val << 3) + src_val)

            elif dst_type == 'r16' and src_type == 'sreg':
                self.emit_byte(0x8C)
                self.emit_byte(0xC0 + (src_val << 3) + dst_val)

            else:
                raise ValueError(f"Unsupported MOV: {dst_type} <- {src_type}")

        elif mnemonic in ('add', 'adc', 'sub', 'sbb', 'and', 'or', 'xor', 'cmp'):
            alu_ops = {'add': 0, 'or': 1, 'adc': 2, 'sbb': 3, 'and': 4, 'sub': 5, 'xor': 6, 'cmp': 7}
            op_num = alu_ops[mnemonic]

            if len(operands) != 2:
                raise ValueError(f"{mnemonic} requires 2 operands")

            dst_type, dst_val = operands[0]
            src_type, src_val = operands[1]

            if dst_type == 'r32' and src_type == 'imm':
                if self.bits == 16:
                    self.emit_byte(0x66)
                if dst_val == 0:  # EAX
                    self.emit_byte(0x05 + (op_num << 3))
                    self.emit_dword(src_val)
                else:
                    self.emit_byte(0x81)
                    self.emit_byte(0xC0 + (op_num << 3) + dst_val)
                    self.emit_dword(src_val)

            elif dst_type == 'r16' and src_type == 'imm':
                if self.bits == 32:
                    self.emit_byte(0x66)
                if dst_val == 0:  # AX
                    self.emit_byte(0x05 + (op_num << 3))
                    self.emit_word(src_val)
                else:
                    self.emit_byte(0x81)
                    self.emit_byte(0xC0 + (op_num << 3) + dst_val)
                    self.emit_word(src_val)

            elif dst_type == 'r32' and src_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                self.emit_byte(0x01 + (op_num << 3))  # OP r/m32, r32
                self.emit_byte(0xC0 + (src_val << 3) + dst_val)

            elif dst_type == 'r16' and src_type == 'r16':
                if self.bits == 32:
                    self.emit_byte(0x66)
                self.emit_byte(0x01 + (op_num << 3))
                self.emit_byte(0xC0 + (src_val << 3) + dst_val)

            else:
                raise ValueError(f"Unsupported {mnemonic}: {dst_type}, {src_type}")

        elif mnemonic in ('inc', 'dec'):
            if len(operands) != 1:
                raise ValueError(f"{mnemonic} requires 1 operand")

            op_type, op_val = operands[0]
            if op_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                base = 0x40 if mnemonic == 'inc' else 0x48
                self.emit_byte(base + op_val)
            elif op_type == 'r16':
                if self.bits == 32:
                    self.emit_byte(0x66)
                base = 0x40 if mnemonic == 'inc' else 0x48
                self.emit_byte(base + op_val)
            else:
                raise ValueError(f"Unsupported {mnemonic}: {op_type}")

        elif mnemonic == 'not':
            if len(operands) != 1:
                raise ValueError("NOT requires 1 operand")
            op_type, op_val = operands[0]
            if op_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                self.emit_byte(0xF7)
                self.emit_byte(0xD0 + op_val)
            else:
                raise ValueError(f"Unsupported NOT: {op_type}")

        elif mnemonic == 'neg':
            if len(operands) != 1:
                raise ValueError("NEG requires 1 operand")
            op_type, op_val = operands[0]
            if op_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                self.emit_byte(0xF7)
                self.emit_byte(0xD8 + op_val)
            else:
                raise ValueError(f"Unsupported NEG: {op_type}")

        elif mnemonic == 'push':
            if len(operands) != 1:
                raise ValueError("PUSH requires 1 operand")
            op_type, op_val = operands[0]
            if op_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                self.emit_byte(0x50 + op_val)
            elif op_type == 'r16':
                if self.bits == 32:
                    self.emit_byte(0x66)
                self.emit_byte(0x50 + op_val)
            elif op_type == 'sreg':
                seg_push = [0x06, 0x0E, 0x16, 0x1E, 0x0F, 0x0F]  # ES, CS, SS, DS, FS, GS
                if op_val >= 4:  # FS/GS need 0F prefix
                    self.emit_byte(0x0F)
                    self.emit_byte(0xA0 + (op_val - 4) * 8)
                else:
                    self.emit_byte(seg_push[op_val])
            elif op_type == 'imm':
                # Check if fits in signed byte
                if -128 <= op_val <= 127:
                    if self.bits == 16:
                        self.emit_byte(0x66)  # Operand size prefix for 32-bit push in 16-bit mode
                    self.emit_byte(0x6A)  # PUSH imm8 (sign-extended to operand size)
                    self.emit_byte(op_val & 0xFF)
                else:
                    if self.bits == 16:
                        self.emit_byte(0x66)  # Operand size prefix for 32-bit push in 16-bit mode
                    self.emit_byte(0x68)  # PUSH imm32
                    self.emit_dword(op_val)
            else:
                raise ValueError(f"Unsupported PUSH: {op_type}")

        elif mnemonic == 'pop':
            if len(operands) != 1:
                raise ValueError("POP requires 1 operand")
            op_type, op_val = operands[0]
            if op_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                self.emit_byte(0x58 + op_val)
            elif op_type == 'r16':
                if self.bits == 32:
                    self.emit_byte(0x66)
                self.emit_byte(0x58 + op_val)
            elif op_type == 'sreg':
                seg_pop = [0x07, None, 0x17, 0x1F, 0x0F, 0x0F]  # ES, CS(invalid), SS, DS, FS, GS
                if op_val == 1:
                    raise ValueError("Cannot POP CS")
                if op_val >= 4:
                    self.emit_byte(0x0F)
                    self.emit_byte(0xA1 + (op_val - 4) * 8)
                else:
                    self.emit_byte(seg_pop[op_val])
            else:
                raise ValueError(f"Unsupported POP: {op_type}")

        elif mnemonic in ('jmp', 'je', 'jne', 'jz', 'jnz', 'jc', 'jnc', 'jo', 'jno', 'js', 'jns',
                          'ja', 'jb', 'jae', 'jbe', 'jg', 'jl', 'jge', 'jle'):
            if len(operands) != 1:
                raise ValueError(f"{mnemonic} requires 1 operand")

            op_type, op_val = operands[0]

            # Condition codes for short and near jumps
            jcc_short = {
                'jo': 0x70, 'jno': 0x71, 'jb': 0x72, 'jc': 0x72, 'jae': 0x73, 'jnc': 0x73,
                'jz': 0x74, 'je': 0x74, 'jnz': 0x75, 'jne': 0x75, 'jbe': 0x76, 'ja': 0x77,
                'js': 0x78, 'jns': 0x79, 'jl': 0x7C, 'jge': 0x7D, 'jle': 0x7E, 'jg': 0x7F
            }
            jcc_near = {
                'jo': 0x80, 'jno': 0x81, 'jb': 0x82, 'jc': 0x82, 'jae': 0x83, 'jnc': 0x83,
                'jz': 0x84, 'je': 0x84, 'jnz': 0x85, 'jne': 0x85, 'jbe': 0x86, 'ja': 0x87,
                'js': 0x88, 'jns': 0x89, 'jl': 0x8C, 'jge': 0x8D, 'jle': 0x8E, 'jg': 0x8F
            }

            # Check if label says 'short' or 'near' explicitly
            use_near = False
            if op_type == 'label' and op_val.startswith('near '):
                use_near = True
                op_val = op_val[5:].strip()
            elif op_type == 'label' and op_val.startswith('short '):
                op_val = op_val[6:].strip()

            if op_type == 'label':
                if use_near:
                    # Near jump (16-bit offset in 16-bit mode)
                    if mnemonic == 'jmp':
                        self.emit_byte(0xE9)  # JMP rel16/32
                    else:
                        self.emit_byte(0x0F)
                        self.emit_byte(jcc_near[mnemonic])
                    offset_size = 2 if self.bits == 16 else 4
                    self.fixups.append((len(self.code), op_val, offset_size, True))
                    if offset_size == 2:
                        self.emit_word(0)
                    else:
                        self.emit_dword(0)
                else:
                    # Short jump (8-bit offset)
                    if mnemonic == 'jmp':
                        self.emit_byte(0xEB)  # JMP rel8
                    else:
                        self.emit_byte(jcc_short[mnemonic])
                    self.fixups.append((len(self.code), op_val, 1, True))
                    self.emit_byte(0x00)  # Placeholder
            elif op_type == 'imm':
                # Direct jump to address (treated as relative)
                if mnemonic == 'jmp':
                    self.emit_byte(0xEB)
                else:
                    self.emit_byte(jcc_short[mnemonic])
                # Calculate relative offset
                rel = op_val - (len(self.code) + 1 + self.org)
                self.emit_byte(rel & 0xFF)
            else:
                raise ValueError(f"Unsupported {mnemonic}: {op_type}")

        elif mnemonic == 'call':
            if len(operands) != 1:
                raise ValueError("CALL requires 1 operand")
            op_type, op_val = operands[0]
            if op_type == 'label':
                self.emit_byte(0xE8)  # CALL rel32
                self.fixups.append((len(self.code), op_val, 4, True))
                self.emit_dword(0)  # Placeholder
            else:
                raise ValueError(f"Unsupported CALL: {op_type}")

        elif mnemonic == 'ret':
            self.emit_byte(0xC3)

        elif mnemonic == 'lea':
            if len(operands) != 2:
                raise ValueError("LEA requires 2 operands")
            dst_type, dst_val = operands[0]
            src_type, src_val = operands[1]
            if dst_type == 'r32' and src_type == 'mem32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                base_reg, disp = src_val
                self.emit_byte(0x8D)
                if disp == 0 and base_reg != 5:
                    self.emit_byte((dst_val << 3) + base_reg)
                else:
                    self.emit_byte(0x40 + (dst_val << 3) + base_reg)
                    self.emit_byte(disp & 0xFF)
            else:
                raise ValueError(f"Unsupported LEA: {dst_type}, {src_type}")

        elif mnemonic == 'xchg':
            if len(operands) != 2:
                raise ValueError("XCHG requires 2 operands")
            op1_type, op1_val = operands[0]
            op2_type, op2_val = operands[1]
            if op1_type == 'r32' and op2_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                if op1_val == 0:  # EAX
                    self.emit_byte(0x90 + op2_val)
                elif op2_val == 0:
                    self.emit_byte(0x90 + op1_val)
                else:
                    self.emit_byte(0x87)
                    self.emit_byte(0xC0 + (op1_val << 3) + op2_val)
            else:
                raise ValueError(f"Unsupported XCHG: {op1_type}, {op2_type}")

        elif mnemonic in ('shl', 'shr', 'sar', 'rol', 'ror'):
            if len(operands) < 1:
                raise ValueError(f"{mnemonic} requires operands")
            dst_type, dst_val = operands[0]
            shift_map = {'rol': 0, 'ror': 1, 'shl': 4, 'shr': 5, 'sar': 7}
            op_num = shift_map[mnemonic]

            if len(operands) == 1 or (operands[1][0] == 'imm' and operands[1][1] == 1):
                # Shift by 1
                if dst_type == 'r32':
                    if self.bits == 16:
                        self.emit_byte(0x66)
                    self.emit_byte(0xD1)
                    self.emit_byte(0xC0 + (op_num << 3) + dst_val)
            elif operands[1][0] == 'imm':
                # Shift by immediate
                if dst_type == 'r32':
                    if self.bits == 16:
                        self.emit_byte(0x66)
                    self.emit_byte(0xC1)
                    self.emit_byte(0xC0 + (op_num << 3) + dst_val)
                    self.emit_byte(operands[1][1] & 0x1F)
            elif operands[1][0] == 'r8' and operands[1][1] == 1:  # CL
                if dst_type == 'r32':
                    if self.bits == 16:
                        self.emit_byte(0x66)
                    self.emit_byte(0xD3)
                    self.emit_byte(0xC0 + (op_num << 3) + dst_val)
            else:
                raise ValueError(f"Unsupported {mnemonic} operand")

        elif mnemonic == 'test':
            if len(operands) != 2:
                raise ValueError("TEST requires 2 operands")
            op1_type, op1_val = operands[0]
            op2_type, op2_val = operands[1]
            if op1_type == 'r32' and op2_type == 'r32':
                if self.bits == 16:
                    self.emit_byte(0x66)
                self.emit_byte(0x85)
                self.emit_byte(0xC0 + (op2_val << 3) + op1_val)
            elif op1_type == 'r32' and op2_type == 'imm':
                if self.bits == 16:
                    self.emit_byte(0x66)
                if op1_val == 0:  # EAX
                    self.emit_byte(0xA9)
                    self.emit_dword(op2_val)
                else:
                    self.emit_byte(0xF7)
                    self.emit_byte(0xC0 + op1_val)
                    self.emit_dword(op2_val)
            else:
                raise ValueError(f"Unsupported TEST: {op1_type}, {op2_type}")

        else:
            raise ValueError(f"Unknown instruction: {mnemonic}")

    def resolve_fixups(self):
        """Resolve label references"""
        for fixup in self.fixups:
            offset, label, size, relative = fixup[:4]
            jcc_opcode = fixup[4] if len(fixup) > 4 else None

            if label not in self.labels:
                raise ValueError(f"Undefined label: {label}")
            target = self.labels[label]
            if relative:
                # Relative offset from end of instruction
                rel = target - (offset + size + self.org)
                if size == 1:
                    if rel < -128 or rel > 127:
                        # Need near jump - expand in place
                        if jcc_opcode is not None:
                            raise ValueError(f"Relative jump out of range: {label} (rel={rel}). Consider using near jump.")
                        else:
                            raise ValueError(f"Relative jump out of range: {label}")
                    self.code[offset] = rel & 0xFF
                else:
                    for i in range(size):
                        self.code[offset + i] = (rel >> (i * 8)) & 0xFF
            else:
                for i in range(size):
                    self.code[offset + i] = (target >> (i * 8)) & 0xFF

    def assemble(self, source):
        """Assemble complete source"""
        for line in source.split('\n'):
            self.assemble_line(line)
        self.resolve_fixups()
        return bytes(self.code)


def asm_to_hex(asm_path: Path) -> bytes:
    """Assemble an .asm file to machine code"""
    source = asm_path.read_text()
    asm = SimpleX86Assembler()
    return asm.assemble(source)


def bytes_to_hex_file(data: bytes, hex_path: Path):
    """Write bytes to hex file format (32-bit words, little-endian)"""
    lines = []
    for i in range(0, len(data), 4):
        chunk = data[i:i+4]
        # Pad to 4 bytes
        while len(chunk) < 4:
            chunk += b'\x00'
        # Convert to 32-bit word (little-endian already, just format as hex)
        word = int.from_bytes(chunk, 'little')
        lines.append(f"{word:08X}")
    hex_path.write_text('\n'.join(lines) + '\n')


def main():
    if len(sys.argv) < 2:
        print("Usage: asm2hex.py <input.asm> [output.hex]")
        sys.exit(1)

    asm_path = Path(sys.argv[1])
    if len(sys.argv) > 2:
        hex_path = Path(sys.argv[2])
    else:
        hex_path = asm_path.with_suffix('.hex')

    try:
        code = asm_to_hex(asm_path)
        bytes_to_hex_file(code, hex_path)
        print(f"Assembled {len(code)} bytes to {hex_path}")

        # Also write binary for QEMU testing
        bin_path = asm_path.with_suffix('.bin')
        bin_path.write_bytes(code)
        print(f"Binary written to {bin_path}")

    except Exception as e:
        print(f"Error: {e}")
        sys.exit(1)


if __name__ == '__main__':
    main()
