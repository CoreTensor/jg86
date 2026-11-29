# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
"""
FPU Microcode Assembler

Converts assembly text to binary micro-ops.
Table-driven, supports labels, two-pass assembly.
"""

import re
from dataclasses import dataclass
from typing import List, Dict, Optional
from .opcodes import *

@dataclass
class SourceLine:
    """Parsed source line"""
    line_num: int
    label: Optional[str]
    mnemonic: Optional[str]
    operands: List[str]
    comment: Optional[str]
    raw: str

@dataclass 
class AssembledOp:
    """Assembled micro-op with metadata"""
    address: int
    binary: int           # 32-bit encoded instruction
    source: SourceLine
    label: Optional[str]  # Label at this address

class AssemblerError(Exception):
    """Assembly error with line number"""
    def __init__(self, message: str, line_num: int, line: str):
        self.line_num = line_num
        self.line = line
        super().__init__(f"Line {line_num}: {message}\n  {line}")

class Assembler:
    """Two-pass assembler for FPU microcode"""
    
    def __init__(self):
        self.labels: Dict[str, int] = {}
        self.output: List[AssembledOp] = []
        self.current_addr = 0
        
    def assemble(self, source: str, base_addr: int = 0) -> List[AssembledOp]:
        """Assemble source code to binary
        
        Args:
            source: Assembly source code text
            base_addr: Base address for this code block
            
        Returns:
            List of assembled operations
        """
        self.labels = {}
        self.output = []
        self.current_addr = base_addr
        
        # Parse source into lines
        lines = self._parse_source(source)
        
        # Pass 1: collect labels
        self._pass1_labels(lines, base_addr)
        
        # Pass 2: assemble instructions
        self.current_addr = base_addr
        self._pass2_assemble(lines)
        
        return self.output
    
    def _parse_source(self, source: str) -> List[SourceLine]:
        """Parse source text into structured lines"""
        lines = []
        for num, raw in enumerate(source.split('\n'), 1):
            line = self._parse_line(num, raw)
            if line:
                lines.append(line)
        return lines
    
    def _parse_line(self, line_num: int, raw: str) -> Optional[SourceLine]:
        """Parse a single source line"""
        # Remove comments
        comment = None
        if ';' in raw:
            code, comment = raw.split(';', 1)
            comment = comment.strip()
        else:
            code = raw
        
        code = code.strip()
        if not code:
            return None
            
        # Check for label
        label = None
        if ':' in code:
            label, code = code.split(':', 1)
            label = label.strip().upper()
            code = code.strip()
        
        # Parse mnemonic and operands
        mnemonic = None
        operands = []
        if code:
            parts = re.split(r'[,\s]+', code)
            parts = [p.strip() for p in parts if p.strip()]
            if parts:
                mnemonic = parts[0].upper()
                operands = [p.upper() for p in parts[1:]]
        
        return SourceLine(line_num, label, mnemonic, operands, comment, raw)
    
    def _pass1_labels(self, lines: List[SourceLine], base_addr: int):
        """First pass: collect all labels and their addresses"""
        addr = base_addr
        for line in lines:
            if line.label:
                if line.label in self.labels:
                    raise AssemblerError(
                        f"Duplicate label: {line.label}",
                        line.line_num, line.raw
                    )
                self.labels[line.label] = addr
            if line.mnemonic:
                addr += 1  # Each instruction is one word
    
    def _pass2_assemble(self, lines: List[SourceLine]):
        """Second pass: generate binary code"""
        for line in lines:
            if line.mnemonic:
                binary = self._assemble_instruction(line)
                self.output.append(AssembledOp(
                    address=self.current_addr,
                    binary=binary,
                    source=line,
                    label=line.label
                ))
                self.current_addr += 1
    
    def _assemble_instruction(self, line: SourceLine) -> int:
        """Assemble a single instruction to binary"""
        mnemonic = line.mnemonic
        operands = line.operands
        
        # Handle branch mnemonics with condition suffix (e.g., "BR.LT")
        branch_cond = BranchCond.ALWAYS
        if mnemonic.startswith("BR"):
            if '.' in mnemonic:
                base, cond = mnemonic.split('.', 1)
                mnemonic = "BR"
                if cond not in BRANCH_COND_NAMES:
                    raise AssemblerError(
                        f"Unknown branch condition: {cond}",
                        line.line_num, line.raw
                    )
                branch_cond = BRANCH_COND_NAMES[cond]
            else:
                mnemonic = "BR"
        
        # Handle FPALU convenience mnemonics (e.g., FPADD -> FPALU with sub-op 0)
        fpalu_subop = None
        FPALU_MNEMONICS = {
            "FPADD": 0x0, "FPSUB": 0x1, "FPMUL": 0x2, "FPDIV": 0x3,
            "FPCMP": 0x4, "FPNEG": 0x5, "FPABS": 0x6, "FPSQRT": 0x7,
            "FPRNDINT": 0x8, "FPTRUNC": 0x9  # FPTRUNC = FRNDINT with truncation mode
        }
        if mnemonic in FPALU_MNEMONICS:
            fpalu_subop = FPALU_MNEMONICS[mnemonic]
            mnemonic = "FPALU"
        
        # Handle EXT80 convenience mnemonics
        ext80_subop = None
        EXT80_MNEMONICS = {
            "GETEXP": 0x0, "GETMANT": 0x1, "GETSIGN": 0x2,
            "SETEXP": 0x3, "SETMANT": 0x4, "SETSIGN": 0x5,
            "FLIPSIGN": 0x6, "ISZERO": 0x7, "ISNAN": 0x8,
            "ISINF": 0x9, "SETC2": 0xA, "FPGETEXP": 0xB, "EXPADD": 0xC
        }
        if mnemonic in EXT80_MNEMONICS:
            ext80_subop = EXT80_MNEMONICS[mnemonic]
            mnemonic = "EXT80"
        
        # Handle LOGIC convenience mnemonics
        logic_subop = None
        LOGIC_MNEMONICS = {"IAND": 0x0, "IOR": 0x1, "IXOR": 0x2, "INOT": 0x3}
        if mnemonic in LOGIC_MNEMONICS:
            logic_subop = LOGIC_MNEMONICS[mnemonic]
            mnemonic = "LOGIC"
        
        # Handle CONST_IDX: CONST with indexed ROM addressing
        # Syntax: CONST_IDX dst, idx_reg, base_offset
        # Encodes as CONST with imm[15:14]="11", imm[6:0]=base_offset
        const_idx_mode = (mnemonic == "CONST_IDX")
        if const_idx_mode:
            mnemonic = "CONST"
        
        # Handle CONSTI: CONST immediate (load raw integer value)
        # Syntax: CONSTI dst, value
        # Encodes as CONST with imm[15]=0 (immediate mode)
        const_imm_mode = (mnemonic == "CONSTI")
        if const_imm_mode:
            mnemonic = "CONST"
        
        # Look up opcode
        if mnemonic not in MNEMONIC_TABLE:
            raise AssemblerError(
                f"Unknown mnemonic: {mnemonic}",
                line.line_num, line.raw
            )
        
        info = MNEMONIC_TABLE[mnemonic]
        
        # Encode instruction
        return self._encode_instruction(info, operands, branch_cond, line,
                                        fpalu_subop, ext80_subop, logic_subop,
                                        const_idx_mode, const_imm_mode)
    
    def _encode_instruction(self, info: OpCodeInfo, operands: List[str],
                           branch_cond: BranchCond, line: SourceLine,
                           fpalu_subop: Optional[int] = None,
                           ext80_subop: Optional[int] = None,
                           logic_subop: Optional[int] = None,
                           const_idx_mode: bool = False,
                           const_imm_mode: bool = False) -> int:
        """Encode instruction to 32-bit binary"""
        opcode = int(info.opcode) << 28
        dst = 0
        src1 = 0
        src2 = 0
        imm = 0
        
        op_idx = 0
        
        # Parse destination
        if info.has_dst:
            if op_idx >= len(operands):
                raise AssemblerError("Missing destination operand", line.line_num, line.raw)
            dst = self._parse_register(operands[op_idx], line) << 24
            op_idx += 1
        
        # Parse source 1
        # CONST_IDX needs src1 even though CONST doesn't normally have it
        if info.has_src1 or const_idx_mode:
            if op_idx >= len(operands):
                raise AssemblerError("Missing source operand", line.line_num, line.raw)
            src1 = self._parse_register(operands[op_idx], line) << 20
            op_idx += 1
        
        # Parse source 2 (optional for some convenience mnemonics)
        if info.has_src2:
            # For FPALU/EXT80/LOGIC convenience mnemonics, src2 is optional
            # (unary ops like FPNEG, FPABS, FPSQRT, FLIPSIGN, INOT)
            if op_idx < len(operands):
                src2 = self._parse_register(operands[op_idx], line) << 16
                op_idx += 1
            else:
                src2 = 0  # Default to R0 or not used
        
        # Parse immediate
        if info.has_imm:
            if op_idx < len(operands):
                imm = self._parse_immediate(operands[op_idx], info.imm_bits, line)
            else:
                imm = 0  # Default
        
        # Special handling for BRANCH - encode condition in upper 8 bits of imm16
        if info.opcode == OpCode.BRANCH:
            imm = (int(branch_cond) << 8) | (imm & 0xFF)
        
        # Special handling for FPALU - encode sub-op in bits 15:12
        if fpalu_subop is not None:
            imm = (fpalu_subop << 12) | (imm & 0x0FFF)
        
        # Special handling for EXT80 - encode sub-op in bits 15:12
        if ext80_subop is not None:
            imm = (ext80_subop << 12) | (imm & 0x0FFF)
        
        # Special handling for LOGIC - encode sub-op in bits 15:14
        if logic_subop is not None:
            imm = (logic_subop << 14) | (imm & 0x3FFF)
        
        # Special handling for CONST_IDX - set indexed mode bits
        # imm[15:14] = "11" for indexed, imm[6:0] = base offset
        if const_idx_mode:
            imm = (0b11 << 14) | (imm & 0x7F)  # Mask to 7 bits for offset
        
        # Special handling for CONST (non-indexed, non-immediate) - set ROM mode bit
        # imm[15] = 1 for ROM mode (load from constant ROM)
        # This applies unless in indexed mode or immediate mode
        if info.opcode == OpCode.CONST and not const_idx_mode and not const_imm_mode:
            imm = (1 << 15) | (imm & 0xFF)  # Set bit 15, keep 8-bit index
        
        return opcode | dst | src1 | src2 | imm
    
    def _parse_register(self, name: str, line: SourceLine) -> int:
        """Parse register name to encoding"""
        if name not in REGISTER_NAMES:
            raise AssemblerError(f"Unknown register: {name}", line.line_num, line.raw)
        return int(REGISTER_NAMES[name])
    
    def _parse_immediate(self, value: str, bits: int, line: SourceLine) -> int:
        """Parse immediate value (numeric or label)"""
        # Check if it's a label reference
        if value in self.labels:
            imm = self.labels[value]
        else:
            # Parse as numeric
            try:
                if value.startswith('0X'):
                    imm = int(value, 16)
                elif value.startswith('0B'):
                    imm = int(value, 2)
                else:
                    imm = int(value)
            except ValueError:
                raise AssemblerError(
                    f"Invalid immediate: {value}",
                    line.line_num, line.raw
                )
        
        # Validate range
        max_val = (1 << bits) - 1
        if imm < 0 or imm > max_val:
            raise AssemblerError(
                f"Immediate {imm} out of range (0-{max_val})",
                line.line_num, line.raw
            )
        
        return imm & max_val
