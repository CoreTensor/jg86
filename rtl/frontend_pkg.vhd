-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Frontend Package
-- VHDL-2008
--
-- Types and constants for the front-end (fetch/decode) pipeline stage.
-- Defines the decoded instruction record that passes from front-end to back-end.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.decode_pkg.all;

package frontend_pkg is

    ---------------------------------------------------------------------------
    -- I-Cache Configuration Constants (2-way set-associative)
    ---------------------------------------------------------------------------
    constant ICACHE_SIZE_BYTES   : natural := 4096;        -- 4KB total
    constant ICACHE_LINE_BYTES   : natural := 32;          -- 32B per line
    constant ICACHE_NUM_WAYS     : natural := 2;           -- 2-way set-associative
    constant ICACHE_NUM_SETS     : natural := ICACHE_SIZE_BYTES / (ICACHE_LINE_BYTES * ICACHE_NUM_WAYS);  -- 64 sets
    constant ICACHE_OFFSET_BITS  : natural := log2(ICACHE_LINE_BYTES);
    constant ICACHE_INDEX_BITS   : natural := log2(ICACHE_NUM_SETS);
    constant ICACHE_TAG_BITS     : natural := 32 - ICACHE_INDEX_BITS - ICACHE_OFFSET_BITS;

    -- I-cache line type (32 bytes = 256 bits)
    subtype icache_line_t is std_logic_vector(ICACHE_LINE_BYTES * 8 - 1 downto 0);

    -- I-cache tag type (21 bits for 2-way)
    subtype icache_tag_t is std_logic_vector(ICACHE_TAG_BITS - 1 downto 0);

    -- I-cache index type (6 bits for 64 sets)
    subtype icache_index_t is std_logic_vector(ICACHE_INDEX_BITS - 1 downto 0);

    -- I-cache offset type (5 bits)
    subtype icache_offset_t is std_logic_vector(ICACHE_OFFSET_BITS - 1 downto 0);

    ---------------------------------------------------------------------------
    -- Fetch Buffer Configuration Constants
    ---------------------------------------------------------------------------
    constant IFETCH_BUF_BYTES    : natural := 32;          -- 32B stream buffer
    constant IFETCH_BUF_PTR_BITS : natural := 5;           -- 5-bit pointers (0-31)
    constant MAX_INSTR_BYTES     : natural := 15;          -- Max x86 instruction length

    ---------------------------------------------------------------------------
    -- Decoded FIFO Configuration Constants
    ---------------------------------------------------------------------------
    constant DECODED_FIFO_DEPTH  : natural := 4;           -- 4-entry FIFO

    ---------------------------------------------------------------------------
    -- I-Cache States
    ---------------------------------------------------------------------------
    type icache_state_t is (
        IC_IDLE,        -- Ready for lookup
        IC_MISS_WAIT,   -- Waiting for refill request to be accepted
        IC_REFILL       -- Refilling cache line
    );

    ---------------------------------------------------------------------------
    -- Fetch Buffer States
    ---------------------------------------------------------------------------
    type ifetch_buf_state_t is (
        IFB_EMPTY,      -- Buffer empty, need fill
        IFB_FILLING,    -- Fill in progress
        IFB_READY       -- Data available for consumption
    );

    ---------------------------------------------------------------------------
    -- Front-End FSM States
    ---------------------------------------------------------------------------
    type frontend_state_t is (
        FE_IDLE,            -- Waiting for backend ready
        FE_TRANSLATE,       -- Request EIP translation from TLB
        FE_ICACHE_WAIT,     -- Wait for I-cache hit/miss
        FE_FILL_BUFFER,     -- Fill fetch buffer from I-cache line
        FE_PREFIX_SCAN,     -- Scan for prefix bytes
        FE_DECODE_WAIT,     -- Wait for decode ROM latency
        FE_FETCH_MODRM,     -- Fetch ModR/M byte
        FE_FETCH_SIB,       -- Fetch SIB byte
        FE_FETCH_DISP,      -- Fetch displacement bytes
        FE_FETCH_IMM,       -- Fetch immediate bytes
        FE_OUTPUT,          -- Output decoded instruction to FIFO
        FE_REFILL_WAIT      -- Wait for I-cache refill
    );

    ---------------------------------------------------------------------------
    -- Decoded Instruction Record
    ---------------------------------------------------------------------------
    -- This record carries all decoded instruction information from front-end
    -- to back-end via the decoded FIFO (~280 bits total).
    type decoded_instr_t is record
        -- Instruction addresses
        eip              : word_t;                          -- Instruction pointer (32 bits)
        eff_addr         : word_t;                          -- Effective address (if computed) (32 bits)
        imm32            : word_t;                          -- Immediate value (sign-extended) (32 bits)

        -- Instruction length and canonical instruction ID
        instr_len        : unsigned(3 downto 0);            -- Instruction length in bytes (4 bits)
        instr_id         : instr_id_t;                      -- Canonical instruction ID (8 bits)
        jcc_cond         : std_logic_vector(3 downto 0);    -- Condition code for INSTR_JCC
        ucode_addr       : ucode_addr_t;                    -- Pre-computed microcode entry point (11 bits)

        -- ModR/M fields
        modrm_valid      : std_logic;                       -- ModR/M byte present
        modrm_reg        : std_logic_vector(2 downto 0);    -- Reg field (3 bits)
        modrm_rm         : std_logic_vector(2 downto 0);    -- R/M field (3 bits)
        modrm_is_reg     : std_logic;                       -- R/M is register (mod=11)
        eff_addr_valid   : std_logic;                       -- Effective address computed
        imm_valid        : std_logic;                       -- Immediate value valid

        -- SIB scale (for address calculation)
        sib_scale        : std_logic_vector(1 downto 0);    -- Scale (2 bits)

        -- AGU: Resolved address registers (decoder computes, executor reads)
        addr_base_reg    : std_logic_vector(2 downto 0);    -- GPR index for base
        addr_index_reg   : std_logic_vector(2 downto 0);    -- GPR index for index
        addr_has_base    : std_logic;                       -- Base register needed
        addr_has_index   : std_logic;                       -- Index register needed

        -- Segment override
        segment          : seg_addr_t;                      -- Effective segment (3 bits)

        -- Decode ROM entry (latched) — single source of truth for decode fields.
        -- Extract fields via decode_pkg constants: DEC_OPD_CLASS_*, DEC_OP_CLASS_*,
        -- DEC_ALU_OP_*, DEC_UPD_FLAGS, DEC_MEM_READ, DEC_MEM_WRITE, DEC_HAS_IMM.
        dec_entry        : decode_entry_t;                  -- Full decode ROM entry (33 bits)

        -- Prefix accumulator
        prefix_op_sz     : std_logic;                       -- Operand size prefix (66h)
        prefix_addr_sz   : std_logic;                       -- Address size prefix (67h)
        prefix_rep       : std_logic;                       -- REP/REPE prefix (F3h)
        prefix_repne     : std_logic;                       -- REPNE prefix (F2h)
        prefix_lock      : std_logic;                       -- LOCK prefix (F0h)

        -- Effective address size: '1' when 16-bit addressing mode
        eff_addr_16      : std_logic;                       -- 16-bit effective address

        -- Operand size (from decode ROM: "00"=byte, "01"=word, "10"=dword)
        op_typ           : std_logic_vector(1 downto 0);    -- Operand type

        -- Write mask for operand size handling (computed in decoder)
        -- "0001" = low byte, "0010" = high byte, "0011" = word, "1111" = dword
        dst_write_mask   : std_logic_vector(3 downto 0);    -- Byte write enable
        dst_reg_addr     : std_logic_vector(2 downto 0);    -- Resolved destination (4-7 mapped to 0-3)
        src_reg_addr     : std_logic_vector(2 downto 0);    -- Resolved source (4-7 mapped to 0-3)
        src_is_high_byte : std_logic;                       -- Source is high byte (for byte extraction)

        -- Exception info (if fetch/decode faulted)
        exc_pending      : std_logic;                       -- Exception occurred during fetch/decode

        -- FPU instruction fields (for hardware-executed FPU instructions)
        -- Set by decoder for FCHS, FABS, FTST, FCOM, FADD, FSUB, FMUL, FDIV, etc.
        fpu_alu_op       : fpu_alu_op_t;                    -- FPU ALU operation
        fpu_st_idx       : std_logic_vector(2 downto 0);    -- ST(i) index from modrm[2:0]
        fpu_pop_count    : std_logic_vector(1 downto 0);    -- Pops after op: 0/1/2
        fpu_swap_ops     : std_logic;                       -- Swap operands (for FSUBR/FDIVR)
        fpu_dst_st0      : std_logic;                       -- Result to ST(0) vs ST(i)
        fpu_cmp_eflags   : std_logic;                       -- FCOMI/FUCOMI: write result to EFLAGS
        fpu_fcmov_cond   : std_logic_vector(2 downto 0);    -- FCMOV condition (0-7)
        fpu_mem_size     : std_logic_vector(3 downto 0);    -- FPU memory operand size encoding

        -- Descriptor load indicator: microcode memory reads are always DWORD
        -- Set for FAR JMP/CALL/RETF and segment register loads that read GDT/LDT
        desc_load        : std_logic;                       -- Microcode reads use DWORD size
    end record decoded_instr_t;

    -- Decoded instruction reset value
    constant DECODED_INSTR_RESET : decoded_instr_t := (
        eip              => (others => '0'),
        eff_addr         => (others => '0'),
        imm32            => (others => '0'),
        instr_len        => (others => '0'),
        instr_id         => INSTR_NOP,
        jcc_cond         => (others => '0'),
        ucode_addr       => (others => '0'),
        modrm_valid      => '0',
        modrm_reg        => (others => '0'),
        modrm_rm         => (others => '0'),
        modrm_is_reg     => '0',
        eff_addr_valid   => '0',
        imm_valid        => '0',
        sib_scale        => (others => '0'),
        addr_base_reg    => (others => '0'),
        addr_index_reg   => (others => '0'),
        addr_has_base    => '0',
        addr_has_index   => '0',
        segment          => SEG_DS,
        dec_entry        => (others => '0'),
        prefix_op_sz     => '0',
        prefix_addr_sz   => '0',
        prefix_rep       => '0',
        prefix_repne     => '0',
        prefix_lock      => '0',
        eff_addr_16      => '0',
        op_typ           => OP_TYP_DWORD,
        dst_write_mask   => "1111",
        dst_reg_addr     => (others => '0'),
        src_reg_addr     => (others => '0'),
        src_is_high_byte => '0',
        exc_pending      => '0',
        fpu_alu_op       => FPU_OP_NOP,
        fpu_st_idx       => (others => '0'),
        fpu_pop_count    => (others => '0'),
        fpu_swap_ops     => '0',
        fpu_dst_st0      => '1',
        fpu_cmp_eflags   => '0',
        fpu_fcmov_cond   => (others => '0'),
        fpu_mem_size     => (others => '0'),
        desc_load        => '0'
    );

    ---------------------------------------------------------------------------
    -- Helper Functions
    ---------------------------------------------------------------------------

    -- Extract I-cache tag from physical address
    function get_icache_tag(phys_addr : word_t) return icache_tag_t;

    -- Extract I-cache index from physical address
    function get_icache_index(phys_addr : word_t) return icache_index_t;

    -- Extract I-cache line offset from physical address
    function get_icache_offset(phys_addr : word_t) return icache_offset_t;

    -- Check if byte is an x86 prefix
    function is_prefix_byte(b : byte_t) return std_logic;

    -- Get segment from prefix byte (returns SEG_NONE if not segment prefix)
    function get_seg_from_prefix(b : byte_t) return seg_addr_t;

    -- Apply write mask for operand-size aware writeback
    -- Merges new value into old value based on mask:
    -- "0001" = low byte, "0010" = high byte, "0011" = word, "1111" = dword
    function apply_write_mask(old_val, new_val : word_t; mask : std_logic_vector(3 downto 0)) return word_t;

    -- Check if opcode is valid with LOCK prefix (Intel SDM Vol.2 LOCK prefix)
    -- LOCK only valid with: ADC, ADD, AND, BTC, BTR, BTS, CMPXCHG, CMPXCHG8B,
    -- DEC, INC, NEG, NOT, OR, SBB, SUB, XOR, XADD, XCHG
    -- Returns '1' if opcode is lockable, '0' otherwise
    function is_lockable_opcode(
        opcode      : byte_t;           -- Primary opcode byte
        is_twobyte  : std_logic;        -- '1' if 0F-prefixed two-byte opcode
        modrm_reg   : std_logic_vector(2 downto 0)  -- ModR/M reg field for group opcodes
    ) return std_logic;

