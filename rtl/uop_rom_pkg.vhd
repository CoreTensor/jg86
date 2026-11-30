-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 CPU Micro-Operation ROM Entry Definitions
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package uop_rom_pkg is

    ---------------------------------------------------------------------------
    -- ROM Entry Type (128-bit)
    ---------------------------------------------------------------------------
    subtype rom_entry_t is std_logic_vector(127 downto 0);

    ---------------------------------------------------------------------------
    -- ROM Entry Bit Field Positions
    ---------------------------------------------------------------------------
    -- [127:125] count      3b  (0-5 templates valid)
    constant ROM_COUNT_HI     : natural := 127;
    constant ROM_COUNT_LO     : natural := 125;

    -- [124:114] ucode_addr 11b (microcode sequencer address)
    constant ROM_UCODE_ADDR_HI : natural := 124;
    constant ROM_UCODE_ADDR_LO : natural := 114;

    -- [113:108] reserved   6b
    constant ROM_RESERVED_HI  : natural := 113;
    constant ROM_RESERVED_LO  : natural := 108;

    -- [107:88] template0   20b
    constant ROM_TMPL0_HI     : natural := 107;
    constant ROM_TMPL0_LO     : natural := 88;

    -- [87:68] template1    20b
    constant ROM_TMPL1_HI     : natural := 87;
    constant ROM_TMPL1_LO     : natural := 68;

    -- [67:48] template2    20b
    constant ROM_TMPL2_HI     : natural := 67;
    constant ROM_TMPL2_LO     : natural := 48;

    -- [47:28] template3    20b
    constant ROM_TMPL3_HI     : natural := 47;
    constant ROM_TMPL3_LO     : natural := 28;

    -- [27:8] template4     20b
    constant ROM_TMPL4_HI     : natural := 27;
    constant ROM_TMPL4_LO     : natural := 8;

    -- [7:0] flags          8b
    constant ROM_FLAGS_HI     : natural := 7;
    constant ROM_FLAGS_LO     : natural := 0;

    ---------------------------------------------------------------------------
    -- Template Type (20-bit compressed µop)
    ---------------------------------------------------------------------------
    subtype template_t is std_logic_vector(19 downto 0);

    ---------------------------------------------------------------------------
    -- Template Bit Field Positions
    ---------------------------------------------------------------------------
    -- [19:14] opcode  6b
    constant TMPL_OPCODE_HI   : natural := 19;
    constant TMPL_OPCODE_LO   : natural := 14;

    -- [13:10] dst     4b
    constant TMPL_DST_HI      : natural := 13;
    constant TMPL_DST_LO      : natural := 10;

    -- [9:6] src1      4b
    constant TMPL_SRC1_HI     : natural := 9;
    constant TMPL_SRC1_LO     : natural := 6;

    -- [5:2] src2      4b
    constant TMPL_SRC2_HI     : natural := 5;
    constant TMPL_SRC2_LO     : natural := 2;

    -- [1:0] flags     2b
    constant TMPL_FLAGS_HI    : natural := 1;
    constant TMPL_FLAGS_LO    : natural := 0;

    ---------------------------------------------------------------------------
    -- Template Opcode Constants (6-bit, maps to 8-bit µop opcode)
    ---------------------------------------------------------------------------
    -- ALU operations
    constant TMPL_OP_NOP    : std_logic_vector(5 downto 0) := "000000";
    constant TMPL_OP_MOV    : std_logic_vector(5 downto 0) := "000001";
    constant TMPL_OP_ADD    : std_logic_vector(5 downto 0) := "000010";
    constant TMPL_OP_ADC    : std_logic_vector(5 downto 0) := "000011";
    constant TMPL_OP_SUB    : std_logic_vector(5 downto 0) := "000100";
    constant TMPL_OP_SBB    : std_logic_vector(5 downto 0) := "000101";
    constant TMPL_OP_AND    : std_logic_vector(5 downto 0) := "000110";
    constant TMPL_OP_OR     : std_logic_vector(5 downto 0) := "000111";
    constant TMPL_OP_XOR    : std_logic_vector(5 downto 0) := "001000";
    constant TMPL_OP_CMP    : std_logic_vector(5 downto 0) := "001001";
    constant TMPL_OP_TEST   : std_logic_vector(5 downto 0) := "001010";
    constant TMPL_OP_NOT    : std_logic_vector(5 downto 0) := "001011";
    constant TMPL_OP_NEG    : std_logic_vector(5 downto 0) := "001100";
    constant TMPL_OP_INC    : std_logic_vector(5 downto 0) := "001101";
    constant TMPL_OP_DEC    : std_logic_vector(5 downto 0) := "001110";
    constant TMPL_OP_BSWAP  : std_logic_vector(5 downto 0) := "001111";

    -- Shift/rotate
    constant TMPL_OP_SHL    : std_logic_vector(5 downto 0) := "010000";
    constant TMPL_OP_SHR    : std_logic_vector(5 downto 0) := "010001";
    constant TMPL_OP_SAR    : std_logic_vector(5 downto 0) := "010010";
    constant TMPL_OP_ROL    : std_logic_vector(5 downto 0) := "010011";
    constant TMPL_OP_ROR    : std_logic_vector(5 downto 0) := "010100";
    constant TMPL_OP_RCL    : std_logic_vector(5 downto 0) := "010101";
    constant TMPL_OP_RCR    : std_logic_vector(5 downto 0) := "010110";
    constant TMPL_OP_SHLD   : std_logic_vector(5 downto 0) := "010111";
    constant TMPL_OP_SHRD   : std_logic_vector(5 downto 0) := "011000";

    -- Multiply/divide
    constant TMPL_OP_MUL    : std_logic_vector(5 downto 0) := "011001";
    constant TMPL_OP_IMUL   : std_logic_vector(5 downto 0) := "011010";
    constant TMPL_OP_IMUL2  : std_logic_vector(5 downto 0) := "011011";  -- 2-operand IMUL
    constant TMPL_OP_DIV    : std_logic_vector(5 downto 0) := "011100";
    constant TMPL_OP_IDIV   : std_logic_vector(5 downto 0) := "011101";
    constant TMPL_OP_BSF    : std_logic_vector(5 downto 0) := "011110";  -- Bit Scan Forward
    constant TMPL_OP_BSR    : std_logic_vector(5 downto 0) := "011111";  -- Bit Scan Reverse

    -- Bit test operations (handled specially in pipeline, not via ALU)
    constant TMPL_OP_BT     : std_logic_vector(5 downto 0) := "100110";  -- Bit Test
    constant TMPL_OP_BTS    : std_logic_vector(5 downto 0) := "100111";  -- Bit Test and Set
    constant TMPL_OP_BTR    : std_logic_vector(5 downto 0) := "110110";  -- Bit Test and Reset
    constant TMPL_OP_BTC    : std_logic_vector(5 downto 0) := "110111";  -- Bit Test and Complement

    -- Memory
    constant TMPL_OP_LD     : std_logic_vector(5 downto 0) := "100000";
    constant TMPL_OP_ST     : std_logic_vector(5 downto 0) := "100001";
    constant TMPL_OP_AGU    : std_logic_vector(5 downto 0) := "100010";
    constant TMPL_OP_LEA    : std_logic_vector(5 downto 0) := "100011";

    -- Stack operations (implicit operand-size adjustment)
    constant TMPL_OP_PUSHADJ : std_logic_vector(5 downto 0) := "100100";  -- ESP = ESP - opsize
    constant TMPL_OP_POPADJ  : std_logic_vector(5 downto 0) := "100101";  -- ESP = ESP + opsize

    -- Adjust/IO
    constant TMPL_OP_ADJ    : std_logic_vector(5 downto 0) := "101000";  -- Adjust (string/BCD)
    constant TMPL_OP_IN     : std_logic_vector(5 downto 0) := "101001";  -- IN from port
    constant TMPL_OP_OUT    : std_logic_vector(5 downto 0) := "101010";  -- OUT to port
    constant TMPL_OP_INSTRLEN : std_logic_vector(5 downto 0) := "101011";  -- Instruction length immediate

    -- Control flow
    constant TMPL_OP_BR     : std_logic_vector(5 downto 0) := "101100";  -- Branch relative (EIP += imm)
    constant TMPL_OP_BRCC   : std_logic_vector(5 downto 0) := "101101";  -- Conditional branch relative
    constant TMPL_OP_LOOP   : std_logic_vector(5 downto 0) := "101110";  -- LOOP: dec ECX, branch if not zero
    constant TMPL_OP_BRCXZ  : std_logic_vector(5 downto 0) := "101111";  -- Branch if ECX is zero
    constant TMPL_OP_BRI    : std_logic_vector(5 downto 0) := "110000";  -- Branch indirect (EIP = src1)
    constant TMPL_OP_CALL   : std_logic_vector(5 downto 0) := "110001";  -- CALL: push next_eip, branch rel
    constant TMPL_OP_CALLI  : std_logic_vector(5 downto 0) := "110010";  -- CALL indirect: push next_eip, branch to src1
    constant TMPL_OP_RET    : std_logic_vector(5 downto 0) := "110011";  -- RET: pop return addr, branch to it

    -- Segment
    constant TMPL_OP_LDSEG  : std_logic_vector(5 downto 0) := "110100";
    constant TMPL_OP_STSEG  : std_logic_vector(5 downto 0) := "110101";

    -- String/IO aliases (reuse existing ops)
    constant TMPL_OP_INS    : std_logic_vector(5 downto 0) := TMPL_OP_IN;
    constant TMPL_OP_OUTS   : std_logic_vector(5 downto 0) := TMPL_OP_OUT;

    -- EFLAGS operations (implicit source/dest)
    constant TMPL_OP_STFLAGS : std_logic_vector(5 downto 0) := "111000";  -- Store EFLAGS to [src1]
    constant TMPL_OP_LDFLAGS : std_logic_vector(5 downto 0) := "111001";  -- Load [src1] to EFLAGS

    -- System (expanded via ucode_addr)
    constant TMPL_OP_UCODE  : std_logic_vector(5 downto 0) := "111111";

    -- FPU operations (111010-111110)
    constant TMPL_OP_FPU_LD   : std_logic_vector(5 downto 0) := "111010";  -- FPU load from memory
    constant TMPL_OP_FPU_ST   : std_logic_vector(5 downto 0) := "111011";  -- FPU store to memory
    constant TMPL_OP_FPU_LDST : std_logic_vector(5 downto 0) := "111100";  -- FPU reg-to-reg (FLD ST(i))
    constant TMPL_OP_FPU_ARITH: std_logic_vector(5 downto 0) := "111101";  -- FPU ALU operation
    constant TMPL_OP_FPU_CTRL : std_logic_vector(5 downto 0) := "111110";  -- FPU control/stack/wait/cmp

    ---------------------------------------------------------------------------
    -- Template Operand Codes (4-bit)
    ---------------------------------------------------------------------------
    -- Literal GPRs (0-7)
    constant OP_EAX         : std_logic_vector(3 downto 0) := "0000";
    constant OP_ECX         : std_logic_vector(3 downto 0) := "0001";
    constant OP_EDX         : std_logic_vector(3 downto 0) := "0010";
    constant OP_EBX         : std_logic_vector(3 downto 0) := "0011";
    constant OP_ESP         : std_logic_vector(3 downto 0) := "0100";
    constant OP_EBP         : std_logic_vector(3 downto 0) := "0101";
    constant OP_ESI         : std_logic_vector(3 downto 0) := "0110";
    constant OP_EDI         : std_logic_vector(3 downto 0) := "0111";

    -- ModRM-derived operands (8-9)
    constant OP_MODRM_REG   : std_logic_vector(3 downto 0) := "1000";  -- /r field
    constant OP_MODRM_RM    : std_logic_vector(3 downto 0) := "1001";  -- r/m field

    -- Opcode-embedded register (10)
    constant OP_OPCODE_REG  : std_logic_vector(3 downto 0) := "1010";  -- opcode[2:0]

    -- Immediate and displacement (11-12)
    constant OP_IMM         : std_logic_vector(3 downto 0) := "1011";  -- Immediate value
    constant OP_DISP        : std_logic_vector(3 downto 0) := "1100";  -- Displacement

    -- Temporary registers (13-15)
    constant OP_T0          : std_logic_vector(3 downto 0) := "1101";
    constant OP_T1          : std_logic_vector(3 downto 0) := "1110";
    constant OP_T2          : std_logic_vector(3 downto 0) := "1111";

    ---------------------------------------------------------------------------
    -- ROM Entry Flags (8-bit)
    ---------------------------------------------------------------------------
    constant ROM_FLAG_MODRM      : natural := 0;  -- Instruction has ModRM byte
    constant ROM_FLAG_PREFIX_66  : natural := 1;  -- Has 66h operand-size prefix
    constant ROM_FLAG_PREFIX_67  : natural := 2;  -- Has 67h address-size prefix
    constant ROM_FLAG_IMM8       : natural := 3;  -- Has 8-bit immediate
    constant ROM_FLAG_IMM16_32   : natural := 4;  -- Has 16/32-bit immediate
    constant ROM_FLAG_REL8       : natural := 5;  -- Has 8-bit relative offset
    constant ROM_FLAG_REL16_32   : natural := 6;  -- Has 16/32-bit relative offset
    constant ROM_FLAG_LOCK       : natural := 7;  -- LOCK prefix valid

    ---------------------------------------------------------------------------
    -- ROM Entry Flags Byte Constants (common combinations for ROM init)
    ---------------------------------------------------------------------------
    constant ROM_FLAGS_NONE       : std_logic_vector(7 downto 0) := x"00";
    constant ROM_FLAGS_MODRM      : std_logic_vector(7 downto 0) := x"01";  -- ModRM only
    constant ROM_FLAGS_IMM8       : std_logic_vector(7 downto 0) := x"08";  -- IMM8 only
    constant ROM_FLAGS_IMM16_32   : std_logic_vector(7 downto 0) := x"10";  -- IMM16/32 only
    constant ROM_FLAGS_MODRM_IMM8 : std_logic_vector(7 downto 0) := x"09";  -- ModRM + IMM8
    constant ROM_FLAGS_MODRM_IMM  : std_logic_vector(7 downto 0) := x"11";  -- ModRM + IMM16/32
    constant ROM_FLAGS_REL8       : std_logic_vector(7 downto 0) := x"20";  -- REL8 only
    constant ROM_FLAGS_REL16_32   : std_logic_vector(7 downto 0) := x"40";  -- REL16/32 only

    ---------------------------------------------------------------------------
    -- Template Flags (2-bit)
    ---------------------------------------------------------------------------
    constant TMPL_FLAG_UPDATE_FLAGS : natural := 0;  -- Update EFLAGS
    constant TMPL_FLAG_X86_BOUNDARY : natural := 1;  -- Last µop of x86 instr

    ---------------------------------------------------------------------------
    -- Helper Function Declarations
    ---------------------------------------------------------------------------

    -- Build a ROM entry from components
    function make_rom_entry(
        count      : std_logic_vector(2 downto 0);
        ucode_addr : std_logic_vector(10 downto 0);
        template0  : template_t;
        template1  : template_t;
        template2  : template_t;
        template3  : template_t;
        template4  : template_t;
        flags      : std_logic_vector(7 downto 0)
    ) return rom_entry_t;

    -- Build a template from components
    function make_template(
        opcode : std_logic_vector(5 downto 0);
        dst    : std_logic_vector(3 downto 0);
        src1   : std_logic_vector(3 downto 0);
        src2   : std_logic_vector(3 downto 0);
        flags  : std_logic_vector(1 downto 0)
    ) return template_t;

    -- Extract fields from ROM entry
    function get_rom_count(entry : rom_entry_t) return std_logic_vector;
    function get_rom_ucode_addr(entry : rom_entry_t) return std_logic_vector;
    function get_rom_flags(entry : rom_entry_t) return std_logic_vector;

    -- Extract template N from ROM entry (0-4)
    function get_template_n(entry : rom_entry_t; n : natural) return template_t;

    -- Extract fields from template
    function get_tmpl_opcode(tmpl : template_t) return std_logic_vector;
    function get_tmpl_dst(tmpl : template_t) return std_logic_vector;
    function get_tmpl_src1(tmpl : template_t) return std_logic_vector;
    function get_tmpl_src2(tmpl : template_t) return std_logic_vector;
    function get_tmpl_flags(tmpl : template_t) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- Reset Constants
    ---------------------------------------------------------------------------
    constant TEMPLATE_NOP : template_t := (others => '0');
    constant ROM_ENTRY_NOP : rom_entry_t := (others => '0');

