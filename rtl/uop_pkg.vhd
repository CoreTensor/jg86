-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 CPU Micro-Operation Definitions
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pkg_types.all;
use work.paging_pkg.all;

package uop_pkg is

    ---------------------------------------------------------------------------
    -- Basic µop Type (72-bit horizontal microinstruction)
    ---------------------------------------------------------------------------
    subtype uop_t is std_logic_vector(71 downto 0);

    ---------------------------------------------------------------------------
    -- µop Bit Field Positions
    ---------------------------------------------------------------------------
    -- [71:64] opcode    8b
    constant UOP_OPCODE_HI  : natural := 71;
    constant UOP_OPCODE_LO  : natural := 64;

    -- [63:59] dst       5b
    constant UOP_DST_HI     : natural := 63;
    constant UOP_DST_LO     : natural := 59;

    -- [58:54] src1      5b
    constant UOP_SRC1_HI    : natural := 58;
    constant UOP_SRC1_LO    : natural := 54;

    -- [53:49] src2      5b
    constant UOP_SRC2_HI    : natural := 53;
    constant UOP_SRC2_LO    : natural := 49;

    -- [48:45] flags     4b
    constant UOP_FLAGS_HI   : natural := 48;
    constant UOP_FLAGS_LO   : natural := 45;

    -- [44:13] imm       32b
    constant UOP_IMM_HI     : natural := 44;
    constant UOP_IMM_LO     : natural := 13;

    -- [12:5] control    8b
    constant UOP_CTRL_HI    : natural := 12;
    constant UOP_CTRL_LO    : natural := 5;

    -- [4:0] meta        5b
    constant UOP_META_HI    : natural := 4;
    constant UOP_META_LO    : natural := 0;

    ---------------------------------------------------------------------------
    -- µop Opcode Constants (8-bit encoding)
    ---------------------------------------------------------------------------
    -- ALU operations (0x00-0x0F)
    constant UOP_NOP      : std_logic_vector(7 downto 0) := x"00";
    constant UOP_MOV      : std_logic_vector(7 downto 0) := x"01";
    constant UOP_ADD      : std_logic_vector(7 downto 0) := x"02";
    constant UOP_ADC      : std_logic_vector(7 downto 0) := x"03";
    constant UOP_SUB      : std_logic_vector(7 downto 0) := x"04";
    constant UOP_SBB      : std_logic_vector(7 downto 0) := x"05";
    constant UOP_AND      : std_logic_vector(7 downto 0) := x"06";
    constant UOP_OR       : std_logic_vector(7 downto 0) := x"07";
    constant UOP_XOR      : std_logic_vector(7 downto 0) := x"08";
    constant UOP_CMP      : std_logic_vector(7 downto 0) := x"09";
    constant UOP_TEST     : std_logic_vector(7 downto 0) := x"0A";
    constant UOP_NOT      : std_logic_vector(7 downto 0) := x"0B";
    constant UOP_NEG      : std_logic_vector(7 downto 0) := x"0C";
    constant UOP_INC      : std_logic_vector(7 downto 0) := x"0D";
    constant UOP_DEC      : std_logic_vector(7 downto 0) := x"0E";
    constant UOP_BSWAP    : std_logic_vector(7 downto 0) := x"0F";  -- Byte swap

    -- Shift/rotate operations (0x10-0x1F)
    constant UOP_SHL      : std_logic_vector(7 downto 0) := x"10";
    constant UOP_SHR      : std_logic_vector(7 downto 0) := x"11";
    constant UOP_SAR      : std_logic_vector(7 downto 0) := x"12";
    constant UOP_ROL      : std_logic_vector(7 downto 0) := x"13";
    constant UOP_ROR      : std_logic_vector(7 downto 0) := x"14";
    constant UOP_RCL      : std_logic_vector(7 downto 0) := x"15";
    constant UOP_RCR      : std_logic_vector(7 downto 0) := x"16";
    constant UOP_SHLD     : std_logic_vector(7 downto 0) := x"17";
    constant UOP_SHRD     : std_logic_vector(7 downto 0) := x"18";
    constant UOP_CMPXCHG  : std_logic_vector(7 downto 0) := x"19";  -- Compare and exchange

    -- Multiply/divide operations (0x20-0x2F)
    constant UOP_MUL      : std_logic_vector(7 downto 0) := x"20";
    constant UOP_IMUL     : std_logic_vector(7 downto 0) := x"21";
    constant UOP_IMUL2    : std_logic_vector(7 downto 0) := x"22";  -- 2-operand IMUL
    constant UOP_DIV      : std_logic_vector(7 downto 0) := x"23";
    constant UOP_IDIV     : std_logic_vector(7 downto 0) := x"24";
    constant UOP_BSF      : std_logic_vector(7 downto 0) := x"25";  -- Bit Scan Forward
    constant UOP_BSR      : std_logic_vector(7 downto 0) := x"26";  -- Bit Scan Reverse
    constant UOP_BT       : std_logic_vector(7 downto 0) := x"27";  -- Bit Test (CF = bit)
    constant UOP_BTS      : std_logic_vector(7 downto 0) := x"28";  -- Bit Test and Set
    constant UOP_BTR      : std_logic_vector(7 downto 0) := x"29";  -- Bit Test and Reset
    constant UOP_BTC      : std_logic_vector(7 downto 0) := x"2A";  -- Bit Test and Complement

    -- Memory operations (0x30-0x3F)
    constant UOP_LD       : std_logic_vector(7 downto 0) := x"30";
    constant UOP_ST       : std_logic_vector(7 downto 0) := x"31";
    constant UOP_AGU      : std_logic_vector(7 downto 0) := x"32";  -- Address generation
    constant UOP_LEA      : std_logic_vector(7 downto 0) := x"33";
    constant UOP_PUSHADJ  : std_logic_vector(7 downto 0) := x"34";  -- ESP = ESP - opsize
    constant UOP_POPADJ   : std_logic_vector(7 downto 0) := x"35";  -- ESP = ESP + opsize

    -- Control flow operations (0x40-0x4F)
    constant UOP_BR       : std_logic_vector(7 downto 0) := x"40";  -- Unconditional branch
    constant UOP_BRCC     : std_logic_vector(7 downto 0) := x"41";  -- Conditional branch
    constant UOP_LOOP     : std_logic_vector(7 downto 0) := x"42";
    constant UOP_BRCXZ    : std_logic_vector(7 downto 0) := x"43";  -- Branch if CX/ECX zero
    constant UOP_CALL     : std_logic_vector(7 downto 0) := x"44";  -- Call (push next EIP + branch)
    constant UOP_CALLI    : std_logic_vector(7 downto 0) := x"45";  -- Call indirect
    constant UOP_RET      : std_logic_vector(7 downto 0) := x"46";  -- Return (pop EIP)
    constant UOP_BRI      : std_logic_vector(7 downto 0) := x"47";  -- Branch indirect (EIP = src1)

    -- Segment operations (0x50-0x5F)
    constant UOP_LDSEG    : std_logic_vector(7 downto 0) := x"50";  -- Load segment register
    constant UOP_STSEG    : std_logic_vector(7 downto 0) := x"51";  -- Store segment register

    -- System operations (0x60-0x6F)
    constant UOP_RDCR     : std_logic_vector(7 downto 0) := x"60";  -- Read control register
    constant UOP_WRCR     : std_logic_vector(7 downto 0) := x"61";  -- Write control register
    constant UOP_RDDR     : std_logic_vector(7 downto 0) := x"62";  -- Read debug register
    constant UOP_WRDR     : std_logic_vector(7 downto 0) := x"63";  -- Write debug register
    constant UOP_RDMSR    : std_logic_vector(7 downto 0) := x"64";  -- Read MSR
    constant UOP_WRMSR    : std_logic_vector(7 downto 0) := x"65";  -- Write MSR
    constant UOP_CPUID    : std_logic_vector(7 downto 0) := x"66";
    constant UOP_HLT      : std_logic_vector(7 downto 0) := x"67";
    constant UOP_INVLPG   : std_logic_vector(7 downto 0) := x"68";  -- Invalidate TLB entry
    constant UOP_IRET     : std_logic_vector(7 downto 0) := x"69";
    constant UOP_EXECUTOR : std_logic_vector(7 downto 0) := x"6A";  -- Legacy executor co-processor
    constant UOP_RDTSC    : std_logic_vector(7 downto 0) := x"6B";  -- Read timestamp counter
    constant UOP_RDPMC    : std_logic_vector(7 downto 0) := x"6C";  -- Read performance counter
    constant UOP_INVD     : std_logic_vector(7 downto 0) := x"6D";  -- Invalidate caches
    constant UOP_CLFLUSH  : std_logic_vector(7 downto 0) := x"6E";  -- Flush cache line

    -- Special/internal operations (0x70-0x7F)
    constant UOP_ADJ      : std_logic_vector(7 downto 0) := x"71";  -- String/BCD adjust (control bits select)
    constant UOP_FENCE    : std_logic_vector(7 downto 0) := x"72";  -- Memory fence
    constant UOP_UCODE    : std_logic_vector(7 downto 0) := x"73";  -- Microcode sequencer control
    constant UOP_IN       : std_logic_vector(7 downto 0) := x"74";  -- I/O port read
    constant UOP_OUT      : std_logic_vector(7 downto 0) := x"75";  -- I/O port write
    constant UOP_INSTRLEN : std_logic_vector(7 downto 0) := x"76";  -- Instruction length immediate
    constant UOP_FLAG_OP  : std_logic_vector(7 downto 0) := x"77";  -- Flag manipulation (CLC/STC/CMC/CLI/STI/CLD/STD)
    constant UOP_STFLAGS  : std_logic_vector(7 downto 0) := x"78";  -- Store EFLAGS to [src1] (PUSHF)
    constant UOP_LDFLAGS  : std_logic_vector(7 downto 0) := x"79";  -- Load [src1] to EFLAGS (POPF)
    constant UOP_CBW      : std_logic_vector(7 downto 0) := x"7A";  -- CBW/CWDE: sign-extend AL->AX or AX->EAX
    constant UOP_CWD      : std_logic_vector(7 downto 0) := x"7B";  -- CWD/CDQ: sign-extend AX->DX:AX or EAX->EDX:EAX
    constant UOP_SAHF     : std_logic_vector(7 downto 0) := x"7C";  -- Store AH into SF/ZF/AF/PF/CF
    constant UOP_LAHF     : std_logic_vector(7 downto 0) := x"7D";  -- Load SF/ZF/AF/PF/CF into AH
    constant UOP_SETCC    : std_logic_vector(7 downto 0) := x"7E";  -- SETcc: set byte to 0 or 1
    constant UOP_CMOV     : std_logic_vector(7 downto 0) := x"7F";  -- CMOVcc: conditional move

    -- FPU operations (0x80-0x8A)
    -- NOTE: 0x80-0x8A reserved for FPU, see below
    constant UOP_FPU_LD   : std_logic_vector(7 downto 0) := x"80";  -- Load mem -> FPU stack
    constant UOP_FPU_ST   : std_logic_vector(7 downto 0) := x"81";  -- Store FPU -> mem
    constant UOP_FPU_LDST : std_logic_vector(7 downto 0) := x"82";  -- FLD ST(i)
    constant UOP_FPU_ARITH: std_logic_vector(7 downto 0) := x"83";  -- ALU op (combinational)
    constant UOP_FPU_SEQ  : std_logic_vector(7 downto 0) := x"84";  -- Sequencer op (multi-cycle)
    constant UOP_FPU_CTRL : std_logic_vector(7 downto 0) := x"85";  -- FINIT/FLDCW/FSTCW/etc
    constant UOP_FPU_STACK: std_logic_vector(7 downto 0) := x"86";  -- FXCH/FFREE/FINCSTP/FDECSTP
    constant UOP_FPU_WAIT : std_logic_vector(7 downto 0) := x"87";  -- FWAIT
    constant UOP_FPU_CMP  : std_logic_vector(7 downto 0) := x"88";  -- FCOM/FUCOM (set SW)
    constant UOP_FPU_CMPI : std_logic_vector(7 downto 0) := x"89";  -- FCOMI/FUCOMI (set EFLAGS)
    constant UOP_FPU_CMOV : std_logic_vector(7 downto 0) := x"8A";  -- FCMOVcc

    -- Extended integer operations (0x90-0x9F)
    constant UOP_SALC     : std_logic_vector(7 downto 0) := x"90";  -- Set AL from CF (undocumented 0xD6)
    constant UOP_MOVZX    : std_logic_vector(7 downto 0) := x"91";  -- Move with zero-extension
    constant UOP_MOVSX    : std_logic_vector(7 downto 0) := x"92";  -- Move with sign-extension
    constant UOP_BCD      : std_logic_vector(7 downto 0) := x"93";  -- BCD adjust (DAA/DAS/AAA/AAS/AAM/AAD)

    -- BCD sub-operation encoding (3-bit, stored in control[2:0] for UOP_BCD)
    constant BCD_OP_DAA   : std_logic_vector(2 downto 0) := "000";
    constant BCD_OP_DAS   : std_logic_vector(2 downto 0) := "001";
    constant BCD_OP_AAA   : std_logic_vector(2 downto 0) := "010";
    constant BCD_OP_AAS   : std_logic_vector(2 downto 0) := "011";
    constant BCD_OP_AAM   : std_logic_vector(2 downto 0) := "100";
    constant BCD_OP_AAD   : std_logic_vector(2 downto 0) := "101";

    ---------------------------------------------------------------------------
    -- FPU Immediate Field Encoding (low 24 bits of 32-bit imm field)
    ---------------------------------------------------------------------------
    -- imm[23:20] = fpu_alu_op (4 bits) - FPU ALU operation
    -- imm[19:17] = st_idx (3 bits) - ST(i) register index
    -- imm[16:15] = pop_count (2 bits) - Number of pops (0-2)
    -- imm[14]    = swap_ops - Swap operands for FSUBR/FDIVR
    -- imm[13]    = dst_st0 - Destination is ST(0) vs ST(i)
    -- imm[12]    = cmp_to_eflags - Write compare result to EFLAGS (FCOMI)
    -- imm[11:8]  = mem_size (4 bits) - Memory operand size
    -- imm[7:0]   = seq_entry/ctrl_op/stack_op - Context-dependent

    constant FPU_IMM_ALU_OP_HI  : natural := 23;
    constant FPU_IMM_ALU_OP_LO  : natural := 20;
    constant FPU_IMM_ST_IDX_HI  : natural := 19;
    constant FPU_IMM_ST_IDX_LO  : natural := 17;
    constant FPU_IMM_POP_CNT_HI : natural := 16;
    constant FPU_IMM_POP_CNT_LO : natural := 15;
    constant FPU_IMM_SWAP_OPS   : natural := 14;
    constant FPU_IMM_DST_ST0    : natural := 13;
    constant FPU_IMM_CMP_EFLAGS : natural := 12;
    constant FPU_IMM_MEM_SZ_HI  : natural := 11;
    constant FPU_IMM_MEM_SZ_LO  : natural := 8;
    constant FPU_IMM_SUBOP_HI   : natural := 7;
    constant FPU_IMM_SUBOP_LO   : natural := 0;

    -- FPU memory size encoding (4 bits)
    constant FPU_MEM_SIZE_32FP  : std_logic_vector(3 downto 0) := "0000";  -- float32
    constant FPU_MEM_SIZE_64FP  : std_logic_vector(3 downto 0) := "0001";  -- float64
    constant FPU_MEM_SIZE_80FP  : std_logic_vector(3 downto 0) := "0010";  -- ext80
    constant FPU_MEM_SIZE_16INT : std_logic_vector(3 downto 0) := "0011";  -- int16
    constant FPU_MEM_SIZE_32INT : std_logic_vector(3 downto 0) := "0100";  -- int32
    constant FPU_MEM_SIZE_64INT : std_logic_vector(3 downto 0) := "0101";  -- int64
    constant FPU_MEM_SIZE_80BCD : std_logic_vector(3 downto 0) := "0110";  -- 80-bit BCD
    constant FPU_MEM_SIZE_14ENV : std_logic_vector(3 downto 0) := "0111";  -- 14-byte env (16-bit)
    constant FPU_MEM_SIZE_28ENV : std_logic_vector(3 downto 0) := "1000";  -- 28-byte env (32-bit)
    constant FPU_MEM_SIZE_94SAV : std_logic_vector(3 downto 0) := "1001";  -- 94-byte save (16-bit)
    constant FPU_MEM_SIZE_108SAV: std_logic_vector(3 downto 0) := "1010";  -- 108-byte save (32-bit)

    -- FPU control operation encoding (8 bits in imm[7:0])
    constant FPU_CTRL_INIT      : std_logic_vector(7 downto 0) := x"00";  -- FINIT
    constant FPU_CTRL_LDCW      : std_logic_vector(7 downto 0) := x"01";  -- FLDCW
    constant FPU_CTRL_STCW      : std_logic_vector(7 downto 0) := x"02";  -- FNSTCW
    constant FPU_CTRL_STSW_MEM  : std_logic_vector(7 downto 0) := x"03";  -- FNSTSW m16
    constant FPU_CTRL_STSW_AX   : std_logic_vector(7 downto 0) := x"04";  -- FNSTSW AX
    constant FPU_CTRL_CLEX      : std_logic_vector(7 downto 0) := x"05";  -- FCLEX
    constant FPU_CTRL_LDENV     : std_logic_vector(7 downto 0) := x"06";  -- FLDENV
    constant FPU_CTRL_STENV     : std_logic_vector(7 downto 0) := x"07";  -- FNSTENV
    constant FPU_CTRL_RSTOR     : std_logic_vector(7 downto 0) := x"08";  -- FRSTOR
    constant FPU_CTRL_SAVE      : std_logic_vector(7 downto 0) := x"09";  -- FNSAVE
    -- Constant load operations
    constant FPU_CTRL_FLD1      : std_logic_vector(7 downto 0) := x"10";  -- FLD1
    constant FPU_CTRL_FLDZ      : std_logic_vector(7 downto 0) := x"11";  -- FLDZ
    constant FPU_CTRL_FLDPI     : std_logic_vector(7 downto 0) := x"12";  -- FLDPI
    constant FPU_CTRL_FLDL2E    : std_logic_vector(7 downto 0) := x"13";  -- FLDL2E
    constant FPU_CTRL_FLDL2T    : std_logic_vector(7 downto 0) := x"14";  -- FLDL2T
    constant FPU_CTRL_FLDLN2    : std_logic_vector(7 downto 0) := x"15";  -- FLDLN2
    constant FPU_CTRL_FLDLG2    : std_logic_vector(7 downto 0) := x"16";  -- FLDLG2

    -- FPU stack operation encoding (8 bits in imm[7:0])
    constant FPU_STK_XCHG       : std_logic_vector(7 downto 0) := x"00";  -- FXCH
    constant FPU_STK_FREE       : std_logic_vector(7 downto 0) := x"01";  -- FFREE
    constant FPU_STK_INCSTP     : std_logic_vector(7 downto 0) := x"02";  -- FINCSTP
    constant FPU_STK_DECSTP     : std_logic_vector(7 downto 0) := x"03";  -- FDECSTP
    constant FPU_STK_FREEP      : std_logic_vector(7 downto 0) := x"04";  -- FFREEP (pop after free)

    -- FCMOVcc condition encoding (4 bits in imm[3:0])
    constant FPU_CMOV_B         : std_logic_vector(3 downto 0) := "0000";  -- CF=1
    constant FPU_CMOV_E         : std_logic_vector(3 downto 0) := "0001";  -- ZF=1
    constant FPU_CMOV_BE        : std_logic_vector(3 downto 0) := "0010";  -- CF=1 or ZF=1
    constant FPU_CMOV_U         : std_logic_vector(3 downto 0) := "0011";  -- PF=1
    constant FPU_CMOV_NB        : std_logic_vector(3 downto 0) := "0100";  -- CF=0
    constant FPU_CMOV_NE        : std_logic_vector(3 downto 0) := "0101";  -- ZF=0
    constant FPU_CMOV_NBE       : std_logic_vector(3 downto 0) := "0110";  -- CF=0 and ZF=0
    constant FPU_CMOV_NU        : std_logic_vector(3 downto 0) := "0111";  -- PF=0

    -- FPU ALU operation encoding (4 bits in imm[23:20])
    constant FPU_ALU_NONE       : std_logic_vector(3 downto 0) := "0000";  -- No ALU op (pure load)
    constant FPU_ALU_ADD        : std_logic_vector(3 downto 0) := "0001";
    constant FPU_ALU_SUB        : std_logic_vector(3 downto 0) := "0010";
    constant FPU_ALU_MUL        : std_logic_vector(3 downto 0) := "0011";
    constant FPU_ALU_DIV        : std_logic_vector(3 downto 0) := "0100";
    constant FPU_ALU_SQRT       : std_logic_vector(3 downto 0) := "0101";
    constant FPU_ALU_ABS        : std_logic_vector(3 downto 0) := "0110";
    constant FPU_ALU_NEG        : std_logic_vector(3 downto 0) := "0111";
    constant FPU_ALU_CMP        : std_logic_vector(3 downto 0) := "1000";
    constant FPU_ALU_XEXAM      : std_logic_vector(3 downto 0) := "1001";
    constant FPU_ALU_RNDINT     : std_logic_vector(3 downto 0) := "1010";
    constant FPU_ALU_TST        : std_logic_vector(3 downto 0) := "1011";

    ---------------------------------------------------------------------------
    -- Register Class Encoding (bits 4:3 of 5-bit register ID)
    ---------------------------------------------------------------------------
    constant REG_CLASS_HI    : natural := 4;
    constant REG_CLASS_LO    : natural := 3;
    constant REG_CLASS_GPR   : std_logic_vector(1 downto 0) := "00";  -- 0-7: EAX-EDI
    constant REG_CLASS_TEMP  : std_logic_vector(1 downto 0) := "01";  -- 8-15: t0-t7
    constant REG_CLASS_SPEC  : std_logic_vector(1 downto 0) := "10";  -- 16-23: EIP, EFLAGS, seg selectors
    constant REG_CLASS_MISC  : std_logic_vector(1 downto 0) := "11";  -- 24-31: seg bases, IMM, ZERO

    -- Register index within class (bits 2:0)
    constant REG_IDX_HI      : natural := 2;
    constant REG_IDX_LO      : natural := 0;

    ---------------------------------------------------------------------------
    -- Register Encoding Constants (5-bit)
    ---------------------------------------------------------------------------
    -- GPRs match x86 encoding (0-7), prefixed to avoid collision with pkg_types 3-bit names
    constant UOP_REG_EAX  : std_logic_vector(4 downto 0) := "00000";
    constant UOP_REG_ECX  : std_logic_vector(4 downto 0) := "00001";
    constant UOP_REG_EDX  : std_logic_vector(4 downto 0) := "00010";
    constant UOP_REG_EBX  : std_logic_vector(4 downto 0) := "00011";
    constant UOP_REG_ESP  : std_logic_vector(4 downto 0) := "00100";
    constant UOP_REG_EBP  : std_logic_vector(4 downto 0) := "00101";
    constant UOP_REG_ESI  : std_logic_vector(4 downto 0) := "00110";
    constant UOP_REG_EDI  : std_logic_vector(4 downto 0) := "00111";

    -- Temporary registers (8-15)
    constant REG_T0       : std_logic_vector(4 downto 0) := "01000";
    constant REG_T1       : std_logic_vector(4 downto 0) := "01001";
    constant REG_T2       : std_logic_vector(4 downto 0) := "01010";
    constant REG_T3       : std_logic_vector(4 downto 0) := "01011";
    constant REG_T4       : std_logic_vector(4 downto 0) := "01100";
    constant REG_T5       : std_logic_vector(4 downto 0) := "01101";
    constant REG_T6       : std_logic_vector(4 downto 0) := "01110";
    constant REG_T7       : std_logic_vector(4 downto 0) := "01111";

    -- Special registers (16-23)
    constant REG_EIP      : std_logic_vector(4 downto 0) := "10000";
    constant REG_EFLAGS   : std_logic_vector(4 downto 0) := "10001";

    -- Segment selectors (18-23)
    constant REG_ES       : std_logic_vector(4 downto 0) := "10010";
    constant REG_CS       : std_logic_vector(4 downto 0) := "10011";
    constant REG_SS       : std_logic_vector(4 downto 0) := "10100";
    constant REG_DS       : std_logic_vector(4 downto 0) := "10101";
    constant REG_FS       : std_logic_vector(4 downto 0) := "10110";
    constant REG_GS       : std_logic_vector(4 downto 0) := "10111";

    -- Segment base addresses (24-29)
    constant REG_SEG_BASE_ES : std_logic_vector(4 downto 0) := "11000";
    constant REG_SEG_BASE_CS : std_logic_vector(4 downto 0) := "11001";
    constant REG_SEG_BASE_SS : std_logic_vector(4 downto 0) := "11010";
    constant REG_SEG_BASE_DS : std_logic_vector(4 downto 0) := "11011";
    constant REG_SEG_BASE_FS : std_logic_vector(4 downto 0) := "11100";
    constant REG_SEG_BASE_GS : std_logic_vector(4 downto 0) := "11101";

    -- Immediate and zero (30-31)
    constant REG_IMM      : std_logic_vector(4 downto 0) := "11110";
    constant REG_ZERO     : std_logic_vector(4 downto 0) := "11111";

    ---------------------------------------------------------------------------
    -- µop Flags Field Constants (4-bit)
    ---------------------------------------------------------------------------
    constant UOP_FLAG_UPDATE_CF : natural := 0;  -- Update carry flag
    constant UOP_FLAG_UPDATE_ZF : natural := 1;  -- Update zero flag
    constant UOP_FLAG_UPDATE_SF : natural := 2;  -- Update sign flag
    constant UOP_FLAG_UPDATE_OF : natural := 3;  -- Update overflow flag

    -- Common flag patterns
    constant UOP_FLAGS_NONE     : std_logic_vector(3 downto 0) := "0000";
    constant UOP_FLAGS_ALL      : std_logic_vector(3 downto 0) := "1111";
    constant UOP_FLAGS_ARITH    : std_logic_vector(3 downto 0) := "1111";  -- All flags
    constant UOP_FLAGS_LOGIC    : std_logic_vector(3 downto 0) := "0110";  -- ZF, SF only
    constant UOP_FLAGS_SHIFT    : std_logic_vector(3 downto 0) := "1111";  -- All flags

    ---------------------------------------------------------------------------
    -- µop Meta Field Constants (5-bit)
    ---------------------------------------------------------------------------
    constant UOP_META_X86_BOUNDARY : natural := 0;  -- Last µop of x86 instruction
    constant UOP_META_SIZE_LO      : natural := 1;  -- Operation size [2:1]
    constant UOP_META_SIZE_HI      : natural := 2;
    constant UOP_META_EXC_CHECK    : natural := 3;  -- May raise exception
    constant UOP_META_PRIVILEGED   : natural := 4;  -- Requires CPL=0

    -- Operation size encoding (meta bits 2:1)
    constant UOP_SIZE_8   : std_logic_vector(1 downto 0) := "00";
    constant UOP_SIZE_16  : std_logic_vector(1 downto 0) := "01";
    constant UOP_SIZE_32  : std_logic_vector(1 downto 0) := "10";
    constant UOP_SIZE_64  : std_logic_vector(1 downto 0) := "11";  -- FPU only

    ---------------------------------------------------------------------------
    -- Branch Condition Codes (4-bit, stored in control[3:0] for BRcc)
    ---------------------------------------------------------------------------
    constant COND_O    : std_logic_vector(3 downto 0) := "0000";  -- OF=1
    constant COND_NO   : std_logic_vector(3 downto 0) := "0001";  -- OF=0
    constant COND_B    : std_logic_vector(3 downto 0) := "0010";  -- CF=1 (B/C/NAE)
    constant COND_NB   : std_logic_vector(3 downto 0) := "0011";  -- CF=0 (NB/NC/AE)
    constant COND_Z    : std_logic_vector(3 downto 0) := "0100";  -- ZF=1 (Z/E)
    constant COND_NZ   : std_logic_vector(3 downto 0) := "0101";  -- ZF=0 (NZ/NE)
    constant COND_BE   : std_logic_vector(3 downto 0) := "0110";  -- CF=1 or ZF=1
    constant COND_NBE  : std_logic_vector(3 downto 0) := "0111";  -- CF=0 and ZF=0 (A)
    constant COND_S    : std_logic_vector(3 downto 0) := "1000";  -- SF=1
    constant COND_NS   : std_logic_vector(3 downto 0) := "1001";  -- SF=0
    constant COND_P    : std_logic_vector(3 downto 0) := "1010";  -- PF=1 (P/PE)
    constant COND_NP   : std_logic_vector(3 downto 0) := "1011";  -- PF=0 (NP/PO)
    constant COND_L    : std_logic_vector(3 downto 0) := "1100";  -- SF!=OF
    constant COND_NL   : std_logic_vector(3 downto 0) := "1101";  -- SF=OF (GE)
    constant COND_LE   : std_logic_vector(3 downto 0) := "1110";  -- ZF=1 or SF!=OF
    constant COND_NLE  : std_logic_vector(3 downto 0) := "1111";  -- ZF=0 and SF=OF (G)

    ---------------------------------------------------------------------------
    -- Control Field Bit Positions (8-bit)
    ---------------------------------------------------------------------------
    constant UOP_CTRL_COND_HI   : natural := 3;   -- [3:0] branch condition
    constant UOP_CTRL_COND_LO   : natural := 0;
    constant UOP_CTRL_LOOP_ZF   : natural := 4;   -- [4] LOOP/REP checks ZF
    constant UOP_CTRL_LOOP_NE   : natural := 7;   -- [7] LOOP/REPNE uses ZF=0
    constant UOP_CTRL_ADDR16    : natural := 5;   -- [5] Address size = 16-bit
    constant UOP_CTRL_LOCK      : natural := 6;   -- [6] LOCK prefix active
    constant UOP_CTRL_SHIFT_CL  : natural := 7;   -- [7] SHLD/SHRD: shift count from ECX
                                                  -- Note: shares bit with UOP_CTRL_LOOP_NE (mutually exclusive ops)

    -- Control field bits for UOP_ADJ and UOP_IN/UOP_OUT
    constant UOP_CTRL_ADJ_SI    : natural := 0;   -- [0] Adjust ESI (UOP_ADJ)
    constant UOP_CTRL_ADJ_DI    : natural := 1;   -- [1] Adjust EDI (UOP_ADJ)
    constant UOP_CTRL_ADJ_DEC   : natural := 2;   -- [2] Decrement (DF=1) when set
    constant UOP_CTRL_IO_IMM    : natural := 3;   -- [3] I/O port from immediate (UOP_IN/UOP_OUT)

    -- Control field bit for LD/ST: use pre-computed effective address
    -- When set, pipeline uses captured eff_addr instead of src1_val
    constant UOP_CTRL_USE_EFFADDR : natural := 4; -- [4] Use eff_addr for LD/ST (GROUP1 mem, etc)

    ---------------------------------------------------------------------------
    -- Forwarding Selection Encodings (2-bit)
    ---------------------------------------------------------------------------
    constant FWD_SEL_RF   : std_logic_vector(1 downto 0) := "00";
    constant FWD_SEL_EX   : std_logic_vector(1 downto 0) := "01";
    constant FWD_SEL_MEM  : std_logic_vector(1 downto 0) := "10";
    constant FWD_SEL_WB   : std_logic_vector(1 downto 0) := "11";

    ---------------------------------------------------------------------------
    -- Helper Function Declarations
    ---------------------------------------------------------------------------

    -- Build a µop from components
    function make_uop(
        opcode  : std_logic_vector(7 downto 0);
        dst     : std_logic_vector(4 downto 0);
        src1    : std_logic_vector(4 downto 0);
        src2    : std_logic_vector(4 downto 0);
        flags   : std_logic_vector(3 downto 0);
        imm     : std_logic_vector(31 downto 0);
        control : std_logic_vector(7 downto 0);
        meta    : std_logic_vector(4 downto 0)
    ) return uop_t;

    -- Extract fields from µop
    function get_opcode(uop : uop_t) return std_logic_vector;
    function get_dst(uop : uop_t) return std_logic_vector;
    function get_src1(uop : uop_t) return std_logic_vector;
    function get_src2(uop : uop_t) return std_logic_vector;
    function get_flags(uop : uop_t) return std_logic_vector;
    function get_imm(uop : uop_t) return std_logic_vector;
    function get_control(uop : uop_t) return std_logic_vector;
    function get_meta(uop : uop_t) return std_logic_vector;

    -- Check if µop marks x86 instruction boundary
    function is_x86_boundary(uop : uop_t) return boolean;

    ---------------------------------------------------------------------------
    -- Register Classification Functions
    ---------------------------------------------------------------------------
    function is_gpr(reg_id : std_logic_vector(4 downto 0)) return boolean;
    function is_temp(reg_id : std_logic_vector(4 downto 0)) return boolean;
    function is_special(reg_id : std_logic_vector(4 downto 0)) return boolean;
    function get_reg_idx(reg_id : std_logic_vector(4 downto 0)) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- µop Classification Functions
    ---------------------------------------------------------------------------
    function is_alu_uop(uop : uop_t) return boolean;
    function is_mem_uop(uop : uop_t) return boolean;
    function is_load_uop(uop : uop_t) return boolean;
    function is_store_uop(uop : uop_t) return boolean;
    function is_io_uop(uop : uop_t) return boolean;
    function is_branch_uop(uop : uop_t) return boolean;
    function is_control_uop(uop : uop_t) return boolean;
    function is_write_uop(uop : uop_t) return boolean;
    function is_muldiv_uop(uop : uop_t) return boolean;
    function is_div_uop(uop : uop_t) return boolean;
    function is_cmpxchg_uop(uop : uop_t) return boolean;
    function is_seg_uop(uop : uop_t) return boolean;
    function is_adj_opcode(uop : uop_t) return boolean;

    ---------------------------------------------------------------------------
    -- Segment Operation Helpers
    ---------------------------------------------------------------------------
    -- Extract segment index from register ID (low 3 bits)
    function get_seg_idx(reg_id : std_logic_vector(4 downto 0)) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- Control Field Helpers
    ---------------------------------------------------------------------------
    function get_branch_cond(uop : uop_t) return std_logic_vector;
    function eval_condition(
        cond   : std_logic_vector(3 downto 0);
        eflags : std_logic_vector(31 downto 0)
    ) return boolean;

    ---------------------------------------------------------------------------
    -- Partial Register (8-bit) Helpers
    ---------------------------------------------------------------------------
    -- Check if 8-bit op targets high byte (AH/CH/DH/BH)
    -- High-byte regs are encoded as 4-7 in ModRM for 8-bit ops
    function is_high_byte_reg(
        reg_id : std_logic_vector(4 downto 0);
        size   : std_logic_vector(1 downto 0)
    ) return boolean;

    -- Map logical 8-bit high byte reg to physical 32-bit GPR
    -- AH(4)->EAX(0), CH(5)->ECX(1), DH(6)->EDX(2), BH(7)->EBX(3)
    function get_phys_reg(
        reg_id : std_logic_vector(4 downto 0);
        size   : std_logic_vector(1 downto 0)
    ) return std_logic_vector;

    -- Compute byte write enable mask from operand size
    -- "0001"=low byte, "0010"=high byte, "0011"=word, "1111"=dword
    function compute_write_mask(
        size    : std_logic_vector(1 downto 0);
        is_high : boolean
    ) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- Template Expansion (for sequencer)
    ---------------------------------------------------------------------------
    function expand_tmpl_opcode(tmpl_op : std_logic_vector(5 downto 0)) return std_logic_vector;
    function resolve_operand(
        op_code    : std_logic_vector(3 downto 0);
        modrm_reg  : std_logic_vector(2 downto 0);
        modrm_rm   : std_logic_vector(2 downto 0);
        opcode_reg : std_logic_vector(2 downto 0)
    ) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- FPU µop Helper Functions
    ---------------------------------------------------------------------------
    -- Check if a µop is an FPU operation
    function is_fpu_uop(uop : uop_t) return boolean;

    -- Extract FPU ALU operation from imm field
    function get_fpu_alu_op(uop : uop_t) return std_logic_vector;

    -- Extract FPU ST(i) index from imm field
    function get_fpu_st_idx(uop : uop_t) return std_logic_vector;

    -- Extract FPU pop count from imm field
    function get_fpu_pop_count(uop : uop_t) return std_logic_vector;

    -- Extract FPU memory size from imm field
    function get_fpu_mem_size(uop : uop_t) return std_logic_vector;

    -- Extract FPU sub-operation (ctrl/stack/seq entry) from imm field
    function get_fpu_subop(uop : uop_t) return std_logic_vector;

    -- Check FPU imm field flags
    function get_fpu_swap_ops(uop : uop_t) return std_logic;
    function get_fpu_dst_st0(uop : uop_t) return std_logic;
    function get_fpu_cmp_eflags(uop : uop_t) return std_logic;

    -- Build FPU immediate field from components
    function make_fpu_imm(
        alu_op     : std_logic_vector(3 downto 0);
        st_idx     : std_logic_vector(2 downto 0);
        pop_count  : std_logic_vector(1 downto 0);
        swap_ops   : std_logic;
        dst_st0    : std_logic;
        cmp_eflags : std_logic;
        mem_size   : std_logic_vector(3 downto 0);
        subop      : std_logic_vector(7 downto 0)
    ) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- Pipeline Stage Interface Records
    ---------------------------------------------------------------------------

    -- Dispatch → Read stage
    type dispatch_read_t is record
        valid   : std_logic;
        uop     : uop_t;
        pc      : std_logic_vector(31 downto 0);  -- x86 instruction PC
        instr_len : unsigned(3 downto 0);
        dst_write_mask : std_logic_vector(3 downto 0);  -- Byte write enable for partial reg
    end record dispatch_read_t;

    constant DISPATCH_READ_RESET : dispatch_read_t := (
        valid   => '0',
        uop     => (others => '0'),
        pc      => (others => '0'),
        instr_len => (others => '0'),
        dst_write_mask => "1111"
    );

    -- Read → Execute stage
    type read_execute_t is record
        valid   : std_logic;
        uop     : uop_t;
        pc      : std_logic_vector(31 downto 0);
        instr_len : unsigned(3 downto 0);
        src1_val: std_logic_vector(31 downto 0);  -- Read operand 1
        src2_val: std_logic_vector(31 downto 0);  -- Read operand 2
        div_hi_val: std_logic_vector(31 downto 0); -- Dividend high (DIV/IDIV)
        dst_write_mask : std_logic_vector(3 downto 0);  -- Byte write enable for partial reg
        dst_old_val : std_logic_vector(31 downto 0);  -- Old dest value for partial reg merge
    end record read_execute_t;

    constant READ_EXECUTE_RESET : read_execute_t := (
        valid    => '0',
        uop      => (others => '0'),
        pc       => (others => '0'),
        instr_len => (others => '0'),
        src1_val => (others => '0'),
        src2_val => (others => '0'),
        div_hi_val => (others => '0'),
        dst_write_mask => "1111",
        dst_old_val => (others => '0')
    );

    -- Execute → Memory stage
    type execute_memory_t is record
        valid    : std_logic;
        uop      : uop_t;
        pc       : std_logic_vector(31 downto 0);
        instr_len : unsigned(3 downto 0);
        result   : std_logic_vector(31 downto 0);  -- ALU result
        result_hi: std_logic_vector(31 downto 0);  -- High result (MUL/DIV)
        addr     : std_logic_vector(31 downto 0);  -- Memory address
        store_val: std_logic_vector(31 downto 0);  -- Value to store
        flags_out: std_logic_vector(31 downto 0);  -- Updated EFLAGS
        branch_taken : std_logic;  -- Branch decision for control uops
        dst_write_mask : std_logic_vector(3 downto 0);  -- Byte write enable for partial reg
        dst_old_val : std_logic_vector(31 downto 0);  -- Old dest value for partial reg merge
    end record execute_memory_t;

    constant EXECUTE_MEMORY_RESET : execute_memory_t := (
        valid     => '0',
        uop       => (others => '0'),
        pc        => (others => '0'),
        instr_len => (others => '0'),
        result    => (others => '0'),
        result_hi => (others => '0'),
        addr      => (others => '0'),
        store_val => (others => '0'),
        flags_out => (others => '0'),
        branch_taken => '0',
        dst_write_mask => "1111",
        dst_old_val => (others => '0')
    );

    -- Memory → Writeback stage
    type memory_writeback_t is record
        valid    : std_logic;
        uop      : uop_t;
        pc       : std_logic_vector(31 downto 0);
        instr_len : unsigned(3 downto 0);
        result   : std_logic_vector(31 downto 0);  -- Final result
        result_hi: std_logic_vector(31 downto 0);  -- High result (MUL/DIV)
        addr     : std_logic_vector(31 downto 0);  -- Branch target (for control uops)
        flags_out: std_logic_vector(31 downto 0);  -- Updated EFLAGS
        branch_taken : std_logic;  -- Branch decision for control uops
        dst_write_mask : std_logic_vector(3 downto 0);  -- Byte write enable for partial reg
        dst_old_val : std_logic_vector(31 downto 0);  -- Old dest value for partial reg merge
    end record memory_writeback_t;

    constant MEMORY_WRITEBACK_RESET : memory_writeback_t := (
        valid     => '0',
        uop       => (others => '0'),
        pc        => (others => '0'),
        instr_len => (others => '0'),
        result    => (others => '0'),
        result_hi => (others => '0'),
        addr      => (others => '0'),
        flags_out => (others => '0'),
        branch_taken => '0',
        dst_write_mask => "1111",
        dst_old_val => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Pipeline Control Bundle
    ---------------------------------------------------------------------------
    type pipeline_ctrl_t is record
        stall    : std_logic;  -- Stall pipeline
        flush    : std_logic;  -- Flush pipeline (branch mispredict, exception)
        flush_pc : std_logic_vector(31 downto 0);  -- Target PC after flush
    end record pipeline_ctrl_t;

    constant PIPELINE_CTRL_RESET : pipeline_ctrl_t := (
        stall    => '0',
        flush    => '0',
        flush_pc => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- NOP µop constant
    ---------------------------------------------------------------------------
    constant UOP_NOP_WORD : uop_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Hierarchical Port Interface Records
    -- Ready for incremental port consolidation of uop_core/uop_pipeline.
    ---------------------------------------------------------------------------

    -- ALU interface: pipeline → ALU
    type alu_req_t is record
        op          : alu_op_t;
        a           : std_logic_vector(31 downto 0);
        b           : std_logic_vector(31 downto 0);
        dividend_hi : std_logic_vector(31 downto 0);
        cf_in       : std_logic;
        op_size     : std_logic_vector(1 downto 0);
    end record alu_req_t;

    constant ALU_REQ_RESET : alu_req_t := (
        op => ALU_NOP, a => (others => '0'), b => (others => '0'),
        dividend_hi => (others => '0'), cf_in => '0', op_size => "10"
    );

    -- ALU interface: ALU → pipeline
    type alu_resp_t is record
        result    : std_logic_vector(31 downto 0);
        result_hi : std_logic_vector(31 downto 0);
        cf        : std_logic;
        zf        : std_logic;
        sf        : std_logic;
        of_flag   : std_logic;
        pf        : std_logic;
        af        : std_logic;
    end record alu_resp_t;

    constant ALU_RESP_RESET : alu_resp_t := (
        result    => (others => '0'),
        result_hi => (others => '0'),
        cf        => '0',
        zf        => '0',
        sf        => '0',
        of_flag   => '0',
        pf        => '0',
        af        => '0'
    );

    -- Register file read interface: pipeline → regfile
    type rf_read_req_t is record
        addr_a  : std_logic_vector(2 downto 0);
        addr_b  : std_logic_vector(2 downto 0);
        sel     : std_logic;  -- 0=executor, 1=uop pipeline
    end record rf_read_req_t;

    constant RF_READ_REQ_RESET : rf_read_req_t := (
        addr_a => (others => '0'),
        addr_b => (others => '0'),
        sel    => '0'
    );

    -- Register file read interface: regfile → pipeline
    type rf_read_resp_t is record
        data_a  : std_logic_vector(31 downto 0);
        data_b  : std_logic_vector(31 downto 0);
        dbg_eax : std_logic_vector(31 downto 0);
        dbg_ecx : std_logic_vector(31 downto 0);
        dbg_edx : std_logic_vector(31 downto 0);
    end record rf_read_resp_t;

    -- Register file write interface: pipeline → regfile
    type rf_write_t is record
        en    : std_logic;
        addr  : std_logic_vector(2 downto 0);
        data  : std_logic_vector(31 downto 0);
        en2   : std_logic;
        addr2 : std_logic_vector(2 downto 0);
        data2 : std_logic_vector(31 downto 0);
    end record rf_write_t;

    constant RF_WRITE_RESET : rf_write_t := (
        en => '0', addr => (others => '0'), data => (others => '0'),
        en2 => '0', addr2 => (others => '0'), data2 => (others => '0')
    );

    -- MMU translation interface: pipeline → MMU
    type mmu_req_t is record
        req    : std_logic;
        linear : std_logic_vector(31 downto 0);
        write  : std_logic;
        user   : std_logic;
    end record mmu_req_t;

    constant MMU_REQ_RESET : mmu_req_t := (
        req => '0', linear => (others => '0'), write => '0', user => '0'
    );

    -- MMU translation interface: MMU → pipeline
    type mmu_resp_t is record
        done  : std_logic;
        fault : std_logic;
        phys  : phys_addr_t;
        error : pf_error_t;
    end record mmu_resp_t;

    -- I/O port interface: pipeline → I/O bus
    type io_req_t is record
        addr     : std_logic_vector(15 downto 0);
        data_out : std_logic_vector(31 downto 0);
        rd       : std_logic;
        wr       : std_logic;
    end record io_req_t;

    constant IO_REQ_RESET : io_req_t := (
        addr => (others => '0'), data_out => (others => '0'),
        rd => '0', wr => '0'
    );

    -- I/O port interface: I/O bus → pipeline
    type io_resp_t is record
        data_in : std_logic_vector(31 downto 0);
        ready   : std_logic;
    end record io_resp_t;

    constant IO_RESP_RESET : io_resp_t := (
        data_in => (others => '0'),
        ready   => '0'
    );

end package uop_pkg;

package body uop_pkg is

    ---------------------------------------------------------------------------
    -- Helper Function Implementations
    ---------------------------------------------------------------------------

    function make_uop(
        opcode  : std_logic_vector(7 downto 0);
        dst     : std_logic_vector(4 downto 0);
        src1    : std_logic_vector(4 downto 0);
        src2    : std_logic_vector(4 downto 0);
        flags   : std_logic_vector(3 downto 0);
        imm     : std_logic_vector(31 downto 0);
        control : std_logic_vector(7 downto 0);
        meta    : std_logic_vector(4 downto 0)
    ) return uop_t is
        variable result : uop_t;
    begin
        result := (others => '0');
        result(UOP_OPCODE_HI downto UOP_OPCODE_LO) := opcode;
        result(UOP_DST_HI downto UOP_DST_LO)       := dst;
        result(UOP_SRC1_HI downto UOP_SRC1_LO)     := src1;
        result(UOP_SRC2_HI downto UOP_SRC2_LO)     := src2;
        result(UOP_FLAGS_HI downto UOP_FLAGS_LO)   := flags;
        result(UOP_IMM_HI downto UOP_IMM_LO)       := imm;
        result(UOP_CTRL_HI downto UOP_CTRL_LO)     := control;
        result(UOP_META_HI downto UOP_META_LO)     := meta;
        return result;
    end function;

    function get_opcode(uop : uop_t) return std_logic_vector is
    begin
        return uop(UOP_OPCODE_HI downto UOP_OPCODE_LO);
    end function;

    function get_dst(uop : uop_t) return std_logic_vector is
    begin
        return uop(UOP_DST_HI downto UOP_DST_LO);
    end function;

    function get_src1(uop : uop_t) return std_logic_vector is
    begin
        return uop(UOP_SRC1_HI downto UOP_SRC1_LO);
    end function;

    function get_src2(uop : uop_t) return std_logic_vector is
    begin
        return uop(UOP_SRC2_HI downto UOP_SRC2_LO);
    end function;

    function get_flags(uop : uop_t) return std_logic_vector is
    begin
        return uop(UOP_FLAGS_HI downto UOP_FLAGS_LO);
    end function;

    function get_imm(uop : uop_t) return std_logic_vector is
    begin
        return uop(UOP_IMM_HI downto UOP_IMM_LO);
    end function;

    function get_control(uop : uop_t) return std_logic_vector is
    begin
        return uop(UOP_CTRL_HI downto UOP_CTRL_LO);
    end function;

    function get_meta(uop : uop_t) return std_logic_vector is
    begin
        return uop(UOP_META_HI downto UOP_META_LO);
    end function;

    function is_x86_boundary(uop : uop_t) return boolean is
    begin
        return uop(UOP_META_LO + UOP_META_X86_BOUNDARY) = '1';
    end function;

    ---------------------------------------------------------------------------
    -- Register Classification Implementations
    ---------------------------------------------------------------------------
    function is_gpr(reg_id : std_logic_vector(4 downto 0)) return boolean is
    begin
        return reg_id(REG_CLASS_HI downto REG_CLASS_LO) = REG_CLASS_GPR;
    end function;

    function is_temp(reg_id : std_logic_vector(4 downto 0)) return boolean is
    begin
        return reg_id(REG_CLASS_HI downto REG_CLASS_LO) = REG_CLASS_TEMP;
    end function;

    function is_special(reg_id : std_logic_vector(4 downto 0)) return boolean is
    begin
        return reg_id(REG_CLASS_HI downto REG_CLASS_LO) = REG_CLASS_SPEC;
    end function;

    function get_reg_idx(reg_id : std_logic_vector(4 downto 0)) return std_logic_vector is
    begin
        return reg_id(REG_IDX_HI downto REG_IDX_LO);
    end function;

    ---------------------------------------------------------------------------
    -- µop Classification Implementations
    ---------------------------------------------------------------------------
    function is_alu_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        -- ALU ops: 0x00-0x0E (basic), 0x10-0x18 (shift), 0x20-0x24 (mul/div)
        return (unsigned(opcode) <= unsigned(UOP_DEC)) or
               (unsigned(opcode) >= unsigned(UOP_SHL) and unsigned(opcode) <= unsigned(UOP_SHRD)) or
               (unsigned(opcode) >= unsigned(UOP_MUL) and unsigned(opcode) <= unsigned(UOP_IDIV)) or
               opcode = UOP_INSTRLEN;
    end function;

    function is_mem_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_LD or opcode = UOP_ST or
               opcode = UOP_LDFLAGS or opcode = UOP_STFLAGS;
    end function;

    function is_load_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_LD or opcode = UOP_LDFLAGS;
    end function;

    function is_store_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_ST or opcode = UOP_STFLAGS;
    end function;

    function is_io_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_IN or opcode = UOP_OUT;
    end function;

    function is_branch_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_BR or opcode = UOP_BRCC or
               opcode = UOP_LOOP or opcode = UOP_BRCXZ or
               opcode = UOP_BRI;
    end function;

    function is_control_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_BR or opcode = UOP_BRCC or
               opcode = UOP_LOOP or opcode = UOP_BRCXZ or
               opcode = UOP_BRI or opcode = UOP_CALL or opcode = UOP_CALLI or
               opcode = UOP_RET;
    end function;

    function is_write_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        -- These do NOT write a register result
        case opcode is
            when UOP_NOP | UOP_CMP | UOP_TEST |
                 UOP_BR | UOP_BRCC | UOP_BRCXZ | UOP_BRI |
                 UOP_ST | UOP_FENCE | UOP_UCODE | UOP_EXECUTOR |
                 UOP_CALL | UOP_CALLI | UOP_RET | UOP_OUT |
                 UOP_SAHF | UOP_FLAG_OP |
                 UOP_STFLAGS | UOP_LDFLAGS |
                 UOP_WRCR | UOP_WRDR |
                 UOP_INVD | UOP_CLFLUSH =>
                return false;
            when others =>
                return true;
        end case;
    end function;

    function is_muldiv_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_MUL or opcode = UOP_IMUL or
               opcode = UOP_DIV or opcode = UOP_IDIV;
    end function;

    function is_div_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_DIV or opcode = UOP_IDIV;
    end function;

    function is_cmpxchg_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_CMPXCHG;
    end function;

    function is_seg_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_LDSEG or opcode = UOP_STSEG;
    end function;

    function is_adj_opcode(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode = UOP_ADJ or opcode = UOP_PUSHADJ or opcode = UOP_POPADJ;
    end function;

    ---------------------------------------------------------------------------
    -- Segment Operation Helper Implementations
    ---------------------------------------------------------------------------
    function get_seg_idx(reg_id : std_logic_vector(4 downto 0)) return std_logic_vector is
    begin
        -- Low 3 bits contain segment index (0=ES, 1=CS, 2=SS, 3=DS, 4=FS, 5=GS)
        return reg_id(2 downto 0);
    end function;

    ---------------------------------------------------------------------------
    -- Control Field Helper Implementations
    ---------------------------------------------------------------------------
    function get_branch_cond(uop : uop_t) return std_logic_vector is
        variable ctrl : std_logic_vector(7 downto 0);
    begin
        ctrl := get_control(uop);
        return ctrl(UOP_CTRL_COND_HI downto UOP_CTRL_COND_LO);
    end function;

    function eval_condition(
        cond   : std_logic_vector(3 downto 0);
        eflags : std_logic_vector(31 downto 0)
    ) return boolean is
        variable cf, zf, sf, of_v, pf : std_logic;
    begin
        cf   := eflags(FLAG_CF);
        pf   := eflags(FLAG_PF);
        zf   := eflags(FLAG_ZF);
        sf   := eflags(FLAG_SF);
        of_v := eflags(FLAG_OF);

        case cond is
            when COND_O   => return of_v = '1';
            when COND_NO  => return of_v = '0';
            when COND_B   => return cf = '1';
            when COND_NB  => return cf = '0';
            when COND_Z   => return zf = '1';
            when COND_NZ  => return zf = '0';
            when COND_BE  => return cf = '1' or zf = '1';
            when COND_NBE => return cf = '0' and zf = '0';
            when COND_S   => return sf = '1';
            when COND_NS  => return sf = '0';
            when COND_P   => return pf = '1';
            when COND_NP  => return pf = '0';
            when COND_L   => return sf /= of_v;
            when COND_NL  => return sf = of_v;
            when COND_LE  => return zf = '1' or sf /= of_v;
            when COND_NLE => return zf = '0' and sf = of_v;
            when others   => return false;
        end case;
    end function;

    ---------------------------------------------------------------------------
    -- Template Expansion Implementations
    ---------------------------------------------------------------------------
    function expand_tmpl_opcode(tmpl_op : std_logic_vector(5 downto 0)) return std_logic_vector is
    begin
        -- Template opcodes map to 8-bit µop opcodes
        -- Encoding matches uop_rom_pkg.vhd TMPL_OP_* constants
        case tmpl_op is
            -- ALU (000000-001110)
            when "000000" => return UOP_NOP;
            when "000001" => return UOP_MOV;
            when "000010" => return UOP_ADD;
            when "000011" => return UOP_ADC;
            when "000100" => return UOP_SUB;
            when "000101" => return UOP_SBB;
            when "000110" => return UOP_AND;
            when "000111" => return UOP_OR;
            when "001000" => return UOP_XOR;
            when "001001" => return UOP_CMP;
            when "001010" => return UOP_TEST;
            when "001011" => return UOP_NOT;
            when "001100" => return UOP_NEG;
            when "001101" => return UOP_INC;
            when "001110" => return UOP_DEC;
            when "001111" => return UOP_BSWAP;
            -- Shift/rotate (010000-011000)
            when "010000" => return UOP_SHL;
            when "010001" => return UOP_SHR;
            when "010010" => return UOP_SAR;
            when "010011" => return UOP_ROL;
            when "010100" => return UOP_ROR;
            when "010101" => return UOP_RCL;
            when "010110" => return UOP_RCR;
            when "010111" => return UOP_SHLD;
            when "011000" => return UOP_SHRD;
            -- Mul/div (011001-011101)
            when "011001" => return UOP_MUL;
            when "011010" => return UOP_IMUL;
            when "011011" => return UOP_IMUL2;
            when "011100" => return UOP_DIV;
            when "011101" => return UOP_IDIV;
            -- BSF/BSR (011110-011111)
            when "011110" => return UOP_BSF;
            when "011111" => return UOP_BSR;
            -- Memory (100000-100011)
            when "100000" => return UOP_LD;
            when "100001" => return UOP_ST;
            when "100010" => return UOP_AGU;
            when "100011" => return UOP_LEA;
            -- Stack adjust (100100-100101)
            when "100100" => return UOP_PUSHADJ;
            when "100101" => return UOP_POPADJ;
            -- Bit test (100110-100111)
            when "100110" => return UOP_BT;
            when "100111" => return UOP_BTS;
            -- Adjust/IO (101000-101010)
            when "101000" => return UOP_ADJ;
            when "101001" => return UOP_IN;
            when "101010" => return UOP_OUT;
            when "101011" => return UOP_INSTRLEN;
            -- Control (101100-110011)
            when "101100" => return UOP_BR;
            when "101101" => return UOP_BRCC;
            when "101110" => return UOP_LOOP;
            when "101111" => return UOP_BRCXZ;
            when "110000" => return UOP_BRI;
            when "110001" => return UOP_CALL;
            when "110010" => return UOP_CALLI;
            when "110011" => return UOP_RET;
            -- Segment (110100-110101)
            when "110100" => return UOP_LDSEG;
            when "110101" => return UOP_STSEG;
            -- Bit test continued (110110-110111)
            when "110110" => return UOP_BTR;
            when "110111" => return UOP_BTC;
            -- EFLAGS operations (111000-111001)
            when "111000" => return UOP_STFLAGS;
            when "111001" => return UOP_LDFLAGS;
            -- FPU operations (111010-111110)
            when "111010" => return UOP_FPU_LD;
            when "111011" => return UOP_FPU_ST;
            when "111100" => return UOP_FPU_LDST;
            when "111101" => return UOP_FPU_ARITH;
            when "111110" => return UOP_FPU_CTRL;
            -- Microcode escape
            when "111111" => return UOP_UCODE;
            when others   => return UOP_NOP;
        end case;
    end function;

    function resolve_operand(
        op_code    : std_logic_vector(3 downto 0);
        modrm_reg  : std_logic_vector(2 downto 0);
        modrm_rm   : std_logic_vector(2 downto 0);
        opcode_reg : std_logic_vector(2 downto 0)
    ) return std_logic_vector is
    begin
        case op_code is
            -- Literal GPRs (0-7)
            when "0000" => return UOP_REG_EAX;
            when "0001" => return UOP_REG_ECX;
            when "0010" => return UOP_REG_EDX;
            when "0011" => return UOP_REG_EBX;
            when "0100" => return UOP_REG_ESP;
            when "0101" => return UOP_REG_EBP;
            when "0110" => return UOP_REG_ESI;
            when "0111" => return UOP_REG_EDI;
            -- ModRM-derived
            when "1000" => return REG_CLASS_GPR & modrm_reg;  -- modrm.reg -> GPR
            when "1001" => return REG_CLASS_GPR & modrm_rm;   -- modrm.rm -> GPR
            -- Opcode-embedded register
            when "1010" => return REG_CLASS_GPR & opcode_reg; -- opcode[2:0] -> GPR
            -- Immediate/displacement
            when "1011" => return REG_IMM;   -- Immediate
            when "1100" => return REG_IMM;   -- Displacement (also via imm field)
            -- Temporaries
            when "1101" => return REG_T0;
            when "1110" => return REG_T1;
            when "1111" => return REG_T2;
            when others => return REG_ZERO;
        end case;
    end function;

    ---------------------------------------------------------------------------
    -- Partial Register (8-bit) Helper Implementations
    ---------------------------------------------------------------------------

    function is_high_byte_reg(
        reg_id : std_logic_vector(4 downto 0);
        size   : std_logic_vector(1 downto 0)
    ) return boolean is
    begin
        -- AH=4, CH=5, DH=6, BH=7 in ModRM encoding for 8-bit ops
        -- These map to reg[2]=1 in the low 3 bits for GPR class
        return size = UOP_SIZE_8 and is_gpr(reg_id) and reg_id(2) = '1';
    end function;

    function get_phys_reg(
        reg_id : std_logic_vector(4 downto 0);
        size   : std_logic_vector(1 downto 0)
    ) return std_logic_vector is
    begin
        -- For high-byte regs (AH/CH/DH/BH = 4-7), map to physical GPR 0-3
        if is_high_byte_reg(reg_id, size) then
            -- Clear bit 2 to get physical register: 4->0, 5->1, 6->2, 7->3
            return reg_id(4 downto 3) & '0' & reg_id(1 downto 0);
        else
            return reg_id;
        end if;
    end function;

    function compute_write_mask(
        size    : std_logic_vector(1 downto 0);
        is_high : boolean
    ) return std_logic_vector is
    begin
        case size is
            when UOP_SIZE_8 =>
                if is_high then
                    return "0010";  -- High byte (bits 15:8)
                else
                    return "0001";  -- Low byte (bits 7:0)
                end if;
            when UOP_SIZE_16 =>
                return "0011";  -- Word (bits 15:0)
            when others =>
                return "1111";  -- Dword (all 32 bits)
        end case;
    end function;

    ---------------------------------------------------------------------------
    -- FPU µop Helper Function Implementations
    ---------------------------------------------------------------------------

    function is_fpu_uop(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        return opcode >= UOP_FPU_LD and opcode <= UOP_FPU_CMOV;
    end function;

    function get_fpu_alu_op(uop : uop_t) return std_logic_vector is
        variable imm : std_logic_vector(31 downto 0);
    begin
        imm := get_imm(uop);
        return imm(FPU_IMM_ALU_OP_HI downto FPU_IMM_ALU_OP_LO);
    end function;

    function get_fpu_st_idx(uop : uop_t) return std_logic_vector is
        variable imm : std_logic_vector(31 downto 0);
    begin
        imm := get_imm(uop);
        return imm(FPU_IMM_ST_IDX_HI downto FPU_IMM_ST_IDX_LO);
    end function;

    function get_fpu_pop_count(uop : uop_t) return std_logic_vector is
        variable imm : std_logic_vector(31 downto 0);
    begin
        imm := get_imm(uop);
        return imm(FPU_IMM_POP_CNT_HI downto FPU_IMM_POP_CNT_LO);
    end function;

    function get_fpu_mem_size(uop : uop_t) return std_logic_vector is
        variable imm : std_logic_vector(31 downto 0);
    begin
        imm := get_imm(uop);
        return imm(FPU_IMM_MEM_SZ_HI downto FPU_IMM_MEM_SZ_LO);
    end function;

    function get_fpu_subop(uop : uop_t) return std_logic_vector is
        variable imm : std_logic_vector(31 downto 0);
    begin
        imm := get_imm(uop);
        return imm(FPU_IMM_SUBOP_HI downto FPU_IMM_SUBOP_LO);
    end function;

    function get_fpu_swap_ops(uop : uop_t) return std_logic is
        variable imm : std_logic_vector(31 downto 0);
    begin
        imm := get_imm(uop);
        return imm(FPU_IMM_SWAP_OPS);
    end function;

    function get_fpu_dst_st0(uop : uop_t) return std_logic is
        variable imm : std_logic_vector(31 downto 0);
    begin
        imm := get_imm(uop);
        return imm(FPU_IMM_DST_ST0);
    end function;

    function get_fpu_cmp_eflags(uop : uop_t) return std_logic is
        variable imm : std_logic_vector(31 downto 0);
    begin
        imm := get_imm(uop);
        return imm(FPU_IMM_CMP_EFLAGS);
    end function;

    function make_fpu_imm(
        alu_op     : std_logic_vector(3 downto 0);
        st_idx     : std_logic_vector(2 downto 0);
        pop_count  : std_logic_vector(1 downto 0);
        swap_ops   : std_logic;
        dst_st0    : std_logic;
        cmp_eflags : std_logic;
        mem_size   : std_logic_vector(3 downto 0);
        subop      : std_logic_vector(7 downto 0)
    ) return std_logic_vector is
        variable result : std_logic_vector(31 downto 0);
    begin
        result := (others => '0');
        result(FPU_IMM_ALU_OP_HI downto FPU_IMM_ALU_OP_LO) := alu_op;
        result(FPU_IMM_ST_IDX_HI downto FPU_IMM_ST_IDX_LO) := st_idx;
        result(FPU_IMM_POP_CNT_HI downto FPU_IMM_POP_CNT_LO) := pop_count;
        result(FPU_IMM_SWAP_OPS) := swap_ops;
        result(FPU_IMM_DST_ST0) := dst_st0;
        result(FPU_IMM_CMP_EFLAGS) := cmp_eflags;
        result(FPU_IMM_MEM_SZ_HI downto FPU_IMM_MEM_SZ_LO) := mem_size;
        result(FPU_IMM_SUBOP_HI downto FPU_IMM_SUBOP_LO) := subop;
        return result;
    end function;

end package body uop_pkg;
