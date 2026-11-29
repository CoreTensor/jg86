-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Micro-Operation Sequencer
-- Translates decoded x86 instructions to µop stream
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.decode_pkg.all;
use work.frontend_pkg.all;
use work.uop_pkg.all;
use work.uop_rom_pkg.all;

entity uop_sequencer is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Input: decoded instruction FIFO
        dec_fifo_data   : in  decoded_instr_t;
        dec_fifo_empty  : in  std_logic;
        dec_fifo_rd_en  : out std_logic;

        -- Output: µop queue
        uop_q_wr_data   : out uop_t;
        uop_q_wr_pc     : out word_t;
        uop_q_wr_len    : out unsigned(3 downto 0);
        uop_q_wr_addr   : out word_t;  -- Effective address for memory ops
        uop_q_wr_en     : out std_logic;
        uop_q_full      : in  std_logic;

        -- ROM interface
        rom_rd_addr     : out std_logic_vector(9 downto 0);
        rom_rd_data     : in  rom_entry_t;

        -- Pipeline control
        flush           : in  std_logic;
        redirect_valid  : in  std_logic;
        redirect_pc     : in  word_t;

        -- Microcode escape (to legacy microcode.vhd)
        ucode_addr      : out std_logic_vector(10 downto 0);
        ucode_start     : out std_logic;
        ucode_done      : in  std_logic;
        ucode_active    : in  std_logic;

        -- Executor µop queue (decoded_instr payload)
        exec_fifo_wr_en   : out std_logic;
        exec_fifo_wr_data : out decoded_instr_t;
        exec_fifo_full    : in  std_logic;
        exec_done         : in  std_logic;
        queue_empty       : in  std_logic;
        pipe_empty        : in  std_logic;

        -- Debug
        seq_state_out   : out std_logic_vector(4 downto 0)
    );
end entity uop_sequencer;