end package uop_rom_pkg;

package body uop_rom_pkg is

    ---------------------------------------------------------------------------
    -- Helper Function Implementations
    ---------------------------------------------------------------------------

    function make_rom_entry(
        count      : std_logic_vector(2 downto 0);
        ucode_addr : std_logic_vector(10 downto 0);
        template0  : template_t;
        template1  : template_t;
        template2  : template_t;
        template3  : template_t;
        template4  : template_t;
        flags      : std_logic_vector(7 downto 0)
    ) return rom_entry_t is
        variable result : rom_entry_t;
    begin
        result := (others => '0');
        result(ROM_COUNT_HI downto ROM_COUNT_LO)           := count;
        result(ROM_UCODE_ADDR_HI downto ROM_UCODE_ADDR_LO) := ucode_addr;
        -- Reserved bits remain zero
        result(ROM_TMPL0_HI downto ROM_TMPL0_LO)           := template0;
        result(ROM_TMPL1_HI downto ROM_TMPL1_LO)           := template1;
        result(ROM_TMPL2_HI downto ROM_TMPL2_LO)           := template2;
        result(ROM_TMPL3_HI downto ROM_TMPL3_LO)           := template3;
        result(ROM_TMPL4_HI downto ROM_TMPL4_LO)           := template4;
        result(ROM_FLAGS_HI downto ROM_FLAGS_LO)           := flags;
        return result;
    end function;

    function make_template(
        opcode : std_logic_vector(5 downto 0);
        dst    : std_logic_vector(3 downto 0);
        src1   : std_logic_vector(3 downto 0);
        src2   : std_logic_vector(3 downto 0);
        flags  : std_logic_vector(1 downto 0)
    ) return template_t is
        variable result : template_t;
    begin
        result := (others => '0');
        result(TMPL_OPCODE_HI downto TMPL_OPCODE_LO) := opcode;
        result(TMPL_DST_HI downto TMPL_DST_LO)       := dst;
        result(TMPL_SRC1_HI downto TMPL_SRC1_LO)     := src1;
        result(TMPL_SRC2_HI downto TMPL_SRC2_LO)     := src2;
        result(TMPL_FLAGS_HI downto TMPL_FLAGS_LO)   := flags;
        return result;
    end function;

    function get_rom_count(entry : rom_entry_t) return std_logic_vector is
    begin
        return entry(ROM_COUNT_HI downto ROM_COUNT_LO);
    end function;

    function get_rom_ucode_addr(entry : rom_entry_t) return std_logic_vector is
    begin
        return entry(ROM_UCODE_ADDR_HI downto ROM_UCODE_ADDR_LO);
    end function;

    function get_rom_flags(entry : rom_entry_t) return std_logic_vector is
    begin
        return entry(ROM_FLAGS_HI downto ROM_FLAGS_LO);
    end function;

    function get_template_n(entry : rom_entry_t; n : natural) return template_t is
    begin
        case n is
            when 0 => return entry(ROM_TMPL0_HI downto ROM_TMPL0_LO);
            when 1 => return entry(ROM_TMPL1_HI downto ROM_TMPL1_LO);
            when 2 => return entry(ROM_TMPL2_HI downto ROM_TMPL2_LO);
            when 3 => return entry(ROM_TMPL3_HI downto ROM_TMPL3_LO);
            when 4 => return entry(ROM_TMPL4_HI downto ROM_TMPL4_LO);
            when others => return TEMPLATE_NOP;
        end case;
    end function;

    function get_tmpl_opcode(tmpl : template_t) return std_logic_vector is
    begin
        return tmpl(TMPL_OPCODE_HI downto TMPL_OPCODE_LO);
    end function;

    function get_tmpl_dst(tmpl : template_t) return std_logic_vector is
    begin
        return tmpl(TMPL_DST_HI downto TMPL_DST_LO);
    end function;

    function get_tmpl_src1(tmpl : template_t) return std_logic_vector is
    begin
        return tmpl(TMPL_SRC1_HI downto TMPL_SRC1_LO);
    end function;

    function get_tmpl_src2(tmpl : template_t) return std_logic_vector is
    begin
        return tmpl(TMPL_SRC2_HI downto TMPL_SRC2_LO);
    end function;

    function get_tmpl_flags(tmpl : template_t) return std_logic_vector is
    begin
        return tmpl(TMPL_FLAGS_HI downto TMPL_FLAGS_LO);
    end function;

end package body uop_rom_pkg;
