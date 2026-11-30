# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
FPU Microsequencer Opcode Definitions

Single source of truth for assembler and disassembler.
Table-driven design enables easy extension and validation.
"""

from dataclasses import dataclass
from enum import IntEnum
from typing import Optional, Dict

class OpCode(IntEnum):
    """4-bit opcode field (bits 31:28)"""
    NOP      = 0x0
    LOAD     = 0x1
    ADD      = 0x2  # Integer add
    SUB      = 0x3  # Integer subtract
    SHIFT_R  = 0x4
    SHIFT_L  = 0x5
    ADD_SHR  = 0x6  # DST = SRC1 + (SRC2 >> IMM)
    SUB_SHR  = 0x7  # DST = SRC1 - (SRC2 >> IMM)
    CONST    = 0x8  # Load from constant ROM (imm[15]=1) or integer imm (imm[15]=0)
    CMP      = 0x9  # Integer compare
    BRANCH   = 0xA
    LOOP     = 0xB
    LOGIC    = 0xC  # AND/OR/XOR/NOT (sub-op in imm[15:14])
    EXT80    = 0xD  # GETEXP/GETMANT/SETEXP/etc (sub-op in imm[15:12])
    FPALU    = 0xE  # FP ADD/SUB/MUL/DIV/CMP/NEG/ABS/SQRT/FRNDINT (sub-op in imm[15:12])
    DONE     = 0xF

class Register(IntEnum):
    """4-bit register field"""
    R0       = 0x0  # Working register 0
    R1       = 0x1
    R2       = 0x2
    R3       = 0x3
    R4       = 0x4
    R5       = 0x5
    R6       = 0x6  # Loop counter / general purpose
    R7       = 0x7  # Flags/status / general purpose
    INPUT_A  = 0x8  # Input operand A (read-only)
    INPUT_B  = 0x9  # Input operand B (read-only)
    OUTPUT   = 0xA  # Primary output
    OUTPUT_B = 0xB  # Secondary output (FSINCOS)
    ZERO     = 0xC  # Constant zero
    ONE      = 0xD  # Constant 1.0
    CONST_IDX= 0xE  # Indexed constant ROM access
    UNUSED   = 0xF

class BranchCond(IntEnum):
    """Branch condition codes (bits 7:0 for BRANCH op)"""
    ALWAYS   = 0x00
    NEVER    = 0x01
    EQ       = 0x02  # Zero flag set
    NE       = 0x03  # Zero flag clear
    LT       = 0x04  # Sign flag set (negative)
    GE       = 0x05  # Sign flag clear (non-negative)
    LE       = 0x06  # Zero OR Sign
    GT       = 0x07  # NOT Zero AND NOT Sign
    CARRY    = 0x08  # Carry flag set
    NO_CARRY = 0x09

class FPALUSubOp(IntEnum):
    """FPALU sub-operation codes (bits 15:12 of immediate)"""
    FPADD    = 0x0
    FPSUB    = 0x1
    FPMUL    = 0x2
    FPDIV    = 0x3
    FPCMP    = 0x4
    FPNEG    = 0x5
    FPABS    = 0x6
    FPSQRT   = 0x7
    FPRNDINT = 0x8

class EXT80SubOp(IntEnum):
    """EXT80 sub-operation codes (bits 15:12 of immediate)"""
    GETEXP   = 0x0  # dst[14:0] = src[78:64] (exponent)
    GETMANT  = 0x1  # dst[63:0] = src[63:0] (mantissa)
    GETSIGN  = 0x2  # dst[0] = src[79]
    SETEXP   = 0x3  # dst[78:64] = src1[14:0], rest from src2
    SETMANT  = 0x4  # dst[63:0] = src1[63:0], rest from src2
    SETSIGN  = 0x5  # dst[79] = src1[0], rest from src2
    FLIPSIGN = 0x6  # dst = src with sign flipped
    ISZERO   = 0x7  # flag_zero = (src == 0)
    ISNAN    = 0x8  # flag_zero = isNaN(src)
    ISINF    = 0x9  # flag_zero = isInf(src)
    SETC2    = 0xA  # cc_c2 = src[0]

class LogicSubOp(IntEnum):
    """LOGIC sub-operation codes (bits 15:14 of immediate)"""
    AND  = 0x0
    OR   = 0x1
    XOR  = 0x2
    NOT  = 0x3

@dataclass
class OpCodeInfo:
    """Metadata for each opcode"""
    mnemonic: str
    opcode: OpCode
    has_dst: bool
    has_src1: bool
    has_src2: bool
    has_imm: bool
    imm_bits: int           # How many bits of immediate
    description: str
    syntax: str             # Assembly syntax template

# Master opcode table - single source of truth
OPCODE_TABLE: Dict[OpCode, OpCodeInfo] = {
    OpCode.NOP: OpCodeInfo(
        mnemonic="NOP",
        opcode=OpCode.NOP,
        has_dst=False, has_src1=False, has_src2=False,
        has_imm=False, imm_bits=0,
        description="No operation",
        syntax="NOP"
    ),
    OpCode.LOAD: OpCodeInfo(
        mnemonic="LOAD",
        opcode=OpCode.LOAD,
        has_dst=True, has_src1=True, has_src2=False,
        has_imm=False, imm_bits=0,
        description="Load register: DST = SRC1",
        syntax="LOAD DST, SRC1"
    ),
    OpCode.ADD: OpCodeInfo(
        mnemonic="ADD",
        opcode=OpCode.ADD,
        has_dst=True, has_src1=True, has_src2=True,
        has_imm=False, imm_bits=0,
        description="Add: DST = SRC1 + SRC2",
        syntax="ADD DST, SRC1, SRC2"
    ),
    OpCode.SUB: OpCodeInfo(
        mnemonic="SUB",
        opcode=OpCode.SUB,
        has_dst=True, has_src1=True, has_src2=True,
        has_imm=False, imm_bits=0,
        description="Subtract: DST = SRC1 - SRC2",
        syntax="SUB DST, SRC1, SRC2"
    ),
    OpCode.SHIFT_R: OpCodeInfo(
        mnemonic="SHR",
        opcode=OpCode.SHIFT_R,
        has_dst=True, has_src1=True, has_src2=False,
        has_imm=True, imm_bits=8,
        description="Arithmetic shift right: DST = SRC1 >> IMM",
        syntax="SHR DST, SRC1, IMM"
    ),
    OpCode.SHIFT_L: OpCodeInfo(
        mnemonic="SHL",
        opcode=OpCode.SHIFT_L,
        has_dst=True, has_src1=True, has_src2=False,
        has_imm=True, imm_bits=8,
        description="Shift left: DST = SRC1 << IMM",
        syntax="SHL DST, SRC1, IMM"
    ),
    OpCode.ADD_SHR: OpCodeInfo(
        mnemonic="ADDSHR",
        opcode=OpCode.ADD_SHR,
        has_dst=True, has_src1=True, has_src2=True,
        has_imm=True, imm_bits=8,
        description="Add with shift: DST = SRC1 + (SRC2 >> IMM)",
        syntax="ADDSHR DST, SRC1, SRC2, IMM"
    ),
    OpCode.SUB_SHR: OpCodeInfo(
        mnemonic="SUBSHR",
        opcode=OpCode.SUB_SHR,
        has_dst=True, has_src1=True, has_src2=True,
        has_imm=True, imm_bits=8,
        description="Sub with shift: DST = SRC1 - (SRC2 >> IMM)",
        syntax="SUBSHR DST, SRC1, SRC2, IMM"
    ),
    OpCode.CONST: OpCodeInfo(
        mnemonic="CONST",
        opcode=OpCode.CONST,
        has_dst=True, has_src1=False, has_src2=False,
        has_imm=True, imm_bits=8,
        description="Load constant: DST = CONST_ROM[IMM]",
        syntax="CONST DST, IMM"
    ),
    OpCode.CMP: OpCodeInfo(
        mnemonic="CMP",
        opcode=OpCode.CMP,
        has_dst=False, has_src1=True, has_src2=True,
        has_imm=False, imm_bits=0,
        description="Compare: set flags from SRC1 - SRC2",
        syntax="CMP SRC1, SRC2"
    ),
    OpCode.BRANCH: OpCodeInfo(
        mnemonic="BR",
        opcode=OpCode.BRANCH,
        has_dst=False, has_src1=False, has_src2=False,
        has_imm=True, imm_bits=16,
        description="Conditional branch: PC = IMM if condition",
        syntax="BR.cond TARGET"
    ),
    OpCode.LOOP: OpCodeInfo(
        mnemonic="LOOP",
        opcode=OpCode.LOOP,
        has_dst=False, has_src1=False, has_src2=False,
        has_imm=True, imm_bits=16,
        description="Decrement R6, branch if nonzero",
        syntax="LOOP TARGET"
    ),
    OpCode.LOGIC: OpCodeInfo(
        mnemonic="LOGIC",
        opcode=OpCode.LOGIC,
        has_dst=True, has_src1=True, has_src2=True,
        has_imm=True, imm_bits=2,
        description="Logic operation: AND/OR/XOR/NOT (sub-op in imm[15:14])",
        syntax="LOGIC DST, SRC1, SRC2, SUBOP"
    ),
    OpCode.EXT80: OpCodeInfo(
        mnemonic="EXT80",
        opcode=OpCode.EXT80,
        has_dst=True, has_src1=True, has_src2=True,
        has_imm=True, imm_bits=4,
        description="Ext80 field ops: GETEXP/GETMANT/etc (sub-op in imm[15:12])",
        syntax="EXT80 DST, SRC1, SRC2, SUBOP"
    ),
    OpCode.FPALU: OpCodeInfo(
        mnemonic="FPALU",
        opcode=OpCode.FPALU,
        has_dst=True, has_src1=True, has_src2=True,
        has_imm=True, imm_bits=4,
        description="FP operation: ADD/SUB/MUL/DIV/CMP/NEG/ABS/SQRT/FRNDINT (sub-op in imm[15:12])",
        syntax="FPALU DST, SRC1, SRC2, SUBOP"
    ),
    OpCode.DONE: OpCodeInfo(
        mnemonic="DONE",
        opcode=OpCode.DONE,
        has_dst=False, has_src1=False, has_src2=False,
        has_imm=False, imm_bits=0,
        description="Signal completion, output result",
        syntax="DONE"
    ),
}

# Reverse lookup: mnemonic string -> OpCodeInfo
MNEMONIC_TABLE: Dict[str, OpCodeInfo] = {
    info.mnemonic: info for info in OPCODE_TABLE.values()
}

# Register name table
REGISTER_NAMES: Dict[str, Register] = {
    "R0": Register.R0, "R1": Register.R1, "R2": Register.R2, "R3": Register.R3,
    "R4": Register.R4, "R5": Register.R5, "R6": Register.R6, "R7": Register.R7,
    "INPUT_A": Register.INPUT_A, "INPUT_B": Register.INPUT_B,
    "A": Register.INPUT_A, "B": Register.INPUT_B,  # Aliases
    "OUTPUT": Register.OUTPUT, "OUTPUT_B": Register.OUTPUT_B,
    "OUT": Register.OUTPUT, "OUT_B": Register.OUTPUT_B,  # Aliases
    "ZERO": Register.ZERO, "ONE": Register.ONE,
}

# Reverse lookup for disassembly
REGISTER_DISASM: Dict[Register, str] = {
    Register.R0: "R0", Register.R1: "R1", Register.R2: "R2", Register.R3: "R3",
    Register.R4: "R4", Register.R5: "R5", Register.R6: "R6", Register.R7: "R7",
    Register.INPUT_A: "A", Register.INPUT_B: "B",
    Register.OUTPUT: "OUT", Register.OUTPUT_B: "OUT_B",
    Register.ZERO: "ZERO", Register.ONE: "ONE",
}

# Branch condition table
BRANCH_COND_NAMES: Dict[str, BranchCond] = {
    "ALWAYS": BranchCond.ALWAYS, "": BranchCond.ALWAYS,
    "NEVER": BranchCond.NEVER,
    "EQ": BranchCond.EQ, "Z": BranchCond.EQ,
    "NE": BranchCond.NE, "NZ": BranchCond.NE,
    "LT": BranchCond.LT, "N": BranchCond.LT, "NEG": BranchCond.LT,
    "GE": BranchCond.GE, "NN": BranchCond.GE, "POS": BranchCond.GE,
    "LE": BranchCond.LE,
    "GT": BranchCond.GT,
    "C": BranchCond.CARRY, "CARRY": BranchCond.CARRY,
    "NC": BranchCond.NO_CARRY,
}

BRANCH_COND_DISASM: Dict[BranchCond, str] = {
    BranchCond.ALWAYS: "", BranchCond.NEVER: ".NEVER",
    BranchCond.EQ: ".EQ", BranchCond.NE: ".NE",
    BranchCond.LT: ".LT", BranchCond.GE: ".GE",
    BranchCond.LE: ".LE", BranchCond.GT: ".GT",
    BranchCond.CARRY: ".C", BranchCond.NO_CARRY: ".NC",
}
