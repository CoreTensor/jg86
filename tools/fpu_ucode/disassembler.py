# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
"""
FPU Microcode Disassembler

Converts binary micro-ops back to assembly text.
Generates readable listings with hex dumps.
"""

from typing import List, Optional, Dict
from .opcodes import *

class DisassembledOp:
    """Disassembled micro-op with formatting"""
    def __init__(self, address: int, binary: int, text: str):
        self.address = address
        self.binary = binary
        self.text = text
    
    def __str__(self) -> str:
        return f"{self.address:04X}  {self.binary:08X}  {self.text}"

class Disassembler:
    """Disassemble binary micro-ops to assembly text"""
    
    def __init__(self):
        self.labels: Dict[int, str] = {}  # address -> label name
        
    def disassemble(self, binary_ops: List[int], base_addr: int = 0,
                   labels: Optional[Dict[int, str]] = None) -> List[DisassembledOp]:
        """Disassemble binary operations to assembly text
        
        Args:
            binary_ops: List of 32-bit encoded instructions
            base_addr: Base address for this code block
            labels: Optional dictionary mapping address -> label name
            
        Returns:
            List of disassembled operations
        """
        self.labels = labels if labels else {}
        result = []
        
        for offset, binary in enumerate(binary_ops):
            addr = base_addr + offset
            text = self._disassemble_instruction(binary, addr)
            result.append(DisassembledOp(addr, binary, text))
            
        return result
    
    def _disassemble_instruction(self, binary: int, addr: int) -> str:
        """Disassemble single instruction to text"""
        # Extract fields
        opcode_val = (binary >> 28) & 0xF
        dst_val = (binary >> 24) & 0xF
        src1_val = (binary >> 20) & 0xF
        src2_val = (binary >> 16) & 0xF
        imm16 = binary & 0xFFFF
        imm8 = binary & 0xFF
        
        # Look up opcode
        try:
            opcode = OpCode(opcode_val)
        except ValueError:
            return f"INVALID_OP_{opcode_val:X}"
        
        if opcode not in OPCODE_TABLE:
            return f"UNKNOWN_OP_{opcode_val:X}"
        
        info = OPCODE_TABLE[opcode]
        
        # Build instruction text
        parts = []
        
        # Add label if present
        if addr in self.labels:
            parts.append(f"{self.labels[addr]}:")
        
        # Special case: BRANCH with condition
        if opcode == OpCode.BRANCH:
            branch_cond_val = (imm16 >> 8) & 0xFF
            target_addr = imm16 & 0xFF
            try:
                cond = BranchCond(branch_cond_val)
                cond_suffix = BRANCH_COND_DISASM.get(cond, f".COND{branch_cond_val:02X}")
            except ValueError:
                cond_suffix = f".COND{branch_cond_val:02X}"
            
            mnemonic = info.mnemonic + cond_suffix
            
            # Format target (use label if available, else hex)
            if target_addr in self.labels:
                target_str = self.labels[target_addr]
            else:
                target_str = f"0x{target_addr:02X}"
            
            parts.append(f"{mnemonic} {target_str}")
            return " ".join(parts)
        
        # Standard instruction format
        mnemonic = info.mnemonic
        operands = []
        
        # Destination
        if info.has_dst:
            try:
                dst_reg = Register(dst_val)
                operands.append(REGISTER_DISASM.get(dst_reg, f"REG{dst_val:X}"))
            except ValueError:
                operands.append(f"REG{dst_val:X}")
        
        # Source 1
        if info.has_src1:
            try:
                src1_reg = Register(src1_val)
                operands.append(REGISTER_DISASM.get(src1_reg, f"REG{src1_val:X}"))
            except ValueError:
                operands.append(f"REG{src1_val:X}")
        
        # Source 2
        if info.has_src2:
            try:
                src2_reg = Register(src2_val)
                operands.append(REGISTER_DISASM.get(src2_reg, f"REG{src2_val:X}"))
            except ValueError:
                operands.append(f"REG{src2_val:X}")
        
        # Immediate
        if info.has_imm:
            if info.imm_bits == 16:
                # Check if it's a label reference (for LOOP)
                if opcode == OpCode.LOOP and imm16 in self.labels:
                    operands.append(self.labels[imm16])
                else:
                    operands.append(f"0x{imm16:04X}")
            elif info.imm_bits == 8:
                operands.append(f"0x{imm8:02X}")
            else:
                operands.append(f"0x{imm8:X}")
        
        # Assemble instruction
        if operands:
            instr = f"{mnemonic} {', '.join(operands)}"
        else:
            instr = mnemonic
        
        parts.append(instr)
        return " ".join(parts)
    
    def format_listing(self, ops: List[DisassembledOp], 
                      show_addr: bool = True,
                      show_binary: bool = True) -> str:
        """Format disassembled operations as a readable listing
        
        Args:
            ops: List of disassembled operations
            show_addr: Include address column
            show_binary: Include binary hex dump
            
        Returns:
            Formatted listing string
        """
        lines = []
        
        for op in ops:
            parts = []
            if show_addr:
                parts.append(f"{op.address:04X}")
            if show_binary:
                parts.append(f"{op.binary:08X}")
            parts.append(op.text)
            
            lines.append("  ".join(parts))
        
        return "\n".join(lines)
