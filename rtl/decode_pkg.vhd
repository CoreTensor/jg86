-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Decode ROM Package
-- VHDL-2008
-- Types, constants, and encode functions for decode ROM

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

package decode_pkg is

    ---------------------------------------------------------------------------
    -- Decode ROM Entry Type (43 bits)
    ---------------------------------------------------------------------------
    -- [0]     has_modrm       ModR/M byte follows opcode
    -- [1]     has_imm         Immediate follows ModR/M/disp
    -- [3:2]   imm_size        00=imm8, 01=imm16, 10=imm32, 11=mode-dep
    -- [8:4]   op_class        Operation class (5 bits, determines execution path)
    -- [13:9]  alu_op          ALU operation code
    -- [15:14] op_typ          Operand type: 00=byte, 01=word, 10=dword
    -- [16]    updates_flags   Instruction updates EFLAGS
    -- [17]    mem_read        Memory read required
    -- [18]    mem_write       Memory write required
    -- [22:19] next_fetch      Next fetch action
    -- [29:23] ucode_entry     Microcode entry point (7 bits)
    -- [32:30] opd_class       Operand class (3 bits)
    -- [40:33] instr_id        Canonical instruction ID (8 bits)
    -- [41]    desc_load       Force DWORD for descriptor table reads
    -- [42]    grp3_test_imm

    subtype decode_entry_t is std_logic_vector(42 downto 0);

    -- Decode ROM address: 9 bits (opcode or 0x100 + 2nd byte for 0F xx)
    subtype decode_addr_t is std_logic_vector(8 downto 0);

    ---------------------------------------------------------------------------
    -- Decode Entry Field Positions
    ---------------------------------------------------------------------------
    constant DEC_HAS_MODRM     : natural := 0;
    constant DEC_HAS_IMM       : natural := 1;
    constant DEC_IMM_SIZE_LO   : natural := 2;
    constant DEC_IMM_SIZE_HI   : natural := 3;
    constant DEC_OP_CLASS_LO   : natural := 4;
    constant DEC_OP_CLASS_HI   : natural := 8;
    constant DEC_ALU_OP_LO     : natural := 9;
    constant DEC_ALU_OP_HI     : natural := 13;
    constant DEC_OP_TYP_LO     : natural := 14;   -- Operand type (2 bits)
    constant DEC_OP_TYP_HI     : natural := 15;
    constant DEC_UPD_FLAGS     : natural := 16;
    constant DEC_MEM_READ      : natural := 17;
    constant DEC_MEM_WRITE     : natural := 18;
    constant DEC_NEXT_FETCH_LO : natural := 19;
    constant DEC_NEXT_FETCH_HI : natural := 22;
    constant DEC_UCODE_LO      : natural := 23;   -- Microcode entry / instruction ID (7 bits)
    constant DEC_UCODE_HI      : natural := 29;
    constant DEC_OPD_CLASS_LO  : natural := 30;   -- Operand class (3 bits)
    constant DEC_OPD_CLASS_HI  : natural := 32;
    constant DEC_INSTR_ID_LO   : natural := 33;   -- Canonical instruction ID (8 bits)
    constant DEC_INSTR_ID_HI   : natural := 40;
    constant DEC_DESC_LOAD     : natural := 41;    -- Force DWORD for descriptor loads
    constant DEC_GRP3_TEST_IMM : natural := 42;    -- GRP3 TEST has conditional immediate

    -- Derived constants for field widths
    constant DEC_UCODE_WIDTH   : natural := DEC_UCODE_HI - DEC_UCODE_LO + 1;  -- 7 bits
    constant DEC_UCODE_MAX     : natural := 2**DEC_UCODE_WIDTH - 1;           -- 127

    ---------------------------------------------------------------------------
    -- Operation Classes (5 bits)
    ---------------------------------------------------------------------------
    constant OP_ALU_REG    : std_logic_vector(4 downto 0) := "00000";  -- ALU reg-reg
    constant OP_ALU_IMM    : std_logic_vector(4 downto 0) := "00001";  -- ALU reg-imm
    constant OP_ALU_MEM    : std_logic_vector(4 downto 0) := "00010";  -- ALU with memory operand
    constant OP_BRANCH     : std_logic_vector(4 downto 0) := "00011";  -- Branch/jump
    constant OP_STACK_PUSH : std_logic_vector(4 downto 0) := "00100";  -- PUSH
    constant OP_STACK_POP  : std_logic_vector(4 downto 0) := "00101";  -- POP
    constant OP_CALL       : std_logic_vector(4 downto 0) := "00110";  -- CALL
    constant OP_RET        : std_logic_vector(4 downto 0) := "00111";  -- RET
    constant OP_MOV_SEG    : std_logic_vector(4 downto 0) := "01000";  -- MOV to/from seg
    constant OP_MOV_CR     : std_logic_vector(4 downto 0) := "01001";  -- MOV to/from CR
    constant OP_UCODE      : std_logic_vector(4 downto 0) := "01010";  -- Microcode sequence
    constant OP_GROUP1     : std_logic_vector(4 downto 0) := "01011";  -- Group 1 (81/83)
    constant OP_GROUP2     : std_logic_vector(4 downto 0) := "01100";  -- Group 2 (C1/D1 shifts)
    constant OP_GROUP3     : std_logic_vector(4 downto 0) := "01101";  -- Group 3 (F7)
    constant OP_GROUP5     : std_logic_vector(4 downto 0) := "01110";  -- Group 5 (FF)
    constant OP_ILLEGAL    : std_logic_vector(4 downto 0) := "11111";  -- Illegal opcode

    ---------------------------------------------------------------------------
    -- Operand Classes (3 bits) - how to resolve abstract slots to real regs
    ---------------------------------------------------------------------------
    -- These tell the sequencer how to interpret SLOT_OP1/OP2 based on ModR/M
    subtype operand_class_t is std_logic_vector(2 downto 0);

    constant OPC_NONE      : operand_class_t := "000";  -- No operands (NOP, HLT)
    constant OPC_REG_RM    : operand_class_t := "001";  -- dst=modrm_reg, src=modrm_rm (e.g. ADD r32,r/m32)
    constant OPC_RM_REG    : operand_class_t := "010";  -- dst=modrm_rm, src=modrm_reg (e.g. ADD r/m32,r32)
    constant OPC_ACC_IMM   : operand_class_t := "011";  -- dst=EAX/AL, src=imm (e.g. ADD EAX,imm32)
    constant OPC_RM_IMM    : operand_class_t := "100";  -- dst=modrm_rm, src=imm (e.g. Group1 r/m,imm)
    constant OPC_REG_ONLY  : operand_class_t := "101";  -- dst=opcode[2:0] (e.g. INC r32, MOV r32,imm32)
    constant OPC_IMPLICIT  : operand_class_t := "110";  -- Implicit operands (PUSH/POP use ESP)
    constant OPC_SPECIAL   : operand_class_t := "111";  -- Special: seg/CR moves, LGDT, etc.

    ---------------------------------------------------------------------------
    -- Abstract Operand Slots (3 bits) - used in microcode src_a/src_b/dst
    ---------------------------------------------------------------------------
    -- The sequencer resolves these to actual register addresses at runtime
    subtype slot_t is std_logic_vector(2 downto 0);

    constant SLOT_OP1      : slot_t := "000";  -- Operand 1 (resolved by operand_class + ModR/M)
    constant SLOT_OP2      : slot_t := "001";  -- Operand 2 (resolved by operand_class + ModR/M)
    constant SLOT_IMM      : slot_t := "010";  -- Immediate value
    constant SLOT_MEM      : slot_t := "011";  -- Memory data register
    constant SLOT_T0       : slot_t := "100";  -- Microcode temp register t0 (dword-only)
    constant SLOT_ESP      : slot_t := "101";  -- Stack pointer (ESP)
    constant SLOT_T1       : slot_t := "110";  -- Microcode temp register t1 (dword-only)
    constant SLOT_ZERO     : slot_t := "111";  -- Constant 0 (reserved for future t2/t3)

    ---------------------------------------------------------------------------
    -- Next Fetch Actions (4 bits)
    ---------------------------------------------------------------------------
    constant NF_EXECUTE    : std_logic_vector(3 downto 0) := "0000";  -- Go to S_EXECUTE
    constant NF_MODRM      : std_logic_vector(3 downto 0) := "0001";  -- Fetch ModR/M
    constant NF_IMM8       : std_logic_vector(3 downto 0) := "0010";  -- Fetch imm8
    constant NF_IMM16      : std_logic_vector(3 downto 0) := "0011";  -- Fetch imm16
    constant NF_IMM32      : std_logic_vector(3 downto 0) := "0100";  -- Fetch imm32
    constant NF_IMM_MODE   : std_logic_vector(3 downto 0) := "0101";  -- Fetch imm16/32 (mode-dep)
    constant NF_REL8       : std_logic_vector(3 downto 0) := "0110";  -- Fetch rel8
    constant NF_REL16      : std_logic_vector(3 downto 0) := "0111";  -- Fetch rel16
    constant NF_REL32      : std_logic_vector(3 downto 0) := "1000";  -- Fetch rel32
    constant NF_REL_MODE   : std_logic_vector(3 downto 0) := "1001";  -- Fetch rel16/32 (mode-dep)
    constant NF_STACK_PUSH : std_logic_vector(3 downto 0) := "1010";  -- Stack push
    constant NF_STACK_POP  : std_logic_vector(3 downto 0) := "1011";  -- Stack pop
    constant NF_TWOBYTE    : std_logic_vector(3 downto 0) := "1100";  -- Two-byte opcode (0F prefix)
    constant NF_HALT       : std_logic_vector(3 downto 0) := "1101";  -- HLT instruction
    constant NF_PREFIX     : std_logic_vector(3 downto 0) := "1110";  -- Prefix byte (handled in sequencer)
    constant NF_RESERVED   : std_logic_vector(3 downto 0) := "1111";  -- Reserved

    ---------------------------------------------------------------------------
    -- Immediate Sizes (2 bits)
    ---------------------------------------------------------------------------
    constant IMM_8         : std_logic_vector(1 downto 0) := "00";
    constant IMM_16        : std_logic_vector(1 downto 0) := "01";
    constant IMM_32        : std_logic_vector(1 downto 0) := "10";
    constant IMM_MODE      : std_logic_vector(1 downto 0) := "11";  -- Mode-dependent

    ---------------------------------------------------------------------------
    -- Operand Type (2 bits) - determines operand size for ALU and writeback
    ---------------------------------------------------------------------------
    -- The ROM already knows the effective operand size (decode16 vs decode32).
    -- This encodes it directly so executor doesn't need to recompute.
    constant OP_TYP_BYTE   : std_logic_vector(1 downto 0) := "00";  -- 8-bit
    constant OP_TYP_WORD   : std_logic_vector(1 downto 0) := "01";  -- 16-bit
    constant OP_TYP_DWORD  : std_logic_vector(1 downto 0) := "10";  -- 32-bit

    ---------------------------------------------------------------------------
    -- Segment Encoding in ucode_entry field (for PUSH/POP seg)
    ---------------------------------------------------------------------------
    -- ucode_entry[2:0] = segment register (SEG_ES, SEG_CS, etc.)
    -- ucode_entry[3]   = is_pop (0 = push, 1 = pop)

    ---------------------------------------------------------------------------
    -- MOV CR/DR ucode_entry encoding
    ---------------------------------------------------------------------------
    -- ucode_entry[4] = is_mov_to_cr (MOV CRn, r32)
    -- ucode_entry[5] = is_mov_from_cr (MOV r32, CRn)
    constant UCODE_MOV_TO_CR   : natural := 16#10#;  -- bit 4 set
    constant UCODE_MOV_FROM_CR : natural := 16#20#;  -- bit 5 set
    -- MOV DRn encoding (not used by decoder, just for consistency)
    constant UCODE_MOV_TO_DR   : natural := 16#30#;  -- bits 4+5 set
    constant UCODE_MOV_FROM_DR : natural := 16#40#;  -- bit 6 set

    ---------------------------------------------------------------------------
    -- Canonical Instruction ID Type (8 bits)
    ---------------------------------------------------------------------------
    -- The decoder normalizes x86 opcodes into canonical instruction IDs.
    -- The executor dispatches on these IDs, never seeing raw opcodes.
    subtype instr_id_t is std_logic_vector(7 downto 0);

    -- Canonical instruction IDs (decoder output, executor input)
    constant INSTR_NOP        : instr_id_t := x"00";
    constant INSTR_HLT        : instr_id_t := x"01";
    constant INSTR_JCC        : instr_id_t := x"02";  -- All conditional jumps
    constant INSTR_JMP        : instr_id_t := x"03";  -- Unconditional near jump
    constant INSTR_CALL       : instr_id_t := x"04";  -- Near CALL
    constant INSTR_RET        : instr_id_t := x"05";
    constant INSTR_FAR_JMP    : instr_id_t := x"06";
    constant INSTR_FAR_CALL   : instr_id_t := x"07";
    constant INSTR_MOV_CR_RD  : instr_id_t := x"08";  -- MOV r32, CRn
    constant INSTR_MOV_CR_WR  : instr_id_t := x"09";  -- MOV CRn, r32
    constant INSTR_ALU        : instr_id_t := x"0A";  -- Generic ALU (alu_op specifies)
    constant INSTR_SHIFT_IMM  : instr_id_t := x"0B";  -- Shift by immediate
    constant INSTR_SHIFT_CL   : instr_id_t := x"0C";  -- Shift by CL
    constant INSTR_PUSH       : instr_id_t := x"0D";
    constant INSTR_POP        : instr_id_t := x"0E";
    constant INSTR_LGDT       : instr_id_t := x"0F";
    constant INSTR_LIDT       : instr_id_t := x"10";
    constant INSTR_MOV        : instr_id_t := x"11";  -- MOV (non-ALU)
    constant INSTR_IRET       : instr_id_t := x"12";
    constant INSTR_RETF       : instr_id_t := x"13";  -- Far return
    constant INSTR_INT        : instr_id_t := x"14";  -- INT imm8 / INT3 / INTO
    constant INSTR_LOOP       : instr_id_t := x"15";  -- LOOP (E2)
    constant INSTR_LOOPE      : instr_id_t := x"54";  -- LOOPE/LOOPZ (E1)
    constant INSTR_LOOPNE     : instr_id_t := x"55";  -- LOOPNE/LOOPNZ (E0)
    constant INSTR_JCXZ       : instr_id_t := x"16";  -- JCXZ/JECXZ
    constant INSTR_IN         : instr_id_t := x"17";  -- IN port
    constant INSTR_OUT        : instr_id_t := x"18";  -- OUT port
    constant INSTR_RDTSC      : instr_id_t := x"56";  -- RDTSC
    constant INSTR_STOS       : instr_id_t := x"80";  -- STOSB/STOSD (0xAA/0xAB)
    constant INSTR_LODS       : instr_id_t := x"81";  -- LODSB/LODSD (0xAC/0xAD)
    constant INSTR_MOVS       : instr_id_t := x"82";  -- MOVSB/MOVSD (0xA4/0xA5)
    constant INSTR_SCAS       : instr_id_t := x"83";  -- SCASB/SCASD (0xAE/0xAF)
    constant INSTR_CMPS       : instr_id_t := x"84";  -- CMPSB/CMPSD (0xA6/0xA7)
    constant INSTR_XLAT       : instr_id_t := x"1A";
    constant INSTR_LEA        : instr_id_t := x"1B";
    constant INSTR_XCHG       : instr_id_t := x"1C";
    constant INSTR_CBW        : instr_id_t := x"1D";  -- CBW/CWDE
    constant INSTR_CWD        : instr_id_t := x"1E";  -- CWD/CDQ
    constant INSTR_PUSHF      : instr_id_t := x"1F";
    constant INSTR_POPF       : instr_id_t := x"20";
    constant INSTR_SAHF       : instr_id_t := x"21";
    constant INSTR_LAHF       : instr_id_t := x"22";
    constant INSTR_FLAG_OP    : instr_id_t := x"23";  -- CLC/STC/CMC/CLI/STI/CLD/STD
    constant INSTR_ENTER      : instr_id_t := x"24";
    constant INSTR_LEAVE      : instr_id_t := x"25";
    constant INSTR_MOV_SEG    : instr_id_t := x"26";  -- MOV to/from segment
    constant INSTR_TEST       : instr_id_t := x"27";
    constant INSTR_UCODE      : instr_id_t := x"28";  -- Dispatch to microcode ROM
    constant INSTR_FPU        : instr_id_t := x"29";  -- FPU instruction
    constant INSTR_FWAIT      : instr_id_t := x"2A";
    constant INSTR_CPUID      : instr_id_t := x"2B";
    constant INSTR_CLTS       : instr_id_t := x"35";
    constant INSTR_INVD       : instr_id_t := x"36";
    constant INSTR_WBINVD     : instr_id_t := x"37";  -- WBINVD (0F 09)
    constant INSTR_MFENCE     : instr_id_t := x"38";  -- MFENCE (0F AE /6)
    constant INSTR_SFENCE     : instr_id_t := x"39";  -- SFENCE (0F AE /7 with mod=11)
    constant INSTR_LFENCE     : instr_id_t := x"3A";  -- LFENCE (0F AE /5 with mod=11)
    constant INSTR_CLFLUSH    : instr_id_t := x"3B";  -- CLFLUSH (0F AE /7 with mod!=11)
    constant INSTR_RDMSR      : instr_id_t := x"3C";  -- RDMSR (0F 32)
    constant INSTR_WRMSR      : instr_id_t := x"3D";  -- WRMSR (0F 30)
    constant INSTR_FSTSW      : instr_id_t := x"3E";  -- FNSTSW AX (DF E0)
    constant INSTR_PUSH_SEG   : instr_id_t := x"3F";  -- PUSH seg (06/0E/16/1E) - executor
    constant INSTR_POP_SEG    : instr_id_t := x"40";  -- POP seg (07/17/1F) - executor
    constant INSTR_POP_MEM    : instr_id_t := x"41";  -- POP r/m memory (8F) - executor
    constant INSTR_MOV_IMM    : instr_id_t := x"42";  -- MOV r/m, imm (C6/C7)
    constant INSTR_SYSENTER   : instr_id_t := x"62";  -- SYSENTER (0F 34)
    constant INSTR_SYSEXIT    : instr_id_t := x"63";  -- SYSEXIT (0F 35)
    constant INSTR_GROUP1     : instr_id_t := x"64";  -- Group 1 ALU (80-83)
    constant INSTR_GROUP6     : instr_id_t := x"2C";  -- 0F 00 group
    constant INSTR_GROUP7     : instr_id_t := x"2D";  -- 0F 01 group
    constant INSTR_MOVZX      : instr_id_t := x"2E";
    constant INSTR_MOVSX      : instr_id_t := x"2F";
    constant INSTR_SHLD_I     : instr_id_t := x"30";  -- SHLD r/m, r, imm8
    constant INSTR_SHLD_C     : instr_id_t := x"31";  -- SHLD r/m, r, CL
    constant INSTR_SHRD_I     : instr_id_t := x"32";  -- SHRD r/m, r, imm8
    constant INSTR_SHRD_C     : instr_id_t := x"33";  -- SHRD r/m, r, CL
    constant INSTR_BOUND      : instr_id_t := x"34";  -- BOUND r, m
    constant INSTR_BSF_ID     : instr_id_t := x"50";  -- BSF r, r/m
    constant INSTR_BSR_ID     : instr_id_t := x"51";  -- BSR r, r/m
    constant INSTR_BT_ID      : instr_id_t := x"5D";  -- BT r/m, r
    constant INSTR_BTS_ID     : instr_id_t := x"5E";  -- BTS r/m, r
    constant INSTR_BTR_ID     : instr_id_t := x"5F";  -- BTR r/m, r
    constant INSTR_BTC_ID     : instr_id_t := x"60";  -- BTC r/m, r
    constant INSTR_BT_IMM_ID  : instr_id_t := x"61";  -- BT/BTS/BTR/BTC r/m, imm8
    constant INSTR_MOV_MOFFS  : instr_id_t := x"57";  -- MOV AL/EAX, moffs or MOV moffs, AL/EAX
    constant INSTR_PUSHA      : instr_id_t := x"58";  -- PUSHA/PUSHAD (0x60)
    constant INSTR_POPA       : instr_id_t := x"59";  -- POPA/POPAD (0x61)
    constant INSTR_IMUL2_ID   : instr_id_t := x"5A";  -- IMUL r, r/m (0F AF)
    constant INSTR_MOV_DR_RD  : instr_id_t := x"5B";  -- MOV r32, DRn (0F 21)
    constant INSTR_MOV_DR_WR  : instr_id_t := x"5C";  -- MOV DRn, r32 (0F 23)
    -- BCD arithmetic instructions (0x27, 0x2F, 0x37, 0x3F, 0xD4, 0xD5)
    constant INSTR_DAA        : instr_id_t := x"75";  -- DAA: Decimal Adjust AL after Addition
    constant INSTR_DAS        : instr_id_t := x"76";  -- DAS: Decimal Adjust AL after Subtraction
    constant INSTR_AAA        : instr_id_t := x"77";  -- AAA: ASCII Adjust AL after Addition
    constant INSTR_AAS        : instr_id_t := x"78";  -- AAS: ASCII Adjust AL after Subtraction
    constant INSTR_AAM        : instr_id_t := x"79";  -- AAM: ASCII Adjust AX after Multiplication
    constant INSTR_AAD        : instr_id_t := x"7A";  -- AAD: ASCII Adjust AX before Division
    constant INSTR_SALC       : instr_id_t := x"6A";  -- SALC: Set AL from Carry (undocumented 0xD6)
    constant INSTR_CMPXCHG_ID : instr_id_t := x"6B";  -- CMPXCHG r/m, r (0F B0/B1)
    constant INSTR_XADD_ID    : instr_id_t := x"6C";  -- XADD r/m, r (0F C0/C1)
    constant INSTR_CMPXCHG8B_ID : instr_id_t := x"70";  -- CMPXCHG8B m64 (0F C7 /1)
    constant INSTR_INS        : instr_id_t := x"6D";  -- INS (0x6C-0x6D)
    constant INSTR_OUTS       : instr_id_t := x"6E";  -- OUTS (0x6E-0x6F)
    constant INSTR_LXS        : instr_id_t := x"71";  -- LDS/LES/LFS/LGS/LSS
    constant INSTR_RDPMC      : instr_id_t := x"6F";  -- RDPMC (0F 33)
    constant INSTR_LAR_ID     : instr_id_t := x"72";  -- LAR r, r/m (0F 02)
    constant INSTR_LSL_ID     : instr_id_t := x"73";  -- LSL r, r/m (0F 03)
    constant INSTR_ARPL_ID    : instr_id_t := x"74";  -- ARPL r/m16, r16 (0x63)
    constant INSTR_GRP3_TEST  : instr_id_t := x"7C";  -- Group 3 TEST r/m, imm (F6/F7 /0)
    constant INSTR_GRP3_NOT   : instr_id_t := x"7D";  -- Group 3 NOT r/m (F6/F7 /2)
    constant INSTR_GRP3_NEG   : instr_id_t := x"7E";  -- Group 3 NEG r/m (F6/F7 /3)
    constant INSTR_GROUP5     : instr_id_t := x"7B";  -- Group 5 INC/DEC (FE/FF /0,/1)
    constant INSTR_ILLEGAL    : instr_id_t := x"FF";

    ---------------------------------------------------------------------------
    -- Instruction ID Constants (for FSM-handled instructions)
    ---------------------------------------------------------------------------
    -- These IDs are stored in ucode_entry field to identify instructions
    -- that need special FSM handling. Using upper half of 7-bit range (64-127)
    -- to avoid conflicts with microcode entry points and segment encodings.

    -- 3-operand IMUL (0x69, 0x6B)
    constant INSTR_IMUL3_IMM32 : natural := 64;   -- IMUL r, r/m, imm32
    constant INSTR_IMUL3_IMM8  : natural := 65;   -- IMUL r, r/m, imm8

    -- Double-precision shifts (0F A4, 0F A5, 0F AC, 0F AD)
    constant INSTR_SHLD_IMM    : natural := 66;   -- SHLD r/m, r, imm8
    constant INSTR_SHLD_CL     : natural := 67;   -- SHLD r/m, r, CL
    constant INSTR_SHRD_IMM    : natural := 68;   -- SHRD r/m, r, imm8
    constant INSTR_SHRD_CL     : natural := 69;   -- SHRD r/m, r, CL

    -- Conditional move (0F 40-4F), condition from opcode2[3:0]
    constant INSTR_CMOV        : instr_id_t := x"46";

    -- Set byte on condition (0F 90-9F), condition from opcode2[3:0]
    constant INSTR_SETCC       : instr_id_t := x"47";

    -- Bit test instructions (0F A3, 0F AB, 0F B3, 0F BB, 0F BA)
    constant INSTR_BT          : natural := 72;   -- BT r/m, r
    constant INSTR_BTS         : natural := 73;   -- BTS r/m, r
    constant INSTR_BTR         : natural := 74;   -- BTR r/m, r
    constant INSTR_BTC         : natural := 75;   -- BTC r/m, r
    constant INSTR_BT_IMM      : natural := 76;   -- BT/BTS/BTR/BTC r/m, imm8

    -- Bit scan instructions (0F BC, 0F BD)
    constant INSTR_BSF         : natural := 77;   -- BSF r, r/m
    constant INSTR_BSR         : natural := 78;   -- BSR r, r/m

    -- Atomic read-modify-write instructions
    constant INSTR_CMPXCHG     : natural := 107;  -- CMPXCHG r/m, r (0F B0/B1)
    constant INSTR_XADD        : natural := 108;  -- XADD r/m, r (0F C0/C1)
    constant INSTR_CMPXCHG8B   : natural := 112;  -- CMPXCHG8B m64 (0F C7 /1)

    -- System/Descriptor instructions (0F 02, 0F 03, 0x63)
    constant INSTR_LAR         : natural := 109;  -- LAR r, r/m (0F 02)
    constant INSTR_LSL         : natural := 110;  -- LSL r, r/m (0F 03)
    constant INSTR_ARPL        : natural := 111;  -- ARPL r/m16, r16 (0x63)

    -- Byte swap (0F C8-CF), register from opcode2[2:0]
    constant INSTR_BSWAP       : instr_id_t := x"4F";

    -- Group 6 (0F 00): SLDT/STR/LLDT/LTR/VERR/VERW
    -- Instruction ID = INSTR_GRP6_BASE + modrm_reg
    constant INSTR_GRP6_BASE   : natural := 80;
    constant INSTR_SLDT        : natural := 80;   -- /0
    constant INSTR_STR         : natural := 81;   -- /1
    constant INSTR_LLDT        : natural := 82;   -- /2
    constant INSTR_LTR         : natural := 83;   -- /3
    constant INSTR_VERR        : natural := 84;   -- /4
    constant INSTR_VERW        : natural := 85;   -- /5

    -- Group 7 (0F 01): SGDT/SIDT/LGDT/LIDT/SMSW/LMSW/INVLPG
    -- Instruction ID = INSTR_GRP7_BASE + modrm_reg
    -- Note: LGDT and LIDT now have canonical instr_id constants (above)
    constant INSTR_GRP7_BASE   : natural := 88;
    constant INSTR_SGDT        : natural := 88;   -- /0
    constant INSTR_SIDT        : natural := 89;   -- /1
    -- LGDT = 90 (/2) - use INSTR_GRP7_BASE + 2
    -- LIDT = 91 (/3) - use INSTR_GRP7_BASE + 3
    constant INSTR_SMSW        : natural := 92;   -- /4
    constant INSTR_LMSW        : natural := 94;   -- /6
    constant INSTR_INVLPG      : natural := 95;   -- /7

    ---------------------------------------------------------------------------
    -- x86 Opcode Constants (one-byte opcodes)
    ---------------------------------------------------------------------------
    -- ADD group (0x00-0x05)
    constant OP_ADD_RM8_R8    : natural := 16#00#;
    constant OP_ADD_RM32_R32  : natural := 16#01#;
    constant OP_ADD_R8_RM8    : natural := 16#02#;
    constant OP_ADD_R32_RM32  : natural := 16#03#;
    constant OP_ADD_AL_IMM8   : natural := 16#04#;
    constant OP_ADD_EAX_IMM32 : natural := 16#05#;
    constant OP_PUSH_ES       : natural := 16#06#;
    constant OP_POP_ES        : natural := 16#07#;

    -- OR group (0x08-0x0D)
    constant OP_OR_RM8_R8     : natural := 16#08#;
    constant OP_OR_RM32_R32   : natural := 16#09#;
    constant OP_OR_R8_RM8     : natural := 16#0A#;
    constant OP_OR_R32_RM32   : natural := 16#0B#;
    constant OP_OR_AL_IMM8    : natural := 16#0C#;
    constant OP_OR_EAX_IMM32  : natural := 16#0D#;
    constant OP_PUSH_CS       : natural := 16#0E#;
    constant OP_TWOBYTE       : natural := 16#0F#;

    -- ADC group (0x10-0x15)
    constant OP_ADC_RM8_R8    : natural := 16#10#;
    constant OP_ADC_RM32_R32  : natural := 16#11#;
    constant OP_ADC_R8_RM8    : natural := 16#12#;
    constant OP_ADC_R32_RM32  : natural := 16#13#;
    constant OP_ADC_AL_IMM8   : natural := 16#14#;
    constant OP_ADC_EAX_IMM32 : natural := 16#15#;
    constant OP_PUSH_SS       : natural := 16#16#;
    constant OP_POP_SS        : natural := 16#17#;

    -- SBB group (0x18-0x1D)
    constant OP_SBB_RM8_R8    : natural := 16#18#;
    constant OP_SBB_RM32_R32  : natural := 16#19#;
    constant OP_SBB_R8_RM8    : natural := 16#1A#;
    constant OP_SBB_R32_RM32  : natural := 16#1B#;
    constant OP_SBB_AL_IMM8   : natural := 16#1C#;
    constant OP_SBB_EAX_IMM32 : natural := 16#1D#;
    constant OP_PUSH_DS       : natural := 16#1E#;
    constant OP_POP_DS        : natural := 16#1F#;

    -- AND group (0x20-0x25)
    constant OP_AND_RM8_R8    : natural := 16#20#;
    constant OP_AND_RM32_R32  : natural := 16#21#;
    constant OP_AND_R8_RM8    : natural := 16#22#;
    constant OP_AND_R32_RM32  : natural := 16#23#;
    constant OP_AND_AL_IMM8   : natural := 16#24#;
    constant OP_AND_EAX_IMM32 : natural := 16#25#;
    -- 0x26 = ES segment override (handled as prefix)
    constant OP_DAA           : natural := 16#27#;  -- DAA: Decimal Adjust AL after Addition

    -- SUB group (0x28-0x2D)
    constant OP_SUB_RM8_R8    : natural := 16#28#;
    constant OP_SUB_RM32_R32  : natural := 16#29#;
    constant OP_SUB_R8_RM8    : natural := 16#2A#;
    constant OP_SUB_R32_RM32  : natural := 16#2B#;
    constant OP_SUB_AL_IMM8   : natural := 16#2C#;
    constant OP_SUB_EAX_IMM32 : natural := 16#2D#;
    -- 0x2E = CS segment override (handled as prefix)
    constant OP_DAS           : natural := 16#2F#;  -- DAS: Decimal Adjust AL after Subtraction

    -- XOR group (0x30-0x35)
    constant OP_XOR_RM8_R8    : natural := 16#30#;
    constant OP_XOR_RM32_R32  : natural := 16#31#;
    constant OP_XOR_R8_RM8    : natural := 16#32#;
    constant OP_XOR_R32_RM32  : natural := 16#33#;
    constant OP_XOR_AL_IMM8   : natural := 16#34#;
    constant OP_XOR_EAX_IMM32 : natural := 16#35#;
    -- 0x36 = SS segment override (handled as prefix)
    constant OP_AAA           : natural := 16#37#;  -- AAA: ASCII Adjust AL after Addition

    -- CMP group (0x38-0x3D)
    constant OP_CMP_RM8_R8    : natural := 16#38#;
    constant OP_CMP_RM32_R32  : natural := 16#39#;
    constant OP_CMP_R8_RM8    : natural := 16#3A#;
    constant OP_CMP_R32_RM32  : natural := 16#3B#;
    constant OP_CMP_AL_IMM8   : natural := 16#3C#;
    constant OP_CMP_EAX_IMM32 : natural := 16#3D#;
    -- 0x3E = DS segment override (handled as prefix)
    constant OP_AAS           : natural := 16#3F#;  -- AAS: ASCII Adjust AL after Subtraction

    -- INC/DEC r32 (0x40-0x4F)
    constant OP_INC_EAX       : natural := 16#40#;
    constant OP_INC_ECX       : natural := 16#41#;
    constant OP_INC_EDX       : natural := 16#42#;
    constant OP_INC_EBX       : natural := 16#43#;
    constant OP_INC_ESP       : natural := 16#44#;
    constant OP_INC_EBP       : natural := 16#45#;
    constant OP_INC_ESI       : natural := 16#46#;
    constant OP_INC_EDI       : natural := 16#47#;
    constant OP_DEC_EAX       : natural := 16#48#;
    constant OP_DEC_ECX       : natural := 16#49#;
    constant OP_DEC_EDX       : natural := 16#4A#;
    constant OP_DEC_EBX       : natural := 16#4B#;
    constant OP_DEC_ESP       : natural := 16#4C#;
    constant OP_DEC_EBP       : natural := 16#4D#;
    constant OP_DEC_ESI       : natural := 16#4E#;
    constant OP_DEC_EDI       : natural := 16#4F#;

    -- PUSH/POP r32 (0x50-0x5F)
    constant OP_PUSH_EAX      : natural := 16#50#;
    constant OP_PUSH_ECX      : natural := 16#51#;
    constant OP_PUSH_EDX      : natural := 16#52#;
    constant OP_PUSH_EBX      : natural := 16#53#;
    constant OP_PUSH_ESP      : natural := 16#54#;
    constant OP_PUSH_EBP      : natural := 16#55#;
    constant OP_PUSH_ESI      : natural := 16#56#;
    constant OP_PUSH_EDI      : natural := 16#57#;
    constant OP_POP_EAX       : natural := 16#58#;
    constant OP_POP_ECX       : natural := 16#59#;
    constant OP_POP_EDX       : natural := 16#5A#;
    constant OP_POP_EBX       : natural := 16#5B#;
    constant OP_POP_ESP       : natural := 16#5C#;
    constant OP_POP_EBP       : natural := 16#5D#;
    constant OP_POP_ESI       : natural := 16#5E#;
    constant OP_POP_EDI       : natural := 16#5F#;

    -- PUSHA/POPA (0x60-0x61)
    constant OP_PUSHA         : natural := 16#60#;  -- PUSHA/PUSHAD
    constant OP_POPA          : natural := 16#61#;  -- POPA/POPAD

    -- BOUND (0x62)
    constant OP_BOUND         : natural := 16#62#;

    -- ARPL (0x63)
    constant OP_ARPL          : natural := 16#63#;

    -- PUSH imm (0x68, 0x6A)
    constant OP_PUSH_IMM32    : natural := 16#68#;
    constant OP_PUSH_IMM8     : natural := 16#6A#;

    -- IMUL r, r/m, imm (0x69, 0x6B) - 3-operand multiply
    constant OP_IMUL_R_RM_IMM32 : natural := 16#69#;  -- IMUL r16/32, r/m16/32, imm16/32
    constant OP_IMUL_R_RM_IMM8  : natural := 16#6B#;  -- IMUL r16/32, r/m16/32, imm8 (sign-extended)

    -- Group 1 (0x80-0x83)
    constant OP_GROUP1_RM8_IMM8   : natural := 16#80#;
    constant OP_GROUP1_RM32_IMM32 : natural := 16#81#;
    constant OP_GROUP1_RM32_IMM8  : natural := 16#83#;

    -- TEST/XCHG (0x84-0x87)
    constant OP_TEST_RM8_R8   : natural := 16#84#;
    constant OP_TEST_RM32_R32 : natural := 16#85#;
    constant OP_XCHG_RM8_R8   : natural := 16#86#;
    constant OP_XCHG_RM32_R32 : natural := 16#87#;

    -- MOV with ModR/M (0x88-0x8B)
    constant OP_MOV_RM8_R8    : natural := 16#88#;
    constant OP_MOV_RM32_R32  : natural := 16#89#;
    constant OP_MOV_R8_RM8    : natural := 16#8A#;
    constant OP_MOV_R32_RM32  : natural := 16#8B#;

    -- Segment MOV, LEA (0x8C-0x8E)
    constant OP_MOV_RM16_SREG : natural := 16#8C#;
    constant OP_LEA           : natural := 16#8D#;
    constant OP_MOV_SREG_RM16 : natural := 16#8E#;

    -- POP r/m16/32 (0x8F) - Group 1a (only modrm.reg=0 is valid)
    constant OP_POP_RM        : natural := 16#8F#;

    -- NOP and XCHG EAX (0x90-0x97)
    constant OP_NOP           : natural := 16#90#;
    constant OP_XCHG_EAX_ECX  : natural := 16#91#;
    constant OP_XCHG_EAX_EDX  : natural := 16#92#;
    constant OP_XCHG_EAX_EBX  : natural := 16#93#;
    constant OP_XCHG_EAX_ESP  : natural := 16#94#;
    constant OP_XCHG_EAX_EBP  : natural := 16#95#;
    constant OP_XCHG_EAX_ESI  : natural := 16#96#;
    constant OP_XCHG_EAX_EDI  : natural := 16#97#;

    -- TEST AL/EAX (0xA8-0xA9)
    constant OP_TEST_AL_IMM8  : natural := 16#A8#;
    constant OP_TEST_EAX_IMM32: natural := 16#A9#;

    -- MOV r8, imm8 (0xB0-0xB7)
    constant OP_MOV_AL_IMM8   : natural := 16#B0#;
    constant OP_MOV_CL_IMM8   : natural := 16#B1#;
    constant OP_MOV_DL_IMM8   : natural := 16#B2#;
    constant OP_MOV_BL_IMM8   : natural := 16#B3#;
    constant OP_MOV_AH_IMM8   : natural := 16#B4#;
    constant OP_MOV_CH_IMM8   : natural := 16#B5#;
    constant OP_MOV_DH_IMM8   : natural := 16#B6#;
    constant OP_MOV_BH_IMM8   : natural := 16#B7#;

    -- MOV r32, imm32 (0xB8-0xBF)
    constant OP_MOV_EAX_IMM32 : natural := 16#B8#;
    constant OP_MOV_ECX_IMM32 : natural := 16#B9#;
    constant OP_MOV_EDX_IMM32 : natural := 16#BA#;
    constant OP_MOV_EBX_IMM32 : natural := 16#BB#;
    constant OP_MOV_ESP_IMM32 : natural := 16#BC#;
    constant OP_MOV_EBP_IMM32 : natural := 16#BD#;
    constant OP_MOV_ESI_IMM32 : natural := 16#BE#;
    constant OP_MOV_EDI_IMM32 : natural := 16#BF#;

    -- Group 2 shifts (0xC0-0xC1, 0xD0-0xD3)
    constant OP_GROUP2_RM8_IMM8  : natural := 16#C0#;
    constant OP_GROUP2_RM32_IMM8 : natural := 16#C1#;

    -- MOV r/m, imm (Group 11) (0xC6-0xC7)
    constant OP_MOV_RM8_IMM8   : natural := 16#C6#;
    constant OP_MOV_RM32_IMM32 : natural := 16#C7#;

    constant OP_LES           : natural := 16#C4#;  -- LES r, m (load far pointer to ES)
    constant OP_LDS           : natural := 16#C5#;  -- LDS r, m (load far pointer to DS)
    constant OP_ENTER         : natural := 16#C8#;
    constant OP_LEAVE         : natural := 16#C9#;
    constant OP_XLAT          : natural := 16#D7#;  -- XLAT/XLATB table lookup

    -- x87 FPU opcodes
    constant OP_FWAIT         : natural := 16#9B#;  -- FWAIT/WAIT - wait for FPU
    constant OP_FPU_D8        : natural := 16#D8#;  -- FPU escape D8
    constant OP_FPU_D9        : natural := 16#D9#;  -- FPU escape D9
    constant OP_FPU_DA        : natural := 16#DA#;  -- FPU escape DA
    constant OP_FPU_DB        : natural := 16#DB#;  -- FPU escape DB
    constant OP_FPU_DC        : natural := 16#DC#;  -- FPU escape DC
    constant OP_FPU_DD        : natural := 16#DD#;  -- FPU escape DD
    constant OP_FPU_DE        : natural := 16#DE#;  -- FPU escape DE
    constant OP_FPU_DF        : natural := 16#DF#;  -- FPU escape DF

    constant OP_LOOPNE        : natural := 16#E0#;  -- LOOPNE/LOOPNZ rel8
    constant OP_LOOPE         : natural := 16#E1#;  -- LOOPE/LOOPZ rel8
    constant OP_LOOP          : natural := 16#E2#;  -- LOOP rel8
    constant OP_GROUP2_RM8_1  : natural := 16#D0#;
    constant OP_GROUP2_RM32_1 : natural := 16#D1#;
    constant OP_GROUP2_RM8_CL : natural := 16#D2#;
    constant OP_GROUP2_RM32_CL: natural := 16#D3#;
    constant OP_AAM           : natural := 16#D4#;  -- AAM: ASCII Adjust AX after Multiplication
    constant OP_AAD           : natural := 16#D5#;  -- AAD: ASCII Adjust AX before Division
    constant OP_SALC          : natural := 16#D6#;  -- SALC: Set AL from Carry (undocumented)
    -- 0xD7 = XLAT (defined elsewhere)

    -- IRET (0xCF)
    constant OP_IRET          : natural := 16#CF#;

    -- I/O instructions (0xE4-0xEF)
    constant OP_IN_AL_IMM8    : natural := 16#E4#;
    constant OP_IN_EAX_IMM8   : natural := 16#E5#;
    constant OP_OUT_IMM8_AL   : natural := 16#E6#;
    constant OP_OUT_IMM8_EAX  : natural := 16#E7#;

    -- I/O with DX (0xEC-0xEF)
    constant OP_IN_AL_DX      : natural := 16#EC#;
    constant OP_IN_EAX_DX     : natural := 16#ED#;
    constant OP_OUT_DX_AL     : natural := 16#EE#;
    constant OP_OUT_DX_EAX    : natural := 16#EF#;

    -- MOV AL/EAX, moffs (0xA0-0xA3)
    constant OP_MOV_AL_MOFFS8   : natural := 16#A0#;
    constant OP_MOV_EAX_MOFFS32 : natural := 16#A1#;
    constant OP_MOV_MOFFS8_AL   : natural := 16#A2#;
    constant OP_MOV_MOFFS32_EAX : natural := 16#A3#;

    -- PUSHF/POPF (0x9C-0x9D)
    constant OP_PUSHF         : natural := 16#9C#;
    constant OP_POPF          : natural := 16#9D#;

    -- FAR transfers (0x9A, 0xCA, 0xCB, 0xEA)
    constant OP_CALL_FAR      : natural := 16#9A#;  -- CALL ptr16:32
    constant OP_RETF_IMM16    : natural := 16#CA#;  -- RETF imm16
    constant OP_RETF          : natural := 16#CB#;  -- RETF
    constant OP_JMP_FAR       : natural := 16#EA#;  -- JMP ptr16:32

    -- Flag manipulation (0x9E-0x9F, 0xF5, 0xF8-0xF9)
    constant OP_SAHF          : natural := 16#9E#;
    constant OP_LAHF          : natural := 16#9F#;
    constant OP_CMC           : natural := 16#F5#;
    constant OP_CLC           : natural := 16#F8#;
    constant OP_STC           : natural := 16#F9#;

    -- Sign extend (0x98-0x99)
    constant OP_CBW           : natural := 16#98#;  -- CBW/CWDE
    constant OP_CWD           : natural := 16#99#;  -- CWD/CDQ

    -- INT instructions (0xCC-0xCE, 0xF1)
    constant OP_INT3          : natural := 16#CC#;
    constant OP_INT_IMM8      : natural := 16#CD#;
    constant OP_INTO          : natural := 16#CE#;
    constant OP_INT1          : natural := 16#F1#;  -- INT1/ICEBP (debug trap)

    -- Group 4 INC/DEC r/m8 (0xFE)
    constant OP_GROUP4_FE     : natural := 16#FE#;

    -- Misc (0xF4, 0xF6-0xF7, 0xFA-0xFD, 0xFF)
    constant OP_HLT           : natural := 16#F4#;
    constant OP_GROUP3_RM32   : natural := 16#F7#;
    constant OP_CLI           : natural := 16#FA#;
    constant OP_STI           : natural := 16#FB#;
    constant OP_CLD           : natural := 16#FC#;
    constant OP_STD           : natural := 16#FD#;
    constant OP_GROUP5_FF     : natural := 16#FF#;

    ---------------------------------------------------------------------------
    -- Byte-type opcode constants (for case statement use in executor)
    ---------------------------------------------------------------------------
    subtype opcode_byte_t is std_logic_vector(7 downto 0);

    constant OPCODE_CMC    : opcode_byte_t := x"F5";
    constant OPCODE_CLC    : opcode_byte_t := x"F8";
    constant OPCODE_STC    : opcode_byte_t := x"F9";
    constant OPCODE_CLI    : opcode_byte_t := x"FA";
    constant OPCODE_STI    : opcode_byte_t := x"FB";
    constant OPCODE_CLD    : opcode_byte_t := x"FC";
    constant OPCODE_STD    : opcode_byte_t := x"FD";

    -- Two-byte opcode base (0x0F xx → 0x100 + xx)
    constant OP_2BYTE_BASE    : natural := 16#100#;

    ---------------------------------------------------------------------------
    -- Group Dispatch Table Base Addresses (microcode ROM)
    ---------------------------------------------------------------------------
    -- These are base addresses for group opcode dispatch tables.
    -- The sequencer computes: ucode_addr = base + modrm_reg[2:0]
    constant UCODE_GRP1_BASE      : natural := 16#200#;  -- Group1: ADD/OR/ADC/SBB/AND/SUB/XOR/CMP
    constant UCODE_GRP2_BASE      : natural := 16#210#;  -- Group2: ROL/ROR/RCL/RCR/SHL/SHR/-/SAR
    constant UCODE_GRP3_BASE      : natural := 16#220#;  -- Group3: TEST/-/NOT/NEG/MUL/IMUL/DIV/IDIV
    constant UCODE_GRP5_BASE      : natural := 16#230#;  -- Group5: INC/DEC/CALL/JMP/PUSH
    constant UCODE_LGDT_BASE      : natural := 16#320#;  -- LGDT sequence
    constant UCODE_LIDT_BASE      : natural := 16#328#;  -- LIDT sequence
    constant UCODE_FAR_JMP_BASE   : natural := 16#330#;  -- Far JMP/CALL protected mode
    constant UCODE_MOV_SREG_BASE  : natural := 16#340#;  -- MOV Sreg protected mode

    -- Two-byte opcodes (add to OP_2BYTE_BASE)
    constant OP2_GROUP6       : natural := 16#00#;  -- SLDT/STR/LLDT/LTR/VERR/VERW
    constant OP2_GROUP7       : natural := 16#01#;  -- LGDT/LIDT/etc.
    constant OP2_LAR          : natural := 16#02#;  -- LAR r, r/m (load access rights)
    constant OP2_LSL          : natural := 16#03#;  -- LSL r, r/m (load segment limit)
    constant OP2_MOV_R32_CR   : natural := 16#20#;  -- MOV r32, CRn
    constant OP2_MOV_R32_DR   : natural := 16#21#;  -- MOV r32, DRn
    constant OP2_MOV_CR_R32   : natural := 16#22#;  -- MOV CRn, r32
    constant OP2_MOV_DR_R32   : natural := 16#23#;  -- MOV DRn, r32
    constant OP2_PUSH_FS      : natural := 16#A0#;
    constant OP2_POP_FS       : natural := 16#A1#;
    constant OP2_PUSH_GS      : natural := 16#A8#;
    constant OP2_POP_GS       : natural := 16#A9#;
    constant OP2_LSS           : natural := 16#B2#;  -- LSS r, m (load far pointer to SS)
    constant OP2_LFS           : natural := 16#B4#;  -- LFS r, m (load far pointer to FS)
    constant OP2_LGS           : natural := 16#B5#;  -- LGS r, m (load far pointer to GS)
    constant OP2_MOVZX_R32_RM8  : natural := 16#B6#;  -- MOVZX r32, r/m8
    constant OP2_MOVZX_R32_RM16 : natural := 16#B7#;  -- MOVZX r32, r/m16
    constant OP2_MOVSX_R32_RM8  : natural := 16#BE#;  -- MOVSX r32, r/m8
    constant OP2_MOVSX_R32_RM16 : natural := 16#BF#;  -- MOVSX r32, r/m16

    -- i686 instructions
    constant OP2_CLTS         : natural := 16#06#;  -- CLTS
    constant OP2_INVD         : natural := 16#08#;  -- INVD
    constant OP2_WBINVD       : natural := 16#09#;  -- WBINVD
    constant OP2_UD2          : natural := 16#0B#;  -- UD2
    constant OP2_UD1          : natural := 16#B9#;  -- UD1
    constant OP2_UD0          : natural := 16#FF#;  -- UD0
    constant OP2_NOP_MODRM    : natural := 16#1F#;  -- Multi-byte NOP (0F 1F /r)
    constant OP2_WRMSR        : natural := 16#30#;  -- WRMSR
    constant OP2_RDTSC        : natural := 16#31#;  -- RDTSC
    constant OP2_RDMSR        : natural := 16#32#;  -- RDMSR
    constant OP2_RDPMC        : natural := 16#33#;  -- RDPMC
    constant OP2_SYSENTER     : natural := 16#34#;  -- SYSENTER
    constant OP2_SYSEXIT      : natural := 16#35#;  -- SYSEXIT
    constant OP2_CPUID        : natural := 16#A2#;  -- CPUID
    constant OP2_CMOV_BASE    : natural := 16#40#;  -- CMOVcc base (0x40-0x4F)
    constant OP2_SETCC_BASE   : natural := 16#90#;  -- SETcc base (0x90-0x9F)
    constant OP2_CMPXCHG_B    : natural := 16#B0#;  -- CMPXCHG r/m8, r8
    constant OP2_CMPXCHG_D    : natural := 16#B1#;  -- CMPXCHG r/m32, r32
    constant OP2_CMPXCHG8B    : natural := 16#C7#;  -- CMPXCHG8B m64 (/1)
    constant OP2_XADD_B       : natural := 16#C0#;  -- XADD r/m8, r8
    constant OP2_XADD_D       : natural := 16#C1#;  -- XADD r/m16/32, r16/32
    -- Bit test instructions
    constant OP2_BT           : natural := 16#A3#;  -- BT r/m16/32, r16/32
    constant OP2_BTS          : natural := 16#AB#;  -- BTS r/m16/32, r16/32
    constant OP2_BTR          : natural := 16#B3#;  -- BTR r/m16/32, r16/32
    constant OP2_BTC          : natural := 16#BB#;  -- BTC r/m16/32, r16/32
    constant OP2_BT_IMM       : natural := 16#BA#;  -- BT/BTS/BTR/BTC r/m, imm8 (group)

    -- Bit scan instructions
    constant OP2_BSF          : natural := 16#BC#;  -- BSF r16/32, r/m16/32
    constant OP2_BSR          : natural := 16#BD#;  -- BSR r16/32, r/m16/32

    -- Double-precision shift instructions
    constant OP2_SHLD_IMM     : natural := 16#A4#;  -- SHLD r/m16/32, r16/32, imm8
    constant OP2_SHLD_CL      : natural := 16#A5#;  -- SHLD r/m16/32, r16/32, CL
    constant OP2_SHRD_IMM     : natural := 16#AC#;  -- SHRD r/m16/32, r16/32, imm8
    constant OP2_SHRD_CL      : natural := 16#AD#;  -- SHRD r/m16/32, r16/32, CL

    -- 2-operand IMUL (0F AF)
    constant OP2_IMUL         : natural := 16#AF#;  -- IMUL r16/32, r/m16/32

    -- Byte swap instruction
    constant OP2_BSWAP        : natural := 16#C8#;  -- BSWAP r32 (0F C8+rd)

    -- Memory fence and cache flush instructions
    constant OP2_AE           : natural := 16#AE#;  -- LFENCE/MFENCE/SFENCE/CLFLUSH

    ---------------------------------------------------------------------------
    -- ModR/M Field Constants
    ---------------------------------------------------------------------------
    constant MOD_INDIRECT     : std_logic_vector(1 downto 0) := "00";
    constant MOD_DISP8        : std_logic_vector(1 downto 0) := "01";
    constant MOD_DISP32       : std_logic_vector(1 downto 0) := "10";
    constant MOD_REGISTER     : std_logic_vector(1 downto 0) := "11";

    constant RM_SIB           : std_logic_vector(2 downto 0) := "100";
    constant RM_DISP32_ONLY   : std_logic_vector(2 downto 0) := "101";
    constant RM_DISP16_ONLY   : std_logic_vector(2 downto 0) := "110";

    ---------------------------------------------------------------------------
    -- Encode Function: Create decode ROM entry
    ---------------------------------------------------------------------------
    function encode_decode(
        has_modrm    : std_logic;
        has_imm      : std_logic;
        imm_size     : std_logic_vector(1 downto 0);
        op_class     : std_logic_vector(4 downto 0);
        alu_op       : std_logic_vector(4 downto 0);
        op_typ       : std_logic_vector(1 downto 0);
        upd_flags    : std_logic;
        mem_read     : std_logic;
        mem_write    : std_logic;
        next_fetch   : std_logic_vector(3 downto 0);
        opd_class    : operand_class_t;
        ucode_entry  : natural range 0 to DEC_UCODE_MAX;
        instr_id     : instr_id_t := INSTR_UCODE;
        desc_load    : std_logic := '0';
        grp3_test_imm : std_logic := '0'
    ) return decode_entry_t;

    -- Extract canonical instruction ID from decode ROM entry
    function get_instr_id(d : decode_entry_t) return instr_id_t;

    -- Extract desc_load flag from decode ROM entry
    function get_desc_load(d : decode_entry_t) return std_logic;

    ---------------------------------------------------------------------------
    -- Shorthand Encode Functions for Common Patterns
    ---------------------------------------------------------------------------

    -- Simple 1-byte instruction (NOP, HLT)
    function encode_simple(
        next_fetch : std_logic_vector(3 downto 0)
    ) return decode_entry_t;

    -- String instruction (STOSB, STOSD, LODSB, LODSD, etc.) with explicit op_typ
    function encode_string(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- Instruction with register encoded in opcode[2:0] (INC r32, DEC r32, PUSH r32, POP r32, MOV r32,imm32)
    function encode_plus_reg(
        next_fetch : std_logic_vector(3 downto 0)
    ) return decode_entry_t;

    -- ALU r32, imm32 (5 bytes, or 3 in 16-bit mode)
    function encode_alu_imm32(
        alu_op : std_logic_vector(4 downto 0);
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- ALU r/m32, r32 or r32, r/m32 with ModR/M
    function encode_alu_modrm(
        alu_op : std_logic_vector(4 downto 0);
        op_typ : std_logic_vector(1 downto 0);
        mem_read : std_logic;
        mem_write : std_logic
    ) return decode_entry_t;

    -- MOV r32, imm32
    function encode_mov_imm(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- MOV r8, imm8
    function encode_mov_imm8 return decode_entry_t;

    -- MOV with ModR/M
    function encode_mov_modrm(
        op_typ : std_logic_vector(1 downto 0);
        mem_read : std_logic;
        mem_write : std_logic
    ) return decode_entry_t;

    -- PUSH r32 (1 byte)
    function encode_push_reg(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- PUSH imm32 (5 bytes)
    function encode_push_imm32(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- PUSH imm8 (2 bytes)
    function encode_push_imm8(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- POP r32 (1 byte)
    function encode_pop_reg(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- PUSH segment register (with segment index)
    function encode_push_seg(
        seg : seg_addr_t;
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- POP segment register (with segment index)
    function encode_pop_seg(
        seg : seg_addr_t;
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- JMP rel8
    function encode_jmp_rel8 return decode_entry_t;

    -- JMP rel32
    function encode_jmp_rel32 return decode_entry_t;

    -- Jcc rel8 (conditional jump)
    function encode_jcc_rel8 return decode_entry_t;

    -- CALL rel16/32
    function encode_call(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- RET
    function encode_ret(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- Group1 (81/83)
    function encode_group1(
        imm_size : std_logic_vector(1 downto 0);
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- Group2 shifts (C1/D1)
    function encode_group2(
        has_imm : std_logic;
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- Group3 (F7)
    function encode_group3(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t;

    -- Illegal opcode
    function encode_illegal return decode_entry_t;

    -- Two-byte opcode prefix
    function encode_twobyte return decode_entry_t;

end package decode_pkg;

package body decode_pkg is

    ---------------------------------------------------------------------------
    -- Main Encode Function
    ---------------------------------------------------------------------------
    function encode_decode(
        has_modrm    : std_logic;
        has_imm      : std_logic;
        imm_size     : std_logic_vector(1 downto 0);
        op_class     : std_logic_vector(4 downto 0);
        alu_op       : std_logic_vector(4 downto 0);
        op_typ       : std_logic_vector(1 downto 0);
        upd_flags    : std_logic;
        mem_read     : std_logic;
        mem_write    : std_logic;
        next_fetch   : std_logic_vector(3 downto 0);
        opd_class    : operand_class_t;
        ucode_entry  : natural range 0 to DEC_UCODE_MAX;
        instr_id     : instr_id_t := INSTR_UCODE;
        desc_load    : std_logic := '0';
        grp3_test_imm : std_logic := '0'
    ) return decode_entry_t is
        variable result : decode_entry_t := (others => '0');
    begin
        result(DEC_HAS_MODRM) := has_modrm;
        result(DEC_HAS_IMM) := has_imm;
        result(DEC_IMM_SIZE_HI downto DEC_IMM_SIZE_LO) := imm_size;
        result(DEC_OP_CLASS_HI downto DEC_OP_CLASS_LO) := op_class;
        result(DEC_ALU_OP_HI downto DEC_ALU_OP_LO) := alu_op;
        result(DEC_OP_TYP_HI downto DEC_OP_TYP_LO) := op_typ;
        result(DEC_UPD_FLAGS) := upd_flags;
        result(DEC_MEM_READ) := mem_read;
        result(DEC_MEM_WRITE) := mem_write;
        result(DEC_NEXT_FETCH_HI downto DEC_NEXT_FETCH_LO) := next_fetch;
        result(DEC_OPD_CLASS_HI downto DEC_OPD_CLASS_LO) := opd_class;
        result(DEC_UCODE_HI downto DEC_UCODE_LO) :=
            std_logic_vector(to_unsigned(ucode_entry, DEC_UCODE_WIDTH));
        result(DEC_INSTR_ID_HI downto DEC_INSTR_ID_LO) := instr_id;
        result(DEC_DESC_LOAD) := desc_load;
        result(DEC_GRP3_TEST_IMM) := grp3_test_imm;
        return result;
    end function;

    function get_instr_id(d : decode_entry_t) return instr_id_t is
    begin
        return d(DEC_INSTR_ID_HI downto DEC_INSTR_ID_LO);
    end function;

    function get_desc_load(d : decode_entry_t) return std_logic is
    begin
        return d(DEC_DESC_LOAD);
    end function;

    ---------------------------------------------------------------------------
    -- Shorthand Functions
    ---------------------------------------------------------------------------

    function encode_simple(
        next_fetch : std_logic_vector(3 downto 0)
    ) return decode_entry_t is
        -- Determine if we need to fetch extra bytes based on next_fetch
        variable need_fetch : std_logic;
        variable imm_sz : std_logic_vector(1 downto 0);
    begin
        -- Check if next_fetch indicates bytes to fetch
        case next_fetch is
            when NF_REL8 | NF_IMM8 =>
                need_fetch := '1';
                imm_sz := IMM_8;
            when NF_REL16 | NF_IMM16 =>
                need_fetch := '1';
                imm_sz := IMM_16;
            when NF_REL32 | NF_IMM32 =>
                need_fetch := '1';
                imm_sz := IMM_32;
            when NF_REL_MODE | NF_IMM_MODE =>
                need_fetch := '1';
                imm_sz := IMM_MODE;
            when others =>
                need_fetch := '0';
                imm_sz := IMM_8;
        end case;

        return encode_decode(
            has_modrm   => '0',
            has_imm     => need_fetch,
            imm_size    => imm_sz,
            op_class    => OP_ALU_REG,
            alu_op      => "00000",  -- ALU_NOP
            op_typ      => OP_TYP_DWORD,  -- simple instrs don't use op_typ
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => next_fetch,
            opd_class   => OPC_NONE,
            ucode_entry => 0
        );
    end function;

    -- String instruction (STOSB, STOSD, LODSB, LODSD, MOVSB, MOVSD, etc.)
    function encode_string(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_ALU_REG,
            alu_op      => "00000",   -- ALU_NOP
            op_typ      => op_typ,    -- Operand size for string ops
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_EXECUTE,
            opd_class   => OPC_NONE,
            ucode_entry => 0
        );
    end function;

    -- Instruction with register encoded in opcode[2:0] (INC r32, DEC r32, PUSH r32, POP r32, MOV r32,imm32)
    function encode_plus_reg(
        next_fetch : std_logic_vector(3 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_ALU_REG,
            alu_op      => "00000",  -- ALU_NOP
            op_typ      => OP_TYP_DWORD,  -- plus_reg instrs don't use op_typ directly
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => next_fetch,
            opd_class   => OPC_REG_ONLY,  -- Register encoded in opcode[2:0]
            ucode_entry => 0
        );
    end function;

    function encode_alu_imm32(
        alu_op : std_logic_vector(4 downto 0);
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',
            imm_size    => IMM_MODE,  -- 32-bit or 16-bit depending on mode
            op_class    => OP_ALU_IMM,
            alu_op      => alu_op,
            op_typ      => op_typ,
            upd_flags   => '1',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_IMM_MODE,
            opd_class   => OPC_ACC_IMM,
            ucode_entry => 0
        );
    end function;

    function encode_alu_modrm(
        alu_op : std_logic_vector(4 downto 0);
        op_typ : std_logic_vector(1 downto 0);
        mem_read : std_logic;
        mem_write : std_logic
    ) return decode_entry_t is
        -- mem_read='1' means r32,r/m32 (REG_RM), mem_write='1' means r/m32,r32 (RM_REG)
        variable opc : operand_class_t;
    begin
        if mem_write = '1' then
            opc := OPC_RM_REG;
        else
            opc := OPC_REG_RM;
        end if;
        return encode_decode(
            has_modrm   => '1',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_ALU_MEM,
            alu_op      => alu_op,
            op_typ      => op_typ,
            upd_flags   => '1',
            mem_read    => mem_read,
            mem_write   => mem_write,
            next_fetch  => NF_MODRM,
            opd_class   => opc,
            ucode_entry => 0
        );
    end function;

    function encode_mov_imm(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',
            imm_size    => IMM_MODE,
            op_class    => OP_ALU_REG,
            alu_op      => "00000",  -- NOP (just load imm)
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_IMM_MODE,
            opd_class   => OPC_REG_ONLY,
            ucode_entry => 0
        );
    end function;

    function encode_mov_imm8 return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',
            imm_size    => IMM_8,
            op_class    => OP_ALU_REG,
            alu_op      => "00000",
            op_typ      => OP_TYP_BYTE,
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_IMM8,
            opd_class   => OPC_REG_ONLY,
            ucode_entry => 0
        );
    end function;

    function encode_mov_modrm(
        op_typ : std_logic_vector(1 downto 0);
        mem_read : std_logic;
        mem_write : std_logic
    ) return decode_entry_t is
        -- mem_read='1' means r32,r/m32 (REG_RM), mem_write='1' means r/m32,r32 (RM_REG)
        variable opc : operand_class_t;
    begin
        if mem_write = '1' then
            opc := OPC_RM_REG;
        else
            opc := OPC_REG_RM;
        end if;
        return encode_decode(
            has_modrm   => '1',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_ALU_MEM,
            alu_op      => "00000",  -- NOP (just move)
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => mem_read,
            mem_write   => mem_write,
            next_fetch  => NF_MODRM,
            opd_class   => opc,
            ucode_entry => 0
        );
    end function;

    function encode_push_reg(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_STACK_PUSH,
            alu_op      => "00000",
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '1',
            next_fetch  => NF_STACK_PUSH,
            opd_class   => OPC_REG_ONLY,
            ucode_entry => 0
        );
    end function;

    function encode_push_imm32(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',
            imm_size    => IMM_32,
            op_class    => OP_STACK_PUSH,
            alu_op      => "00000",
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '1',
            next_fetch  => NF_IMM32,
            opd_class   => OPC_IMPLICIT,
            ucode_entry => 0
        );
    end function;

    function encode_push_imm8(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',
            imm_size    => IMM_8,
            op_class    => OP_STACK_PUSH,
            alu_op      => "00000",
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '1',
            next_fetch  => NF_IMM8,
            opd_class   => OPC_IMPLICIT,
            ucode_entry => 0
        );
    end function;

    function encode_pop_reg(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_STACK_POP,
            alu_op      => "00000",
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '1',
            mem_write   => '0',
            next_fetch  => NF_STACK_POP,
            opd_class   => OPC_REG_ONLY,
            ucode_entry => 0
        );
    end function;

    function encode_push_seg(
        seg : seg_addr_t;
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_STACK_PUSH,
            alu_op      => "00000",
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '1',
            next_fetch  => NF_STACK_PUSH,
            opd_class   => OPC_SPECIAL,
            ucode_entry => to_integer(unsigned(seg))  -- Segment index in ucode_entry[2:0]
        );
    end function;

    function encode_pop_seg(
        seg : seg_addr_t;
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_STACK_POP,
            alu_op      => "00000",
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '1',
            mem_write   => '0',
            next_fetch  => NF_STACK_POP,
            opd_class   => OPC_SPECIAL,
            ucode_entry => to_integer(unsigned(seg)) + 8  -- bit 3 = is_pop
        );
    end function;

    function encode_jmp_rel8 return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',  -- rel8 displacement needs fetching
            imm_size    => IMM_8,
            op_class    => OP_BRANCH,
            alu_op      => "00000",
            op_typ      => OP_TYP_DWORD,  -- control flow doesn't use op_typ
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_REL8,
            opd_class   => OPC_NONE,
            ucode_entry => 0
        );
    end function;

    function encode_jmp_rel32 return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',  -- rel32 displacement needs fetching
            imm_size    => IMM_32,
            op_class    => OP_BRANCH,
            alu_op      => "00000",
            op_typ      => OP_TYP_DWORD,  -- control flow doesn't use op_typ
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_REL32,
            opd_class   => OPC_NONE,
            ucode_entry => 0
        );
    end function;

    function encode_jcc_rel8 return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',  -- rel8 displacement needs fetching
            imm_size    => IMM_8,
            op_class    => OP_BRANCH,
            alu_op      => "00000",
            op_typ      => OP_TYP_DWORD,  -- control flow doesn't use op_typ
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_REL8,
            opd_class   => OPC_NONE,
            ucode_entry => 1  -- ucode_entry=1 means conditional
        );
    end function;

    function encode_call(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '1',  -- rel16/32 displacement needs fetching
            imm_size    => IMM_MODE,
            op_class    => OP_CALL,
            alu_op      => "00000",
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '1',
            next_fetch  => NF_REL_MODE,
            opd_class   => OPC_IMPLICIT,
            ucode_entry => 0
        );
    end function;

    function encode_ret(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_RET,
            alu_op      => "00000",
            op_typ      => op_typ,
            upd_flags   => '0',
            mem_read    => '1',
            mem_write   => '0',
            next_fetch  => NF_STACK_POP,
            opd_class   => OPC_IMPLICIT,
            ucode_entry => 0
        );
    end function;

    function encode_group1(
        imm_size : std_logic_vector(1 downto 0);
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '1',
            has_imm     => '1',
            imm_size    => imm_size,
            op_class    => OP_GROUP1,
            alu_op      => "00000",  -- Determined by modrm.reg
            op_typ      => op_typ,
            upd_flags   => '1',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_MODRM,
            opd_class   => OPC_RM_IMM,
            ucode_entry => 0
        );
    end function;

    function encode_group2(
        has_imm : std_logic;
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '1',
            has_imm     => has_imm,
            imm_size    => IMM_8,
            op_class    => OP_GROUP2,
            alu_op      => "00000",  -- Determined by modrm.reg
            op_typ      => op_typ,
            upd_flags   => '1',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_MODRM,
            opd_class   => OPC_RM_IMM,
            ucode_entry => 0
        );
    end function;

    function encode_group3(
        op_typ : std_logic_vector(1 downto 0)
    ) return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '1',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_GROUP3,
            alu_op      => "00000",  -- Determined by modrm.reg
            op_typ      => op_typ,
            upd_flags   => '1',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_MODRM,
            opd_class   => OPC_RM_IMM,
            ucode_entry => 0
        );
    end function;

    function encode_illegal return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_ILLEGAL,
            alu_op      => "00000",
            op_typ      => OP_TYP_DWORD,  -- don't care
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_EXECUTE,
            opd_class   => OPC_NONE,
            ucode_entry => 0
        );
    end function;

    function encode_twobyte return decode_entry_t is
    begin
        return encode_decode(
            has_modrm   => '0',
            has_imm     => '0',
            imm_size    => IMM_8,
            op_class    => OP_UCODE,
            alu_op      => "00000",
            op_typ      => OP_TYP_DWORD,  -- two-byte escape doesn't use op_typ
            upd_flags   => '0',
            mem_read    => '0',
            mem_write   => '0',
            next_fetch  => NF_TWOBYTE,
            opd_class   => OPC_NONE,
            ucode_entry => 0
        );
    end function;

end package body decode_pkg;