end package frontend_pkg;

package body frontend_pkg is

    ---------------------------------------------------------------------------
    -- Extract I-cache tag from physical address (bits 31:11 for 2-way)
    ---------------------------------------------------------------------------
    function get_icache_tag(phys_addr : word_t) return icache_tag_t is
    begin
        return phys_addr(31 downto ICACHE_OFFSET_BITS + ICACHE_INDEX_BITS);
    end function;

    ---------------------------------------------------------------------------
    -- Extract I-cache index from physical address
    ---------------------------------------------------------------------------
    function get_icache_index(phys_addr : word_t) return icache_index_t is
    begin
        return phys_addr(ICACHE_OFFSET_BITS + ICACHE_INDEX_BITS - 1 downto ICACHE_OFFSET_BITS);
    end function;

    ---------------------------------------------------------------------------
    -- Extract I-cache line offset from physical address
    ---------------------------------------------------------------------------
    function get_icache_offset(phys_addr : word_t) return icache_offset_t is
    begin
        return phys_addr(ICACHE_OFFSET_BITS - 1 downto 0);
    end function;

    ---------------------------------------------------------------------------
    -- Check if byte is an x86 prefix byte
    ---------------------------------------------------------------------------
    function is_prefix_byte(b : byte_t) return std_logic is
    begin
        case b is
            -- Segment overrides
            when x"26" => return '1';  -- ES
            when x"2E" => return '1';  -- CS
            when x"36" => return '1';  -- SS
            when x"3E" => return '1';  -- DS
            when x"64" => return '1';  -- FS
            when x"65" => return '1';  -- GS
            -- Operand size
            when x"66" => return '1';
            -- Address size
            when x"67" => return '1';
            -- REP prefixes
            when x"F2" => return '1';  -- REPNE
            when x"F3" => return '1';  -- REP/REPE
            -- LOCK
            when x"F0" => return '1';
            when others => return '0';
        end case;
    end function;

    ---------------------------------------------------------------------------
    -- Get segment from prefix byte
    ---------------------------------------------------------------------------
    function get_seg_from_prefix(b : byte_t) return seg_addr_t is
    begin
        case b is
            when x"26" => return SEG_ES;
            when x"2E" => return SEG_CS;
            when x"36" => return SEG_SS;
            when x"3E" => return SEG_DS;
            when x"64" => return SEG_FS;
            when x"65" => return SEG_GS;
            when others => return SEG_NONE;
        end case;
    end function;

    ---------------------------------------------------------------------------
    -- Apply write mask for operand-size aware writeback
    -- Merges new_val into old_val based on byte-enable mask:
    -- "0001" = low byte only (AL, CL, DL, BL)
    -- "0010" = high byte only (AH, CH, DH, BH)
    -- "0011" = low word (AX, CX, etc.)
    -- "1111" = full dword (EAX, ECX, etc.)
    ---------------------------------------------------------------------------
    function apply_write_mask(old_val, new_val : word_t; mask : std_logic_vector(3 downto 0)) return word_t is
        variable result : word_t;
    begin
        case mask is
            when "0001" =>
                -- Low byte: preserve [31:8], write [7:0]
                result := old_val(31 downto 8) & new_val(7 downto 0);
            when "0010" =>
                -- High byte: preserve [31:16] and [7:0], write [15:8]
                result := old_val(31 downto 16) & new_val(7 downto 0) & old_val(7 downto 0);
            when "0011" =>
                -- Word: preserve [31:16], write [15:0]
                result := old_val(31 downto 16) & new_val(15 downto 0);
            when others =>
                -- Dword: write full value
                result := new_val;
        end case;
        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Check if opcode is valid with LOCK prefix
    -- Intel SDM Vol.2: LOCK valid only with memory-destination forms of:
    -- ADC, ADD, AND, BTC, BTR, BTS, CMPXCHG, CMPXCHG8B,
    -- DEC, INC, NEG, NOT, OR, SBB, SUB, XOR, XADD, XCHG
    ---------------------------------------------------------------------------
    function is_lockable_opcode(
        opcode      : byte_t;
        is_twobyte  : std_logic;
        modrm_reg   : std_logic_vector(2 downto 0)
    ) return std_logic is
    begin
        if is_twobyte = '0' then
            -- One-byte opcodes
            case opcode is
                -- ADD r/m, r and ADD r, r/m (00-03) - lockable when dest is mem
                when x"00" | x"01" | x"02" | x"03" =>
                    return '1';
                -- OR r/m, r and OR r, r/m (08-0B)
                when x"08" | x"09" | x"0A" | x"0B" =>
                    return '1';
                -- ADC r/m, r and ADC r, r/m (10-13)
                when x"10" | x"11" | x"12" | x"13" =>
                    return '1';
                -- SBB r/m, r and SBB r, r/m (18-1B)
                when x"18" | x"19" | x"1A" | x"1B" =>
                    return '1';
                -- AND r/m, r and AND r, r/m (20-23)
                when x"20" | x"21" | x"22" | x"23" =>
                    return '1';
                -- SUB r/m, r and SUB r, r/m (28-2B)
                when x"28" | x"29" | x"2A" | x"2B" =>
                    return '1';
                -- XOR r/m, r and XOR r, r/m (30-33)
                when x"30" | x"31" | x"32" | x"33" =>
                    return '1';
                -- Group 1: 80/81/82/83 - ADD/OR/ADC/SBB/AND/SUB/XOR (not CMP)
                when x"80" | x"81" | x"82" | x"83" =>
                    -- modrm_reg: 0=ADD, 1=OR, 2=ADC, 3=SBB, 4=AND, 5=SUB, 6=XOR, 7=CMP
                    -- CMP (reg=7) is NOT lockable (doesn't write to destination)
                    if modrm_reg /= "111" then
                        return '1';
                    else
                        return '0';
                    end if;
                -- XCHG r/m8, r8 and XCHG r/m32, r32 (86-87)
                when x"86" | x"87" =>
                    return '1';
                -- Group 4: FE - INC/DEC r/m8
                when x"FE" =>
                    -- modrm_reg: 0=INC, 1=DEC - both lockable
                    if modrm_reg = "000" or modrm_reg = "001" then
                        return '1';
                    else
                        return '0';
                    end if;
                -- Group 5: FF - INC/DEC r/m32 (only /0 INC and /1 DEC are lockable)
                when x"FF" =>
                    if modrm_reg = "000" or modrm_reg = "001" then
                        return '1';
                    else
                        return '0';
                    end if;
                -- Group 3: F6/F7 - NOT/NEG
                when x"F6" | x"F7" =>
                    -- modrm_reg: 2=NOT, 3=NEG - both lockable
                    if modrm_reg = "010" or modrm_reg = "011" then
                        return '1';
                    else
                        return '0';
                    end if;
                when others =>
                    return '0';
            end case;
        else
            -- Two-byte opcodes (0F xx)
            case opcode is
                -- CMPXCHG r/m8, r8 (0F B0) and CMPXCHG r/m32, r32 (0F B1)
                when x"B0" | x"B1" =>
                    return '1';
                -- BTS r/m, r (0F AB)
                when x"AB" =>
                    return '1';
                -- BTR r/m, r (0F B3)
                when x"B3" =>
                    return '1';
                -- BTC r/m, r (0F BB)
                when x"BB" =>
                    return '1';
                -- BT/BTS/BTR/BTC r/m, imm8 (0F BA) - only BTS/BTR/BTC are lockable
                when x"BA" =>
                    -- modrm_reg: 4=BT (read-only, NOT lockable), 5=BTS, 6=BTR, 7=BTC
                    if modrm_reg = "101" or modrm_reg = "110" or modrm_reg = "111" then
                        return '1';
                    else
                        return '0';
                    end if;
                -- XADD r/m8, r8 (0F C0) and XADD r/m32, r32 (0F C1)
                when x"C0" | x"C1" =>
                    return '1';
                -- CMPXCHG8B m64 (0F C7 /1)
                when x"C7" =>
                    if modrm_reg = "001" then
                        return '1';
                    else
                        return '0';
                    end if;
                when others =>
                    return '0';
            end case;
        end if;
    end function;

end package body frontend_pkg;