architecture rtl of uop_sequencer is

    ---------------------------------------------------------------------------
    -- FSM States
    ---------------------------------------------------------------------------
    type seq_state_t is (
        SEQ_IDLE,           -- Wait for decoded_fifo non-empty
        SEQ_ROM_READ,       -- Issue ROM address, 1-cycle latency
        SEQ_ROM_LATCH,      -- Latch ROM data
        SEQ_REP_PREFIX,     -- Emit BRCXZ for REP prefix
        SEQ_EMIT,           -- Emit µop N, patch template operands
        SEQ_EMIT_STALL,     -- Wait for uop_queue space
        SEQ_REP_SUFFIX,     -- Emit LOOP for REP prefix
        SEQ_UCODE_LEGACY,   -- Escape to microcode.vhd
        SEQ_FPU_EMIT,       -- Emit FPU µop directly
        SEQ_ALU_REG_EMIT,   -- Emit register-mode ALU µop directly
        SEQ_LEA_EMIT,       -- Emit LEA µop using resolved addr_* fields
        SEQ_LEA_IDX,        -- LEA: emit ADD/SHL for index register
        SEQ_LEA_MERGE,      -- LEA: emit ADD to merge shifted index into T0
        SEQ_GRP1_MEM_AGU,   -- GROUP1 mem: emit AGU to compute address into T0
        SEQ_GRP1_MEM_AGU_IDX,   -- GROUP1 mem: ADD/SHL index register
        SEQ_GRP1_MEM_AGU_MERGE, -- GROUP1 mem: ADD shifted index into T0
        SEQ_GRP1_MEM_LD,    -- GROUP1 mem: emit LD from [T0]
        SEQ_GRP1_MEM_ALU,   -- GROUP1 mem: emit ALU op
        SEQ_GRP1_MEM_ST,    -- GROUP1 mem: emit ST to [T0] (skip for CMP)
        SEQ_BT_IMM_REG,    -- BT-imm register: emit single BT/BTS/BTR/BTC uop
        -- ROM AGU unified into GRP1 AGU via AGU_EXIT_ROM
        SEQ_ROM_REG_EMIT,   -- ROM register-form bypass: emit ALU template directly
        SEQ_CMPXCHG_LD,     -- CMPXCHG mem: emit LD T1, [T0]
        SEQ_CMPXCHG_ALU,    -- CMPXCHG: emit CMPXCHG uop (reg or after LD)
        SEQ_CMPXCHG_ST,     -- CMPXCHG mem: emit ST [T0], T1
        SEQ_GRP3_NOTNEG_REG, -- GROUP3 NOT/NEG register form
        SEQ_XADD_REG_MOV,   -- XADD reg,reg: MOV T0, rm
        SEQ_XADD_REG_ADD,   -- XADD reg,reg: ADD rm, rm, reg
        SEQ_XADD_REG_MOV2,  -- XADD reg,reg: MOV reg, T0
        SEQ_EMIT_ONE,       -- Emit single pre-built uop and return to IDLE
        SEQ_COMPUTE_ST_EVAL, -- Compute-then-Store: emit compute uop (e.g., SETCC T1)
        SEQ_COMPUTE_ST_ST,   -- Compute-then-Store: emit ST [T0], T1 with x86 boundary
        SEQ_IMM_ST,          -- MOV r/m, imm: emit ST [T0], imm with x86 boundary
        SEQ_STSEG_MEM,       -- MOV r/m16, Sreg (mem): emit STSEG T1
        SEQ_STSEG_MEM_ST,    -- MOV r/m16, Sreg (mem): emit ST [T0], T1
        SEQ_STSEG_REG,       -- MOV r16/r32, Sreg (reg): emit STSEG GPR
        SEQ_LD_COMPUTE_LD,   -- Load-then-Compute: emit LD T1, [T0]
        SEQ_LD_COMPUTE_EXEC, -- Load-then-Compute: emit compute uop with T1 as source
        SEQ_XLAT_AGU,       -- XLAT: emit ADD T0, EBX, T0 (address computation)
        SEQ_XLAT_LD,        -- XLAT: emit LD EAX, [T0] (byte load)
        SEQ_LEAVE_LD,       -- LEAVE: emit LD EBP, [ESP]
        SEQ_LEAVE_POPADJ,   -- LEAVE: emit POPADJ ESP
        SEQ_ENTER_ST,       -- ENTER: emit ST [ESP], EBP
        SEQ_ENTER_MOV,      -- ENTER: emit MOV EBP, ESP (stack-addr-size)
        SEQ_ENTER_SUB,      -- ENTER: emit SUB ESP, ESP, imm16 (stack-addr-size)
        -- CLTS: clear CR0.TS (3-uop sequence)
        SEQ_CLTS_AND,       -- CLTS: emit AND T0, T0, ~8 (clear TS)
        SEQ_CLTS_WRCR,      -- CLTS: emit WRCR CR0, T0
        -- WBINVD: FENCE -> INVD
        SEQ_WBINVD_INVD,    -- WBINVD: emit INVD (after fence)
        -- CLFLUSH: AGU -> FENCE -> CLFLUSH
        SEQ_CLFLUSH_FENCE,  -- CLFLUSH: emit FENCE (drain write buffer)
        SEQ_CLFLUSH_INV,    -- CLFLUSH: emit UOP_CLFLUSH (invalidate + broadcast)
        -- PUSH segment: STSEG T0,seg -> PUSHADJ -> ST [ESP],T0
        SEQ_PUSH_SEG_ADJ,   -- PUSH_SEG: emit PUSHADJ ESP, ESP
        SEQ_PUSH_SEG_ST,    -- PUSH_SEG: emit ST T0, [ESP] (x86 boundary)
        -- POP segment: LD T0,[ESP] -> LDSEG seg,T0 -> POPADJ
        SEQ_POP_SEG_LDSEG,  -- POP_SEG: emit LDSEG seg, T0
        SEQ_POP_SEG_ADJ,    -- POP_SEG: emit POPADJ ESP, ESP (x86 boundary)
        -- String operations (STOS/LODS/MOVS/SCAS/CMPS/INS/OUTS)
        SEQ_STOS_ST,        -- STOS: emit ST [EDI], EAX
        SEQ_STOS_ADJ,       -- STOS: emit ADJ EDI
        SEQ_LODS_LD,        -- LODS: emit LD EAX, [ESI]
        SEQ_LODS_ADJ,       -- LODS: emit ADJ ESI
        SEQ_MOVS_LD,        -- MOVS: emit LD T1, [ESI]
        SEQ_MOVS_ST,        -- MOVS: emit ST [EDI], T1
        SEQ_MOVS_ADJ_SI,    -- MOVS: emit ADJ ESI
        SEQ_MOVS_ADJ_DI,    -- MOVS: emit ADJ EDI
        SEQ_SCAS_LD,        -- SCAS: emit LD T1, [EDI]
        SEQ_SCAS_CMP,       -- SCAS: emit CMP EAX, T1
        SEQ_SCAS_ADJ,       -- SCAS: emit ADJ EDI
        SEQ_CMPS_LD1,       -- CMPS: emit LD T1, [ESI]
        SEQ_CMPS_LD2,       -- CMPS: emit LD T2, [EDI]
        SEQ_CMPS_CMP,       -- CMPS: emit CMP T1, T2
        SEQ_CMPS_ADJ,       -- CMPS: emit combined ADJ (ESI + EDI)
        SEQ_INS_IN,         -- INS: emit IN T1, DX
        SEQ_INS_ST,         -- INS: emit ST [EDI], T1
        SEQ_INS_ADJ,        -- INS: emit ADJ EDI
        SEQ_OUTS_LD,        -- OUTS: emit LD T1, [ESI]
        SEQ_OUTS_OUT,       -- OUTS: emit OUT DX, T1
        SEQ_OUTS_ADJ,       -- OUTS: emit ADJ ESI
        SEQ_FLUSH,          -- Abort current instruction on redirect
        -- PUSHA/POPA/POP mem
        SEQ_PUSHA_MOV,      -- PUSHA: emit MOV T0, ESP (save original)
        SEQ_PUSHA_ADJ,      -- PUSHA: emit PUSHADJ ESP
        SEQ_PUSHA_ST,       -- PUSHA: emit ST [ESP], reg(cnt)
        SEQ_POPA_LD,        -- POPA: emit LD reg(cnt), [ESP]
        SEQ_POPA_ADJ,       -- POPA: emit POPADJ ESP
        SEQ_POP_MEM_LD,     -- POP mem: emit LD T1, [ESP]
        SEQ_POP_MEM_ADJ,    -- POP mem: emit POPADJ ESP
        SEQ_POP_MEM_ST,     -- POP mem: emit ST [T0/disp], T1
        -- Executor handshake
        SEQ_EXEC_DRAIN,     -- Wait for queue + pipeline to drain
        SEQ_EXEC_ACTIVE     -- Wait for executor to complete
    );

    -- State Group Transitions:
    --
    -- CORE DISPATCH:
    --   IDLE → ROM_READ → ROM_LATCH → EMIT → EMIT_STALL (backpressure) → EMIT
    --   ROM_LATCH may bypass to: ALU_REG_EMIT, FPU_EMIT, LEA_EMIT, XLAT_AGU,
    --     GRP1_MEM_AGU, CMPXCHG_ALU, GRP3_NOTNEG_REG, BT_IMM_REG, XADD_REG_MOV,
    --     COMPUTE_ST_EVAL, IMM_ST, STSEG_*, LD_COMPUTE_LD, LEAVE_LD, ENTER_ST,
    --     CLTS_AND, ROM_AGU, ROM_REG_EMIT, EMIT_ONE, EXEC_DRAIN
    --   IDLE may also: REP_PREFIX, PUSHA_MOV, POPA_LD, POP_MEM_LD,
    --     PUSH_SEG_ADJ, POP_SEG_LDSEG, string ops, FLUSH
    --
    -- REP PREFIX:     REP_PREFIX → (body) → REP_SUFFIX → IDLE
    -- EXECUTOR:       EXEC_DRAIN → EXEC_ACTIVE → IDLE
    -- FLUSH:          FLUSH → IDLE (on redirect/abort)
    --
    -- ROM TEMPLATES:  ROM_AGU → ROM_AGU_IDX → ROM_AGU_MERGE → EMIT
    --                 ROM_REG_EMIT → IDLE
    --
    -- GROUP1 MEMORY:  GRP1_MEM_AGU → _AGU_IDX → _AGU_MERGE → _LD → _ALU → _ST → IDLE
    -- CMPXCHG:        CMPXCHG_LD → CMPXCHG_ALU → CMPXCHG_ST → IDLE
    -- XADD REG:       XADD_REG_MOV → _ADD → _MOV2 → IDLE
    -- LEA:            LEA_EMIT → LEA_IDX → LEA_MERGE → IDLE
    -- COMPUTE-ST:     COMPUTE_ST_EVAL → _ST → IDLE
    -- LD-COMPUTE:     LD_COMPUTE_LD → _EXEC → IDLE
    -- XLAT:           XLAT_AGU → XLAT_LD → IDLE
    -- LEAVE:          LEAVE_LD → LEAVE_POPADJ → IDLE
    -- ENTER:          ENTER_ST → ENTER_MOV → ENTER_SUB → IDLE
    -- CLTS:           CLTS_AND → CLTS_WRCR → IDLE
    -- WBINVD:         WBINVD_INVD → IDLE
    -- CLFLUSH:        CLFLUSH_FENCE → CLFLUSH_INV → IDLE
    -- PUSH SEG:       PUSH_SEG_ADJ → PUSH_SEG_ST → IDLE
    -- POP SEG:        POP_SEG_LDSEG → POP_SEG_ADJ → IDLE
    -- PUSHA:          PUSHA_MOV → PUSHA_ADJ → PUSHA_ST → (loop or IDLE)
    -- POPA:           POPA_LD → POPA_ADJ → (loop or IDLE)
    -- POP MEM:        POP_MEM_LD → POP_MEM_ADJ → POP_MEM_ST → IDLE
    --
    -- STRING OPS (each with optional REP_PREFIX/REP_SUFFIX wrapper):
    --   STOS: STOS_ST → STOS_ADJ → IDLE
    --   LODS: LODS_LD → LODS_ADJ → IDLE
    --   MOVS: MOVS_LD → MOVS_ST → MOVS_ADJ_SI → MOVS_ADJ_DI → IDLE
    --   SCAS: SCAS_LD → SCAS_CMP → SCAS_ADJ → IDLE
    --   CMPS: CMPS_LD1 → CMPS_LD2 → CMPS_CMP → CMPS_ADJ → IDLE
    --   INS:  INS_IN → INS_ST → INS_ADJ → IDLE
    --   OUTS: OUTS_LD → OUTS_OUT → OUTS_ADJ → IDLE

    signal state        : seq_state_t := SEQ_IDLE;

    ---------------------------------------------------------------------------
    -- AGU Exit Routing
    ---------------------------------------------------------------------------
    -- After AGU computes address in T0, route to instruction-specific path
    type agu_exit_t is (
        AGU_EXIT_GRP1_LD,      -- GROUP1: LD → ALU → ST
        AGU_EXIT_CMPXCHG_LD,   -- CMPXCHG: LD → CMPXCHG → ST
        AGU_EXIT_COMPUTE_ST,   -- SETCC mem: compute → ST (no load needed)
        AGU_EXIT_LD_COMPUTE,   -- CMOV/MOVZX/MOVSX mem: LD → compute (no store)
        AGU_EXIT_POP_MEM_ST,   -- POP mem: LD [ESP] → POPADJ → ST [T0]
        AGU_EXIT_IMM_ST,       -- MOV r/m, imm (C6/C7): ST [T0], imm
        AGU_EXIT_STSEG_ST,     -- MOV r/m16, Sreg (8C mem): STSEG → ST [T0]
        AGU_EXIT_CLFLUSH,      -- CLFLUSH: FENCE → cache line invalidation
        AGU_EXIT_ROM           -- ROM template path → SEQ_EMIT (or REP_PREFIX)
    );
    signal agu_exit : agu_exit_t := AGU_EXIT_GRP1_LD;

    -- Pre-built compute uop for LD→compute path (CMOV/MOVZX/MOVSX mem forms).
    -- Built at dispatch time, emitted in SEQ_LD_COMPUTE_EXEC after the LD completes.
    signal mem_compute_uop : uop_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Latched Decoded Instruction
    ---------------------------------------------------------------------------
    signal dec_latch    : decoded_instr_t := DECODED_INSTR_RESET;

    ---------------------------------------------------------------------------
    -- ROM Entry Latch
    ---------------------------------------------------------------------------
    signal rom_latch    : rom_entry_t := ROM_ENTRY_NOP;

    ---------------------------------------------------------------------------
    -- Template Emission State
    ---------------------------------------------------------------------------
    signal emit_idx     : unsigned(2 downto 0) := (others => '0');
    signal emit_count   : unsigned(2 downto 0) := (others => '0');
    signal cur_template : template_t := (others => '0');

    ---------------------------------------------------------------------------
    -- REP Prefix State
    ---------------------------------------------------------------------------
    signal rep_active   : std_logic := '0';
    signal rep_is_repne : std_logic := '0';  -- REPNE (F2) vs REPE (F3)

    ---------------------------------------------------------------------------
    -- Group Dispatch State
    ---------------------------------------------------------------------------
    -- For group opcodes (80-83, F6-F7, etc.), we compute a secondary ROM address:
    --   ROM addr = group_base + modrm_reg * 2 + is_mem
    -- where is_mem = 0 if modrm_is_reg=1 (mod=11), else 1
    signal group_rom_addr : std_logic_vector(9 downto 0) := (others => '0');
    signal is_group_opcode : std_logic := '0';

    ---------------------------------------------------------------------------
    -- CL-based Shift State
    ---------------------------------------------------------------------------
    -- For shift/rotate opcodes D2/D3 (Group 2 CL) and SHLD/SHRD CL (0F A5/AD),
    -- we patch OP_IMM -> OP_ECX in expand_template so the same ROM entries
    -- can handle both immediate and CL variants.

    signal shift_uses_cl : std_logic := '0';

    ---------------------------------------------------------------------------
    -- GROUP1 Memory State
    ---------------------------------------------------------------------------
    -- For GROUP1 memory ops (80-83 with mod!=11), we emit LD/ALU/ST directly
    -- using eff_addr from decoder instead of AGU (which would incorrectly use
    -- the ALU immediate as displacement)
    signal grp1_alu_op      : std_logic_vector(7 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- CMPXCHG State
    ---------------------------------------------------------------------------
    signal cmpxchg_has_agu  : std_logic := '0';  -- Whether AGU was used (vs eff_addr)

    ---------------------------------------------------------------------------
    -- Single-uop Emission
    ---------------------------------------------------------------------------
    signal pending_uop      : uop_t := (others => '0');  -- Pre-built uop for SEQ_EMIT_ONE

    ---------------------------------------------------------------------------
    -- ROM AGU Interception State
    ---------------------------------------------------------------------------
    -- When a ROM template starts with TMPL_OP_AGU, we intercept it and
    -- compute the address using resolved addr_base_reg/addr_index_reg
    -- instead of raw modrm_rm (which is wrong for 16-bit addressing).
    ---------------------------------------------------------------------------
    -- String Operation State
    ---------------------------------------------------------------------------
    type string_op_t is (STR_STOS, STR_LODS, STR_MOVS, STR_SCAS, STR_CMPS, STR_INS, STR_OUTS);
    signal string_op : string_op_t := STR_STOS;


    ---------------------------------------------------------------------------
    -- PUSHA/POPA Counter
    ---------------------------------------------------------------------------
    signal pusha_cnt : unsigned(2 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- POP mem State
    ---------------------------------------------------------------------------
    signal pop_mem_has_agu : std_logic := '0';  -- Whether AGU was used for POP mem

    ---------------------------------------------------------------------------
    -- Internal Output Signals
    ---------------------------------------------------------------------------
    signal fifo_rd_en_i : std_logic := '0';
    signal uop_wr_en_i  : std_logic := '0';
    signal uop_wr_data_i: uop_t := (others => '0');
    signal uop_wr_pc_i  : word_t := (others => '0');
    signal uop_wr_len_i : unsigned(3 downto 0) := (others => '0');
    signal uop_wr_addr_i: word_t := (others => '0');
    signal exec_fifo_wr_en_i   : std_logic := '0';
    signal exec_fifo_wr_data_i : decoded_instr_t := DECODED_INSTR_RESET;

    ---------------------------------------------------------------------------
    -- Helper Functions
    ---------------------------------------------------------------------------

    -- Compute group dispatch ROM address
    -- Returns: group_base + modrm_reg * 2 + is_mem
    function compute_group_rom_addr(
        op_class    : std_logic_vector(4 downto 0);
        modrm_reg   : std_logic_vector(2 downto 0);
        modrm_is_reg: std_logic
    ) return std_logic_vector is
        variable base   : unsigned(9 downto 0);
        variable offset : unsigned(9 downto 0);
        variable is_mem : unsigned(9 downto 0);
    begin
        -- Determine group base address
        case op_class is
            when OP_GROUP1 => base := to_unsigned(UCODE_GRP1_BASE, 10);
            when OP_GROUP2 => base := to_unsigned(UCODE_GRP2_BASE, 10);
            when OP_GROUP3 => base := to_unsigned(UCODE_GRP3_BASE, 10);
            when OP_GROUP5 => base := to_unsigned(UCODE_GRP5_BASE, 10);
            when others    => base := to_unsigned(0, 10);
        end case;

        -- Compute offset: modrm_reg * 2
        offset := resize(unsigned(modrm_reg), 10);
        offset := shift_left(offset, 1);  -- * 2

        -- is_mem: 0 if register mode (mod=11), 1 if memory mode
        if modrm_is_reg = '1' then
            is_mem := to_unsigned(0, 10);
        else
            is_mem := to_unsigned(1, 10);
        end if;

        return std_logic_vector(base + offset + is_mem);
    end function;

    -- Check if operation class is a group opcode
    function is_group_op_class(op_class : std_logic_vector(4 downto 0)) return boolean is
    begin
        return op_class = OP_GROUP1 or op_class = OP_GROUP2 or
               op_class = OP_GROUP3 or op_class = OP_GROUP5;
    end function;

    -- Check if any template in ROM entry uses REG_IMM
    -- Expand template to full µop with optional REG_IMM -> REG_ECX patching
    function expand_template(
        tmpl            : template_t;
        dec             : decoded_instr_t;
        is_last         : boolean;
        patch_imm_to_ecx: boolean
    ) return uop_t is
        variable uop        : uop_t;
        variable opcode     : std_logic_vector(7 downto 0);
        variable dst        : std_logic_vector(4 downto 0);
        variable src1       : std_logic_vector(4 downto 0);
        variable src2       : std_logic_vector(4 downto 0);
        variable flags      : std_logic_vector(3 downto 0);
        variable imm        : std_logic_vector(31 downto 0);
        variable ctrl       : std_logic_vector(7 downto 0);
        variable meta       : std_logic_vector(4 downto 0);
        variable tmpl_flags : std_logic_vector(1 downto 0);
    begin
        -- Expand 6-bit template opcode to 8-bit µop opcode
        opcode := expand_tmpl_opcode(get_tmpl_opcode(tmpl));

        -- Resolve operands using helper from uop_pkg
        dst  := resolve_operand(get_tmpl_dst(tmpl), dec.modrm_reg, dec.modrm_rm, dec.eip(2 downto 0));
        src1 := resolve_operand(get_tmpl_src1(tmpl), dec.modrm_reg, dec.modrm_rm, dec.eip(2 downto 0));
        src2 := resolve_operand(get_tmpl_src2(tmpl), dec.modrm_reg, dec.modrm_rm, dec.eip(2 downto 0));

        -- Patch REG_IMM -> REG_ECX for CL-based shifts (D2/D3, SHLD/SHRD CL)
        -- This allows Group 2 ROM entries to use OP_IMM, with sequencer patching for CL
        if patch_imm_to_ecx then
            if src2 = REG_IMM then
                src2 := UOP_REG_ECX;
            end if;
        end if;

        -- Template flags
        tmpl_flags := get_tmpl_flags(tmpl);

        -- Set µop flags based on template
        if tmpl_flags(TMPL_FLAG_UPDATE_FLAGS) = '1' then
            flags := UOP_FLAGS_ALL;
        else
            flags := UOP_FLAGS_NONE;
        end if;

        -- Immediate: use full 32-bit decoded immediate
        imm := dec.imm32;
        if opcode = UOP_INSTRLEN then
            imm := (others => '0');
        end if;

        -- Control field: include condition code for branches
        ctrl := (others => '0');
        if opcode = UOP_BRCC then
            ctrl(UOP_CTRL_COND_HI downto UOP_CTRL_COND_LO) := dec.jcc_cond;
        end if;
        if opcode = UOP_LOOP then
            ctrl(UOP_CTRL_COND_HI downto UOP_CTRL_COND_LO) := dec.jcc_cond;
            if dec.instr_id = INSTR_LOOPNE then
                ctrl(UOP_CTRL_LOOP_NE) := '1';
                ctrl(UOP_CTRL_LOOP_ZF) := '1';
            elsif dec.instr_id = INSTR_LOOPE then
                ctrl(UOP_CTRL_LOOP_ZF) := '1';
            end if;
            if dec.prefix_rep = '1' or dec.prefix_repne = '1' then
                ctrl(UOP_CTRL_LOOP_ZF) := '1';
                if dec.prefix_repne = '1' then
                    ctrl(UOP_CTRL_LOOP_NE) := '1';
                end if;
            end if;
        end if;
        if opcode = UOP_IN or opcode = UOP_OUT then
            if dec.instr_id = INSTR_IN or dec.instr_id = INSTR_OUT then
                if dec.imm_valid = '1' then
                    ctrl(UOP_CTRL_IO_IMM) := '1';
                end if;
            end if;
        end if;
        if dec.prefix_lock = '1' then
            ctrl(UOP_CTRL_LOCK) := '1';
        end if;
        -- Set SHLD/SHRD CL control bit so pipeline routes shift count from ECX
        if patch_imm_to_ecx and (opcode = UOP_SHLD or opcode = UOP_SHRD) then
            ctrl(UOP_CTRL_SHIFT_CL) := '1';
        end if;
        -- Set ADDR16 for 16-bit address mode (only on memory/stack uops)
        if dec.eff_addr_16 = '1' and
           (get_tmpl_opcode(tmpl) = TMPL_OP_LD or
            get_tmpl_opcode(tmpl) = TMPL_OP_ST or
            get_tmpl_opcode(tmpl) = TMPL_OP_AGU or
            get_tmpl_opcode(tmpl) = TMPL_OP_PUSHADJ or
            get_tmpl_opcode(tmpl) = TMPL_OP_POPADJ or
            get_tmpl_opcode(tmpl) = TMPL_OP_STFLAGS or
            get_tmpl_opcode(tmpl) = TMPL_OP_LDFLAGS) then
            ctrl(UOP_CTRL_ADDR16) := '1';
        end if;

        -- Meta field: operation size + x86 boundary
        meta := (others => '0');
        -- LOOP/JECXZ use address size (CX/ECX), not operand size
        if opcode = UOP_LOOP or opcode = UOP_BRCXZ then
            if dec.eff_addr_16 = '1' then
                meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
            else
                meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
            end if;
        else
            case dec.op_typ is
                when OP_TYP_BYTE  => meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                when OP_TYP_WORD  => meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                when OP_TYP_DWORD => meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                when others       => meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
            end case;
        end if;
        -- Segment register moves are always 16-bit (selector width), regardless of mode/prefix.
        if opcode = UOP_STSEG or opcode = UOP_LDSEG then
            meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
        end if;

        -- Set x86 boundary flag on last µop (but NOT if REP active - LOOP sets it)
        if is_last and tmpl_flags(TMPL_FLAG_X86_BOUNDARY) = '1' then
            meta(UOP_META_X86_BOUNDARY) := '1';
        end if;

        -- Build the µop
        uop := make_uop(opcode, dst, src1, src2, flags, imm, ctrl, meta);
        return uop;
    end function;

    -- Build BRCXZ µop for REP prefix (branch if ECX=0 to exit)
    -- Counter size depends on address size: CX (16-bit) or ECX (32-bit)
    function make_rep_brcxz(dec : decoded_instr_t) return uop_t is
        variable meta : std_logic_vector(4 downto 0);
    begin
        meta := (others => '0');
        if dec.eff_addr_16 = '1' then
            meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
        else
            meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
        end if;
        -- imm field = 0 means "exit to next instruction" (handled by pipeline)
        return make_uop(
            UOP_BRCXZ,          -- opcode
            REG_ZERO,           -- dst (unused)
            UOP_REG_ECX,        -- src1 (counter) - local alias to avoid conflict
            REG_ZERO,           -- src2 (unused)
            UOP_FLAGS_NONE,     -- no flags update
            (others => '0'),    -- imm = 0 (exit offset)
            x"00",              -- control
            meta                -- meta
        );
    end function;

    -- Build LOOP µop for REP prefix (decrement ECX, branch if !=0)
    -- For REPE/REPNE SCAS/CMPS, also checks ZF to exit early on condition match
    -- check_zf: only true for SCAS/CMPS (flag-setting string ops)
    function make_rep_loop(dec : decoded_instr_t; check_zf : boolean) return uop_t is
        variable meta : std_logic_vector(4 downto 0);
        variable ctrl : std_logic_vector(7 downto 0);
        variable neg_len : signed(31 downto 0);
    begin
        meta := (others => '0');
        -- Counter size depends on address size: CX (16-bit) or ECX (32-bit)
        if dec.eff_addr_16 = '1' then
            meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
        else
            meta(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
        end if;
        meta(UOP_META_X86_BOUNDARY) := '1';  -- LOOP marks x86 boundary

        -- Set control bits for REPE/REPNE prefix handling
        -- ZF check only for SCAS/CMPS: REPE exits when ZF=0, REPNE exits when ZF=1
        -- For STOS/LODS/MOVS/INS/OUTS, only check ECX (no ZF)
        ctrl := (others => '0');
        if check_zf and (dec.prefix_rep = '1' or dec.prefix_repne = '1') then
            -- Set condition code to COND_Z (check ZF=1)
            ctrl(UOP_CTRL_COND_HI downto UOP_CTRL_COND_LO) := COND_Z;
            ctrl(UOP_CTRL_LOOP_ZF) := '1';  -- Enable ZF condition check
            if dec.prefix_repne = '1' then
                ctrl(UOP_CTRL_LOOP_NE) := '1';  -- REPNE: invert to check ZF=0
            end if;
        end if;

        -- Displacement = -instr_len to loop back to same x86 instruction
        -- Pipeline computes target = next_pc + disp = (eip + len) + (-len) = eip
        -- src2 = REG_IMM so pipeline reads displacement from imm field
        neg_len := -resize(signed('0' & std_logic_vector(dec.instr_len)), 32);

        return make_uop(
            UOP_LOOP,           -- opcode
            UOP_REG_ECX,        -- dst (ECX is decremented) - local alias
            UOP_REG_ECX,        -- src1 (counter) - local alias
            REG_IMM,            -- src2 (displacement via imm field)
            UOP_FLAGS_NONE,     -- LOOP doesn't affect flags (per x86)
            std_logic_vector(neg_len), -- imm = -instr_len
            ctrl,               -- control (REPE/REPNE condition)
            meta                -- meta
        );
    end function;

    -- Check if instruction should be routed to executor (system-level ops)
    function is_executor_instr(instr_id : instr_id_t) return boolean is
    begin
        case instr_id is
            when INSTR_HLT | INSTR_FAR_JMP | INSTR_FAR_CALL | INSTR_RETF |
                 INSTR_IRET | INSTR_INT | INSTR_GROUP6 |
                 INSTR_GROUP7 |
                 INSTR_LXS | INSTR_CPUID |
                 INSTR_FWAIT |
                 INSTR_RDMSR | INSTR_WRMSR | INSTR_SYSENTER | INSTR_SYSEXIT |
                 INSTR_CMPXCHG8B_ID | INSTR_LAR_ID |
                 INSTR_LSL_ID | INSTR_ARPL_ID | INSTR_BOUND |
                 INSTR_LGDT | INSTR_LIDT | INSTR_FSTSW | INSTR_UCODE |
                 INSTR_ILLEGAL =>
                return true;
            when others =>
                return false;
        end case;
    end function;

begin

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    dec_fifo_rd_en <= fifo_rd_en_i;
    uop_q_wr_en    <= uop_wr_en_i;
    uop_q_wr_data  <= uop_wr_data_i;
    uop_q_wr_pc    <= uop_wr_pc_i;
    uop_q_wr_len   <= uop_wr_len_i;
    uop_q_wr_addr  <= uop_wr_addr_i;
    exec_fifo_wr_en   <= exec_fifo_wr_en_i;
    exec_fifo_wr_data <= exec_fifo_wr_data_i;

    -- ROM address: use decoder's pre-computed ucode_addr or group dispatch address
    -- ucode_addr encoding: bits[10:8]=0 for 1-byte, =1 for 2-byte; bits[7:0]=opcode
    -- For group opcodes, use computed group_rom_addr instead
    rom_rd_addr <= group_rom_addr when is_group_opcode = '1' else
                   dec_latch.ucode_addr(9 downto 0);

    -- Debug state output
    seq_state_out <= std_logic_vector(to_unsigned(seq_state_t'pos(state), 5));

    ---------------------------------------------------------------------------
    -- Current Template Selection
    ---------------------------------------------------------------------------
    process(rom_latch, emit_idx)
    begin
        case safe_to_nat(emit_idx) is
            when 0      => cur_template <= get_template_n(rom_latch, 0);
            when 1      => cur_template <= get_template_n(rom_latch, 1);
            when 2      => cur_template <= get_template_n(rom_latch, 2);
            when 3      => cur_template <= get_template_n(rom_latch, 3);
            when 4      => cur_template <= get_template_n(rom_latch, 4);
            when others => cur_template <= TEMPLATE_NOP;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Main FSM
    ---------------------------------------------------------------------------
    process(clk)
        variable is_last_uop     : boolean;

        variable do_rep_wrap     : boolean;
        -- FPU emit variables
        variable fpu_alu_enc_v   : std_logic_vector(3 downto 0);
        variable fpu_imm_v       : std_logic_vector(31 downto 0);
        variable fpu_opcode_v    : std_logic_vector(7 downto 0);
        variable fpu_meta_v      : std_logic_vector(4 downto 0);
        variable fpu_subop_v     : std_logic_vector(7 downto 0);
        -- ALU reg-mode emit variables
        variable alu_opcode_v    : std_logic_vector(7 downto 0);
        variable alu_uop_v       : std_logic_vector(7 downto 0);
        variable alu_dst_v       : std_logic_vector(4 downto 0);
        variable alu_src1_v      : std_logic_vector(4 downto 0);
        variable alu_src2_v      : std_logic_vector(4 downto 0);
        variable alu_meta_v      : std_logic_vector(4 downto 0);
        variable flags_v         : std_logic_vector(3 downto 0);
        -- GROUP1 memory emit variable
        variable ctrl            : std_logic_vector(7 downto 0);
        -- ROM reg-form bypass variables
        variable reg_tmpl_v      : template_t;
        variable reg_tmpl_fl_v   : std_logic_vector(1 downto 0);
        variable reg_tmpl_op_v   : std_logic_vector(3 downto 0);
        -- ROM default routing flag (set by case branches that fall through)
        variable use_rom_default : boolean;
        -- Segment index for PUSH/POP segment
        variable seg_idx_v       : std_logic_vector(2 downto 0);
    begin
        if rising_edge(clk) then
                if rst = '1' or flush = '1' then
                    state            <= SEQ_IDLE;
                    dec_latch        <= DECODED_INSTR_RESET;
                    rom_latch        <= ROM_ENTRY_NOP;
                    emit_idx         <= (others => '0');
                    emit_count       <= (others => '0');
                    rep_active       <= '0';
                    rep_is_repne     <= '0';
                    is_group_opcode  <= '0';
                    group_rom_addr   <= (others => '0');
                    shift_uses_cl    <= '0';
                    grp1_alu_op      <= (others => '0');
                    agu_exit         <= AGU_EXIT_GRP1_LD;
                    cmpxchg_has_agu  <= '0';
                    fifo_rd_en_i     <= '0';
                    uop_wr_en_i      <= '0';
                    uop_wr_len_i     <= (others => '0');
                    ucode_start      <= '0';
                    exec_fifo_wr_en_i <= '0';
                else
                    -- Default outputs
                    fifo_rd_en_i <= '0';
                    uop_wr_en_i  <= '0';
                    ucode_start  <= '0';
                    exec_fifo_wr_en_i <= '0';

                case state is
                    ---------------------------------------------------------------
                    -- SEQ_IDLE: Wait for decoded instruction
                    ---------------------------------------------------------------
                    when SEQ_IDLE =>
                        if dec_fifo_empty = '0' and ucode_active = '0' then
                            -- Latch decoded instruction
                            dec_latch <= dec_fifo_data;
                            fifo_rd_en_i <= '1';

                            -- Latch REP prefix state
                            rep_active <= dec_fifo_data.prefix_rep or dec_fifo_data.prefix_repne;
                            rep_is_repne <= dec_fifo_data.prefix_repne;

                            -- Check for group opcodes and compute dispatch address
                            if is_group_op_class(dec_fifo_data.dec_entry(DEC_OP_CLASS_HI downto DEC_OP_CLASS_LO)) then
                                is_group_opcode <= '1';
                                group_rom_addr <= compute_group_rom_addr(
                                    dec_fifo_data.dec_entry(DEC_OP_CLASS_HI downto DEC_OP_CLASS_LO),
                                    dec_fifo_data.modrm_reg,
                                    dec_fifo_data.modrm_is_reg
                                );
                            else
                                is_group_opcode <= '0';
                            end if;

                            -- Check for CL-based shift instructions (D2/D3, SHLD/SHRD CL)
                            -- These use the same ROM entries as imm variants but need
                            -- OP_IMM -> OP_ECX patching in expand_template
                            if dec_fifo_data.instr_id = INSTR_SHIFT_CL or
                               dec_fifo_data.instr_id = INSTR_SHLD_C or
                               dec_fifo_data.instr_id = INSTR_SHRD_C then
                                shift_uses_cl <= '1';
                            else
                                shift_uses_cl <= '0';
                            end if;

                            state <= SEQ_ROM_READ;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_ROM_READ: ROM has 1-cycle latency
                    ---------------------------------------------------------------
                    when SEQ_ROM_READ =>
                        state <= SEQ_ROM_LATCH;

                    ---------------------------------------------------------------
                    -- SEQ_ROM_LATCH: Latch ROM data, decide next state
                    ---------------------------------------------------------------
                    when SEQ_ROM_LATCH =>
                        rom_latch <= rom_rd_data;
                        emit_count <= unsigned(get_rom_count(rom_rd_data));
                        emit_idx <= (others => '0');
                        use_rom_default := false;

                        -- Dispatch on instruction ID (case = no ordering sensitivity)
                        -- Each instr_id maps to exactly one branch; template-based
                        -- routing (ROM AGU bypass, microcode escape) is in the
                        -- use_rom_default block below.
                        case dec_latch.instr_id is

                        -- MOV to/from segment register (multi-path)
                        when INSTR_MOV_SEG =>
                            if dec_latch.modrm_valid = '1' and dec_latch.modrm_is_reg = '1' and
                               dec_latch.ucode_addr(7 downto 0) = x"8E" then
                                -- MOV Sreg, r/m16 register form: route to executor
                                state <= SEQ_EXEC_DRAIN;
                            elsif dec_latch.modrm_valid = '1' and dec_latch.modrm_is_reg = '1' then
                                -- MOV r16/r32, Sreg (8C) register form: single STSEG uop
                                state <= SEQ_STSEG_REG;
                            elsif dec_latch.modrm_valid = '1' and dec_latch.modrm_is_reg = '0' and
                                  dec_latch.ucode_addr(7 downto 0) = x"8C" then
                                -- MOV r/m16, Sreg (8C) memory form: AGU -> STSEG -> ST [T0]
                                agu_exit <= AGU_EXIT_STSEG_ST;
                                state <= SEQ_GRP1_MEM_AGU;
                            else
                                use_rom_default := true;
                            end if;

                        -- FPU instructions (D8-DF)
                        when INSTR_FPU =>
                            -- synthesis translate_off
                            report "SEQ: FPU instruction detected, entering SEQ_FPU_EMIT, " &
                                   "fpu_alu_op=" & to_string(dec_latch.fpu_alu_op);
                            -- synthesis translate_on
                            state <= SEQ_FPU_EMIT;

                        -- ALU operations (includes MOV 88-8B reg interception)
                        when INSTR_ALU =>
                            if dec_latch.modrm_valid = '1' and dec_latch.modrm_is_reg = '1' and
                               (dec_latch.ucode_addr(7 downto 0) = x"88" or
                                dec_latch.ucode_addr(7 downto 0) = x"89" or
                                dec_latch.ucode_addr(7 downto 0) = x"8A" or
                                dec_latch.ucode_addr(7 downto 0) = x"8B") then
                                -- MOV r/m,r (88/89) and MOV r,r/m (8A/8B) register form
                                -- ROM templates are AGU->ST / AGU->LD (no ALU template),
                                -- so SEQ_ALU_REG_EMIT would emit NOP. Build MOV uop directly.
                                alu_meta_v := (others => '0');
                                case dec_latch.op_typ is
                                    when "00" =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                    when "01" =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                    when others =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                                end case;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                -- 88/89: MOV r/m, r -> dst=modrm_rm, src1=modrm_reg
                                -- 8A/8B: MOV r, r/m -> dst=modrm_reg, src1=modrm_rm
                                if dec_latch.ucode_addr(1) = '0' then
                                    pending_uop <= make_uop(
                                        UOP_MOV,
                                        "00" & dec_latch.modrm_rm,
                                        "00" & dec_latch.modrm_reg,
                                        REG_ZERO,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        (others => '0'), alu_meta_v
                                    );
                                else
                                    pending_uop <= make_uop(
                                        UOP_MOV,
                                        "00" & dec_latch.modrm_reg,
                                        "00" & dec_latch.modrm_rm,
                                        REG_ZERO,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        (others => '0'), alu_meta_v
                                    );
                                end if;
                                state <= SEQ_EMIT_ONE;
                            elsif dec_latch.modrm_valid = '1' and dec_latch.modrm_is_reg = '1' then
                                -- synthesis translate_off
                                report "SEQ: ALU reg-mode detected, entering SEQ_ALU_REG_EMIT";
                                -- synthesis translate_on
                                state <= SEQ_ALU_REG_EMIT;
                            else
                                -- Memory/accumulator forms: use ROM templates
                                use_rom_default := true;
                            end if;

                        -- XADD reg form: MOV/ADD/MOV sequence
                        when INSTR_XADD_ID =>
                            if dec_latch.modrm_is_reg = '1' then
                                state <= SEQ_XADD_REG_MOV;
                            else
                                -- Memory form: use ROM templates (AGU->LD->XADD->ST)
                                use_rom_default := true;
                            end if;

                        -- LEA: resolved addr_base/index
                        when INSTR_LEA =>
                            -- synthesis translate_off
                            report "SEQ: LEA detected, entering SEQ_LEA_EMIT";
                            -- synthesis translate_on
                            state <= SEQ_LEA_EMIT;

                        -- GROUP3 NOT/NEG: uop pipeline routing
                        when INSTR_GRP3_NOT | INSTR_GRP3_NEG =>
                            if dec_latch.instr_id = INSTR_GRP3_NOT then
                                grp1_alu_op <= UOP_NOT;
                            else
                                grp1_alu_op <= UOP_NEG;
                            end if;
                            if dec_latch.modrm_is_reg = '1' then
                                state <= SEQ_GRP3_NOTNEG_REG;
                            else
                                agu_exit <= AGU_EXIT_GRP1_LD;

                                if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                    state <= SEQ_GRP1_MEM_AGU;
                                else
                                    state <= SEQ_GRP1_MEM_LD;
                                end if;
                            end if;

                        -- GROUP3 TEST: mem form routes through GROUP1 path
                        when INSTR_GRP3_TEST =>
                            if dec_latch.modrm_is_reg = '0' then
                                -- synthesis translate_off
                                report "SEQ: GROUP3 TEST mem detected, routing to GRP1 mem path" &
                                       " eff_addr=" & to_hstring(dec_latch.eff_addr) &
                                       " imm32=" & to_hstring(dec_latch.imm32);
                                -- synthesis translate_on
                                grp1_alu_op <= UOP_TEST;
                                agu_exit <= AGU_EXIT_GRP1_LD;
                                if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                    state <= SEQ_GRP1_MEM_AGU;
                                else
                                    state <= SEQ_GRP1_MEM_LD;
                                end if;
                            else
                                -- Register form: handled by group dispatch ROM
                                use_rom_default := true;
                            end if;

                        -- BT-imm (0F BA): reg and mem forms
                        when INSTR_BT_IMM_ID =>
                            case dec_latch.modrm_reg is
                                when "100" => grp1_alu_op <= UOP_BT;
                                when "101" => grp1_alu_op <= UOP_BTS;
                                when "110" => grp1_alu_op <= UOP_BTR;
                                when "111" => grp1_alu_op <= UOP_BTC;
                                when others => grp1_alu_op <= UOP_BT;
                            end case;
                            if dec_latch.modrm_is_reg = '1' then
                                -- synthesis translate_off
                                report "SEQ: BT-imm reg detected, modrm_reg=" &
                                       to_hstring("00000" & dec_latch.modrm_reg) &
                                       " modrm_rm=" & to_hstring("00000" & dec_latch.modrm_rm) &
                                       " imm8=" & to_hstring(dec_latch.imm32(7 downto 0));
                                -- synthesis translate_on
                                state <= SEQ_BT_IMM_REG;
                            else
                                -- synthesis translate_off
                                report "SEQ: BT-imm mem detected, routing to GRP1 mem path";
                                -- synthesis translate_on
                                agu_exit <= AGU_EXIT_GRP1_LD;

                                if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                    state <= SEQ_GRP1_MEM_AGU;
                                else
                                    state <= SEQ_GRP1_MEM_LD;
                                end if;
                            end if;

                        -- GROUP1 memory ops (80-83): LD/ALU/ST with eff_addr
                        when INSTR_GROUP1 =>
                            if dec_latch.modrm_is_reg = '0' then
                                -- synthesis translate_off
                                report "SEQ: GROUP1 mem detected, eff_addr=" & to_hstring(dec_latch.eff_addr) &
                                       " modrm_reg=" & to_hstring("00000" & dec_latch.modrm_reg) &
                                       " imm32=" & to_hstring(dec_latch.imm32);
                                -- synthesis translate_on
                                case dec_latch.modrm_reg is
                                    when "000" => grp1_alu_op <= UOP_ADD;
                                    when "001" => grp1_alu_op <= UOP_OR;
                                    when "010" => grp1_alu_op <= UOP_ADC;
                                    when "011" => grp1_alu_op <= UOP_SBB;
                                    when "100" => grp1_alu_op <= UOP_AND;
                                    when "101" => grp1_alu_op <= UOP_SUB;
                                    when "110" => grp1_alu_op <= UOP_XOR;
                                    when "111" => grp1_alu_op <= UOP_CMP;
                                    when others => grp1_alu_op <= UOP_ADD;
                                end case;
                                agu_exit <= AGU_EXIT_GRP1_LD;
                                if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                    state <= SEQ_GRP1_MEM_AGU;
                                else
                                    state <= SEQ_GRP1_MEM_LD;
                                end if;
                            else
                                -- Register form: handled by group dispatch ROM
                                use_rom_default := true;
                            end if;

                        -- MOVZX / MOVSX
                        when INSTR_MOVZX | INSTR_MOVSX =>
                            if dec_latch.modrm_is_reg = '1' then
                                -- Register form: single uop
                                ctrl := (others => '0');
                                ctrl(0) := dec_latch.src_is_high_byte;
                                if dec_latch.op_typ = "01" then
                                    ctrl(1) := '1';
                                end if;
                                alu_meta_v := (others => '0');
                                alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                if dec_latch.instr_id = INSTR_MOVZX then
                                    pending_uop <= make_uop(
                                        UOP_MOVZX,
                                        "00" & dec_latch.modrm_reg,
                                        "00" & dec_latch.src_reg_addr,
                                        REG_ZERO,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v
                                    );
                                else
                                    pending_uop <= make_uop(
                                        UOP_MOVSX,
                                        "00" & dec_latch.modrm_reg,
                                        "00" & dec_latch.src_reg_addr,
                                        REG_ZERO,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v
                                    );
                                end if;
                                state <= SEQ_EMIT_ONE;
                            else
                                -- Memory form: AGU -> LD T1,[T0] -> MOVZX/MOVSX dst, T1
                                ctrl := (others => '0');
                                if dec_latch.op_typ = "01" then
                                    ctrl(1) := '1';
                                end if;
                                alu_meta_v := (others => '0');
                                alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                if dec_latch.instr_id = INSTR_MOVZX then
                                    mem_compute_uop <= make_uop(
                                        UOP_MOVZX,
                                        "00" & dec_latch.modrm_reg,
                                        REG_T1, REG_ZERO,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v
                                    );
                                else
                                    mem_compute_uop <= make_uop(
                                        UOP_MOVSX,
                                        "00" & dec_latch.modrm_reg,
                                        REG_T1, REG_ZERO,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v
                                    );
                                end if;
                                agu_exit <= AGU_EXIT_LD_COMPUTE;
                                if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                    state <= SEQ_GRP1_MEM_AGU;
                                else
                                    state <= SEQ_LD_COMPUTE_LD;
                                end if;
                            end if;

                        -- XLAT: custom 3-uop sequence
                        -- MOVZX T0, AL(byte); ADD T0, EBX, T0; LD EAX, [T0](byte)
                        when INSTR_XLAT =>
                            ctrl := (others => '0');
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                            uop_wr_data_i <= make_uop(
                                UOP_MOVZX,
                                REG_T0, UOP_REG_EAX, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_XLAT_AGU;

                        -- LEAVE: custom 3-uop sequence
                        -- MOV ESP, EBP; LD EBP, [ESP]; POPADJ
                        when INSTR_LEAVE =>
                            ctrl := (others => '0');
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_MOV,
                                "00100", "00101", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_LEAVE_LD;

                        -- String operations: individual IDs from decode ROM
                        when INSTR_STOS | INSTR_LODS | INSTR_MOVS | INSTR_SCAS |
                             INSTR_CMPS | INSTR_INS | INSTR_OUTS =>
                            -- synthesis translate_off
                            report "SEQ: String op intercept, instr_id=" & to_hstring(dec_latch.instr_id) &
                                   " eip=" & to_hstring(dec_latch.eip) &
                                   " prefix_rep=" & std_logic'image(dec_latch.prefix_rep) &
                                   " prefix_repne=" & std_logic'image(dec_latch.prefix_repne);
                            -- synthesis translate_on
                            -- Set string_op for REP suffix ZF check
                            if dec_latch.instr_id = INSTR_STOS then string_op <= STR_STOS;
                            elsif dec_latch.instr_id = INSTR_LODS then string_op <= STR_LODS;
                            elsif dec_latch.instr_id = INSTR_MOVS then string_op <= STR_MOVS;
                            elsif dec_latch.instr_id = INSTR_SCAS then string_op <= STR_SCAS;
                            elsif dec_latch.instr_id = INSTR_CMPS then string_op <= STR_CMPS;
                            elsif dec_latch.instr_id = INSTR_INS then string_op <= STR_INS;
                            else string_op <= STR_OUTS;
                            end if;
                            -- REP handling: route through SEQ_REP_PREFIX to emit BRCXZ
                            if dec_latch.prefix_rep = '1' or dec_latch.prefix_repne = '1' then
                                rep_active <= '1';
                                rep_is_repne <= dec_latch.prefix_repne;
                                state <= SEQ_REP_PREFIX;
                            else
                                -- Non-REP: go directly to first body state
                                if dec_latch.instr_id = INSTR_STOS then state <= SEQ_STOS_ST;
                                elsif dec_latch.instr_id = INSTR_LODS then state <= SEQ_LODS_LD;
                                elsif dec_latch.instr_id = INSTR_MOVS then state <= SEQ_MOVS_LD;
                                elsif dec_latch.instr_id = INSTR_SCAS then state <= SEQ_SCAS_LD;
                                elsif dec_latch.instr_id = INSTR_CMPS then state <= SEQ_CMPS_LD1;
                                elsif dec_latch.instr_id = INSTR_INS then state <= SEQ_INS_IN;
                                else state <= SEQ_OUTS_LD;
                                end if;
                            end if;

                        -- PUSHA (0x60)
                        when INSTR_PUSHA =>
                            pusha_cnt <= (others => '0');
                            state <= SEQ_PUSHA_MOV;

                        -- POPA (0x61)
                        when INSTR_POPA =>
                            pusha_cnt <= (others => '0');
                            state <= SEQ_POPA_LD;

                        -- POP mem (0x8F): LD T1,[ESP]; POPADJ; ST [addr],T1
                        when INSTR_POP_MEM =>
                            if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                agu_exit <= AGU_EXIT_POP_MEM_ST;
                                pop_mem_has_agu <= '1';
                                state <= SEQ_GRP1_MEM_AGU;
                            else
                                pop_mem_has_agu <= '0';
                                state <= SEQ_POP_MEM_LD;
                            end if;

                        -- MOV r/m, imm (C6/C7)
                        when INSTR_MOV_IMM =>
                            if dec_latch.modrm_is_reg = '1' then
                                -- Register form: emit single MOV rm, imm
                                alu_meta_v := (others => '0');
                                case dec_latch.op_typ is
                                    when "00" =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                    when "01" =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                    when others =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                                end case;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                pending_uop <= make_uop(UOP_MOV,
                                    "00" & dec_latch.modrm_rm, REG_IMM, REG_ZERO,
                                    UOP_FLAGS_NONE, dec_latch.imm32,
                                    (others => '0'), alu_meta_v);
                                state <= SEQ_EMIT_ONE;
                            else
                                -- Memory form: always route through AGU -> ST [T0], imm
                                agu_exit <= AGU_EXIT_IMM_ST;
                                state <= SEQ_GRP1_MEM_AGU;
                            end if;

                        -- BCD arithmetic (DAA/DAS/AAA/AAS/AAM/AAD): single UOP_BCD uop
                        when INSTR_DAA | INSTR_DAS | INSTR_AAA | INSTR_AAS |
                             INSTR_AAM | INSTR_AAD =>
                            ctrl := (others => '0');
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            case dec_latch.instr_id is
                                when INSTR_DAA =>
                                    ctrl(2 downto 0) := BCD_OP_DAA;
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when INSTR_DAS =>
                                    ctrl(2 downto 0) := BCD_OP_DAS;
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when INSTR_AAA =>
                                    ctrl(2 downto 0) := BCD_OP_AAA;
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when INSTR_AAS =>
                                    ctrl(2 downto 0) := BCD_OP_AAS;
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when INSTR_AAM =>
                                    ctrl(2 downto 0) := BCD_OP_AAM;
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when INSTR_AAD =>
                                    ctrl(2 downto 0) := BCD_OP_AAD;
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    null;
                            end case;
                            if dec_latch.instr_id = INSTR_AAM or dec_latch.instr_id = INSTR_AAD then
                                pending_uop <= make_uop(
                                    UOP_BCD, UOP_REG_EAX, UOP_REG_EAX, REG_IMM,
                                    UOP_FLAGS_ALL, dec_latch.imm32,
                                    ctrl, alu_meta_v
                                );
                            else
                                pending_uop <= make_uop(
                                    UOP_BCD, UOP_REG_EAX, UOP_REG_EAX, REG_ZERO,
                                    UOP_FLAGS_ALL, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                            end if;
                            state <= SEQ_EMIT_ONE;

                        -- ENTER imm16, 0: custom 4-uop sequence
                        when INSTR_ENTER =>
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_PUSHADJ,
                                "00100", "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_ENTER_ST;

                        -- CMPXCHG: handle in uop pipeline
                        when INSTR_CMPXCHG_ID =>
                            -- synthesis translate_off
                            report "SEQ_CMPXCHG: intercepted, modrm_is_reg=" & std_logic'image(dec_latch.modrm_is_reg) &
                                   " modrm_reg=" & to_hstring("00000" & dec_latch.modrm_reg) &
                                   " modrm_rm=" & to_hstring("00000" & dec_latch.modrm_rm) &
                                   " addr_has_base=" & std_logic'image(dec_latch.addr_has_base) &
                                   " eff_addr=" & to_hstring(dec_latch.eff_addr);
                            -- synthesis translate_on
                            if dec_latch.modrm_is_reg = '1' then
                                state <= SEQ_CMPXCHG_ALU;
                            else
                                agu_exit <= AGU_EXIT_CMPXCHG_LD;
                                if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                    cmpxchg_has_agu <= '1';
                                    state <= SEQ_GRP1_MEM_AGU;
                                else
                                    cmpxchg_has_agu <= '0';
                                    state <= SEQ_CMPXCHG_LD;
                                end if;
                            end if;

                        -- FLAG_OP: CLC/STC/CMC/CLI/STI/CLD/STD
                        when INSTR_FLAG_OP =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_FLAG_OP, REG_EFLAGS, REG_EFLAGS, REG_IMM,
                                UOP_FLAGS_NONE,
                                x"000000" & dec_latch.ucode_addr(7 downto 0),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- SAHF: store AH into SF/ZF/AF/PF/CF
                        when INSTR_SAHF =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_SAHF, REG_EFLAGS, UOP_REG_EAX, REG_EFLAGS,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- LAHF: load SF/ZF/AF/PF/CF into AH
                        when INSTR_LAHF =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_LAHF, UOP_REG_EAX, UOP_REG_EAX, REG_EFLAGS,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- SALC: set AL from CF
                        when INSTR_SALC =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_SALC, UOP_REG_EAX, UOP_REG_EAX, REG_EFLAGS,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- CBW/CWDE: sign-extend AL->AX or AX->EAX
                        when INSTR_CBW =>
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_CBW, UOP_REG_EAX, UOP_REG_EAX, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- CWD/CDQ: sign-extend AX->DX:AX or EAX->EDX:EAX
                        when INSTR_CWD =>
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_CWD, UOP_REG_EDX, UOP_REG_EAX, UOP_REG_EDX,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- SETCC: set byte on condition
                        when INSTR_SETCC =>
                            if dec_latch.modrm_is_reg = '1' then
                                ctrl := (others => '0');
                                ctrl(UOP_CTRL_COND_HI downto UOP_CTRL_COND_LO) := dec_latch.jcc_cond;
                                alu_meta_v := (others => '0');
                                alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                pending_uop <= make_uop(
                                    UOP_SETCC,
                                    "00" & dec_latch.modrm_rm,
                                    "00" & dec_latch.modrm_rm,
                                    REG_EFLAGS,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                state <= SEQ_EMIT_ONE;
                            else
                                -- Memory form: AGU -> SETCC T1 -> ST [T0], T1
                                agu_exit <= AGU_EXIT_COMPUTE_ST;
                                if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                    state <= SEQ_GRP1_MEM_AGU;
                                else
                                    state <= SEQ_COMPUTE_ST_EVAL;
                                end if;
                            end if;

                        -- CMOV: conditional move
                        when INSTR_CMOV =>
                            if dec_latch.modrm_is_reg = '1' then
                                ctrl := (others => '0');
                                ctrl(UOP_CTRL_COND_HI downto UOP_CTRL_COND_LO) := dec_latch.jcc_cond;
                                alu_meta_v := (others => '0');
                                case dec_latch.op_typ is
                                    when "01" =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                    when others =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                                end case;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                pending_uop <= make_uop(
                                    UOP_CMOV,
                                    "00" & dec_latch.modrm_reg,
                                    "00" & dec_latch.modrm_reg,
                                    "00" & dec_latch.modrm_rm,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                state <= SEQ_EMIT_ONE;
                            else
                                -- Memory form: AGU -> LD T1,[T0] -> CMOV dst, dst, T1
                                ctrl := (others => '0');
                                ctrl(UOP_CTRL_COND_HI downto UOP_CTRL_COND_LO) := dec_latch.jcc_cond;
                                alu_meta_v := (others => '0');
                                case dec_latch.op_typ is
                                    when "01" =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                    when others =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                                end case;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                mem_compute_uop <= make_uop(
                                    UOP_CMOV,
                                    "00" & dec_latch.modrm_reg,
                                    "00" & dec_latch.modrm_reg,
                                    REG_T1,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                agu_exit <= AGU_EXIT_LD_COMPUTE;
                                if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                    state <= SEQ_GRP1_MEM_AGU;
                                else
                                    state <= SEQ_LD_COMPUTE_LD;
                                end if;
                            end if;

                        -- POP: ESP special case, otherwise default ROM
                        when INSTR_POP =>
                            if dec_latch.ucode_addr(2 downto 0) = "100" then
                                -- POP ESP: LD ESP,[ESP] only, skip POPADJ
                                -- Intel SDM: ESP = MEM[old_ESP]
                                alu_meta_v := (others => '0');
                                case dec_latch.op_typ is
                                    when "01" =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                    when others =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                                end case;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                ctrl := (others => '0');
                                if dec_latch.eff_addr_16 = '1' then
                                    ctrl(UOP_CTRL_ADDR16) := '1';
                                end if;
                                pending_uop <= make_uop(
                                    UOP_LD, "00100", "00100", REG_ZERO,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                state <= SEQ_EMIT_ONE;
                            else
                                use_rom_default := true;
                            end if;

                        -- LFENCE: NOP in in-order CPU (loads already strictly ordered)
                        when INSTR_LFENCE =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_NOP, REG_ZERO, REG_ZERO, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- MFENCE/SFENCE: drain write buffer
                        when INSTR_MFENCE | INSTR_SFENCE =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_FENCE, REG_ZERO, REG_ZERO, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- INVD: invalidate caches (no write buffer drain)
                        when INSTR_INVD =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_INVD, REG_ZERO, REG_ZERO, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- WBINVD: drain write buffer, then invalidate caches
                        when INSTR_WBINVD =>
                            -- First uop: FENCE (drain write buffer)
                            alu_meta_v := (others => '0');
                            uop_wr_data_i <= make_uop(
                                UOP_FENCE, REG_ZERO, REG_ZERO, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_WBINVD_INVD;

                        -- CLFLUSH: AGU -> FENCE -> UOP_CLFLUSH
                        -- Always memory operand (0F AE /7 with mod!=11)
                        when INSTR_CLFLUSH =>
                            agu_exit <= AGU_EXIT_CLFLUSH;
                            state <= SEQ_GRP1_MEM_AGU;

                        -- PUSH segment: STSEG T0,seg -> PUSHADJ -> ST [ESP],T0
                        when INSTR_PUSH_SEG =>
                            -- Compute segment index from opcode
                            -- One-byte (06/0E/16/1E): seg = ucode_addr[4:3]
                            -- Two-byte (0F A0/A8): seg = "10" & ucode_addr[3]
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                            if dec_latch.ucode_addr(8) = '0' then
                                seg_idx_v := "0" & dec_latch.ucode_addr(4 downto 3);
                            else
                                seg_idx_v := "10" & dec_latch.ucode_addr(3);
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_STSEG, REG_T0,
                                "00" & seg_idx_v, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_PUSH_SEG_ADJ;

                        -- POP segment: LD T0,[ESP] -> LDSEG seg,T0 -> POPADJ
                        when INSTR_POP_SEG =>
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when OP_TYP_WORD  => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others        => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, REG_T0,
                                UOP_REG_ESP, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_POP_SEG_LDSEG;

                        -- MOV r32, CRn (0F 20): read control register
                        when INSTR_MOV_CR_RD =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_RDCR, "00" & dec_latch.modrm_rm,
                                "00" & dec_latch.modrm_reg, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- MOV CRn, r32 (0F 22): write control register
                        when INSTR_MOV_CR_WR =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_WRCR, "00" & dec_latch.modrm_reg,
                                "00" & dec_latch.modrm_rm, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- MOV r32, DRn (0F 21): read debug register
                        when INSTR_MOV_DR_RD =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_RDDR, "00" & dec_latch.modrm_rm,
                                "00" & dec_latch.modrm_reg, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- MOV DRn, r32 (0F 23): write debug register
                        when INSTR_MOV_DR_WR =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_WRDR, "00" & dec_latch.modrm_reg,
                                "00" & dec_latch.modrm_rm, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- RDTSC: read timestamp counter → EAX:EDX
                        when INSTR_RDTSC =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_RDTSC, UOP_REG_EAX, REG_ZERO, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- RDPMC: read performance counter (ECX selects) → EAX:EDX
                        when INSTR_RDPMC =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            pending_uop <= make_uop(
                                UOP_RDPMC, UOP_REG_EAX, UOP_REG_ECX, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            state <= SEQ_EMIT_ONE;

                        -- CLTS: clear CR0.TS (3-uop: RDCR T0,CR0 → AND T0,T0,~8 → WRCR CR0,T0)
                        when INSTR_CLTS =>
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            uop_wr_data_i <= make_uop(
                                UOP_RDCR, REG_T0, "00000", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_CLTS_AND;

                        -- All other instructions: executor check + ROM template routing
                        when others =>
                            use_rom_default := true;

                        end case;

                        -- ROM default routing (for instructions not handled above)
                        -- Checks: executor → microcode escape → ROM AGU → default emit
                        if use_rom_default then
                            if is_executor_instr(dec_latch.instr_id) then
                                state <= SEQ_EXEC_DRAIN;
                            elsif get_rom_count(rom_rd_data) = "000" or
                               get_tmpl_opcode(get_template_n(rom_rd_data, 0)) = TMPL_OP_UCODE then
                                -- Escape to legacy microcode
                                ucode_addr <= get_rom_ucode_addr(rom_rd_data);
                                ucode_start <= '1';
                                state <= SEQ_UCODE_LEGACY;
                            elsif get_tmpl_opcode(get_template_n(rom_rd_data, 0)) = TMPL_OP_AGU and
                                  dec_latch.modrm_is_reg = '1' then
                                -- synthesis translate_off
                                report "SEQ: ROM reg-form bypass, entering SEQ_ROM_REG_EMIT";
                                -- synthesis translate_on
                                state <= SEQ_ROM_REG_EMIT;
                            elsif get_tmpl_opcode(get_template_n(rom_rd_data, 0)) = TMPL_OP_AGU and
                                  dec_latch.modrm_is_reg = '0' then
                                -- ROM AGU interception: use resolved addr registers
                                emit_idx <= "001";
                                -- synthesis translate_off
                                report "SEQ: ROM AGU intercept, has_base=" &
                                       std_logic'image(dec_latch.addr_has_base) &
                                       " has_idx=" & std_logic'image(dec_latch.addr_has_index) &
                                       " disp=" & to_hstring(dec_latch.eff_addr) &
                                       " has_imm=" & std_logic'image(dec_latch.dec_entry(DEC_HAS_IMM));
                                -- synthesis translate_on
                                agu_exit <= AGU_EXIT_ROM;
                                state <= SEQ_GRP1_MEM_AGU;
                            else
                                -- Default ROM template emit
                                if rep_active = '1' then
                                    state <= SEQ_REP_PREFIX;
                                else
                                    state <= SEQ_EMIT;
                                end if;
                            end if;
                        end if;


                    ---------------------------------------------------------------
                    -- SEQ_REP_PREFIX: Emit BRCXZ for REP prefix
                    ---------------------------------------------------------------
                    when SEQ_REP_PREFIX =>
                        if uop_q_full = '1' then
                            -- Stay in this state until queue has space
                            null;
                        else
                            uop_wr_data_i <= make_rep_brcxz(dec_latch);
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            -- Route to string op body states or ROM emit
                            case string_op is
                                when STR_STOS => state <= SEQ_STOS_ST;
                                when STR_LODS => state <= SEQ_LODS_LD;
                                when STR_MOVS => state <= SEQ_MOVS_LD;
                                when STR_SCAS => state <= SEQ_SCAS_LD;
                                when STR_CMPS => state <= SEQ_CMPS_LD1;
                                when STR_INS  => state <= SEQ_INS_IN;
                                when STR_OUTS => state <= SEQ_OUTS_LD;
                            end case;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_EMIT: Emit ROM templates as µops
                    ---------------------------------------------------------------
                    when SEQ_EMIT =>
                        if uop_q_full = '1' then
                            state <= SEQ_EMIT_STALL;
                        else
                            is_last_uop := (emit_idx = emit_count - 1);

                            -- Emit µop with optional patching:
                            -- - REG_IMM -> REG_ECX if CL-based shift (D2/D3, SHLD/SHRD CL)
                            -- Don't set x86_boundary if REP active (LOOP will set it)
                            uop_wr_data_i <= expand_template(
                                cur_template,
                                dec_latch,
                                is_last_uop and (rep_active = '0'),
                                shift_uses_cl = '1'
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';

                            if is_last_uop then
                                is_group_opcode <= '0';  -- Clear for next instruction
                                if rep_active = '1' then
                                    state <= SEQ_REP_SUFFIX;
                                else
                                    state <= SEQ_IDLE;
                                end if;
                            else
                                emit_idx <= emit_idx + 1;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_EMIT_STALL: Wait for queue space
                    ---------------------------------------------------------------
                    when SEQ_EMIT_STALL =>
                        if uop_q_full = '0' then
                            state <= SEQ_EMIT;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_REP_SUFFIX: Emit LOOP for REP prefix
                    ---------------------------------------------------------------
                    when SEQ_REP_SUFFIX =>
                        if uop_q_full = '1' then
                            -- Stay in this state until queue has space
                            null;
                        else
                            -- ZF check only for SCAS/CMPS (REPE/REPNE exit condition)
                            uop_wr_data_i <= make_rep_loop(dec_latch,
                                string_op = STR_SCAS or string_op = STR_CMPS);
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            is_group_opcode <= '0';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_UCODE_LEGACY: Wait for microcode to complete
                    ---------------------------------------------------------------
                    when SEQ_UCODE_LEGACY =>
                        if ucode_done = '1' then
                            is_group_opcode <= '0';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_FPU_EMIT: Emit FPU µop directly
                    -- Uses decoded FPU fields to construct appropriate UOP_FPU_* µop
                    ---------------------------------------------------------------
                    when SEQ_FPU_EMIT =>
                        if uop_q_full = '1' then
                            -- Wait for queue space
                            null;
                        else
                            -- Build FPU µop based on decoded fields
                            -- Encode fpu_alu_op to 4-bit value
                            case dec_latch.fpu_alu_op is
                                when FPU_OP_ADD     => fpu_alu_enc_v := FPU_ALU_ADD;
                                when FPU_OP_SUB     => fpu_alu_enc_v := FPU_ALU_SUB;
                                when FPU_OP_MUL     => fpu_alu_enc_v := FPU_ALU_MUL;
                                when FPU_OP_DIV     => fpu_alu_enc_v := FPU_ALU_DIV;
                                when FPU_OP_SQRT    => fpu_alu_enc_v := FPU_ALU_SQRT;
                                when FPU_OP_ABS     => fpu_alu_enc_v := FPU_ALU_ABS;
                                when FPU_OP_NEG     => fpu_alu_enc_v := FPU_ALU_NEG;
                                when FPU_OP_CMP     => fpu_alu_enc_v := FPU_ALU_CMP;
                                when FPU_OP_TST     => fpu_alu_enc_v := FPU_ALU_TST;
                                when FPU_OP_XEXAM   => fpu_alu_enc_v := FPU_ALU_XEXAM;
                                when FPU_OP_FRNDINT => fpu_alu_enc_v := FPU_ALU_RNDINT;
                                when others         => fpu_alu_enc_v := FPU_ALU_NONE;  -- No ALU op
                            end case;

                            -- Determine subop for control/stack operations
                            fpu_subop_v := (others => '0');
                            case dec_latch.fpu_alu_op is
                                when FPU_OP_FINIT  => fpu_subop_v := FPU_CTRL_INIT;
                                when FPU_OP_FLDCW  => fpu_subop_v := FPU_CTRL_LDCW;
                                when FPU_OP_FSTCW  => fpu_subop_v := FPU_CTRL_STCW;
                                when FPU_OP_FSTSW    => fpu_subop_v := FPU_CTRL_STSW_MEM;
                                when FPU_OP_FSTSW_AX => fpu_subop_v := FPU_CTRL_STSW_AX;
                                when FPU_OP_FCLEX  => fpu_subop_v := FPU_CTRL_CLEX;
                                when FPU_OP_FLDENV => fpu_subop_v := FPU_CTRL_LDENV;
                                when FPU_OP_FSTENV => fpu_subop_v := FPU_CTRL_STENV;
                                when FPU_OP_FRSTOR => fpu_subop_v := FPU_CTRL_RSTOR;
                                when FPU_OP_FSAVE  => fpu_subop_v := FPU_CTRL_SAVE;
                                when FPU_OP_FXCH   => fpu_subop_v := FPU_STK_XCHG;
                                when FPU_OP_FFREE  => fpu_subop_v := FPU_STK_FREE;
                                when FPU_OP_INCSTP => fpu_subop_v := FPU_STK_INCSTP;
                                when FPU_OP_DECSTP => fpu_subop_v := FPU_STK_DECSTP;
                                when FPU_OP_FCMOV  => fpu_subop_v := "00000" & dec_latch.fpu_fcmov_cond;
                                -- Constant loads
                                when FPU_OP_FLD1   => fpu_subop_v := FPU_CTRL_FLD1;
                                when FPU_OP_FLDZ   => fpu_subop_v := FPU_CTRL_FLDZ;
                                when FPU_OP_FLDPI  => fpu_subop_v := FPU_CTRL_FLDPI;
                                when FPU_OP_FLDL2E => fpu_subop_v := FPU_CTRL_FLDL2E;
                                when FPU_OP_FLDL2T => fpu_subop_v := FPU_CTRL_FLDL2T;
                                when FPU_OP_FLDLN2 => fpu_subop_v := FPU_CTRL_FLDLN2;
                                when FPU_OP_FLDLG2 => fpu_subop_v := FPU_CTRL_FLDLG2;
                                when others        => null;
                            end case;

                            -- Build FPU immediate field
                            fpu_imm_v := make_fpu_imm(
                                alu_op    => fpu_alu_enc_v,
                                st_idx    => dec_latch.fpu_st_idx,
                                pop_count => dec_latch.fpu_pop_count,
                                swap_ops  => dec_latch.fpu_swap_ops,
                                dst_st0   => dec_latch.fpu_dst_st0,
                                cmp_eflags=> dec_latch.fpu_cmp_eflags,
                                mem_size  => dec_latch.fpu_mem_size,
                                subop     => fpu_subop_v
                            );

                            -- Determine FPU µop opcode based on operation type
                            case dec_latch.fpu_alu_op is
                                -- Memory load operations
                                when FPU_OP_FLD | FPU_OP_FILD | FPU_OP_FBLD =>
                                    fpu_opcode_v := UOP_FPU_LD;
                                -- Memory store operations
                                when FPU_OP_FST | FPU_OP_FSTP | FPU_OP_FIST |
                                     FPU_OP_FISTP | FPU_OP_FBSTP =>
                                    fpu_opcode_v := UOP_FPU_ST;
                                -- Register-to-register load (FLD ST(i))
                                when FPU_OP_FLDST =>
                                    fpu_opcode_v := UOP_FPU_LDST;
                                -- Control operations
                                when FPU_OP_FINIT | FPU_OP_FLDCW | FPU_OP_FSTCW |
                                     FPU_OP_FSTSW | FPU_OP_FSTSW_AX | FPU_OP_FCLEX | FPU_OP_FLDENV |
                                     FPU_OP_FSTENV | FPU_OP_FRSTOR | FPU_OP_FSAVE |
                                     FPU_OP_FWAIT =>
                                    fpu_opcode_v := UOP_FPU_CTRL;
                                -- Stack operations
                                when FPU_OP_FXCH | FPU_OP_FFREE | FPU_OP_INCSTP |
                                     FPU_OP_DECSTP =>
                                    fpu_opcode_v := UOP_FPU_STACK;
                                -- Conditional move
                                when FPU_OP_FCMOV =>
                                    fpu_opcode_v := UOP_FPU_CMOV;
                                -- Transcendental/sequencer operations
                                when FPU_OP_FSIN | FPU_OP_FCOS | FPU_OP_FSINCOS |
                                     FPU_OP_FPTAN | FPU_OP_FPATAN | FPU_OP_FYL2X |
                                     FPU_OP_FYL2XP1 | FPU_OP_F2XM1 | FPU_OP_FSCALE |
                                     FPU_OP_FPREM | FPU_OP_FPREM1 | FPU_OP_FXTRACT =>
                                    fpu_opcode_v := UOP_FPU_SEQ;
                                -- Constant load operations
                                when FPU_OP_FLD1 | FPU_OP_FLDZ | FPU_OP_FLDPI |
                                     FPU_OP_FLDL2E | FPU_OP_FLDL2T | FPU_OP_FLDLN2 |
                                     FPU_OP_FLDLG2 =>
                                    fpu_opcode_v := UOP_FPU_CTRL;
                                -- Compare operations
                                when FPU_OP_CMP =>
                                    -- Check if memory operand (modrm_is_reg=0 means memory form)
                                    if dec_latch.modrm_is_reg = '0' and dec_latch.modrm_valid = '1' then
                                        fpu_opcode_v := UOP_FPU_LD;  -- Memory compare: load then compare
                                    elsif dec_latch.fpu_cmp_eflags = '1' then
                                        fpu_opcode_v := UOP_FPU_CMPI; -- FCOMI/FUCOMI: set EFLAGS
                                    else
                                        fpu_opcode_v := UOP_FPU_CMP;  -- FCOM/FUCOM: set SW
                                    end if;
                                -- Default: arithmetic (ADD/SUB/MUL/DIV/SQRT/ABS/NEG/etc)
                                when others =>
                                    -- Check if memory operand (modrm_is_reg=0 means memory form)
                                    if dec_latch.modrm_is_reg = '0' and dec_latch.modrm_valid = '1' then
                                        fpu_opcode_v := UOP_FPU_LD;  -- Memory arith: load then arith
                                    else
                                        fpu_opcode_v := UOP_FPU_ARITH;  -- Register arith
                                    end if;
                            end case;

                            -- Build meta field with default 32-bit operand size
                            fpu_meta_v := (others => '0');
                            fpu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;

                            -- Build and emit the µop (positional args)
                            -- Use REG_ZERO (11111) as placeholder for unused reg fields
                            uop_wr_data_i <= make_uop(
                                fpu_opcode_v,           -- opcode
                                REG_ZERO,               -- dst (unused for FPU)
                                REG_ZERO,               -- src1 (unused for FPU)
                                REG_ZERO,               -- src2 (unused for FPU)
                                UOP_FLAGS_NONE,         -- flags
                                fpu_imm_v,              -- imm
                                (others => '0'),        -- control
                                fpu_meta_v              -- meta
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_addr_i <= dec_latch.eff_addr;  -- Effective address for FPU mem ops
                            uop_wr_en_i <= '1';
                            -- synthesis translate_off
                            report "SEQ: Emitting FPU µop=" & to_hstring(fpu_opcode_v) &
                                   " imm=" & to_hstring(fpu_imm_v) &
                                   " eff_addr=" & to_hstring(dec_latch.eff_addr);
                            -- synthesis translate_on
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_ALU_REG_EMIT: Emit register-mode ALU µop directly
                    -- Bypasses ROM for reg-reg ALU ops (modrm_is_reg='1')
                    ---------------------------------------------------------------
                    when SEQ_ALU_REG_EMIT =>
                        if uop_q_full = '1' then
                            -- Wait for queue space
                            null;
                        else
                            -- Determine UOP opcode from x86 opcode
                            -- x86 opcodes: 00-05=ADD, 08-0D=OR, 10-15=ADC, 18-1D=SBB,
                            --              20-25=AND, 28-2D=SUB, 30-35=XOR, 38-3D=CMP
                            --              40-47=INC, 48-4F=DEC
                            alu_opcode_v := dec_latch.ucode_addr(7 downto 0);
                            case alu_opcode_v(7 downto 3) is
                                when "00000" =>  -- 00-07: ADD or OR
                                    if alu_opcode_v(2 downto 0) < "110" then
                                        alu_uop_v := UOP_ADD;  -- 00-05 = ADD
                                    else
                                        alu_uop_v := UOP_OR;   -- 08-0D (lower bits after masking)
                                    end if;
                                when "00001" =>  -- 08-0F: OR or ADC
                                    if alu_opcode_v(2 downto 0) < "110" then
                                        alu_uop_v := UOP_OR;   -- 08-0D = OR
                                    else
                                        alu_uop_v := UOP_ADC;  -- 10-15 starts here
                                    end if;
                                when "00010" =>  -- 10-17: ADC or SBB
                                    if alu_opcode_v(2 downto 0) < "110" then
                                        alu_uop_v := UOP_ADC;  -- 10-15 = ADC
                                    else
                                        alu_uop_v := UOP_SBB;  -- 18-1D starts here
                                    end if;
                                when "00011" =>  -- 18-1F: SBB or AND
                                    if alu_opcode_v(2 downto 0) < "110" then
                                        alu_uop_v := UOP_SBB;  -- 18-1D = SBB
                                    else
                                        alu_uop_v := UOP_AND;  -- 20-25 starts here
                                    end if;
                                when "00100" =>  -- 20-27: AND or SUB
                                    if alu_opcode_v(2 downto 0) < "110" then
                                        alu_uop_v := UOP_AND;  -- 20-25 = AND
                                    else
                                        alu_uop_v := UOP_SUB;  -- 28-2D starts here
                                    end if;
                                when "00101" =>  -- 28-2F: SUB or XOR
                                    if alu_opcode_v(2 downto 0) < "110" then
                                        alu_uop_v := UOP_SUB;  -- 28-2D = SUB
                                    else
                                        alu_uop_v := UOP_XOR;  -- 30-35 starts here
                                    end if;
                                when "00110" =>  -- 30-37: XOR or CMP
                                    if alu_opcode_v(2 downto 0) < "110" then
                                        alu_uop_v := UOP_XOR;  -- 30-35 = XOR
                                    else
                                        alu_uop_v := UOP_CMP;  -- 38-3D starts here
                                    end if;
                                when "00111" =>  -- 38-3F: CMP or INC
                                    if alu_opcode_v(2 downto 0) < "110" then
                                        alu_uop_v := UOP_CMP;  -- 38-3D = CMP
                                    else
                                        alu_uop_v := UOP_INC;  -- 40-47 starts at 0x40
                                    end if;
                                when "01000" =>  -- 40-47: INC
                                    alu_uop_v := UOP_INC;
                                when "01001" =>  -- 48-4F: DEC
                                    alu_uop_v := UOP_DEC;
                                when others =>
                                    alu_uop_v := UOP_NOP;  -- Shouldn't happen
                            end case;

                            -- Determine operands based on opcode direction bit
                            -- Bit 1 of opcode: 0 = r/m is dst, 1 = reg is dst
                            -- INC/DEC use opcode[2:0] as register
                            if alu_opcode_v(7 downto 4) = x"4" then
                                -- INC/DEC r32: register encoded in opcode[2:0]
                                alu_dst_v := "00" & alu_opcode_v(2 downto 0);
                                alu_src1_v := alu_dst_v;
                                alu_src2_v := REG_ZERO;  -- unused
                            elsif alu_opcode_v(1) = '0' then
                                -- Direction bit 0: op r/m, r -> dst=rm, src1=rm, src2=reg
                                alu_dst_v := "00" & dec_latch.modrm_rm;
                                alu_src1_v := alu_dst_v;
                                alu_src2_v := "00" & dec_latch.modrm_reg;
                            else
                                -- Direction bit 1: op r, r/m -> dst=reg, src1=reg, src2=rm
                                alu_dst_v := "00" & dec_latch.modrm_reg;
                                alu_src1_v := alu_dst_v;
                                alu_src2_v := "00" & dec_latch.modrm_rm;
                            end if;

                            -- Build meta field with operand size from decoder
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>  -- Byte
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>  -- Word
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>  -- Dword
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            -- Set x86 boundary bit
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            -- Emit the ALU µop
                            uop_wr_data_i <= make_uop(
                                alu_uop_v,              -- opcode
                                alu_dst_v,              -- dst
                                alu_src1_v,             -- src1
                                alu_src2_v,             -- src2
                                UOP_FLAGS_ALL,          -- flags: update all
                                (others => '0'),        -- imm (unused for reg-reg)
                                (others => '0'),        -- control
                                alu_meta_v              -- meta
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            -- synthesis translate_off
                            report "SEQ: Emitting ALU reg-mode µop=" & to_hstring(alu_uop_v) &
                                   " dst=" & to_hstring(alu_dst_v) &
                                   " src1=" & to_hstring(alu_src1_v) &
                                   " src2=" & to_hstring(alu_src2_v);
                            -- synthesis translate_on
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_LEA_EMIT: Emit LEA µop using resolved addr_* fields
                    -- Uses addr_base_reg/addr_index_reg instead of raw modrm_rm
                    -- If index register present, emits to T0 first, then
                    -- SEQ_LEA_IDX adds index*scale, SEQ_LEA_MERGE combines.
                    ---------------------------------------------------------------
                    when SEQ_LEA_EMIT =>
                        if uop_q_full = '1' then
                            null;
                        else
                            if dec_latch.addr_has_base = '1' then
                                alu_src1_v := "00" & dec_latch.addr_base_reg;
                            else
                                alu_src1_v := REG_ZERO;
                            end if;
                            alu_src2_v := REG_IMM;

                            -- Build meta field with operand size
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;

                            if dec_latch.addr_has_index = '1' then
                                -- Has index: emit LEA T0, [base + disp] (no boundary)
                                uop_wr_data_i <= make_uop(
                                    UOP_LEA, REG_T0, alu_src1_v, alu_src2_v,
                                    UOP_FLAGS_NONE,
                                    dec_latch.imm32,
                                    (others => '0'), alu_meta_v
                                );
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                state <= SEQ_LEA_IDX;
                            else
                                -- No index: emit LEA dst, [base + disp] (x86 boundary)
                                alu_dst_v := "00" & dec_latch.modrm_reg;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                -- Set ADDR16 control bit for 16-bit address masking
                                ctrl := (others => '0');
                                if dec_latch.eff_addr_16 = '1' then
                                    ctrl(UOP_CTRL_ADDR16) := '1';
                                end if;
                                uop_wr_data_i <= make_uop(
                                    UOP_LEA, alu_dst_v, alu_src1_v, alu_src2_v,
                                    UOP_FLAGS_NONE,
                                    dec_latch.imm32,
                                    ctrl, alu_meta_v
                                );
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                state <= SEQ_IDLE;
                            end if;
                            -- synthesis translate_off
                            report "SEQ: LEA_EMIT base=" & to_hstring("00000" & dec_latch.addr_base_reg) &
                                   " has_idx=" & std_logic'image(dec_latch.addr_has_index) &
                                   " disp=" & to_hstring(dec_latch.imm32);
                            -- synthesis translate_on
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_LEA_IDX: Add index register (with optional SHL for scale)
                    -- If scale=0: ADD dst, T0, index (x86 boundary) -> IDLE
                    -- If scale>0: SHL T2, index, scale (no boundary) -> LEA_MERGE
                    ---------------------------------------------------------------
                    when SEQ_LEA_IDX =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;

                            -- Set ADDR16 control for 16-bit address masking
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;

                            if dec_latch.sib_scale = "00" then
                                -- Scale=1: ADD dst, T0, index_reg (x86 boundary)
                                alu_dst_v := "00" & dec_latch.modrm_reg;
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                uop_wr_data_i <= make_uop(
                                    UOP_ADD, alu_dst_v, REG_T0,
                                    "00" & dec_latch.addr_index_reg,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                state <= SEQ_IDLE;
                            else
                                -- Scale>1: SHL T2, index_reg, scale (no boundary)
                                uop_wr_data_i <= make_uop(
                                    UOP_SHL, REG_T2,
                                    "00" & dec_latch.addr_index_reg, REG_IMM,
                                    UOP_FLAGS_NONE,
                                    x"000000" & "000000" & dec_latch.sib_scale,
                                    (others => '0'), alu_meta_v
                                );
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                state <= SEQ_LEA_MERGE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_LEA_MERGE: ADD dst, T0, T2 (x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_LEA_MERGE =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_dst_v := "00" & dec_latch.modrm_reg;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            -- Set ADDR16 control for 16-bit address masking
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;

                            uop_wr_data_i <= make_uop(
                                UOP_ADD, alu_dst_v, REG_T0, REG_T2,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_GRP1_MEM_AGU: Emit LEA T0, [base + disp] to compute address
                    -- For register indirect addressing (e.g., [ESI]), we need to add
                    -- the base register value to the displacement to get the address.
                    -- If index register present, continues to AGU_IDX/AGU_MERGE.
                    ---------------------------------------------------------------
                    when SEQ_GRP1_MEM_AGU =>
                        if uop_q_full = '1' then
                            null;  -- Wait for queue space
                        else
                            -- Build meta field with 32-bit address computation
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;

                            -- AGU: T0 = base_reg + displacement
                            if dec_latch.addr_has_base = '1' then
                                alu_src1_v := "00" & dec_latch.addr_base_reg;
                            else
                                alu_src1_v := REG_ZERO;
                            end if;

                            -- Set ADDR16 on final uop (when no index follows)
                            ctrl := (others => '0');
                            if dec_latch.addr_has_index = '0' and dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;

                            -- Emit LEA T0, [base_reg + disp]
                            uop_wr_data_i <= make_uop(
                                UOP_LEA, REG_T0, alu_src1_v, REG_IMM,
                                UOP_FLAGS_NONE,
                                dec_latch.eff_addr,  -- displacement (NOT imm32!)
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            -- synthesis translate_off
                            report "SEQ: GRP1_MEM_AGU emitting LEA T0, [" &
                                   to_hstring("00000" & dec_latch.addr_base_reg) & " + " &
                                   to_hstring(dec_latch.eff_addr) & "]" &
                                   " has_idx=" & std_logic'image(dec_latch.addr_has_index);
                            -- synthesis translate_on
                            if dec_latch.addr_has_index = '1' then
                                state <= SEQ_GRP1_MEM_AGU_IDX;
                            else
                                case agu_exit is
                                    when AGU_EXIT_GRP1_LD    => state <= SEQ_GRP1_MEM_LD;
                                    when AGU_EXIT_CMPXCHG_LD => state <= SEQ_CMPXCHG_LD;
                                    when AGU_EXIT_COMPUTE_ST => state <= SEQ_COMPUTE_ST_EVAL;
                                    when AGU_EXIT_LD_COMPUTE => state <= SEQ_LD_COMPUTE_LD;
                                    when AGU_EXIT_POP_MEM_ST => state <= SEQ_POP_MEM_LD;
                                    when AGU_EXIT_IMM_ST     => state <= SEQ_IMM_ST;
                                    when AGU_EXIT_STSEG_ST   => state <= SEQ_STSEG_MEM;
                                    when AGU_EXIT_CLFLUSH    => state <= SEQ_CLFLUSH_FENCE;
                                    when AGU_EXIT_ROM        =>
                                        if rep_active = '1' then state <= SEQ_REP_PREFIX;
                                        else state <= SEQ_EMIT; end if;
                                end case;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_GRP1_MEM_AGU_IDX: Add index register for GROUP1 mem AGU
                    -- If scale=0: ADD T0, T0, index_reg -> GRP1_MEM_LD
                    -- If scale>0: SHL T2, index_reg, scale -> AGU_MERGE
                    ---------------------------------------------------------------
                    when SEQ_GRP1_MEM_AGU_IDX =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;

                            -- Set ADDR16 on final AGU uop (scale=0 case)
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;

                            if dec_latch.sib_scale = "00" then
                                -- Scale=1: ADD T0, T0, index_reg (final AGU uop)
                                uop_wr_data_i <= make_uop(
                                    UOP_ADD, REG_T0, REG_T0,
                                    "00" & dec_latch.addr_index_reg,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                case agu_exit is
                                    when AGU_EXIT_GRP1_LD    => state <= SEQ_GRP1_MEM_LD;
                                    when AGU_EXIT_CMPXCHG_LD => state <= SEQ_CMPXCHG_LD;
                                    when AGU_EXIT_COMPUTE_ST => state <= SEQ_COMPUTE_ST_EVAL;
                                    when AGU_EXIT_LD_COMPUTE => state <= SEQ_LD_COMPUTE_LD;
                                    when AGU_EXIT_POP_MEM_ST => state <= SEQ_POP_MEM_LD;
                                    when AGU_EXIT_IMM_ST     => state <= SEQ_IMM_ST;
                                    when AGU_EXIT_STSEG_ST   => state <= SEQ_STSEG_MEM;
                                    when AGU_EXIT_CLFLUSH    => state <= SEQ_CLFLUSH_FENCE;
                                    when AGU_EXIT_ROM        =>
                                        if rep_active = '1' then state <= SEQ_REP_PREFIX;
                                        else state <= SEQ_EMIT; end if;
                                end case;
                            else
                                -- Scale>1: SHL T2, index_reg, scale (not final)
                                uop_wr_data_i <= make_uop(
                                    UOP_SHL, REG_T2,
                                    "00" & dec_latch.addr_index_reg, REG_IMM,
                                    UOP_FLAGS_NONE,
                                    x"000000" & "000000" & dec_latch.sib_scale,
                                    (others => '0'), alu_meta_v
                                );
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                state <= SEQ_GRP1_MEM_AGU_MERGE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_GRP1_MEM_AGU_MERGE: ADD T0, T0, T2 -> GRP1_MEM_LD
                    ---------------------------------------------------------------
                    when SEQ_GRP1_MEM_AGU_MERGE =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;

                            -- Set ADDR16 on final AGU uop
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;

                            uop_wr_data_i <= make_uop(
                                UOP_ADD, REG_T0, REG_T0, REG_T2,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            case agu_exit is
                                when AGU_EXIT_GRP1_LD    => state <= SEQ_GRP1_MEM_LD;
                                when AGU_EXIT_CMPXCHG_LD => state <= SEQ_CMPXCHG_LD;
                                when AGU_EXIT_COMPUTE_ST => state <= SEQ_COMPUTE_ST_EVAL;
                                when AGU_EXIT_LD_COMPUTE => state <= SEQ_LD_COMPUTE_LD;
                                when AGU_EXIT_POP_MEM_ST => state <= SEQ_POP_MEM_LD;
                                when AGU_EXIT_IMM_ST     => state <= SEQ_IMM_ST;
                                when AGU_EXIT_STSEG_ST   => state <= SEQ_STSEG_MEM;
                                when AGU_EXIT_CLFLUSH    => state <= SEQ_CLFLUSH_FENCE;
                                when AGU_EXIT_ROM        =>
                                    if rep_active = '1' then state <= SEQ_REP_PREFIX;
                                    else state <= SEQ_EMIT; end if;
                            end case;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_GRP1_MEM_LD: Emit LD T1, [T0] or LD T1, [eff_addr]
                    -- If AGU was used, load from T0; otherwise use eff_addr directly
                    ---------------------------------------------------------------
                    when SEQ_GRP1_MEM_LD =>
                        if uop_q_full = '1' then
                            null;  -- Wait for queue space
                        else
                            -- Build meta field with operand size
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;

                            -- If AGU was used (base/index present), address is in T0
                            -- Otherwise (disp-only), use eff_addr directly via USE_EFFADDR
                            if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                -- Use T0 (address from AGU)
                                ctrl := (others => '0');  -- No USE_EFFADDR
                                uop_wr_data_i <= make_uop(
                                    UOP_LD,                 -- opcode
                                    REG_T1,                 -- dst = T1 (temp for loaded value)
                                    REG_T0,                 -- src1 = T0 (address from AGU)
                                    REG_ZERO,               -- src2 (unused)
                                    UOP_FLAGS_NONE,         -- LD doesn't affect flags
                                    (others => '0'),        -- imm (unused)
                                    ctrl,                   -- control: no USE_EFFADDR
                                    alu_meta_v              -- meta
                                );
                                -- synthesis translate_off
                                report "SEQ: GRP1_MEM_LD emitting LD T1, [T0]";
                                -- synthesis translate_on
                            else
                                -- Disp-only mode: use eff_addr directly
                                ctrl := (others => '0');
                                ctrl(UOP_CTRL_USE_EFFADDR) := '1';
                                uop_wr_data_i <= make_uop(
                                    UOP_LD,                 -- opcode
                                    REG_T1,                 -- dst = T1 (temp for loaded value)
                                    REG_ZERO,               -- src1 (ignored, use eff_addr)
                                    REG_ZERO,               -- src2 (unused)
                                    UOP_FLAGS_NONE,         -- LD doesn't affect flags
                                    (others => '0'),        -- imm (unused)
                                    ctrl,                   -- control: USE_EFFADDR
                                    alu_meta_v              -- meta
                                );
                                uop_wr_addr_i <= dec_latch.eff_addr;  -- Pass eff_addr to pipeline
                                -- synthesis translate_off
                                report "SEQ: GRP1_MEM_LD emitting LD T1, [" & to_hstring(dec_latch.eff_addr) & "]";
                                -- synthesis translate_on
                            end if;

                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_GRP1_MEM_ALU;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_GRP1_MEM_ALU: Emit ALU T1, T1, IMM (or T3 if split)
                    ---------------------------------------------------------------
                    when SEQ_GRP1_MEM_ALU =>
                        if uop_q_full = '1' then
                            null;  -- Wait for queue space
                        else
                            -- Build meta field with operand size
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;

                            -- For CMP/TEST/BT, this is the last µop (no store needed)
                            if grp1_alu_op = UOP_CMP or grp1_alu_op = UOP_TEST or
                               grp1_alu_op = UOP_BT then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;

                            -- NOT/NEG are unary: no immediate operand
                            if grp1_alu_op = UOP_NOT or grp1_alu_op = UOP_NEG then
                                alu_src2_v := REG_ZERO;
                            else
                                alu_src2_v := REG_IMM;
                            end if;

                            -- NOT doesn't affect flags; NEG and others affect all
                            if grp1_alu_op = UOP_NOT then
                                flags_v := UOP_FLAGS_NONE;
                            else
                                flags_v := UOP_FLAGS_ALL;
                            end if;

                            -- Emit ALU T1, T1, src2
                            uop_wr_data_i <= make_uop(
                                grp1_alu_op,            -- opcode (ADD/OR/ADC/SBB/AND/SUB/XOR/CMP/NOT/NEG)
                                REG_T1,                 -- dst = T1
                                REG_T1,                 -- src1 = T1 (loaded value)
                                alu_src2_v,             -- src2 = IMM, T3, or ZERO (for NOT/NEG)
                                flags_v,                -- Update flags (none for NOT, all for others)
                                dec_latch.imm32,                -- immediate operand (ignored for NOT/NEG)
                                (others => '0'),        -- control
                                alu_meta_v              -- meta
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            -- synthesis translate_off
                            report "SEQ: GRP1_MEM_ALU emitting " & to_hstring(grp1_alu_op) &
                                   " T1, T1, " & to_hstring(dec_latch.imm32);
                            -- synthesis translate_on

                            -- CMP, TEST, and BT don't write back, so skip ST
                            if grp1_alu_op = UOP_CMP or grp1_alu_op = UOP_TEST or
                               grp1_alu_op = UOP_BT then
                                is_group_opcode <= '0';
                                state <= SEQ_IDLE;
                            else
                                state <= SEQ_GRP1_MEM_ST;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_GRP1_MEM_ST: Emit ST [T0], T1 or ST [eff_addr], T1
                    ---------------------------------------------------------------
                    when SEQ_GRP1_MEM_ST =>
                        if uop_q_full = '1' then
                            null;  -- Wait for queue space
                        else
                            -- Build meta field with operand size and x86 boundary
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            -- If AGU was used (base/index present), address is in T0
                            -- Otherwise (disp-only), use eff_addr directly via USE_EFFADDR
                            if dec_latch.addr_has_base = '1' or dec_latch.addr_has_index = '1' then
                                -- Use T0 (address from AGU)
                                ctrl := (others => '0');  -- No USE_EFFADDR
                                uop_wr_data_i <= make_uop(
                                    UOP_ST,                 -- opcode
                                    REG_ZERO,               -- dst (unused for ST)
                                    REG_T0,                 -- src1 = T0 (address from AGU)
                                    REG_T1,                 -- src2 = T1 (ALU result to store)
                                    UOP_FLAGS_NONE,         -- ST doesn't affect flags
                                    (others => '0'),        -- imm (unused)
                                    ctrl,                   -- control: no USE_EFFADDR
                                    alu_meta_v              -- meta
                                );
                                -- synthesis translate_off
                                report "SEQ: GRP1_MEM_ST emitting ST [T0], T1";
                                -- synthesis translate_on
                            else
                                -- Disp-only mode: use eff_addr directly
                                ctrl := (others => '0');
                                ctrl(UOP_CTRL_USE_EFFADDR) := '1';
                                uop_wr_data_i <= make_uop(
                                    UOP_ST,                 -- opcode
                                    REG_ZERO,               -- dst (unused for ST)
                                    REG_ZERO,               -- src1 (ignored, use eff_addr)
                                    REG_T1,                 -- src2 = T1 (ALU result to store)
                                    UOP_FLAGS_NONE,         -- ST doesn't affect flags
                                    (others => '0'),        -- imm (unused)
                                    ctrl,                   -- control: USE_EFFADDR
                                    alu_meta_v              -- meta
                                );
                                uop_wr_addr_i <= dec_latch.eff_addr;  -- Pass eff_addr to pipeline
                                -- synthesis translate_off
                                report "SEQ: GRP1_MEM_ST emitting ST [" & to_hstring(dec_latch.eff_addr) & "], T1";
                                -- synthesis translate_on
                            end if;

                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            is_group_opcode <= '0';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_BT_IMM_REG: Emit single BT/BTS/BTR/BTC uop for register form
                    -- src1 = modrm_rm (value), src2 = IMM (bit position from imm8)
                    ---------------------------------------------------------------
                    when SEQ_BT_IMM_REG =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            -- Resolve modrm_rm to register
                            alu_src1_v := "00" & dec_latch.modrm_rm;

                            -- Emit BT/BTS/BTR/BTC rm, imm8
                            uop_wr_data_i <= make_uop(
                                grp1_alu_op,            -- BT/BTS/BTR/BTC
                                alu_src1_v,             -- dst = modrm_rm (for BTS/BTR/BTC writeback)
                                alu_src1_v,             -- src1 = modrm_rm (value to test)
                                REG_IMM,                -- src2 = immediate (bit position)
                                UOP_FLAGS_ALL,          -- Update flags (CF)
                                dec_latch.imm32,  -- imm8 bit position
                                (others => '0'),        -- control
                                alu_meta_v              -- meta
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            -- synthesis translate_off
                            report "SEQ: BT_IMM_REG emitting " & to_hstring(grp1_alu_op) &
                                   " rm=" & to_hstring("00000" & dec_latch.modrm_rm) &
                                   " imm8=" & to_hstring(dec_latch.imm32(7 downto 0));
                            -- synthesis translate_on
                            is_group_opcode <= '0';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_GRP3_NOTNEG_REG: Emit single NOT/NEG uop for register form
                    -- NOT: dst = NOT(src), no flags
                    -- NEG: dst = 0 - src, all flags
                    ---------------------------------------------------------------
                    when SEQ_GRP3_NOTNEG_REG =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            alu_src1_v := "00" & dec_latch.modrm_rm;

                            -- NOT doesn't affect flags; NEG affects all flags
                            if grp1_alu_op = UOP_NOT then
                                flags_v := UOP_FLAGS_NONE;
                            else
                                flags_v := UOP_FLAGS_ALL;
                            end if;

                            uop_wr_data_i <= make_uop(
                                grp1_alu_op,            -- NOT or NEG
                                alu_src1_v,             -- dst = modrm_rm
                                alu_src1_v,             -- src1 = modrm_rm
                                REG_ZERO,               -- src2 unused (unary op)
                                flags_v,
                                (others => '0'),        -- no immediate
                                (others => '0'),        -- control
                                alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            is_group_opcode <= '0';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_ROM_REG_EMIT: Register-form ROM bypass
                    -- When a ROM entry starts with AGU but modrm_is_reg='1',
                    -- skip AGU+LD(+ST) and emit just the ALU template (index 2)
                    -- with OP_T1 resolved to modrm_rm for register-form operation.
                    ---------------------------------------------------------------
                    when SEQ_ROM_REG_EMIT =>
                        if uop_q_full = '1' then
                            null;  -- Wait for queue space
                        else
                            -- Extract template 2 (the ALU template) from ROM entry
                            reg_tmpl_v := get_template_n(rom_latch, 2);
                            alu_uop_v := expand_tmpl_opcode(get_tmpl_opcode(reg_tmpl_v));
                            reg_tmpl_fl_v := get_tmpl_flags(reg_tmpl_v);

                            -- Resolve dst: OP_T1 -> MODRM_RM for register form
                            reg_tmpl_op_v := get_tmpl_dst(reg_tmpl_v);
                            case reg_tmpl_op_v is
                                when OP_T1 | OP_MODRM_RM =>
                                    alu_dst_v := "00" & dec_latch.modrm_rm;
                                when OP_MODRM_REG =>
                                    alu_dst_v := "00" & dec_latch.modrm_reg;
                                when OP_IMM | OP_DISP =>
                                    alu_dst_v := REG_IMM;
                                when OP_T0 =>
                                    alu_dst_v := REG_T0;
                                when OP_T2 =>
                                    alu_dst_v := REG_T2;
                                when others =>
                                    -- Literal GPR (0-7) including OP_EAX
                                    alu_dst_v := "00" & reg_tmpl_op_v(2 downto 0);
                            end case;

                            -- Resolve src1: OP_T1 -> MODRM_RM for register form
                            reg_tmpl_op_v := get_tmpl_src1(reg_tmpl_v);
                            case reg_tmpl_op_v is
                                when OP_T1 | OP_MODRM_RM =>
                                    alu_src1_v := "00" & dec_latch.modrm_rm;
                                when OP_MODRM_REG =>
                                    alu_src1_v := "00" & dec_latch.modrm_reg;
                                when OP_IMM | OP_DISP =>
                                    alu_src1_v := REG_IMM;
                                when OP_T0 =>
                                    alu_src1_v := REG_T0;
                                when OP_T2 =>
                                    alu_src1_v := REG_T2;
                                when others =>
                                    -- Literal GPR (0-7) including OP_EAX
                                    alu_src1_v := "00" & reg_tmpl_op_v(2 downto 0);
                            end case;

                            -- Resolve src2: OP_T1 -> MODRM_RM, OP_IMM -> ECX if CL shift
                            reg_tmpl_op_v := get_tmpl_src2(reg_tmpl_v);
                            case reg_tmpl_op_v is
                                when OP_T1 | OP_MODRM_RM =>
                                    alu_src2_v := "00" & dec_latch.modrm_rm;
                                when OP_MODRM_REG =>
                                    alu_src2_v := "00" & dec_latch.modrm_reg;
                                when OP_IMM | OP_DISP =>
                                    if shift_uses_cl = '1' then
                                        alu_src2_v := UOP_REG_ECX;
                                    else
                                        alu_src2_v := REG_IMM;
                                    end if;
                                when OP_T0 =>
                                    alu_src2_v := REG_T0;
                                when OP_T2 =>
                                    alu_src2_v := REG_T2;
                                when others =>
                                    -- Literal GPR (0-7) including OP_EAX
                                    alu_src2_v := "00" & reg_tmpl_op_v(2 downto 0);
                            end case;

                            -- Build meta field with operand size + x86_boundary
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            -- Control field: LOCK + SHIFT_CL
                            ctrl := (others => '0');
                            if dec_latch.prefix_lock = '1' then
                                ctrl(UOP_CTRL_LOCK) := '1';
                            end if;
                            if shift_uses_cl = '1' and
                               (alu_uop_v = UOP_SHLD or alu_uop_v = UOP_SHRD) then
                                ctrl(UOP_CTRL_SHIFT_CL) := '1';
                            end if;

                            -- Emit the single ALU uop
                            uop_wr_data_i <= make_uop(
                                alu_uop_v,
                                alu_dst_v,
                                alu_src1_v,
                                alu_src2_v,
                                (others => reg_tmpl_fl_v(TMPL_FLAG_UPDATE_FLAGS)),
                                dec_latch.imm32,
                                ctrl,
                                alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            -- synthesis translate_off
                            report "SEQ: ROM_REG_EMIT opcode=" & to_hstring(alu_uop_v) &
                                   " dst=" & to_hstring(alu_dst_v) &
                                   " src1=" & to_hstring(alu_src1_v) &
                                   " src2=" & to_hstring(alu_src2_v);
                            -- synthesis translate_on
                            is_group_opcode <= '0';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_CMPXCHG_LD: Emit LD T1, [T0] or LD T1, [eff_addr]
                    ---------------------------------------------------------------
                    when SEQ_CMPXCHG_LD =>
                        if uop_q_full = '1' then
                            null;  -- Wait for queue space
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;

                            if cmpxchg_has_agu = '1' then
                                ctrl := (others => '0');
                                uop_wr_data_i <= make_uop(
                                    UOP_LD, REG_T1, REG_T0, REG_ZERO,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                            else
                                ctrl := (others => '0');
                                ctrl(UOP_CTRL_USE_EFFADDR) := '1';
                                uop_wr_data_i <= make_uop(
                                    UOP_LD, REG_T1, REG_ZERO, REG_ZERO,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                uop_wr_addr_i <= dec_latch.eff_addr;
                            end if;

                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_CMPXCHG_ALU;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_CMPXCHG_ALU: Emit CMPXCHG uop
                    -- Register form: CMPXCHG dst=MODRM_RM, src1=MODRM_RM, src2=MODRM_REG
                    -- Memory form: CMPXCHG dst=T1, src1=T1, src2=MODRM_REG
                    -- Pipeline reads EAX via rf_dbg_eax (div_hi_val path)
                    ---------------------------------------------------------------
                    when SEQ_CMPXCHG_ALU =>
                        if uop_q_full = '1' then
                            null;  -- Wait for queue space
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;

                            ctrl := (others => '0');
                            if dec_latch.prefix_lock = '1' then
                                ctrl(UOP_CTRL_LOCK) := '1';
                            end if;

                            if dec_latch.modrm_is_reg = '1' then
                                -- Register form: single uop, x86 boundary
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                uop_wr_data_i <= make_uop(
                                    UOP_CMPXCHG,
                                    "00" & dec_latch.modrm_rm,    -- dst = modrm_rm
                                    "00" & dec_latch.modrm_rm,    -- src1 = modrm_rm (dest value)
                                    "00" & dec_latch.modrm_reg,   -- src2 = modrm_reg (source value)
                                    UOP_FLAGS_ALL,
                                    (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                state <= SEQ_IDLE;
                            else
                                -- Memory form: CMPXCHG on T1, followed by ST
                                uop_wr_data_i <= make_uop(
                                    UOP_CMPXCHG,
                                    REG_T1,                       -- dst = T1 (result for store)
                                    REG_T1,                       -- src1 = T1 (loaded dest value)
                                    "00" & dec_latch.modrm_reg,   -- src2 = modrm_reg (source value)
                                    UOP_FLAGS_ALL,
                                    (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                state <= SEQ_CMPXCHG_ST;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_CMPXCHG_ST: Emit ST [T0], T1 or ST [eff_addr], T1
                    ---------------------------------------------------------------
                    when SEQ_CMPXCHG_ST =>
                        if uop_q_full = '1' then
                            null;  -- Wait for queue space
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            if cmpxchg_has_agu = '1' then
                                ctrl := (others => '0');
                                if dec_latch.prefix_lock = '1' then
                                    ctrl(UOP_CTRL_LOCK) := '1';
                                end if;
                                uop_wr_data_i <= make_uop(
                                    UOP_ST, REG_ZERO, REG_T0, REG_T1,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                            else
                                ctrl := (others => '0');
                                ctrl(UOP_CTRL_USE_EFFADDR) := '1';
                                if dec_latch.prefix_lock = '1' then
                                    ctrl(UOP_CTRL_LOCK) := '1';
                                end if;
                                uop_wr_data_i <= make_uop(
                                    UOP_ST, REG_ZERO, REG_ZERO, REG_T1,
                                    UOP_FLAGS_NONE, (others => '0'),
                                    ctrl, alu_meta_v
                                );
                                uop_wr_addr_i <= dec_latch.eff_addr;
                            end if;

                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- XADD reg,reg: MOV T0, rm
                    ---------------------------------------------------------------
                    when SEQ_XADD_REG_MOV =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_MOV, REG_T0,
                                "00" & dec_latch.modrm_rm, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_XADD_REG_ADD;
                        end if;

                    ---------------------------------------------------------------
                    -- XADD reg,reg: ADD rm, rm, reg (updates flags)
                    ---------------------------------------------------------------
                    when SEQ_XADD_REG_ADD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_ADD, "00" & dec_latch.modrm_rm,
                                "00" & dec_latch.modrm_rm, "00" & dec_latch.modrm_reg,
                                UOP_FLAGS_ARITH, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_XADD_REG_MOV2;
                        end if;

                    ---------------------------------------------------------------
                    -- XADD reg,reg: MOV reg, T0 (x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_XADD_REG_MOV2 =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            uop_wr_data_i <= make_uop(
                                UOP_MOV, "00" & dec_latch.modrm_reg,
                                REG_T0, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_EMIT_ONE: Emit single pre-built uop and return to IDLE
                    ---------------------------------------------------------------
                    when SEQ_EMIT_ONE =>
                        if uop_q_full = '1' then
                            null;
                        else
                            uop_wr_data_i <= pending_uop;
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_addr_i <= dec_latch.eff_addr;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_COMPUTE_ST_EVAL: Emit compute uop (SETCC T1, condition)
                    -- T0 = address from AGU (or unused for disp-only)
                    ---------------------------------------------------------------
                    when SEQ_COMPUTE_ST_EVAL =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- SETCC: evaluate condition → 0 or 1 into T1
                            ctrl := (others => '0');
                            ctrl(UOP_CTRL_COND_HI downto UOP_CTRL_COND_LO) := dec_latch.jcc_cond;
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                            uop_wr_data_i <= make_uop(
                                UOP_SETCC, REG_T1, REG_ZERO, REG_EFLAGS,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_COMPUTE_ST_ST;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_COMPUTE_ST_ST: Emit ST [T0], T1 (or ST [eff_addr], T1)
                    -- Marks x86 boundary to complete instruction
                    ---------------------------------------------------------------
                    when SEQ_COMPUTE_ST_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            ctrl := (others => '0');
                            if dec_latch.addr_has_base = '0' and dec_latch.addr_has_index = '0' then
                                -- Disp-only: use USE_EFFADDR on ST
                                ctrl(UOP_CTRL_USE_EFFADDR) := '1';
                            end if;

                            uop_wr_data_i <= make_uop(
                                UOP_ST, REG_T0, REG_T0, REG_T1,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_addr_i <= dec_latch.eff_addr;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_IMM_ST: Emit ST [T0], imm
                    -- Used by MOV r/m, imm (C6/C7) memory form (after AGU)
                    ---------------------------------------------------------------
                    when SEQ_IMM_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            -- Address always in T0 (routed through AGU)
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;

                            uop_wr_data_i <= make_uop(
                                UOP_ST, REG_ZERO,
                                REG_T0, REG_IMM,
                                UOP_FLAGS_NONE, dec_latch.imm32,
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_addr_i <= dec_latch.eff_addr;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_STSEG_MEM: Emit STSEG T1 (segment selector -> temp)
                    -- Address already computed in T0 by AGU
                    ---------------------------------------------------------------
                    when SEQ_STSEG_MEM =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;

                            uop_wr_data_i <= make_uop(
                                UOP_STSEG, REG_T1,
                                "00" & dec_latch.modrm_reg, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_STSEG_MEM_ST;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_STSEG_MEM_ST: Emit ST [T0], T1 (x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_STSEG_MEM_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;

                            uop_wr_data_i <= make_uop(
                                UOP_ST, REG_ZERO,
                                REG_T0, REG_T1,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_addr_i <= dec_latch.eff_addr;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_STSEG_REG: MOV r16/r32, Sreg (8C reg form)
                    -- Single STSEG uop writing to GPR (x86 boundary)
                    -- 32-bit mode: zero-extend (meta=DWORD); 16-bit: merge (meta=WORD)
                    ---------------------------------------------------------------
                    when SEQ_STSEG_REG =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when OP_TYP_WORD =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';

                            uop_wr_data_i <= make_uop(
                                UOP_STSEG, "00" & dec_latch.modrm_rm,
                                "00" & dec_latch.modrm_reg, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i  <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i  <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_LD_COMPUTE_LD: Emit LD T1, [T0] (or LD T1, [eff_addr])
                    -- Used by CMOV/MOVZX/MOVSX memory forms
                    ---------------------------------------------------------------
                    when SEQ_LD_COMPUTE_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.addr_has_base = '0' and dec_latch.addr_has_index = '0' then
                                ctrl(UOP_CTRL_USE_EFFADDR) := '1';
                            end if;
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            -- LD size from dec_latch.op_typ (source operand size)
                            case dec_latch.op_typ is
                                when "00" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, REG_T1, REG_T0, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_addr_i <= dec_latch.eff_addr;
                            uop_wr_en_i <= '1';
                            state <= SEQ_LD_COMPUTE_EXEC;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_LD_COMPUTE_EXEC: Emit pre-built compute uop (x86 boundary)
                    -- Used by CMOV/MOVZX/MOVSX memory forms
                    ---------------------------------------------------------------
                    when SEQ_LD_COMPUTE_EXEC =>
                        if uop_q_full = '1' then
                            null;
                        else
                            uop_wr_data_i <= mem_compute_uop;
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_XLAT_AGU: Emit ADD T0, EBX, T0 (address = base + zero-extended AL)
                    ---------------------------------------------------------------
                    when SEQ_XLAT_AGU =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit uop 2: ADD T0, EBX, T0 (no flags)
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            uop_wr_data_i <= make_uop(
                                UOP_ADD,
                                REG_T0, UOP_REG_EBX, REG_T0,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_XLAT_LD;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_XLAT_LD: Emit LD EAX, [T0] (byte, x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_XLAT_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit uop 3: LD EAX, [T0] (byte load, x86 boundary)
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            uop_wr_data_i <= make_uop(
                                UOP_LD,
                                UOP_REG_EAX, REG_T0, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_LEAVE_LD: Emit LD EBP, [ESP] (pop EBP from new ESP)
                    -- ESP already set to EBP by MOV in previous uop
                    ---------------------------------------------------------------
                    when SEQ_LEAVE_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD,
                                "00101", "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_LEAVE_POPADJ;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_LEAVE_POPADJ: Emit POPADJ ESP (x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_LEAVE_POPADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            uop_wr_data_i <= make_uop(
                                UOP_POPADJ,
                                "00100", "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_ENTER_ST: Emit ST [ESP], EBP (write old EBP to stack)
                    -- ESP already decremented by PUSHADJ in previous uop
                    ---------------------------------------------------------------
                    when SEQ_ENTER_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_ST,
                                REG_ZERO, "00100", "00101",
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_ENTER_MOV;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_ENTER_MOV: Emit MOV EBP, ESP (frame pointer = post-push ESP)
                    -- Uses STACK ADDRESS SIZE (eff_addr_16) for write mask, not operand size
                    -- This is asymmetric with LEAVE which uses operand size
                    ---------------------------------------------------------------
                    when SEQ_ENTER_MOV =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            alu_meta_v := (others => '0');
                            -- Stack address size determines BP vs EBP write mask
                            if dec_latch.eff_addr_16 = '1' then
                                alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                            else
                                alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_MOV,
                                "00101", "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_ENTER_SUB;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_ENTER_SUB: Emit SUB ESP, ESP, imm16 (allocate locals)
                    -- Uses STACK ADDRESS SIZE for write mask (x86 boundary)
                    -- imm16 from dec_latch.imm32(15 downto 0)
                    ---------------------------------------------------------------
                    when SEQ_ENTER_SUB =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            -- Stack address size determines SP vs ESP write mask
                            if dec_latch.eff_addr_16 = '1' then
                                alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                            else
                                alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end if;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            uop_wr_data_i <= make_uop(
                                UOP_SUB,
                                "00100", "00100", REG_IMM,
                                UOP_FLAGS_NONE,
                                x"0000" & dec_latch.imm32(15 downto 0),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_CLTS_AND: Emit AND T0, T0, ~8 (clear CR0.TS bit)
                    ---------------------------------------------------------------
                    when SEQ_CLTS_AND =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            uop_wr_data_i <= make_uop(
                                UOP_AND, REG_T0, REG_T0, REG_IMM,
                                UOP_FLAGS_NONE, x"FFFFFFF7",
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_CLTS_WRCR;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_CLTS_WRCR: Emit WRCR CR0, T0 (write back cleared value)
                    ---------------------------------------------------------------
                    when SEQ_CLTS_WRCR =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            uop_wr_data_i <= make_uop(
                                UOP_WRCR, "00000", REG_T0, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_WBINVD_INVD: Emit INVD (cache invalidate, x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_WBINVD_INVD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            uop_wr_data_i <= make_uop(
                                UOP_INVD, REG_ZERO, REG_ZERO, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_CLFLUSH_FENCE: Emit FENCE (drain write buffer before inv)
                    ---------------------------------------------------------------
                    when SEQ_CLFLUSH_FENCE =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            uop_wr_data_i <= make_uop(
                                UOP_FENCE, REG_ZERO, REG_ZERO, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_CLFLUSH_INV;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_CLFLUSH_INV: Emit UOP_CLFLUSH src1=T0 (address, x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_CLFLUSH_INV =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            uop_wr_data_i <= make_uop(
                                UOP_CLFLUSH, REG_ZERO, REG_T0, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_PUSH_SEG_ADJ: Emit PUSHADJ ESP, ESP
                    ---------------------------------------------------------------
                    when SEQ_PUSH_SEG_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when OP_TYP_WORD  => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others        => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_PUSHADJ, UOP_REG_ESP, UOP_REG_ESP, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_PUSH_SEG_ST;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_PUSH_SEG_ST: Emit ST T0, [ESP] (x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_PUSH_SEG_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when OP_TYP_WORD  => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others        => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_ST, REG_ZERO, UOP_REG_ESP, REG_T0,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_POP_SEG_LDSEG: Emit LDSEG seg, T0
                    ---------------------------------------------------------------
                    when SEQ_POP_SEG_LDSEG =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                            -- Compute segment index
                            if dec_latch.ucode_addr(8) = '0' then
                                seg_idx_v := "0" & dec_latch.ucode_addr(4 downto 3);
                            else
                                seg_idx_v := "10" & dec_latch.ucode_addr(3);
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_LDSEG, "00" & seg_idx_v, REG_T0, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_POP_SEG_ADJ;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_POP_SEG_ADJ: Emit POPADJ ESP, ESP (x86 boundary)
                    ---------------------------------------------------------------
                    when SEQ_POP_SEG_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when OP_TYP_WORD  => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others        => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_POPADJ, UOP_REG_ESP, UOP_REG_ESP, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- String Operations: STOS
                    -- ST [EDI], EAX -> ADJ EDI
                    ---------------------------------------------------------------
                    when SEQ_STOS_ST =>
                        -- synthesis translate_off
                        report "SEQ_STOS_ST: uop_q_full=" & std_logic'image(uop_q_full) &
                               " op_typ=" & to_hstring(dec_latch.op_typ) &
                               " eff_addr_16=" & std_logic'image(dec_latch.eff_addr_16);
                        -- synthesis translate_on
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_ST, REG_ZERO, UOP_REG_EDI, UOP_REG_EAX,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_STOS_ADJ;
                        end if;

                    when SEQ_STOS_ADJ =>
                        -- synthesis translate_off
                        report "SEQ_STOS_ADJ: uop_q_full=" & std_logic'image(uop_q_full) &
                               " rep_active=" & std_logic'image(rep_active);
                        -- synthesis translate_on
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            ctrl(UOP_CTRL_ADJ_DI) := '1';
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            if rep_active = '0' then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_ADJ, UOP_REG_EDI, UOP_REG_EDI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if rep_active = '1' then
                                state <= SEQ_REP_SUFFIX;
                            else
                                state <= SEQ_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- String Operations: LODS
                    -- LD EAX, [ESI] -> ADJ ESI
                    ---------------------------------------------------------------
                    when SEQ_LODS_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, UOP_REG_EAX, UOP_REG_ESI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_LODS_ADJ;
                        end if;

                    when SEQ_LODS_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            ctrl(UOP_CTRL_ADJ_SI) := '1';
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            if rep_active = '0' then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_ADJ, UOP_REG_ESI, UOP_REG_ESI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if rep_active = '1' then
                                state <= SEQ_REP_SUFFIX;
                            else
                                state <= SEQ_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- String Operations: MOVS
                    -- LD T1, [ESI] -> ST [EDI], T1 -> ADJ ESI -> ADJ EDI
                    ---------------------------------------------------------------
                    when SEQ_MOVS_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, REG_T1, UOP_REG_ESI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_MOVS_ST;
                        end if;

                    when SEQ_MOVS_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_ST, REG_ZERO, UOP_REG_EDI, REG_T1,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_MOVS_ADJ_SI;
                        end if;

                    when SEQ_MOVS_ADJ_SI =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            ctrl(UOP_CTRL_ADJ_SI) := '1';
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_ADJ, UOP_REG_ESI, UOP_REG_ESI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_MOVS_ADJ_DI;
                        end if;

                    when SEQ_MOVS_ADJ_DI =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            ctrl(UOP_CTRL_ADJ_DI) := '1';
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            if rep_active = '0' then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_ADJ, UOP_REG_EDI, UOP_REG_EDI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if rep_active = '1' then
                                state <= SEQ_REP_SUFFIX;
                            else
                                state <= SEQ_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- String Operations: SCAS
                    -- LD T1, [EDI] -> CMP EAX, T1 (flags) -> ADJ EDI
                    ---------------------------------------------------------------
                    when SEQ_SCAS_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, REG_T1, UOP_REG_EDI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_SCAS_CMP;
                        end if;

                    when SEQ_SCAS_CMP =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            -- CMP EAX, T1: dst=REG_ZERO (no writeback), flags=ALL
                            uop_wr_data_i <= make_uop(
                                UOP_CMP, REG_ZERO, UOP_REG_EAX, REG_T1,
                                UOP_FLAGS_ALL, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_SCAS_ADJ;
                        end if;

                    when SEQ_SCAS_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            ctrl(UOP_CTRL_ADJ_DI) := '1';
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            if rep_active = '0' then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_ADJ, UOP_REG_EDI, UOP_REG_EDI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if rep_active = '1' then
                                state <= SEQ_REP_SUFFIX;
                            else
                                state <= SEQ_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- String Operations: CMPS
                    -- LD T1, [ESI] -> LD T2, [EDI] -> CMP T1, T2 -> ADJ ESI -> ADJ EDI
                    ---------------------------------------------------------------
                    when SEQ_CMPS_LD1 =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, REG_T1, UOP_REG_ESI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_CMPS_LD2;
                        end if;

                    when SEQ_CMPS_LD2 =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, REG_T2, UOP_REG_EDI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_CMPS_CMP;
                        end if;

                    when SEQ_CMPS_CMP =>
                        if uop_q_full = '1' then
                            null;
                        else
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            -- CMP T1, T2: dst=REG_ZERO (no writeback), flags=ALL
                            uop_wr_data_i <= make_uop(
                                UOP_CMP, REG_ZERO, REG_T1, REG_T2,
                                UOP_FLAGS_ALL, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_CMPS_ADJ;
                        end if;

                    when SEQ_CMPS_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            -- Combined adjust: primary dst=EDI, secondary src2=ESI
                            ctrl(UOP_CTRL_ADJ_SI) := '1';
                            ctrl(UOP_CTRL_ADJ_DI) := '1';
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            if rep_active = '0' then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_ADJ, UOP_REG_EDI, UOP_REG_EDI, UOP_REG_ESI,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if rep_active = '1' then
                                state <= SEQ_REP_SUFFIX;
                            else
                                state <= SEQ_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- String Operations: INS
                    -- IN T1, DX -> ST [EDI], T1 -> ADJ EDI
                    ---------------------------------------------------------------
                    when SEQ_INS_IN =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            -- UOP_IN: src1=DX (port), no IO_IMM (port from register)
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_IN, REG_T1, UOP_REG_EDX, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_INS_ST;
                        end if;

                    when SEQ_INS_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_ST, REG_ZERO, UOP_REG_EDI, REG_T1,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_INS_ADJ;
                        end if;

                    when SEQ_INS_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            ctrl(UOP_CTRL_ADJ_DI) := '1';
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            if rep_active = '0' then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_ADJ, UOP_REG_EDI, UOP_REG_EDI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if rep_active = '1' then
                                state <= SEQ_REP_SUFFIX;
                            else
                                state <= SEQ_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- String Operations: OUTS
                    -- LD T1, [ESI] -> OUT DX, T1 -> ADJ ESI
                    ---------------------------------------------------------------
                    when SEQ_OUTS_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, REG_T1, UOP_REG_ESI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_OUTS_OUT;
                        end if;

                    when SEQ_OUTS_OUT =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            -- UOP_OUT: src1=DX (port), src2=T1 (data), no IO_IMM
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_OUT, REG_ZERO, UOP_REG_EDX, REG_T1,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_OUTS_ADJ;
                        end if;

                    when SEQ_OUTS_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            ctrl := (others => '0');
                            ctrl(UOP_CTRL_ADJ_SI) := '1';
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "00" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_8;
                                when "01" => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others => alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            if rep_active = '0' then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_ADJ, UOP_REG_ESI, UOP_REG_ESI, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if rep_active = '1' then
                                state <= SEQ_REP_SUFFIX;
                            else
                                state <= SEQ_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- PUSHA: MOV T0, ESP -> (PUSHADJ; ST [ESP], reg) x8
                    ---------------------------------------------------------------
                    when SEQ_PUSHA_MOV =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit MOV T0, ESP (save original ESP for slot 4)
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            uop_wr_data_i <= make_uop(
                                UOP_MOV, REG_T0, "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                (others => '0'), alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_PUSHA_ADJ;
                        end if;

                    when SEQ_PUSHA_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit PUSHADJ ESP
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_PUSHADJ,
                                "00100", "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_PUSHA_ST;
                        end if;

                    when SEQ_PUSHA_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit ST [ESP], reg based on pusha_cnt
                            -- cnt: 0=EAX, 1=ECX, 2=EDX, 3=EBX, 4=T0(orig ESP), 5=EBP, 6=ESI, 7=EDI
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;

                            -- Select source register
                            case pusha_cnt is
                                when "000" => -- EAX
                                    uop_wr_data_i <= make_uop(
                                        UOP_ST, REG_ZERO, "00100", UOP_REG_EAX,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v);
                                when "001" => -- ECX
                                    uop_wr_data_i <= make_uop(
                                        UOP_ST, REG_ZERO, "00100", UOP_REG_ECX,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v);
                                when "010" => -- EDX
                                    uop_wr_data_i <= make_uop(
                                        UOP_ST, REG_ZERO, "00100", UOP_REG_EDX,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v);
                                when "011" => -- EBX
                                    uop_wr_data_i <= make_uop(
                                        UOP_ST, REG_ZERO, "00100", UOP_REG_EBX,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v);
                                when "100" => -- T0 (original ESP)
                                    uop_wr_data_i <= make_uop(
                                        UOP_ST, REG_ZERO, "00100", REG_T0,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v);
                                when "101" => -- EBP
                                    uop_wr_data_i <= make_uop(
                                        UOP_ST, REG_ZERO, "00100", "00101",
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v);
                                when "110" => -- ESI
                                    uop_wr_data_i <= make_uop(
                                        UOP_ST, REG_ZERO, "00100", UOP_REG_ESI,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v);
                                when "111" => -- EDI
                                    alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                                    uop_wr_data_i <= make_uop(
                                        UOP_ST, REG_ZERO, "00100", UOP_REG_EDI,
                                        UOP_FLAGS_NONE, (others => '0'),
                                        ctrl, alu_meta_v);
                                when others =>
                                    null;
                            end case;
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if pusha_cnt = 7 then
                                state <= SEQ_IDLE;
                            else
                                pusha_cnt <= pusha_cnt + 1;
                                state <= SEQ_PUSHA_ADJ;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- POPA: (LD reg,[ESP]; POPADJ) x8, skip LD for ESP slot
                    ---------------------------------------------------------------
                    when SEQ_POPA_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            if pusha_cnt = 3 then
                                -- ESP slot: skip LD, go straight to POPADJ
                                state <= SEQ_POPA_ADJ;
                            else
                                -- Emit LD reg, [ESP]
                                -- cnt: 0=EDI, 1=ESI, 2=EBP, 3=skip, 4=EBX, 5=EDX, 6=ECX, 7=EAX
                                ctrl := (others => '0');
                                if dec_latch.eff_addr_16 = '1' then
                                    ctrl(UOP_CTRL_ADDR16) := '1';
                                end if;
                                alu_meta_v := (others => '0');
                                case dec_latch.op_typ is
                                    when "01" =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                    when others =>
                                        alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                                end case;
                                case pusha_cnt is
                                    when "000" => -- EDI
                                        uop_wr_data_i <= make_uop(
                                            UOP_LD, UOP_REG_EDI, "00100", REG_ZERO,
                                            UOP_FLAGS_NONE, (others => '0'),
                                            ctrl, alu_meta_v);
                                    when "001" => -- ESI
                                        uop_wr_data_i <= make_uop(
                                            UOP_LD, UOP_REG_ESI, "00100", REG_ZERO,
                                            UOP_FLAGS_NONE, (others => '0'),
                                            ctrl, alu_meta_v);
                                    when "010" => -- EBP
                                        uop_wr_data_i <= make_uop(
                                            UOP_LD, "00101", "00100", REG_ZERO,
                                            UOP_FLAGS_NONE, (others => '0'),
                                            ctrl, alu_meta_v);
                                    when "100" => -- EBX
                                        uop_wr_data_i <= make_uop(
                                            UOP_LD, UOP_REG_EBX, "00100", REG_ZERO,
                                            UOP_FLAGS_NONE, (others => '0'),
                                            ctrl, alu_meta_v);
                                    when "101" => -- EDX
                                        uop_wr_data_i <= make_uop(
                                            UOP_LD, UOP_REG_EDX, "00100", REG_ZERO,
                                            UOP_FLAGS_NONE, (others => '0'),
                                            ctrl, alu_meta_v);
                                    when "110" => -- ECX
                                        uop_wr_data_i <= make_uop(
                                            UOP_LD, UOP_REG_ECX, "00100", REG_ZERO,
                                            UOP_FLAGS_NONE, (others => '0'),
                                            ctrl, alu_meta_v);
                                    when "111" => -- EAX
                                        uop_wr_data_i <= make_uop(
                                            UOP_LD, UOP_REG_EAX, "00100", REG_ZERO,
                                            UOP_FLAGS_NONE, (others => '0'),
                                            ctrl, alu_meta_v);
                                    when others =>
                                        null;
                                end case;
                                uop_wr_pc_i <= dec_latch.eip;
                                uop_wr_len_i <= dec_latch.instr_len;
                                uop_wr_en_i <= '1';
                                state <= SEQ_POPA_ADJ;
                            end if;
                        end if;

                    when SEQ_POPA_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit POPADJ ESP
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            if pusha_cnt = 7 then
                                alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            end if;
                            uop_wr_data_i <= make_uop(
                                UOP_POPADJ,
                                "00100", "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            if pusha_cnt = 7 then
                                state <= SEQ_IDLE;
                            else
                                pusha_cnt <= pusha_cnt + 1;
                                state <= SEQ_POPA_LD;
                            end if;
                        end if;

                    ---------------------------------------------------------------
                    -- POP mem (0x8F): LD T1,[ESP]; POPADJ ESP; ST [addr],T1
                    ---------------------------------------------------------------
                    when SEQ_POP_MEM_LD =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit LD T1, [ESP]
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_LD, REG_T1, "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_POP_MEM_ADJ;
                        end if;

                    when SEQ_POP_MEM_ADJ =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit POPADJ ESP
                            ctrl := (others => '0');
                            if dec_latch.eff_addr_16 = '1' then
                                ctrl(UOP_CTRL_ADDR16) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            uop_wr_data_i <= make_uop(
                                UOP_POPADJ,
                                "00100", "00100", REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';
                            state <= SEQ_POP_MEM_ST;
                        end if;

                    when SEQ_POP_MEM_ST =>
                        if uop_q_full = '1' then
                            null;
                        else
                            -- Emit ST [T0/disp], T1 with x86_boundary
                            ctrl := (others => '0');
                            if pop_mem_has_agu = '0' then
                                -- Disp-only: use eff_addr for ST address
                                ctrl(UOP_CTRL_USE_EFFADDR) := '1';
                            end if;
                            alu_meta_v := (others => '0');
                            case dec_latch.op_typ is
                                when "01" =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_16;
                                when others =>
                                    alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            end case;
                            alu_meta_v(UOP_META_X86_BOUNDARY) := '1';
                            uop_wr_data_i <= make_uop(
                                UOP_ST, REG_T0, REG_T0, REG_T1,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_addr_i <= dec_latch.eff_addr;
                            uop_wr_en_i <= '1';
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_EXEC_DRAIN: Wait for uop queue + pipeline to drain
                    ---------------------------------------------------------------
                    when SEQ_EXEC_DRAIN =>
                        if queue_empty = '1' and pipe_empty = '1' and
                           uop_q_full = '0' and exec_fifo_full = '0' then
                            -- Emit UOP_EXECUTOR and enqueue decoded_instr payload
                            ctrl := (others => '0');
                            alu_meta_v := (others => '0');
                            alu_meta_v(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) := UOP_SIZE_32;
                            uop_wr_data_i <= make_uop(
                                UOP_EXECUTOR, REG_ZERO, REG_ZERO, REG_ZERO,
                                UOP_FLAGS_NONE, (others => '0'),
                                ctrl, alu_meta_v
                            );
                            uop_wr_pc_i <= dec_latch.eip;
                            uop_wr_len_i <= dec_latch.instr_len;
                            uop_wr_en_i <= '1';

                            exec_fifo_wr_en_i <= '1';
                            exec_fifo_wr_data_i <= dec_latch;
                            state <= SEQ_EXEC_ACTIVE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_EXEC_ACTIVE: Wait for executor to complete
                    ---------------------------------------------------------------
                    when SEQ_EXEC_ACTIVE =>
                        if exec_done = '1' then
                            state <= SEQ_IDLE;
                        end if;

                    ---------------------------------------------------------------
                    -- SEQ_FLUSH: Pipeline flush in progress
                    ---------------------------------------------------------------
                    when SEQ_FLUSH =>
                        is_group_opcode <= '0';
                        state <= SEQ_IDLE;

                    when others =>
                        is_group_opcode <= '0';
                        state <= SEQ_IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
