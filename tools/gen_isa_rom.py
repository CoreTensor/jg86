#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""
jg86 ISA ROM Generator

Reads rtl/isadata.toml and generates:
  1. rtl/decode_rom.vhd  - 512x43b instruction decode ROM
  2. rtl/uop_rom.vhd     - 1024x128b micro-operation template ROM

Usage:
    python3 tools/gen_isa_rom.py rtl/isadata.toml rtl/decode_rom.vhd rtl/uop_rom.vhd
"""

import sys
import tomllib


# ---------------------------------------------------------------------------
# Field mappings: symbolic names -> VHDL constants (decode ROM)
# ---------------------------------------------------------------------------

OP_CLASS_MAP = {
    'ALU_REG':    'OP_ALU_REG',
    'ALU_IMM':    'OP_ALU_IMM',
    'ALU_MEM':    'OP_ALU_MEM',
    'BRANCH':     'OP_BRANCH',
    'STACK_PUSH': 'OP_STACK_PUSH',
    'STACK_POP':  'OP_STACK_POP',
    'CALL':       'OP_CALL',
    'RET':        'OP_RET',
    'MOV_SEG':    'OP_MOV_SEG',
    'MOV_CR':     'OP_MOV_CR',
    'UCODE':      'OP_UCODE',
    'GROUP1':     'OP_GROUP1',
    'GROUP2':     'OP_GROUP2',
    'GROUP3':     'OP_GROUP3',
    'GROUP5':     'OP_GROUP5',
    'ILLEGAL':    'OP_ILLEGAL',
}

ALU_OP_MAP = {
    '0':      '"00000"',
    'ADD':    'alu_op_encode(ALU_ADD)',
    'ADC':    'alu_op_encode(ALU_ADC)',
    'SUB':    'alu_op_encode(ALU_SUB)',
    'SBB':    'alu_op_encode(ALU_SBB)',
    'AND':    'alu_op_encode(ALU_AND)',
    'OR':     'alu_op_encode(ALU_OR)',
    'XOR':    'alu_op_encode(ALU_XOR)',
    'CMP':    'alu_op_encode(ALU_CMP)',
    'TEST':   'alu_op_encode(ALU_TEST)',
    'CBW':    'alu_op_encode(ALU_CBW)',
    'CWD':    'alu_op_encode(ALU_CWD)',
    'BSWAP':  'alu_op_encode(ALU_BSWAP)',
}

NEXT_FETCH_MAP = {
    'EXECUTE':    'NF_EXECUTE',
    'MODRM':      'NF_MODRM',
    'IMM8':       'NF_IMM8',
    'IMM16':      'NF_IMM16',
    'IMM32':      'NF_IMM32',
    'IMM_MODE':   'NF_IMM_MODE',
    'REL8':       'NF_REL8',
    'REL16':      'NF_REL16',
    'REL32':      'NF_REL32',
    'REL_MODE':   'NF_REL_MODE',
    'STACK_PUSH': 'NF_STACK_PUSH',
    'STACK_POP':  'NF_STACK_POP',
    'TWOBYTE':    'NF_TWOBYTE',
    'HALT':       'NF_HALT',
}

OPD_CLASS_MAP = {
    'NONE':     'OPC_NONE',
    'REG_RM':   'OPC_REG_RM',
    'RM_REG':   'OPC_RM_REG',
    'ACC_IMM':  'OPC_ACC_IMM',
    'RM_IMM':   'OPC_RM_IMM',
    'REG_ONLY': 'OPC_REG_ONLY',
    'IMPLICIT': 'OPC_IMPLICIT',
    'SPECIAL':  'OPC_SPECIAL',
}

IMM_SIZE_MAP = {
    '8':    'IMM_8',
    '16':   'IMM_16',
    '32':   'IMM_32',
    'MODE': 'IMM_MODE',
}

OP_TYP_MAP_16 = {
    'BYTE':  'OP_TYP_BYTE',
    'WORD':  'OP_TYP_WORD',
    'DWORD': 'OP_TYP_DWORD',
    'MODE':  'OP_TYP_WORD',
}

OP_TYP_MAP_32 = {
    'BYTE':  'OP_TYP_BYTE',
    'WORD':  'OP_TYP_WORD',
    'DWORD': 'OP_TYP_DWORD',
    'MODE':  'OP_TYP_DWORD',
}

# Symbolic instr_id names -> VHDL constant names
INSTR_ID_MAP = {
    'INSTR_NOP':         'INSTR_NOP',
    'INSTR_HLT':         'INSTR_HLT',
    'INSTR_JCC':         'INSTR_JCC',
    'INSTR_JMP':         'INSTR_JMP',
    'INSTR_CALL':        'INSTR_CALL',
    'INSTR_RET':         'INSTR_RET',
    'INSTR_FAR_JMP':     'INSTR_FAR_JMP',
    'INSTR_FAR_CALL':    'INSTR_FAR_CALL',
    'INSTR_MOV_CR_RD':   'INSTR_MOV_CR_RD',
    'INSTR_MOV_CR_WR':   'INSTR_MOV_CR_WR',
    'INSTR_ALU':         'INSTR_ALU',
    'INSTR_SHIFT_IMM':   'INSTR_SHIFT_IMM',
    'INSTR_SHIFT_CL':    'INSTR_SHIFT_CL',
    'INSTR_PUSH':        'INSTR_PUSH',
    'INSTR_POP':         'INSTR_POP',
    'INSTR_LGDT':        'INSTR_LGDT',
    'INSTR_LIDT':        'INSTR_LIDT',
    'INSTR_MOV':         'INSTR_MOV',
    'INSTR_IRET':        'INSTR_IRET',
    'INSTR_RETF':        'INSTR_RETF',
    'INSTR_INT':         'INSTR_INT',
    'INSTR_LOOP':        'INSTR_LOOP',
    'INSTR_LOOPE':       'INSTR_LOOPE',
    'INSTR_LOOPNE':      'INSTR_LOOPNE',
    'INSTR_JCXZ':        'INSTR_JCXZ',
    'INSTR_IN':          'INSTR_IN',
    'INSTR_OUT':         'INSTR_OUT',
    'INSTR_RDTSC':       'INSTR_RDTSC',
    'INSTR_STOS':        'INSTR_STOS',
    'INSTR_LODS':        'INSTR_LODS',
    'INSTR_MOVS':        'INSTR_MOVS',
    'INSTR_SCAS':        'INSTR_SCAS',
    'INSTR_CMPS':        'INSTR_CMPS',
    'INSTR_INS':         'INSTR_INS',
    'INSTR_OUTS':        'INSTR_OUTS',
    'INSTR_XLAT':        'INSTR_XLAT',
    'INSTR_LEA':         'INSTR_LEA',
    'INSTR_XCHG':        'INSTR_XCHG',
    'INSTR_CBW':         'INSTR_CBW',
    'INSTR_CWD':         'INSTR_CWD',
    'INSTR_PUSHF':       'INSTR_PUSHF',
    'INSTR_POPF':        'INSTR_POPF',
    'INSTR_SAHF':        'INSTR_SAHF',
    'INSTR_LAHF':        'INSTR_LAHF',
    'INSTR_FLAG_OP':     'INSTR_FLAG_OP',
    'INSTR_ENTER':       'INSTR_ENTER',
    'INSTR_LEAVE':       'INSTR_LEAVE',
    'INSTR_MOV_SEG':     'INSTR_MOV_SEG',
    'INSTR_TEST':        'INSTR_TEST',
    'INSTR_UCODE':       'INSTR_UCODE',
    'INSTR_FPU':         'INSTR_FPU',
    'INSTR_FWAIT':       'INSTR_FWAIT',
    'INSTR_CPUID':       'INSTR_CPUID',
    'INSTR_CLTS':        'INSTR_CLTS',
    'INSTR_INVD':        'INSTR_INVD',
    'INSTR_WBINVD':      'INSTR_WBINVD',
    'INSTR_RDMSR':       'INSTR_RDMSR',
    'INSTR_WRMSR':       'INSTR_WRMSR',
    'INSTR_FSTSW':       'INSTR_FSTSW',
    'INSTR_PUSH_SEG':    'INSTR_PUSH_SEG',
    'INSTR_POP_SEG':     'INSTR_POP_SEG',
    'INSTR_POP_MEM':     'INSTR_POP_MEM',
    'INSTR_MOV_IMM':     'INSTR_MOV_IMM',
    'INSTR_SYSENTER':    'INSTR_SYSENTER',
    'INSTR_SYSEXIT':     'INSTR_SYSEXIT',
    'INSTR_GROUP1':      'INSTR_GROUP1',
    'INSTR_GROUP6':      'INSTR_GROUP6',
    'INSTR_GROUP7':      'INSTR_GROUP7',
    'INSTR_MOVZX':       'INSTR_MOVZX',
    'INSTR_MOVSX':       'INSTR_MOVSX',
    'INSTR_SHLD_I':      'INSTR_SHLD_I',
    'INSTR_SHLD_C':      'INSTR_SHLD_C',
    'INSTR_SHRD_I':      'INSTR_SHRD_I',
    'INSTR_SHRD_C':      'INSTR_SHRD_C',
    'INSTR_BOUND':       'INSTR_BOUND',
    'INSTR_BSF_ID':      'INSTR_BSF_ID',
    'INSTR_BSR_ID':      'INSTR_BSR_ID',
    'INSTR_BT_ID':       'INSTR_BT_ID',
    'INSTR_BTS_ID':      'INSTR_BTS_ID',
    'INSTR_BTR_ID':      'INSTR_BTR_ID',
    'INSTR_BTC_ID':      'INSTR_BTC_ID',
    'INSTR_BT_IMM_ID':   'INSTR_BT_IMM_ID',
    'INSTR_MOV_MOFFS':   'INSTR_MOV_MOFFS',
    'INSTR_PUSHA':       'INSTR_PUSHA',
    'INSTR_POPA':        'INSTR_POPA',
    'INSTR_IMUL2_ID':    'INSTR_IMUL2_ID',
    'INSTR_MOV_DR_RD':   'INSTR_MOV_DR_RD',
    'INSTR_MOV_DR_WR':   'INSTR_MOV_DR_WR',
    'INSTR_BSWAP':       'INSTR_BSWAP',
    'INSTR_CMOV':        'INSTR_CMOV',
    'INSTR_SETCC':       'INSTR_SETCC',
    'INSTR_DAA':         'INSTR_DAA',
    'INSTR_DAS':         'INSTR_DAS',
    'INSTR_AAA':         'INSTR_AAA',
    'INSTR_AAS':         'INSTR_AAS',
    'INSTR_AAM':         'INSTR_AAM',
    'INSTR_AAD':         'INSTR_AAD',
    'INSTR_SALC':        'INSTR_SALC',
    'INSTR_CMPXCHG_ID':  'INSTR_CMPXCHG_ID',
    'INSTR_XADD_ID':     'INSTR_XADD_ID',
    'INSTR_CMPXCHG8B_ID': 'INSTR_CMPXCHG8B_ID',
    'INSTR_LXS':         'INSTR_LXS',
    'INSTR_RDPMC':       'INSTR_RDPMC',
    'INSTR_LAR_ID':      'INSTR_LAR_ID',
    'INSTR_LSL_ID':      'INSTR_LSL_ID',
    'INSTR_ARPL_ID':     'INSTR_ARPL_ID',
    'INSTR_GRP3_TEST':   'INSTR_GRP3_TEST',
    'INSTR_GRP3_NOT':    'INSTR_GRP3_NOT',
    'INSTR_GRP3_NEG':    'INSTR_GRP3_NEG',
    'INSTR_GROUP5':      'INSTR_GROUP5',
    'INSTR_ILLEGAL':     'INSTR_ILLEGAL',
    'INSTR_STRING':      'INSTR_STRING',
}

# Symbolic ucode_entry names -> VHDL expressions
UCODE_ENTRY_MAP = {
    'INSTR_IMUL3_IMM32': 'INSTR_IMUL3_IMM32',
    'INSTR_IMUL3_IMM8':  'INSTR_IMUL3_IMM8',
    'INSTR_SHLD_IMM':    'INSTR_SHLD_IMM',
    'INSTR_SHLD_CL':     'INSTR_SHLD_CL',
    'INSTR_SHRD_IMM':    'INSTR_SHRD_IMM',
    'INSTR_SHRD_CL':     'INSTR_SHRD_CL',
    'INSTR_BT':          'INSTR_BT',
    'INSTR_BTS':         'INSTR_BTS',
    'INSTR_BTR':         'INSTR_BTR',
    'INSTR_BTC':         'INSTR_BTC',
    'INSTR_BT_IMM':      'INSTR_BT_IMM',
    'INSTR_BSF':         'INSTR_BSF',
    'INSTR_BSR':         'INSTR_BSR',
    'INSTR_CMPXCHG':     'INSTR_CMPXCHG',
    'INSTR_XADD':        'INSTR_XADD',
    'INSTR_CMPXCHG8B':   'INSTR_CMPXCHG8B',
    'INSTR_LAR':         'INSTR_LAR',
    'INSTR_LSL':         'INSTR_LSL',
    'INSTR_ARPL':        'INSTR_ARPL',
    'UCODE_MOV_FROM_CR': 'UCODE_MOV_FROM_CR',
    'UCODE_MOV_TO_CR':   'UCODE_MOV_TO_CR',
    'UCODE_MOV_FROM_DR': 'UCODE_MOV_FROM_DR',
    'UCODE_MOV_TO_DR':   'UCODE_MOV_TO_DR',
    'INSTR_GRP6_BASE':   'INSTR_GRP6_BASE',
    'INSTR_GRP7_BASE':   'INSTR_GRP7_BASE',
    'INSTR_PUSHA':   'to_integer(unsigned(INSTR_PUSHA))',
    'INSTR_POPA':    'to_integer(unsigned(INSTR_POPA))',
    'INSTR_BSWAP':   'to_integer(unsigned(INSTR_BSWAP))',
    'INSTR_IMUL2_ID': 'to_integer(unsigned(INSTR_IMUL2_ID))',
    'SEG_ES': 'to_integer(unsigned(SEG_ES))',
    'SEG_CS': 'to_integer(unsigned(SEG_CS))',
    'SEG_SS': 'to_integer(unsigned(SEG_SS))',
    'SEG_DS': 'to_integer(unsigned(SEG_DS))',
    'SEG_FS': 'to_integer(unsigned(SEG_FS))',
    'SEG_GS': 'to_integer(unsigned(SEG_GS))',
    'POP_ES': 'to_integer(unsigned(SEG_ES)) + 8',
    'POP_SS': 'to_integer(unsigned(SEG_SS)) + 8',
    'POP_DS': 'to_integer(unsigned(SEG_DS)) + 8',
    'POP_FS': 'to_integer(unsigned(SEG_FS)) + 8',
    'POP_GS': 'to_integer(unsigned(SEG_GS)) + 8',
}


# ---------------------------------------------------------------------------
# UOP ROM field mappings
# ---------------------------------------------------------------------------

# Template opcode names -> VHDL constant names
TMPL_OP_VHDL = {
    'NOP': 'TMPL_OP_NOP', 'MOV': 'TMPL_OP_MOV', 'ADD': 'TMPL_OP_ADD',
    'ADC': 'TMPL_OP_ADC', 'SUB': 'TMPL_OP_SUB', 'SBB': 'TMPL_OP_SBB',
    'AND': 'TMPL_OP_AND', 'OR': 'TMPL_OP_OR', 'XOR': 'TMPL_OP_XOR',
    'CMP': 'TMPL_OP_CMP', 'TEST': 'TMPL_OP_TEST', 'NOT': 'TMPL_OP_NOT',
    'NEG': 'TMPL_OP_NEG', 'INC': 'TMPL_OP_INC', 'DEC': 'TMPL_OP_DEC',
    'BSWAP': 'TMPL_OP_BSWAP',
    'SHL': 'TMPL_OP_SHL', 'SHR': 'TMPL_OP_SHR', 'SAR': 'TMPL_OP_SAR',
    'ROL': 'TMPL_OP_ROL', 'ROR': 'TMPL_OP_ROR', 'RCL': 'TMPL_OP_RCL',
    'RCR': 'TMPL_OP_RCR', 'SHLD': 'TMPL_OP_SHLD', 'SHRD': 'TMPL_OP_SHRD',
    'MUL': 'TMPL_OP_MUL', 'IMUL': 'TMPL_OP_IMUL', 'IMUL2': 'TMPL_OP_IMUL2',
    'DIV': 'TMPL_OP_DIV', 'IDIV': 'TMPL_OP_IDIV',
    'BSF': 'TMPL_OP_BSF', 'BSR': 'TMPL_OP_BSR',
    'BT': 'TMPL_OP_BT', 'BTS': 'TMPL_OP_BTS',
    'BTR': 'TMPL_OP_BTR', 'BTC': 'TMPL_OP_BTC',
    'LD': 'TMPL_OP_LD', 'ST': 'TMPL_OP_ST', 'AGU': 'TMPL_OP_AGU',
    'LEA': 'TMPL_OP_LEA',
    'PUSHADJ': 'TMPL_OP_PUSHADJ', 'POPADJ': 'TMPL_OP_POPADJ',
    'ADJ': 'TMPL_OP_ADJ', 'IN': 'TMPL_OP_IN', 'OUT': 'TMPL_OP_OUT',
    'INSTRLEN': 'TMPL_OP_INSTRLEN',
    'BR': 'TMPL_OP_BR', 'BRCC': 'TMPL_OP_BRCC', 'LOOP': 'TMPL_OP_LOOP',
    'BRCXZ': 'TMPL_OP_BRCXZ', 'BRI': 'TMPL_OP_BRI',
    'CALL': 'TMPL_OP_CALL', 'CALLI': 'TMPL_OP_CALLI', 'RET': 'TMPL_OP_RET',
    'LDSEG': 'TMPL_OP_LDSEG', 'STSEG': 'TMPL_OP_STSEG',
    'STFLAGS': 'TMPL_OP_STFLAGS', 'LDFLAGS': 'TMPL_OP_LDFLAGS',
    'FPU_LD': 'TMPL_OP_FPU_LD', 'FPU_ST': 'TMPL_OP_FPU_ST',
    'FPU_LDST': 'TMPL_OP_FPU_LDST', 'FPU_ARITH': 'TMPL_OP_FPU_ARITH',
    'FPU_CTRL': 'TMPL_OP_FPU_CTRL',
    'UCODE': 'TMPL_OP_UCODE',
}

# Template operand names -> VHDL constant names
TMPL_OPERAND_VHDL = {
    'EAX': 'OP_EAX', 'ECX': 'OP_ECX', 'EDX': 'OP_EDX', 'EBX': 'OP_EBX',
    'ESP': 'OP_ESP', 'EBP': 'OP_EBP', 'ESI': 'OP_ESI', 'EDI': 'OP_EDI',
    'MODRM_REG': 'OP_MODRM_REG', 'MODRM_RM': 'OP_MODRM_RM',
    'OPCODE_REG': 'OP_OPCODE_REG',
    'IMM': 'OP_IMM', 'DISP': 'OP_DISP',
    'T0': 'OP_T0', 'T1': 'OP_T1', 'T2': 'OP_T2',
}

# ROM flags names -> VHDL constant names
ROM_FLAGS_VHDL = {
    'NONE': 'ROM_FLAGS_NONE',
    'MODRM': 'ROM_FLAGS_MODRM',
    'IMM8': 'ROM_FLAGS_IMM8',
    'IMM16_32': 'ROM_FLAGS_IMM16_32',
    'MODRM_IMM8': 'ROM_FLAGS_MODRM_IMM8',
    'MODRM_IMM': 'ROM_FLAGS_MODRM_IMM',
    'REL8': 'ROM_FLAGS_REL8',
    'REL16_32': 'ROM_FLAGS_REL16_32',
}


# ---------------------------------------------------------------------------
# Address Parsing
# ---------------------------------------------------------------------------

def parse_addr(addr_str):
    """Parse addr field into list of int addresses."""
    addr_str = addr_str.strip()
    if '-' in addr_str:
        parts = addr_str.split('-')
        lo = _parse_single_addr(parts[0])
        hi = _parse_single_addr(parts[1])
        return list(range(lo, hi + 1))
    else:
        return [_parse_single_addr(addr_str)]


def _parse_single_addr(s):
    """Parse a single address like '01', '0F02', etc."""
    s = s.strip().upper()
    if len(s) > 2 and s.startswith('0F'):
        return 0x100 + int(s[2:], 16)
    else:
        return int(s, 16)


# ---------------------------------------------------------------------------
# TOML Parsing
# ---------------------------------------------------------------------------

def resolve_ucode_entry(val):
    """Resolve ucode_entry value to VHDL expression."""
    if isinstance(val, int):
        return str(val)
    val = str(val).strip()
    if not val or val == '0':
        return '0'
    if val in UCODE_ENTRY_MAP:
        return UCODE_ENTRY_MAP[val]
    return val


def resolve_instr_id(val):
    """Resolve instr_id value to VHDL expression."""
    val = str(val).strip()
    if not val or val == 'INSTR_UCODE':
        return 'INSTR_UCODE'
    if val in INSTR_ID_MAP:
        return INSTR_ID_MAP[val]
    raise ValueError(f"Unknown instr_id '{val}' (not in INSTR_ID_MAP)")


def _expand_blocks(data, profiles, tmacros):
    """Process [[expand]] blocks into synthetic [[instr]] items.

    Each [[expand]] block has:
      var    - substitution variable name (e.g. "OP")
      values - list of values to substitute
      addrs  - list of base addresses (hex strings), one per value
      instr  - list of sub-entry templates with addr_offset and {VAR} placeholders
    """
    items = []
    for exp in data.get('expand', []):
        var = exp['var']
        values = exp['values']
        addrs = exp['addrs']
        if len(values) != len(addrs):
            raise ValueError(f"[[expand]] var={var}: values and addrs length mismatch")

        for value, base_addr_str in zip(values, addrs):
            base_addr = _parse_single_addr(base_addr_str)
            for sub in exp['instr']:
                item = dict(sub)
                item['addr'] = f"{base_addr + item.pop('addr_offset'):02X}"
                # Set alu_op from expansion variable
                item['alu_op'] = value
                # Substitute {VAR} in mnemonic
                item['mnemonic'] = item['mnemonic'].replace(f'{{{var}}}', value)
                items.append(item)

    return items


def _resolve_item(item, profiles, tmacros):
    """Resolve profile and tmacro references on a raw TOML item.

    Returns the item with profile fields merged and tmacro expanded.
    """
    # Resolve profile: merge profile fields as defaults, item fields override
    if 'profile' in item:
        pname = item['profile']
        if pname not in profiles:
            raise ValueError(f"Unknown profile '{pname}' in '{item.get('mnemonic', '?')}'")
        base = dict(profiles[pname])
        base.update({k: v for k, v in item.items() if k != 'profile'})
        item = base

    # Resolve tmacro: expand template macro with {OP} substitution
    if 'tmacro' in item:
        mname = item.pop('tmacro')
        if mname not in tmacros:
            raise ValueError(f"Unknown tmacro '{mname}' in '{item.get('mnemonic', '?')}'")
        alu_op = item.get('alu_op', '')
        item['templates'] = [t.replace('{OP}', str(alu_op)) for t in tmacros[mname]]

    return item


def parse_toml(toml_path):
    """Parse the isadata.toml file.

    Returns list of entry dicts. Entries with addr < 0x200 have decode fields.
    All entries may optionally have template fields (rom_flags, templates).

    Supports three abstraction layers:
      1. [profile.*] - named decode-field bundles (merged as defaults)
      2. [tmacro]    - named template arrays with {OP} substitution
      3. [[expand]]  - parametric expansion generating synthetic entries
    """
    with open(toml_path, 'rb') as f:
        data = tomllib.load(f)

    # Parse profiles and template macros
    profiles = data.get('profile', {})
    tmacros = data.get('tmacro', {})

    # Collect all items: explicit [[instr]] + expanded [[expand]] entries
    raw_items = list(data.get('instr', []))
    raw_items.extend(_expand_blocks(data, profiles, tmacros))

    entries = []
    for idx, item in enumerate(raw_items):
        # Resolve profile and tmacro references
        item = _resolve_item(item, profiles, tmacros)

        addrs = parse_addr(item['addr'])
        is_uop_only = all(a >= 0x200 for a in addrs)

        entry = {
            'addrs': addrs,
            'mnemonic': item['mnemonic'],
            'row_num': idx + 1,
            'is_uop_only': is_uop_only,
        }

        # Decode fields (only for addr < 0x200)
        if not is_uop_only:
            entry.update({
                'has_modrm': '1' if item.get('has_modrm', False) else '0',
                'has_imm': '1' if item.get('has_imm', False) else '0',
                'imm_size': str(item.get('imm_size', '8')),
                'op_class': item['op_class'],
                'alu_op': str(item.get('alu_op', '0')),
                'op_typ': item['op_typ'],
                'upd_flags': '1' if item.get('upd_flags', False) else '0',
                'mem_read': '1' if item.get('mem_read', False) else '0',
                'mem_write': '1' if item.get('mem_write', False) else '0',
                'next_fetch': item['next_fetch'],
                'opd_class': item['opd_class'],
                'ucode_entry': str(item.get('ucode_entry', 0)),
                'instr_id': item.get('instr_id', 'INSTR_UCODE'),
                'desc_load': '1' if item.get('desc_load', False) else '0',
                'grp3_test_imm': '1' if item.get('grp3_test_imm', False) else '0',
            })
            validate_decode_entry(entry, toml_path)

        # UOP ROM fields (optional for all entries)
        entry['rom_flags'] = item.get('rom_flags', None)
        entry['templates'] = item.get('templates', None)
        entry['uop_ucode_addr'] = item.get('uop_ucode_addr', None)

        entries.append(entry)

    return entries


def validate_decode_entry(entry, path):
    """Validate decode fields of a parsed entry."""
    row = entry['row_num']
    prefix = f"{path}:entry#{row}"

    if entry['op_class'] not in OP_CLASS_MAP:
        raise ValueError(f"{prefix}: unknown op_class '{entry['op_class']}'")
    if entry['alu_op'] not in ALU_OP_MAP:
        raise ValueError(f"{prefix}: unknown alu_op '{entry['alu_op']}'")
    if entry['op_typ'] not in ('BYTE', 'WORD', 'DWORD', 'MODE'):
        raise ValueError(f"{prefix}: unknown op_typ '{entry['op_typ']}'")
    if entry['imm_size'] not in IMM_SIZE_MAP:
        raise ValueError(f"{prefix}: unknown imm_size '{entry['imm_size']}'")
    if entry['next_fetch'] not in NEXT_FETCH_MAP:
        raise ValueError(f"{prefix}: unknown next_fetch '{entry['next_fetch']}'")
    if entry['opd_class'] not in OPD_CLASS_MAP:
        raise ValueError(f"{prefix}: unknown opd_class '{entry['opd_class']}'")


# ---------------------------------------------------------------------------
# Decode ROM VHDL Generation
# ---------------------------------------------------------------------------

def gen_encode_call(entry, is_16bit):
    """Generate a single encode_decode(...) call string."""
    op_typ_map = OP_TYP_MAP_16 if is_16bit else OP_TYP_MAP_32

    has_modrm = f"'{entry['has_modrm']}'"
    has_imm = f"'{entry['has_imm']}'"
    imm_size = IMM_SIZE_MAP[entry['imm_size']]
    op_class = OP_CLASS_MAP[entry['op_class']]
    alu_op = ALU_OP_MAP[entry['alu_op']]
    op_typ = op_typ_map[entry['op_typ']]
    upd_flags = f"'{entry['upd_flags']}'"
    mem_read = f"'{entry['mem_read']}'"
    mem_write = f"'{entry['mem_write']}'"
    next_fetch = NEXT_FETCH_MAP[entry['next_fetch']]
    opd_class = OPD_CLASS_MAP[entry['opd_class']]
    ucode_entry = resolve_ucode_entry(entry['ucode_entry'])
    instr_id = resolve_instr_id(entry['instr_id'])
    desc_load = f"'{entry['desc_load']}'"
    grp3_test_imm = f"'{entry['grp3_test_imm']}'"

    return (f"encode_decode({has_modrm}, {has_imm}, {imm_size}, "
            f"{op_class}, {alu_op},\n"
            f"                                   {op_typ}, {upd_flags}, "
            f"{mem_read}, {mem_write}, {next_fetch}, {opd_class}, "
            f"{ucode_entry},\n"
            f"                                   {instr_id}, {desc_load}, {grp3_test_imm})")


def fmt_addr(addr):
    """Format a ROM address as a VHDL hex literal."""
    return f"16#{addr:02X}#" if addr < 0x100 else f"16#{addr:03X}#"


def gen_init_function(entries, is_16bit, address_map):
    """Generate an init_romXX function body."""
    mode = "16" if is_16bit else "32"
    lines = []
    lines.append(f"    function init_rom{mode} return rom_t is")
    lines.append(f"        variable r : rom_t := (others => encode_illegal);")
    lines.append(f"    begin")

    for entry in entries:
        if entry['is_uop_only']:
            continue
        mnemonic = entry['mnemonic']
        for addr in entry['addrs']:
            if addr in address_map:
                prev = address_map[addr]
                raise ValueError(
                    f"Duplicate ROM address 0x{addr:03X}: "
                    f"'{mnemonic}' (entry {entry['row_num']}) conflicts with "
                    f"'{prev['mnemonic']}' (entry {prev['row_num']})")
            address_map[addr] = entry

            call = gen_encode_call(entry, is_16bit)
            lines.append(f"        -- {mnemonic}")
            lines.append(f"        r({fmt_addr(addr)}) := {call};")

    lines.append(f"        return r;")
    lines.append(f"    end function;")
    return lines


def generate_decode_rom_vhdl(entries, out_path):
    """Generate the complete decode_rom.vhd file."""
    addr_map_16 = {}
    addr_map_32 = {}

    rom16_lines = gen_init_function(entries, True, addr_map_16)
    rom32_lines = gen_init_function(entries, False, addr_map_32)

    lines = []
    lines.append("-- jg86 CPU Decode ROM - Unified 16/32-bit Mode")
    lines.append("-- GENERATED FILE - DO NOT EDIT")
    lines.append("-- Source: rtl/isadata.toml")
    lines.append("-- Generator: tools/gen_isa_rom.py")
    lines.append("-- VHDL-2008")
    lines.append("-- 512 x 43-bit ROM for instruction decoding")
    lines.append("-- Address 0x00-0xFF: one-byte opcodes")
    lines.append("-- Address 0x100-0x1FF: two-byte opcodes (0F xx)")
    lines.append("")
    lines.append("library ieee;")
    lines.append("use ieee.std_logic_1164.all;")
    lines.append("use ieee.numeric_std.all;")
    lines.append("")
    lines.append("use work.pkg_types.all;")
    lines.append("use work.decode_pkg.all;")
    lines.append("")
    lines.append("entity decode_rom is")
    lines.append("    port (")
    lines.append("        clk     : in  std_logic;")
    lines.append("        addr    : in  decode_addr_t;")
    lines.append("        mode_16 : in  std_logic;")
    lines.append("        data    : out decode_entry_t")
    lines.append("    );")
    lines.append("end entity decode_rom;")
    lines.append("")
    lines.append("architecture rtl of decode_rom is")
    lines.append("")
    lines.append("    type rom_t is array (0 to 511) of decode_entry_t;")
    lines.append("")
    lines.extend(rom16_lines)
    lines.append("")
    lines.extend(rom32_lines)
    lines.append("")
    lines.append("    constant ROM16 : rom_t := init_rom16;")
    lines.append("    constant ROM32 : rom_t := init_rom32;")
    lines.append("")
    lines.append("    signal data_r : decode_entry_t := (others => '0');")
    lines.append("")
    lines.append("begin")
    lines.append("")
    lines.append("    process(clk)")
    lines.append("    begin")
    lines.append("        if rising_edge(clk) then")
    lines.append("            if mode_16 = '1' then")
    lines.append("                data_r <= ROM16(to_integer(unsigned(addr)));")
    lines.append("            else")
    lines.append("                data_r <= ROM32(to_integer(unsigned(addr)));")
    lines.append("            end if;")
    lines.append("        end if;")
    lines.append("    end process;")
    lines.append("")
    lines.append("    data <= data_r;")
    lines.append("")
    lines.append("end architecture rtl;")
    lines.append("")

    text = '\n'.join(lines)
    with open(out_path, 'w') as f:
        f.write(text)
    print(f"Generated {out_path} ({len(addr_map_32)} decode entries)")


# ---------------------------------------------------------------------------
# UOP ROM VHDL Generation
# ---------------------------------------------------------------------------

def parse_template_str(s):
    """Parse template string 'AGU T0, MODRM_RM, DISP, 00' into components.

    Returns (opcode_vhdl, dst_vhdl, src1_vhdl, src2_vhdl, flags_str).
    """
    parts = [p.strip().rstrip(',') for p in s.split()]
    if len(parts) != 5:
        raise ValueError(f"Template must have 5 fields (op dst src1 src2 flags): '{s}'")

    op_name, dst_name, src1_name, src2_name, flags = parts

    if op_name not in TMPL_OP_VHDL:
        raise ValueError(f"Unknown template opcode '{op_name}' in '{s}'")
    if dst_name not in TMPL_OPERAND_VHDL:
        raise ValueError(f"Unknown template operand '{dst_name}' in '{s}'")
    if src1_name not in TMPL_OPERAND_VHDL:
        raise ValueError(f"Unknown template operand '{src1_name}' in '{s}'")
    if src2_name not in TMPL_OPERAND_VHDL:
        raise ValueError(f"Unknown template operand '{src2_name}' in '{s}'")
    if flags not in ('00', '01', '10', '11'):
        raise ValueError(f"Template flags must be 00/01/10/11, got '{flags}' in '{s}'")

    return (TMPL_OP_VHDL[op_name], TMPL_OPERAND_VHDL[dst_name],
            TMPL_OPERAND_VHDL[src1_name], TMPL_OPERAND_VHDL[src2_name], flags)


def gen_make_template(tmpl_str, opcode_reg_idx=None):
    """Generate a make_template(...) VHDL call from template string.

    If opcode_reg_idx is set, OPCODE_REG operands are replaced with
    to_unsigned(N, 4) for the literal register value.
    """
    op, dst, src1, src2, flags = parse_template_str(tmpl_str)
    # Replace OP_OPCODE_REG with literal register if expanding a range
    if opcode_reg_idx is not None:
        lit_reg = f'std_logic_vector(to_unsigned({opcode_reg_idx}, 4))'
        if dst == 'OP_OPCODE_REG':
            dst = lit_reg
        if src1 == 'OP_OPCODE_REG':
            src1 = lit_reg
        if src2 == 'OP_OPCODE_REG':
            src2 = lit_reg
    return f'make_template({op}, {dst}, {src1}, {src2}, "{flags}")'


def _has_opcode_reg(templates):
    """Check if any template string contains OPCODE_REG."""
    return any('OPCODE_REG' in t for t in templates)


def gen_uop_rom_entry(entry, addr, opcode_reg_idx=None):
    """Generate VHDL lines for one UOP ROM entry at given address.

    opcode_reg_idx: if set, replaces OPCODE_REG with literal register value.
    """
    templates = entry['templates']
    rom_flags = entry.get('rom_flags', 'NONE') or 'NONE'

    if rom_flags not in ROM_FLAGS_VHDL:
        raise ValueError(f"Unknown rom_flags '{rom_flags}' in entry '{entry['mnemonic']}'")

    count = len(templates)
    if count < 1 or count > 5:
        raise ValueError(f"Template count must be 1-5, got {count} in '{entry['mnemonic']}'")

    # Resolve ucode_addr
    ucode_addr = entry.get('uop_ucode_addr', None)
    if ucode_addr is not None:
        ucode_vhdl = f'std_logic_vector(to_unsigned({ucode_addr}, 11))'
    else:
        ucode_vhdl = "(others => '0')"

    # Build template VHDL calls
    tmpl_calls = []
    for i in range(5):
        if i < count:
            tmpl_calls.append(gen_make_template(templates[i], opcode_reg_idx))
        else:
            tmpl_calls.append('TEMPLATE_NOP')

    lines = []
    lines.append(f"        -- {entry['mnemonic']}")
    lines.append(f"        rom({fmt_addr(addr)}) := make_rom_entry(")
    lines.append(f"            count      => \"{count:03b}\",")
    lines.append(f"            ucode_addr => {ucode_vhdl},")
    for i in range(5):
        comma = ',' if i < 4 else ','
        lines.append(f"            template{i}  => {tmpl_calls[i]}{comma}")
    lines.append(f"            flags      => {ROM_FLAGS_VHDL[rom_flags]}")
    lines.append(f"        );")

    return lines


def generate_uop_rom_vhdl(entries, out_path):
    """Generate the complete uop_rom.vhd file."""
    lines = []
    lines.append("-- jg86 CPU Micro-Operation Translation ROM")
    lines.append("-- GENERATED FILE - DO NOT EDIT")
    lines.append("-- Source: rtl/isadata.toml")
    lines.append("-- Generator: tools/gen_isa_rom.py")
    lines.append("-- 1024 entries x 128 bits")
    lines.append("-- Translates decoded x86 opcodes to µop templates")
    lines.append("-- VHDL-2008")
    lines.append("")
    lines.append("library ieee;")
    lines.append("use ieee.std_logic_1164.all;")
    lines.append("use ieee.numeric_std.all;")
    lines.append("")
    lines.append("use work.pkg_types.all;")
    lines.append("use work.uop_pkg.all;")
    lines.append("use work.uop_rom_pkg.all;")
    lines.append("")
    lines.append("entity uop_rom is")
    lines.append("    port (")
    lines.append("        clk         : in  std_logic;")
    lines.append("")
    lines.append("        -- Read interface (1-cycle latency)")
    lines.append("        rd_addr     : in  std_logic_vector(9 downto 0);")
    lines.append("        rd_data     : out rom_entry_t")
    lines.append("    );")
    lines.append("end entity uop_rom;")
    lines.append("")
    lines.append("architecture rtl of uop_rom is")
    lines.append("")
    lines.append("    -- ROM address map:")
    lines.append("    -- 0x000-0x0FF: 1-byte opcodes (00-FF)")
    lines.append("    -- 0x100-0x1FF: 2-byte 0F-prefix (0F 00 - 0F FF)")
    lines.append("    -- 0x200-0x27F: Group 1-8 dispatch (8 groups x 8 sub-ops x 2 modes)")
    lines.append("    -- 0x280-0x2FF: 3-byte opcodes (0F 38, 0F 3A) - basic set")
    lines.append("    -- 0x300-0x3FF: Reserved for expansion")
    lines.append("")
    lines.append("    type rom_array_t is array(0 to 1023) of rom_entry_t;")
    lines.append("")
    lines.append("    function init_rom return rom_array_t is")
    lines.append("        variable rom : rom_array_t := (others => ROM_ENTRY_NOP);")
    lines.append("    begin")

    # Collect all UOP ROM entries
    uop_addr_map = {}
    entry_count = 0

    for entry in entries:
        if entry['templates'] is None:
            continue  # No UOP ROM entry for this instruction

        addrs = entry['addrs']
        # For range entries with OPCODE_REG, expand to literal register values
        needs_reg_expand = (len(addrs) > 1 and
                            _has_opcode_reg(entry['templates']))

        for addr in addrs:
            if addr in uop_addr_map:
                prev = uop_addr_map[addr]
                raise ValueError(
                    f"Duplicate UOP ROM address 0x{addr:03X}: "
                    f"'{entry['mnemonic']}' conflicts with '{prev['mnemonic']}'")
            uop_addr_map[addr] = entry

            # For microcode entries, set uop_ucode_addr to ROM address if not specified
            eff_entry = dict(entry)
            if (entry['uop_ucode_addr'] is None and
                    entry['templates'] == ["UCODE EAX, EAX, EAX, 11"]):
                eff_entry['uop_ucode_addr'] = addr

            # Compute literal register index for OPCODE_REG expansion
            # Low 3 bits of opcode byte encode the register index
            opcode_reg_idx = (addr & 0x7) if needs_reg_expand else None

            rom_lines = gen_uop_rom_entry(eff_entry, addr, opcode_reg_idx)
            lines.extend(rom_lines)
            entry_count += 1

    lines.append("")
    lines.append("        return rom;")
    lines.append("    end function;")
    lines.append("")
    lines.append("    signal rom_data : rom_array_t := init_rom;")
    lines.append("    signal rd_reg   : rom_entry_t := ROM_ENTRY_NOP;")
    lines.append("")
    lines.append("begin")
    lines.append("")
    lines.append("    -- Synchronous read with 1-cycle latency")
    lines.append("    process(clk)")
    lines.append("    begin")
    lines.append("        if rising_edge(clk) then")
    lines.append("            rd_reg <= rom_data(to_integer(unsigned(rd_addr)));")
    lines.append("        end if;")
    lines.append("    end process;")
    lines.append("")
    lines.append("    rd_data <= rd_reg;")
    lines.append("")
    lines.append("end architecture rtl;")
    lines.append("")

    text = '\n'.join(lines)
    with open(out_path, 'w') as f:
        f.write(text)
    print(f"Generated {out_path} ({entry_count} UOP ROM entries)")


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main():
    if len(sys.argv) < 3:
        print(f"Usage: {sys.argv[0]} <input.toml> <decode_rom.vhd> [uop_rom.vhd]",
              file=sys.stderr)
        sys.exit(1)

    toml_path = sys.argv[1]
    decode_out = sys.argv[2]
    uop_out = sys.argv[3] if len(sys.argv) > 3 else None

    entries = parse_toml(toml_path)

    # Always generate decode ROM
    generate_decode_rom_vhdl(entries, decode_out)

    # Generate UOP ROM if output path given
    if uop_out:
        generate_uop_rom_vhdl(entries, uop_out)


if __name__ == '__main__':
    main()
