-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Microcode ROM
-- VHDL-2008
-- 2048 x 64-bit horizontal microcode

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.decode_pkg.all;

entity microcode_rom is
    port (
        clk     : in  std_logic;
        addr    : in  ucode_addr_t;  -- 11-bit address (2048 entries)
        data    : out uinstr_t       -- 64-bit microinstruction
    );
end entity microcode_rom;

architecture rtl of microcode_rom is

    ---------------------------------------------------------------------------
    -- Microcode Entry Builder (48-bit compressed format)
    ---------------------------------------------------------------------------
    -- Helper function to build microinstruction
    -- Removed dead fields: src_c, imm, mem_sz
    -- Merged branch+br_cond into br_type (4 bits)
    function uop(
        alu        : alu_op_t := ALU_NOP;
        src_a      : reg_addr_t := "000";
        src_b      : reg_addr_t := "000";
        dst        : reg_addr_t := "000";
        dst_we     : std_logic := '0';
        use_imm    : std_logic := '0';
        mem_rd     : std_logic := '0';
        mem_wr     : std_logic := '0';
        upd_fl     : std_logic := '0';
        end_i      : std_logic := '0';
        next_ua    : std_logic_vector(10 downto 0) := "000" & x"00";  -- 11 bits
        result_sel : std_logic_vector(1 downto 0) := RESULT_ALU;
        special    : std_logic_vector(4 downto 0) := UCODE_SPECIAL_NONE;
        cont       : std_logic := '0'  -- Continue to next micro-op
    ) return uinstr_t is
        variable ui : uinstr_t;
    begin
        ui := (others => '0');
        ui(UINSTR_ALU_OP_HI downto UINSTR_ALU_OP_LO) := alu_op_encode(alu);
        ui(UINSTR_SRC_A_HI downto UINSTR_SRC_A_LO) := src_a;
        ui(UINSTR_SRC_B_HI downto UINSTR_SRC_B_LO) := src_b;
        ui(UINSTR_DST_HI downto UINSTR_DST_LO) := dst;
        ui(UINSTR_DST_WE) := dst_we;
        ui(UINSTR_USE_IMM) := use_imm;
        ui(UINSTR_MEM_RD) := mem_rd;
        ui(UINSTR_MEM_WR) := mem_wr;
        ui(UINSTR_UPD_FLAGS) := upd_fl;
        ui(UINSTR_END_INSTR) := end_i;
        ui(UINSTR_NEXT_UA_HI downto UINSTR_NEXT_UA_LO) := next_ua;
        ui(UINSTR_RESULT_SEL_HI downto UINSTR_RESULT_SEL_LO) := result_sel;
        ui(UINSTR_SPECIAL_HI downto UINSTR_SPECIAL_LO) := special;
        ui(UINSTR_CONTINUE) := cont;
        return ui;
    end function;

    ---------------------------------------------------------------------------
    -- Microcode ROM Contents
    ---------------------------------------------------------------------------
    -- Address mapping:
    -- 0x000-0x0FF: Single-byte opcodes (direct opcode -> ucode addr)
    -- 0x100-0x1FF: Two-byte opcodes (0F xx)
    -- 0x200-0x3FF: ModR/M dispatch tables
    -- 0x400-0x7FF: Complex instruction sequences
    --
    -- For Phase 0, we only implement:
    -- - NOP (0x90)
    -- - MOV r32, imm32 (0xB8-0xBF)
    -- - HLT (0xF4) for test termination

    type ucode_array_t is array (0 to 2047) of uinstr_t;

    -- Default microinstruction: end instruction immediately (used for unimplemented opcodes)
    constant UCODE_NOP : uinstr_t := uop(end_i => '1');

    ---------------------------------------------------------------------------
    -- ALU Register-Register Microcode
    ---------------------------------------------------------------------------
    -- These use abstract slots that get resolved by the sequencer:
    --   SLOT_OP1 = first operand (resolved via operand_class + ModR/M)
    --   SLOT_OP2 = second operand (resolved via operand_class + ModR/M)
    -- For reg-reg ops: dst=SLOT_OP1, src_a=SLOT_OP1, src_b=SLOT_OP2
    ---------------------------------------------------------------------------

    -- ADD r/m32, r32 or ADD r32, r/m32 (reg-reg form)
    constant UCODE_ALU_ADD : uinstr_t := uop(
        alu     => ALU_ADD,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- OR r/m32, r32 or OR r32, r/m32 (reg-reg form)
    constant UCODE_ALU_OR : uinstr_t := uop(
        alu     => ALU_OR,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- ADC r/m32, r32 or ADC r32, r/m32 (reg-reg form)
    constant UCODE_ALU_ADC : uinstr_t := uop(
        alu     => ALU_ADC,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- SBB r/m32, r32 or SBB r32, r/m32 (reg-reg form)
    constant UCODE_ALU_SBB : uinstr_t := uop(
        alu     => ALU_SBB,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- AND r/m32, r32 or AND r32, r/m32 (reg-reg form)
    constant UCODE_ALU_AND : uinstr_t := uop(
        alu     => ALU_AND,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- SUB r/m32, r32 or SUB r32, r/m32 (reg-reg form)
    constant UCODE_ALU_SUB : uinstr_t := uop(
        alu     => ALU_SUB,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- XOR r/m32, r32 or XOR r32, r/m32 (reg-reg form)
    constant UCODE_ALU_XOR : uinstr_t := uop(
        alu     => ALU_XOR,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- CMP r/m32, r32 or CMP r32, r/m32 (reg-reg form)
    -- Same as SUB but no writeback
    constant UCODE_ALU_CMP : uinstr_t := uop(
        alu     => ALU_CMP,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '0',  -- CMP doesn't write back
        upd_fl  => '1',
        end_i   => '1'
    );

    -- TEST r/m32, r32 (reg-reg form)
    -- Same as AND but no writeback
    constant UCODE_ALU_TEST : uinstr_t := uop(
        alu     => ALU_TEST,
        src_a   => SLOT_OP1,
        src_b   => SLOT_OP2,
        dst     => SLOT_OP1,
        dst_we  => '0',  -- TEST doesn't write back
        upd_fl  => '1',
        end_i   => '1'
    );

    -- MOV r32, imm32 microcode:
    -- The sequencer pre-fetches the immediate and places it in a temp register.
    -- This micro-op moves from temp (src controlled by sequencer) to dst reg.
    -- Dst reg is encoded in opcode[2:0] (B8=EAX, B9=ECX, etc.)
    -- The actual dst selection happens in the sequencer based on opcode.
    -- Here we just mark it as "write to dst from immediate" with end_i.
    constant UCODE_MOV_R32_IMM32 : uinstr_t := uop(
        alu        => ALU_NOP,
        dst        => SLOT_OP1,  -- Will be resolved to opcode[2:0]
        dst_we     => '1',
        use_imm    => '1',       -- Sequencer provides full 32-bit imm, not from this field
        end_i      => '1',
        result_sel => RESULT_IMM -- Write imm32_r to register
    );

    -- MOV r8, imm8 microcode:
    -- Dst reg is encoded in opcode[2:0] (B0=AL, B1=CL, ..., B4=AH, ..., B7=BH)
    -- For byte ops, executor handles byte register mapping and merging.
    constant UCODE_MOV_R8_IMM8 : uinstr_t := uop(
        alu        => ALU_NOP,
        dst        => SLOT_OP1,  -- Will be resolved: low 3 bits -> reg, bit 2 -> high byte select
        dst_we     => '1',
        use_imm    => '1',
        end_i      => '1',
        result_sel => RESULT_IMM -- Write imm8 to byte register
    );

    ---------------------------------------------------------------------------
    -- MOV Memory Operations
    ---------------------------------------------------------------------------
    -- MOV r/m32, r32 (0x89): Write register to memory
    -- OPC_RM_REG: dst=modrm_rm (memory), src=modrm_reg
    -- Memory operands: mem_wr=1, data from SLOT_OP2 (reg)
    constant UCODE_MOV_RM_REG : uinstr_t := uop(
        alu     => ALU_NOP,
        src_a   => SLOT_OP2,  -- Source: modrm_reg
        mem_wr  => '1',       -- Memory write
        end_i   => '1'
    );

    -- MOV r/m32, imm32 (0xC7): Write immediate to memory
    -- OPC_RM_IMM: dst=modrm_rm (memory), src=imm32
    -- Uses result_sel=RESULT_IMM to indicate immediate as data source
    constant UCODE_MOV_RM_IMM : uinstr_t := uop(
        alu        => ALU_NOP,
        mem_wr     => '1',       -- Memory write
        result_sel => RESULT_IMM, -- Use immediate as write data
        end_i      => '1'
    );

    -- MOV r32, r/m32 (0x8B): Read memory to register
    -- OPC_REG_RM: dst=modrm_reg, src=modrm_rm (memory)
    -- Memory operands: mem_rd=1, write to SLOT_OP1 (reg)
    -- Note: reg-reg case (mod=11) is handled via BE_EXECUTE, not microcode
    constant UCODE_MOV_REG_RM : uinstr_t := uop(
        alu        => ALU_NOP,
        dst        => SLOT_OP1,  -- Destination: modrm_reg
        dst_we     => '1',       -- Write to register
        mem_rd     => '1',       -- Memory read
        end_i      => '1',
        result_sel => RESULT_MEM -- Write mem_data_r to register
    );

    ---------------------------------------------------------------------------
    -- ALU Accumulator-Immediate Operations (ACC_IMM class)
    -- src_a = accumulator (EAX/AX/AL), src_b = immediate via use_imm
    ---------------------------------------------------------------------------
    -- ADD EAX/AL, imm (0x04, 0x05)
    constant UCODE_ALU_ACC_ADD : uinstr_t := uop(
        alu     => ALU_ADD,
        src_a   => SLOT_OP1,   -- Will be resolved to EAX
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',        -- Use immediate as second operand
        upd_fl  => '1',
        end_i   => '1'
    );

    -- OR EAX/AL, imm (0x0C, 0x0D)
    constant UCODE_ALU_ACC_OR : uinstr_t := uop(
        alu     => ALU_OR,
        src_a   => SLOT_OP1,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- ADC EAX/AL, imm (0x14, 0x15)
    constant UCODE_ALU_ACC_ADC : uinstr_t := uop(
        alu     => ALU_ADC,
        src_a   => SLOT_OP1,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- SBB EAX/AL, imm (0x1C, 0x1D)
    constant UCODE_ALU_ACC_SBB : uinstr_t := uop(
        alu     => ALU_SBB,
        src_a   => SLOT_OP1,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- AND EAX/AL, imm (0x24, 0x25)
    constant UCODE_ALU_ACC_AND : uinstr_t := uop(
        alu     => ALU_AND,
        src_a   => SLOT_OP1,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- SUB EAX/AL, imm (0x2C, 0x2D)
    constant UCODE_ALU_ACC_SUB : uinstr_t := uop(
        alu     => ALU_SUB,
        src_a   => SLOT_OP1,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- XOR EAX/AL, imm (0x34, 0x35)
    constant UCODE_ALU_ACC_XOR : uinstr_t := uop(
        alu     => ALU_XOR,
        src_a   => SLOT_OP1,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- CMP EAX/AL, imm (0x3C, 0x3D) - no writeback, flags only
    constant UCODE_ALU_ACC_CMP : uinstr_t := uop(
        alu     => ALU_CMP,
        src_a   => SLOT_OP1,
        dst     => SLOT_OP1,
        dst_we  => '0',        -- CMP doesn't write back
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- TEST EAX, imm32 (0xA9) - no writeback, flags only
    constant UCODE_ALU_ACC_TEST : uinstr_t := uop(
        alu     => ALU_TEST,
        src_a   => SLOT_OP1,
        dst     => SLOT_OP1,
        dst_we  => '0',        -- TEST doesn't write back
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    ---------------------------------------------------------------------------
    -- INC/DEC r32 Operations
    ---------------------------------------------------------------------------
    -- INC r32 (0x40-0x47) - register encoded in opcode[2:0]
    -- Sequencer provides register value in src_a
    constant UCODE_INC : uinstr_t := uop(
        alu     => ALU_INC,
        dst     => SLOT_OP1,   -- Will be resolved to opcode[2:0]
        dst_we  => '1',
        upd_fl  => '1',        -- Note: CF is preserved by ALU for INC/DEC
        end_i   => '1'
    );

    -- DEC r32 (0x48-0x4F)
    constant UCODE_DEC : uinstr_t := uop(
        alu     => ALU_DEC,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    ---------------------------------------------------------------------------
    -- PUSH/POP r32 Operations
    ---------------------------------------------------------------------------
    -- PUSH r32 (0x50-0x57): Push register to stack
    -- Memory write is handled by sequencer states, microcode just signals end
    -- ESP update is handled by S_UCODE_EXEC writeback
    constant UCODE_PUSH_R32 : uinstr_t := uop(
        alu     => ALU_NOP,
        src_a   => SLOT_OP1,  -- Source register (opcode[2:0])
        mem_wr  => '1',       -- Memory write (already done by state machine)
        end_i   => '1'
    );

    -- POP r32 (0x58-0x5F): Pop from stack to register
    -- Memory read is handled by sequencer states, microcode just signals end
    -- Both dest reg and ESP updates handled by S_UCODE_EXEC writeback
    constant UCODE_POP_R32 : uinstr_t := uop(
        alu        => ALU_NOP,
        dst        => SLOT_OP1,  -- Destination register (opcode[2:0])
        dst_we     => '1',       -- Write to destination
        mem_rd     => '1',       -- Memory read (already done by state machine)
        end_i      => '1',
        result_sel => RESULT_MEM -- Write mem_data_r to register
    );

    ---------------------------------------------------------------------------
    -- Group1 ALU Operations (0x81, 0x83)
    ---------------------------------------------------------------------------
    -- Group1: ALU r/m, imm (operation selected by modrm_reg)
    -- /0=ADD, /1=OR, /2=ADC, /3=SBB, /4=AND, /5=SUB, /6=XOR, /7=CMP
    -- Separate microcode entries at 0x200-0x207 indexed by modrm_reg

    -- Group1 ADD r/m, imm (/0)
    constant UCODE_GRP1_ADD : uinstr_t := uop(
        alu     => ALU_ADD,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group1 OR r/m, imm (/1)
    constant UCODE_GRP1_OR : uinstr_t := uop(
        alu     => ALU_OR,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group1 ADC r/m, imm (/2)
    constant UCODE_GRP1_ADC : uinstr_t := uop(
        alu     => ALU_ADC,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group1 SBB r/m, imm (/3)
    constant UCODE_GRP1_SBB : uinstr_t := uop(
        alu     => ALU_SBB,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group1 AND r/m, imm (/4)
    constant UCODE_GRP1_AND : uinstr_t := uop(
        alu     => ALU_AND,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group1 SUB r/m, imm (/5)
    constant UCODE_GRP1_SUB : uinstr_t := uop(
        alu     => ALU_SUB,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group1 XOR r/m, imm (/6)
    constant UCODE_GRP1_XOR : uinstr_t := uop(
        alu     => ALU_XOR,
        dst     => SLOT_OP1,
        dst_we  => '1',
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group1 CMP r/m, imm (/7) - no writeback
    constant UCODE_GRP1_CMP : uinstr_t := uop(
        alu     => ALU_CMP,
        dst     => SLOT_OP1,
        dst_we  => '0',  -- CMP doesn't write back
        use_imm => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    ---------------------------------------------------------------------------
    -- Group2 Shift/Rotate Operations (0xC1, 0xD1, 0xD3)
    ---------------------------------------------------------------------------
    -- Shift/rotate r/m, imm8/1/CL
    -- /0=ROL, /1=ROR, /2=RCL, /3=RCR, /4=SHL, /5=SHR, /6=reserved, /7=SAR
    -- Separate microcode entries at 0x210-0x217 indexed by modrm_reg

    -- Group2 ROL r/m, count (/0)
    constant UCODE_GRP2_ROL : uinstr_t := uop(
        alu     => ALU_ROL,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group2 ROR r/m, count (/1)
    constant UCODE_GRP2_ROR : uinstr_t := uop(
        alu     => ALU_ROR,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group2 RCL r/m, count (/2)
    constant UCODE_GRP2_RCL : uinstr_t := uop(
        alu     => ALU_RCL,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group2 RCR r/m, count (/3)
    constant UCODE_GRP2_RCR : uinstr_t := uop(
        alu     => ALU_RCR,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group2 SHL r/m, count (/4)
    constant UCODE_GRP2_SHL : uinstr_t := uop(
        alu     => ALU_SHL,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group2 SHR r/m, count (/5)
    constant UCODE_GRP2_SHR : uinstr_t := uop(
        alu     => ALU_SHR,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group2 /6 is reserved (undefined)
    constant UCODE_GRP2_RESERVED : uinstr_t := uop(end_i => '1');

    -- Group2 SAR r/m, count (/7)
    constant UCODE_GRP2_SAR : uinstr_t := uop(
        alu     => ALU_SAR,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );



    ---------------------------------------------------------------------------
    -- SHLD/SHRD Double Shift Operations (0F A4, 0F A5, 0F AC, 0F AD)
    ---------------------------------------------------------------------------
    -- SHLD r/m, r, count: Shift left double (bits from r shifted into r/m from right)
    -- SHRD r/m, r, count: Shift right double (bits from r shifted into r/m from left)
    -- src_a = r/m (value to shift), shift-in bits from shld_src_r (executor handles)
    -- Sequencer provides count in alu_shift_count

    -- SHLD r/m, r, imm8/CL
    -- Note: src_c removed - executor uses shld_src_r for shift-in bits
    constant UCODE_SHLD : uinstr_t := uop(
        alu     => ALU_SHLD,
        src_a   => SLOT_OP1,   -- r/m: value to shift
        dst     => SLOT_OP1,   -- r/m: destination
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- SHRD r/m, r, imm8/CL
    -- Note: src_c removed - executor uses shld_src_r for shift-in bits
    constant UCODE_SHRD : uinstr_t := uop(
        alu     => ALU_SHRD,
        src_a   => SLOT_OP1,   -- r/m: value to shift
        dst     => SLOT_OP1,   -- r/m: destination
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    ---------------------------------------------------------------------------
    -- IMUL 3-operand (0x69, 0x6B)
    ---------------------------------------------------------------------------
    -- IMUL r, r/m, imm: dst = (r/m * imm)[31:0], flags OF/CF if result != sign-ext
    -- Operand 1 (r) is destination, Operand 2 (r/m) is multiplicand, imm is multiplier
    -- Sequencer provides imm32_r as alu_b; src_a = r/m operand
    constant UCODE_IMUL3 : uinstr_t := uop(
        alu     => ALU_IMUL,
        src_a   => SLOT_OP2,   -- r/m: multiplicand
        use_imm => '1',        -- Use imm32 as multiplier (alu_b)
        dst     => SLOT_OP1,   -- r: destination register
        dst_we  => '1',
        upd_fl  => '1',        -- Sets OF/CF
        end_i   => '1'
    );

    ---------------------------------------------------------------------------
    -- XCHG Operations
    ---------------------------------------------------------------------------
    -- XCHG r/m32, r32 (0x87): Exchange register with r/m
    -- Dual writeback handled by sequencer
    constant UCODE_XCHG : uinstr_t := uop(
        alu     => ALU_NOP,
        dst     => SLOT_OP1,  -- Will be modrm_rm
        dst_we  => '1',       -- Dual write handled by sequencer
        end_i   => '1'
    );

    -- XCHG EAX, r32 (0x91-0x97): Exchange EAX with register
    constant UCODE_XCHG_EAX : uinstr_t := uop(
        alu     => ALU_NOP,
        dst     => SLOT_OP1,  -- Will be opcode[2:0]
        dst_we  => '1',       -- Dual write handled by sequencer
        end_i   => '1'
    );

    ---------------------------------------------------------------------------
    -- LEA Operation
    ---------------------------------------------------------------------------
    -- LEA r32, [mem] (0x8D): Load effective address
    -- Just moves eff_addr to register, no memory access
    constant UCODE_LEA : uinstr_t := uop(
        alu        => ALU_NOP,
        dst        => SLOT_OP1,  -- Will be modrm_reg
        dst_we     => '1',
        end_i      => '1',
        result_sel => RESULT_ADDR  -- Write eff_addr to register
    );

    ---------------------------------------------------------------------------
    -- Group3 Unary Operations (0xF7)
    ---------------------------------------------------------------------------
    -- 0xF7: modrm_reg selects operation
    -- /0=TEST, /1=reserved, /2=NOT, /3=NEG, /4=MUL, /5=IMUL, /6=DIV, /7=IDIV
    -- Separate microcode entries at 0x220-0x227 indexed by modrm_reg

    -- Group3 TEST r/m, imm (/0) - no writeback
    constant UCODE_GRP3_TEST : uinstr_t := uop(
        alu     => ALU_TEST,
        dst     => SLOT_OP1,
        dst_we  => '0',  -- TEST doesn't write back
        use_imm => '1',  -- TEST r/m, imm uses immediate as second operand
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group3 /1 is reserved (undefined)
    constant UCODE_GRP3_RESERVED : uinstr_t := uop(end_i => '1');

    -- Group3 NOT r/m (/2) - no flag update
    constant UCODE_GRP3_NOT : uinstr_t := uop(
        alu     => ALU_NOT,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '0',  -- NOT doesn't update flags
        end_i   => '1'
    );

    -- Group3 NEG r/m (/3)
    constant UCODE_GRP3_NEG : uinstr_t := uop(
        alu     => ALU_NEG,
        dst     => SLOT_OP1,
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group3 MUL r/m (/4) - unsigned multiply, result in EDX:EAX
    -- For OPC_RM_IMM: SLOT_OP2="000"=EAX, SLOT_OP1=modrm_rm
    -- Executor handles dual write: AX=result, DX=result_hi
    constant UCODE_GRP3_MUL : uinstr_t := uop(
        alu     => ALU_MUL,
        src_a   => SLOT_OP2,   -- EAX (accumulator)
        src_b   => SLOT_OP1,   -- r/m operand
        dst     => SLOT_OP2,   -- EAX (low result)
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group3 IMUL r/m (/5) - signed multiply, result in EDX:EAX
    constant UCODE_GRP3_IMUL : uinstr_t := uop(
        alu     => ALU_IMUL,
        src_a   => SLOT_OP2,   -- EAX (accumulator)
        src_b   => SLOT_OP1,   -- r/m operand
        dst     => SLOT_OP2,   -- EAX (low result)
        dst_we  => '1',
        upd_fl  => '1',
        end_i   => '1'
    );

    -- Group3 DIV r/m (/6) - unsigned divide, quotient in EAX, remainder in EDX
    -- Dividend is DX:AX (alu_dividend_hi:alu_a), divisor is r/m (alu_b)
    constant UCODE_GRP3_DIV : uinstr_t := uop(
        alu     => ALU_DIV,
        src_a   => SLOT_OP2,   -- EAX (low dividend)
        src_b   => SLOT_OP1,   -- r/m operand (divisor)
        dst     => SLOT_OP2,   -- EAX (quotient)
        dst_we  => '1',
        upd_fl  => '0',  -- DIV doesn't update flags (undefined)
        end_i   => '1'
    );

    -- Group3 IDIV r/m (/7) - signed divide, quotient in EAX, remainder in EDX
    constant UCODE_GRP3_IDIV : uinstr_t := uop(
        alu     => ALU_IDIV,
        src_a   => SLOT_OP2,   -- EAX (low dividend)
        src_b   => SLOT_OP1,   -- r/m operand (divisor)
        dst     => SLOT_OP2,   -- EAX (quotient)
        dst_we  => '1',
        upd_fl  => '0',  -- IDIV doesn't update flags (undefined)
        end_i   => '1'
    );



    ---------------------------------------------------------------------------
    -- LGDT/LIDT Microcode Sequences (0x320+)
    ---------------------------------------------------------------------------
    -- LGDT/LIDT read 6 bytes from memory: 2-byte limit + 4-byte base
    -- Memory layout: [eff_addr+0] = limit[7:0], [+1] = limit[15:8],
    --                [+2] = base[7:0], [+3] = base[15:8],
    --                [+4] = base[23:16], [+5] = base[31:24]
    -- First dword read: limit[15:0] in bits[15:0], base[15:0] in bits[31:16]
    -- Second dword read: base[31:16] in bits[15:0] (upper 16 bits ignored)

    -- LGDT uop0: Read first dword from [eff_addr]
    constant UCODE_LGDT_RD1 : uinstr_t := uop(
        alu     => ALU_NOP,
        mem_rd  => '1',
        next_ua => std_logic_vector(to_unsigned(UCODE_LGDT_BASE + 1, 11))
    );

    -- LGDT uop1: Latch first read to ucode_tmp1_r
    constant UCODE_LGDT_LATCH : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LATCH_T0,
        next_ua => std_logic_vector(to_unsigned(UCODE_LGDT_BASE + 2, 11))
    );

    -- LGDT uop2: Increment eff_addr by 4
    constant UCODE_LGDT_INC : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_ADDR_INC4,
        next_ua => std_logic_vector(to_unsigned(UCODE_LGDT_BASE + 3, 11))
    );

    -- LGDT uop3: Read second dword from [eff_addr+4]
    constant UCODE_LGDT_RD2 : uinstr_t := uop(
        alu     => ALU_NOP,
        mem_rd  => '1',
        next_ua => std_logic_vector(to_unsigned(UCODE_LGDT_BASE + 4, 11))
    );

    -- LGDT uop4 @ 0x324: Write GDTR from temps, end instruction
    constant UCODE_LGDT_WR : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LGDT,
        end_i   => '1'
    );

    -- LIDT uop0: Read first dword
    constant UCODE_LIDT_RD1 : uinstr_t := uop(
        alu     => ALU_NOP,
        mem_rd  => '1',
        next_ua => std_logic_vector(to_unsigned(UCODE_LIDT_BASE + 1, 11))
    );

    -- LIDT uop1: Latch first read to ucode_tmp1_r
    constant UCODE_LIDT_LATCH : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LATCH_T0,
        next_ua => std_logic_vector(to_unsigned(UCODE_LIDT_BASE + 2, 11))
    );

    -- LIDT uop2: Increment eff_addr by 4
    constant UCODE_LIDT_INC : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_ADDR_INC4,
        next_ua => std_logic_vector(to_unsigned(UCODE_LIDT_BASE + 3, 11))
    );

    -- LIDT uop3: Read second dword
    constant UCODE_LIDT_RD2 : uinstr_t := uop(
        alu     => ALU_NOP,
        mem_rd  => '1',
        next_ua => std_logic_vector(to_unsigned(UCODE_LIDT_BASE + 4, 11))
    );

    -- LIDT uop4 @ 0x32C: Write IDTR from temps, end instruction
    constant UCODE_LIDT_WR : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LIDT,
        end_i   => '1'
    );

    ---------------------------------------------------------------------------
    -- Far JMP Protected Mode Microcode Sequences (0x330+)
    ---------------------------------------------------------------------------
    -- Far JMP/CALL in protected mode: fetch GDT descriptor, parse, commit to CS
    -- Entry: selector in t0_r[15:0] (latched by executor before dispatch)
    --        far offset in curr_instr.imm32
    --
    -- Sequence:
    -- 1. Compute GDT descriptor address: eff_addr = gdtr_base + (selector[15:3] << 3)
    -- 2. Read low dword of descriptor → t0
    -- 3. Read high dword of descriptor → t1
    -- 4. Commit descriptor to CS segment file
    -- 5. Branch to far offset (end_i with flush/redirect handled by executor)

    -- FAR_JMP_PM uop0: Compute GDT descriptor address
    constant UCODE_FAR_JMP_GDT_ADDR : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_GDT_ADDR,
        next_ua => std_logic_vector(to_unsigned(UCODE_FAR_JMP_BASE + 1, 11))
    );

    -- FAR_JMP_PM uop1: Read low dword of GDT descriptor
    constant UCODE_FAR_JMP_RD_LOW : uinstr_t := uop(
        alu     => ALU_NOP,
        mem_rd  => '1',
        next_ua => std_logic_vector(to_unsigned(UCODE_FAR_JMP_BASE + 2, 11))
    );

    -- FAR_JMP_PM uop2: Latch low dword to t0
    constant UCODE_FAR_JMP_LATCH_LOW : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LATCH_T0,
        next_ua => std_logic_vector(to_unsigned(UCODE_FAR_JMP_BASE + 3, 11))
    );

    -- FAR_JMP_PM uop3: Increment eff_addr by 4
    constant UCODE_FAR_JMP_INC : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_ADDR_INC4,
        next_ua => std_logic_vector(to_unsigned(UCODE_FAR_JMP_BASE + 4, 11))
    );

    -- FAR_JMP_PM uop4: Read high dword of GDT descriptor
    constant UCODE_FAR_JMP_RD_HIGH : uinstr_t := uop(
        alu     => ALU_NOP,
        mem_rd  => '1',
        next_ua => std_logic_vector(to_unsigned(UCODE_FAR_JMP_BASE + 5, 11))
    );

    -- FAR_JMP_PM uop5: Latch high dword to t1
    constant UCODE_FAR_JMP_LATCH_HIGH : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LATCH_T1,
        next_ua => std_logic_vector(to_unsigned(UCODE_FAR_JMP_BASE + 6, 11))
    );

    -- FAR_JMP_PM uop6 @ 0x336: Commit descriptor to CS, update EIP, flush
    -- DESC_COMMIT parses t0/t1, writes to segment file, and handles
    -- EIP update and flush (using far_off_r for far JMP/CALL)
    constant UCODE_FAR_JMP_COMMIT : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_DESC_COMMIT,
        end_i   => '1'
    );

    ---------------------------------------------------------------------------
    -- MOV Sreg, r/m16 Protected Mode Sequence (0x340+)
    -- Loads GDT descriptor and commits to data segment register
    ---------------------------------------------------------------------------
    -- MOV_SREG_PM uop0: Load selector from GPR to t0
    constant UCODE_MOV_SREG_LOAD_SEL : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LOAD_SEL_T0,
        next_ua => std_logic_vector(to_unsigned(UCODE_MOV_SREG_BASE + 1, 11))
    );

    -- MOV_SREG_PM uop1: Compute GDT descriptor address
    constant UCODE_MOV_SREG_GDT_ADDR : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_GDT_ADDR,
        next_ua => std_logic_vector(to_unsigned(UCODE_MOV_SREG_BASE + 2, 11))
    );

    -- MOV_SREG_PM uop2: Read low dword of GDT descriptor
    constant UCODE_MOV_SREG_RD_LOW : uinstr_t := uop(
        alu     => ALU_NOP,
        mem_rd  => '1',
        next_ua => std_logic_vector(to_unsigned(UCODE_MOV_SREG_BASE + 3, 11))
    );

    -- MOV_SREG_PM uop3: Latch low dword to t0
    constant UCODE_MOV_SREG_LATCH_LOW : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LATCH_T0,
        next_ua => std_logic_vector(to_unsigned(UCODE_MOV_SREG_BASE + 4, 11))
    );

    -- MOV_SREG_PM uop4: Increment eff_addr by 4
    constant UCODE_MOV_SREG_INC : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_ADDR_INC4,
        next_ua => std_logic_vector(to_unsigned(UCODE_MOV_SREG_BASE + 5, 11))
    );

    -- MOV_SREG_PM uop5: Read high dword of GDT descriptor
    constant UCODE_MOV_SREG_RD_HIGH : uinstr_t := uop(
        alu     => ALU_NOP,
        mem_rd  => '1',
        next_ua => std_logic_vector(to_unsigned(UCODE_MOV_SREG_BASE + 6, 11))
    );

    -- MOV_SREG_PM uop6: Latch high dword to t1
    constant UCODE_MOV_SREG_LATCH_HIGH : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_LATCH_T1,
        next_ua => std_logic_vector(to_unsigned(UCODE_MOV_SREG_BASE + 7, 11))
    );

    -- MOV_SREG_PM uop7 @ 0x347: Commit descriptor to data segment, end
    constant UCODE_MOV_SREG_COMMIT : uinstr_t := uop(
        alu     => ALU_NOP,
        special => UCODE_SPECIAL_DATA_SEG_COMMIT,  -- Commit to seg_wr_addr_r
        end_i   => '1'
    );

    function init_ucode return ucode_array_t is
        variable rom : ucode_array_t := (others => UCODE_NOP);
    begin
        -- Default: all entries initialized to UCODE_NOP (end immediately)
        -- NOP (0x90) and HLT (0xF4) are fast-pathed in executor, no ROM entry needed

        -- MOV r8, imm8: opcodes 0xB0-0xB7
        rom(OP_MOV_AL_IMM8) := UCODE_MOV_R8_IMM8;  -- MOV AL, imm8
        rom(OP_MOV_CL_IMM8) := UCODE_MOV_R8_IMM8;  -- MOV CL, imm8
        rom(OP_MOV_DL_IMM8) := UCODE_MOV_R8_IMM8;  -- MOV DL, imm8
        rom(OP_MOV_BL_IMM8) := UCODE_MOV_R8_IMM8;  -- MOV BL, imm8
        rom(OP_MOV_AH_IMM8) := UCODE_MOV_R8_IMM8;  -- MOV AH, imm8
        rom(OP_MOV_CH_IMM8) := UCODE_MOV_R8_IMM8;  -- MOV CH, imm8
        rom(OP_MOV_DH_IMM8) := UCODE_MOV_R8_IMM8;  -- MOV DH, imm8
        rom(OP_MOV_BH_IMM8) := UCODE_MOV_R8_IMM8;  -- MOV BH, imm8

        -- MOV r32, imm32: opcodes 0xB8-0xBF
        rom(OP_MOV_EAX_IMM32) := UCODE_MOV_R32_IMM32;  -- MOV EAX, imm32
        rom(OP_MOV_ECX_IMM32) := UCODE_MOV_R32_IMM32;  -- MOV ECX, imm32
        rom(OP_MOV_EDX_IMM32) := UCODE_MOV_R32_IMM32;  -- MOV EDX, imm32
        rom(OP_MOV_EBX_IMM32) := UCODE_MOV_R32_IMM32;  -- MOV EBX, imm32
        rom(OP_MOV_ESP_IMM32) := UCODE_MOV_R32_IMM32;  -- MOV ESP, imm32
        rom(OP_MOV_EBP_IMM32) := UCODE_MOV_R32_IMM32;  -- MOV EBP, imm32
        rom(OP_MOV_ESI_IMM32) := UCODE_MOV_R32_IMM32;  -- MOV ESI, imm32
        rom(OP_MOV_EDI_IMM32) := UCODE_MOV_R32_IMM32;  -- MOV EDI, imm32

        -----------------------------------------------------------------------
        -- ALU Register-Register Operations
        -----------------------------------------------------------------------
        -- ADD: opcodes 0x01 (r/m32,r32), 0x03 (r32,r/m32)
        rom(OP_ADD_RM32_R32) := UCODE_ALU_ADD;
        rom(OP_ADD_R32_RM32) := UCODE_ALU_ADD;

        -- OR: opcodes 0x09 (r/m32,r32), 0x0B (r32,r/m32)
        rom(OP_OR_RM32_R32) := UCODE_ALU_OR;
        rom(OP_OR_R32_RM32) := UCODE_ALU_OR;

        -- ADC: opcodes 0x11 (r/m32,r32), 0x13 (r32,r/m32)
        rom(OP_ADC_RM32_R32) := UCODE_ALU_ADC;
        rom(OP_ADC_R32_RM32) := UCODE_ALU_ADC;

        -- SBB: opcodes 0x19 (r/m32,r32), 0x1B (r32,r/m32)
        rom(OP_SBB_RM32_R32) := UCODE_ALU_SBB;
        rom(OP_SBB_R32_RM32) := UCODE_ALU_SBB;

        -- AND: opcodes 0x21 (r/m32,r32), 0x23 (r32,r/m32)
        rom(OP_AND_RM32_R32) := UCODE_ALU_AND;
        rom(OP_AND_R32_RM32) := UCODE_ALU_AND;

        -- SUB: opcodes 0x29 (r/m32,r32), 0x2B (r32,r/m32)
        rom(OP_SUB_RM32_R32) := UCODE_ALU_SUB;
        rom(OP_SUB_R32_RM32) := UCODE_ALU_SUB;

        -- XOR: opcodes 0x31 (r/m32,r32), 0x33 (r32,r/m32)
        rom(OP_XOR_RM32_R32) := UCODE_ALU_XOR;
        rom(OP_XOR_R32_RM32) := UCODE_ALU_XOR;

        -- CMP: opcodes 0x39 (r/m32,r32), 0x3B (r32,r/m32)
        rom(OP_CMP_RM32_R32) := UCODE_ALU_CMP;
        rom(OP_CMP_R32_RM32) := UCODE_ALU_CMP;

        -- TEST: opcode 0x85 (r/m32,r32)
        rom(OP_TEST_RM32_R32) := UCODE_ALU_TEST;

        -----------------------------------------------------------------------
        -- ALU Accumulator-Immediate Operations (ACC_IMM class)
        -----------------------------------------------------------------------
        -- ADD AL/EAX, imm8/imm32 (0x04, 0x05)
        rom(OP_ADD_AL_IMM8) := UCODE_ALU_ACC_ADD;
        rom(OP_ADD_EAX_IMM32) := UCODE_ALU_ACC_ADD;
        -- OR AL/EAX, imm8/imm32 (0x0C, 0x0D)
        rom(OP_OR_AL_IMM8) := UCODE_ALU_ACC_OR;
        rom(OP_OR_EAX_IMM32) := UCODE_ALU_ACC_OR;
        -- ADC AL/EAX, imm8/imm32 (0x14, 0x15)
        rom(OP_ADC_AL_IMM8) := UCODE_ALU_ACC_ADC;
        rom(OP_ADC_EAX_IMM32) := UCODE_ALU_ACC_ADC;
        -- SBB AL/EAX, imm8/imm32 (0x1C, 0x1D)
        rom(OP_SBB_AL_IMM8) := UCODE_ALU_ACC_SBB;
        rom(OP_SBB_EAX_IMM32) := UCODE_ALU_ACC_SBB;
        -- AND AL/EAX, imm8/imm32 (0x24, 0x25)
        rom(OP_AND_AL_IMM8) := UCODE_ALU_ACC_AND;
        rom(OP_AND_EAX_IMM32) := UCODE_ALU_ACC_AND;
        -- SUB AL/EAX, imm8/imm32 (0x2C, 0x2D)
        rom(OP_SUB_AL_IMM8) := UCODE_ALU_ACC_SUB;
        rom(OP_SUB_EAX_IMM32) := UCODE_ALU_ACC_SUB;
        -- XOR AL/EAX, imm8/imm32 (0x34, 0x35)
        rom(OP_XOR_AL_IMM8) := UCODE_ALU_ACC_XOR;
        rom(OP_XOR_EAX_IMM32) := UCODE_ALU_ACC_XOR;
        -- CMP AL/EAX, imm8/imm32 (0x3C, 0x3D)
        rom(OP_CMP_AL_IMM8) := UCODE_ALU_ACC_CMP;
        rom(OP_CMP_EAX_IMM32) := UCODE_ALU_ACC_CMP;
        -- TEST EAX, imm32 (0xA9)
        rom(OP_TEST_EAX_IMM32) := UCODE_ALU_ACC_TEST;

        -----------------------------------------------------------------------
        -- INC/DEC r32 Operations
        -----------------------------------------------------------------------
        -- INC r32: 0x40-0x47
        for i in 0 to 7 loop
            rom(OP_INC_EAX + i) := UCODE_INC;
        end loop;
        -- DEC r32: 0x48-0x4F
        for i in 0 to 7 loop
            rom(OP_DEC_EAX + i) := UCODE_DEC;
        end loop;

        -----------------------------------------------------------------------
        -- PUSH/POP r32 Operations
        -----------------------------------------------------------------------
        -- PUSH r32: 0x50-0x57
        for i in 0 to 7 loop
            rom(OP_PUSH_EAX + i) := UCODE_PUSH_R32;
        end loop;
        -- POP r32: 0x58-0x5F
        for i in 0 to 7 loop
            rom(OP_POP_EAX + i) := UCODE_POP_R32;
        end loop;

        -- Group1 (0x81, 0x83): dispatch via group table at 0x200
        -- Group2 (0xC1, 0xD1): dispatch via group table at 0x210
        -- Group3 (0xF7): dispatch via group table at 0x220

        -----------------------------------------------------------------------
        -- IMUL 3-operand (0x69, 0x6B)
        -----------------------------------------------------------------------
        rom(OP_IMUL_R_RM_IMM32) := UCODE_IMUL3;     -- IMUL r, r/m, imm32
        rom(OP_IMUL_R_RM_IMM8) := UCODE_IMUL3;      -- IMUL r, r/m, imm8

        -----------------------------------------------------------------------
        -- XCHG Operations
        -----------------------------------------------------------------------
        rom(OP_XCHG_RM32_R32) := UCODE_XCHG;       -- XCHG r/m32, r32
        -- XCHG EAX, r32: 0x91-0x97
        for i in 1 to 7 loop
            rom(OP_NOP + i) := UCODE_XCHG_EAX;
        end loop;

        -----------------------------------------------------------------------
        -- LEA Operation
        -----------------------------------------------------------------------
        rom(OP_LEA) := UCODE_LEA;                  -- LEA r32, [mem]

        -----------------------------------------------------------------------
        -- MOV Memory Operations
        -----------------------------------------------------------------------
        -- MOV r/m32, r32 (0x89)
        rom(OP_MOV_RM32_R32) := UCODE_MOV_RM_REG;
        -- MOV r32, r/m32 (0x8B)
        rom(OP_MOV_R32_RM32) := UCODE_MOV_REG_RM;
        -- MOV r/m8, imm8 (0xC6)
        rom(OP_MOV_RM8_IMM8) := UCODE_MOV_RM_IMM;
        -- MOV r/m32, imm32 (0xC7)
        rom(OP_MOV_RM32_IMM32) := UCODE_MOV_RM_IMM;

        -- SHLD/SHRD double shift operations
        rom(OP_2BYTE_BASE + OP2_SHLD_IMM) := UCODE_SHLD;  -- SHLD r/m, r, imm8
        rom(OP_2BYTE_BASE + OP2_SHLD_CL) := UCODE_SHLD;   -- SHLD r/m, r, CL
        rom(OP_2BYTE_BASE + OP2_SHRD_IMM) := UCODE_SHRD;  -- SHRD r/m, r, imm8
        rom(OP_2BYTE_BASE + OP2_SHRD_CL) := UCODE_SHRD;   -- SHRD r/m, r, CL

        -----------------------------------------------------------------------
        -- Group Dispatch Tables (0x200-0x2FF)
        -----------------------------------------------------------------------
        -- These provide per-modrm_reg microcode entries for group opcodes.
        -- The sequencer computes: upc = group_base + modrm_reg[2:0]

        -- Group1 dispatch table (ADD/OR/ADC/SBB/AND/SUB/XOR/CMP)
        rom(UCODE_GRP1_BASE + 0) := UCODE_GRP1_ADD;   -- /0 = ADD
        rom(UCODE_GRP1_BASE + 1) := UCODE_GRP1_OR;    -- /1 = OR
        rom(UCODE_GRP1_BASE + 2) := UCODE_GRP1_ADC;   -- /2 = ADC
        rom(UCODE_GRP1_BASE + 3) := UCODE_GRP1_SBB;   -- /3 = SBB
        rom(UCODE_GRP1_BASE + 4) := UCODE_GRP1_AND;   -- /4 = AND
        rom(UCODE_GRP1_BASE + 5) := UCODE_GRP1_SUB;   -- /5 = SUB
        rom(UCODE_GRP1_BASE + 6) := UCODE_GRP1_XOR;   -- /6 = XOR
        rom(UCODE_GRP1_BASE + 7) := UCODE_GRP1_CMP;   -- /7 = CMP

        -- Group2 dispatch table (ROL/ROR/RCL/RCR/SHL/SHR/-/SAR)
        rom(UCODE_GRP2_BASE + 0) := UCODE_GRP2_ROL;      -- /0 = ROL
        rom(UCODE_GRP2_BASE + 1) := UCODE_GRP2_ROR;      -- /1 = ROR
        rom(UCODE_GRP2_BASE + 2) := UCODE_GRP2_RCL;      -- /2 = RCL
        rom(UCODE_GRP2_BASE + 3) := UCODE_GRP2_RCR;      -- /3 = RCR
        rom(UCODE_GRP2_BASE + 4) := UCODE_GRP2_SHL;      -- /4 = SHL/SAL
        rom(UCODE_GRP2_BASE + 5) := UCODE_GRP2_SHR;      -- /5 = SHR
        rom(UCODE_GRP2_BASE + 6) := UCODE_GRP2_RESERVED; -- /6 = reserved
        rom(UCODE_GRP2_BASE + 7) := UCODE_GRP2_SAR;      -- /7 = SAR

        -- Group3 dispatch table (TEST/-/NOT/NEG/MUL/IMUL/DIV/IDIV)
        rom(UCODE_GRP3_BASE + 0) := UCODE_GRP3_TEST;     -- /0 = TEST (imm)
        rom(UCODE_GRP3_BASE + 1) := UCODE_GRP3_RESERVED; -- /1 = reserved
        rom(UCODE_GRP3_BASE + 2) := UCODE_GRP3_NOT;      -- /2 = NOT
        rom(UCODE_GRP3_BASE + 3) := UCODE_GRP3_NEG;      -- /3 = NEG
        rom(UCODE_GRP3_BASE + 4) := UCODE_GRP3_MUL;      -- /4 = MUL
        rom(UCODE_GRP3_BASE + 5) := UCODE_GRP3_IMUL;     -- /5 = IMUL
        rom(UCODE_GRP3_BASE + 6) := UCODE_GRP3_DIV;      -- /6 = DIV
        rom(UCODE_GRP3_BASE + 7) := UCODE_GRP3_IDIV;     -- /7 = IDIV

        -----------------------------------------------------------------------
        -- LGDT/LIDT Sequences (0x320+)
        -----------------------------------------------------------------------
        -- LGDT sequence
        rom(UCODE_LGDT_BASE + 0) := UCODE_LGDT_RD1;      -- Read first dword (limit + base[15:0])
        rom(UCODE_LGDT_BASE + 1) := UCODE_LGDT_LATCH;    -- Latch to ucode_tmp1_r
        rom(UCODE_LGDT_BASE + 2) := UCODE_LGDT_INC;      -- eff_addr += 4
        rom(UCODE_LGDT_BASE + 3) := UCODE_LGDT_RD2;      -- Read second dword (base[31:16])
        rom(UCODE_LGDT_BASE + 4) := UCODE_LGDT_WR;       -- Write GDTR, end

        -- LIDT sequence
        rom(UCODE_LIDT_BASE + 0) := UCODE_LIDT_RD1;      -- Read first dword (limit + base[15:0])
        rom(UCODE_LIDT_BASE + 1) := UCODE_LIDT_LATCH;    -- Latch to ucode_tmp1_r
        rom(UCODE_LIDT_BASE + 2) := UCODE_LIDT_INC;      -- eff_addr += 4
        rom(UCODE_LIDT_BASE + 3) := UCODE_LIDT_RD2;      -- Read second dword (base[31:16])
        rom(UCODE_LIDT_BASE + 4) := UCODE_LIDT_WR;       -- Write IDTR, end

        -----------------------------------------------------------------------
        -- Far JMP/CALL Protected Mode Sequence (0x330+)
        -----------------------------------------------------------------------
        rom(UCODE_FAR_JMP_BASE + 0) := UCODE_FAR_JMP_GDT_ADDR;   -- Compute GDT descriptor addr
        rom(UCODE_FAR_JMP_BASE + 1) := UCODE_FAR_JMP_RD_LOW;     -- Read descriptor low dword
        rom(UCODE_FAR_JMP_BASE + 2) := UCODE_FAR_JMP_LATCH_LOW;  -- Latch to TEMP0
        rom(UCODE_FAR_JMP_BASE + 3) := UCODE_FAR_JMP_INC;        -- eff_addr += 4
        rom(UCODE_FAR_JMP_BASE + 4) := UCODE_FAR_JMP_RD_HIGH;    -- Read descriptor high dword
        rom(UCODE_FAR_JMP_BASE + 5) := UCODE_FAR_JMP_LATCH_HIGH; -- Latch to TEMP1
        rom(UCODE_FAR_JMP_BASE + 6) := UCODE_FAR_JMP_COMMIT;     -- Commit CS, update EIP, flush

        -----------------------------------------------------------------------
        -- MOV Sreg, r/m16 Protected Mode Sequence (0x340+)
        -----------------------------------------------------------------------
        rom(UCODE_MOV_SREG_BASE + 0) := UCODE_MOV_SREG_LOAD_SEL;   -- t0 <= GPR[modrm_rm]
        rom(UCODE_MOV_SREG_BASE + 1) := UCODE_MOV_SREG_GDT_ADDR;   -- eff_addr = gdtr_base + (t0[15:3] << 3)
        rom(UCODE_MOV_SREG_BASE + 2) := UCODE_MOV_SREG_RD_LOW;     -- Read descriptor low dword
        rom(UCODE_MOV_SREG_BASE + 3) := UCODE_MOV_SREG_LATCH_LOW;  -- Latch to t0
        rom(UCODE_MOV_SREG_BASE + 4) := UCODE_MOV_SREG_INC;        -- eff_addr += 4
        rom(UCODE_MOV_SREG_BASE + 5) := UCODE_MOV_SREG_RD_HIGH;    -- Read descriptor high dword
        rom(UCODE_MOV_SREG_BASE + 6) := UCODE_MOV_SREG_LATCH_HIGH; -- Latch to t1
        rom(UCODE_MOV_SREG_BASE + 7) := UCODE_MOV_SREG_COMMIT;     -- Commit to seg_wr_addr_r, end

        return rom;
    end function;

    signal ucode_rom : ucode_array_t := init_ucode;
    signal data_r    : uinstr_t := (others => '0');

begin

    ---------------------------------------------------------------------------
    -- Synchronous ROM Read
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            data_r <= ucode_rom(safe_to_nat(unsigned(addr)));
        end if;
    end process;

    data <= data_r;

end architecture rtl;
