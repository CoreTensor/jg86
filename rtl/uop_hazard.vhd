-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Micro-Operation Hazard Detection
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.uop_pkg.all;

entity uop_hazard is
    port (
        dispatch_uop  : in  uop_t;
        dispatch_valid: in  std_logic;

        read_uop      : in  uop_t;
        read_valid    : in  std_logic;

        execute_uop   : in  uop_t;
        execute_valid : in  std_logic;

        memory_uop    : in  uop_t;
        memory_valid  : in  std_logic;

        writeback_uop : in  uop_t;
        writeback_valid : in std_logic;

        mem_inflight  : in  std_logic;

        stall_dispatch: out std_logic;
        forward_sel_src1 : out std_logic_vector(1 downto 0);
        forward_sel_src2 : out std_logic_vector(1 downto 0)
    );
end entity uop_hazard;

architecture rtl of uop_hazard is

    -- Local function: check if two register IDs match for hazard detection
    -- Note: is_gpr, is_temp, is_mem_uop, is_load_uop, is_branch_uop, is_write_uop
    -- are now in uop_pkg
    function reg_matches(src, dst : std_logic_vector(4 downto 0)) return boolean is
    begin
        if dst = REG_ZERO or dst = REG_IMM then
            return false;
        end if;
        if is_gpr(dst) or is_temp(dst) then
            return src = dst;
        end if;
        return false;
    end function;

    signal src1_id : std_logic_vector(4 downto 0) := (others => '0');
    signal src2_id : std_logic_vector(4 downto 0) := (others => '0');
    signal dst_rd  : std_logic_vector(4 downto 0) := (others => '0');
    signal dst_ex  : std_logic_vector(4 downto 0) := (others => '0');
    signal dst_mem : std_logic_vector(4 downto 0) := (others => '0');
    signal dst_wb  : std_logic_vector(4 downto 0) := (others => '0');

    signal src1_dep_rd  : std_logic := '0';
    signal src1_dep_ex  : std_logic := '0';
    signal src1_dep_mem : std_logic := '0';
    signal src1_dep_wb  : std_logic := '0';
    signal src2_dep_rd  : std_logic := '0';
    signal src2_dep_ex  : std_logic := '0';
    signal src2_dep_mem : std_logic := '0';
    signal src2_dep_wb  : std_logic := '0';
    signal read_hazard : std_logic := '0';
    signal load_use_hazard : std_logic := '0';
    signal mem_struct_hazard : std_logic := '0';
    signal branch_hazard : std_logic := '0';
    signal partial_reg_hazard : std_logic := '0';
    signal eflags_hazard : std_logic := '0';
    signal load_mem_hazard : std_logic := '0';

    -- Check if µop reads EFLAGS (conditional branches, SBB, ADC, etc.)
    function reads_eflags(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        -- Conditional branches read flags
        if opcode = UOP_BRCC then
            return true;
        end if;
        -- LOOP can read ZF for LOOPE/LOOPNE
        if opcode = UOP_LOOP then
            return uop(UOP_CTRL_LO + UOP_CTRL_LOOP_ZF) = '1';
        end if;
        -- ADC, SBB, RCL, RCR read carry flag
        if opcode = UOP_ADC or opcode = UOP_SBB or
           opcode = UOP_RCL or opcode = UOP_RCR then
            return true;
        end if;
        -- SETCC, CMOV read EFLAGS to evaluate condition
        -- FLAG_OP, SAHF, LAHF, SALC read EFLAGS via src1/src2
        -- BCD reads CF/AF from EFLAGS (and builds output flags from rf_eflags_out)
        if opcode = UOP_SETCC or opcode = UOP_CMOV or
           opcode = UOP_FPU_CMOV or
           opcode = UOP_FLAG_OP or opcode = UOP_SAHF or
           opcode = UOP_LAHF or opcode = UOP_SALC or
           opcode = UOP_BCD then
            return true;
        end if;
        return false;
    end function;

    -- Check if µop writes EFLAGS (has non-zero flags field or writes REG_EFLAGS directly)
    function writes_eflags(uop : uop_t) return boolean is
    begin
        return get_flags(uop) /= "0000" or get_dst(uop) = REG_EFLAGS;
    end function;

    -- Check if µop implicitly reads ECX (SHLD/SHRD CL variant)
    function reads_ecx_implicit(uop : uop_t) return boolean is
        variable opcode : std_logic_vector(7 downto 0);
        variable ctrl : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(uop);
        ctrl := get_control(uop);
        return (opcode = UOP_SHLD or opcode = UOP_SHRD) and ctrl(UOP_CTRL_SHIFT_CL) = '1';
    end function;

    signal ecx_implicit_hazard : std_logic := '0';
    signal merge_hazard : std_logic := '0';

    -- Partial register (8-bit) support
    signal dispatch_op_size  : std_logic_vector(1 downto 0) := (others => '0');
    signal read_op_size      : std_logic_vector(1 downto 0) := (others => '0');
    signal execute_op_size   : std_logic_vector(1 downto 0) := (others => '0');
    signal memory_op_size    : std_logic_vector(1 downto 0) := (others => '0');
    signal writeback_op_size : std_logic_vector(1 downto 0) := (others => '0');
    -- Effective sizes: override meta size for uops where it means something else
    -- LD/ST src1: always DWORD (address), UOP_ADJ dst: always DWORD (address reg)
    signal dispatch_src1_eff_size : std_logic_vector(1 downto 0) := (others => '0');
    signal read_dst_eff_size      : std_logic_vector(1 downto 0) := (others => '0');
    signal execute_dst_eff_size   : std_logic_vector(1 downto 0) := (others => '0');
    signal memory_dst_eff_size    : std_logic_vector(1 downto 0) := (others => '0');
    signal writeback_dst_eff_size : std_logic_vector(1 downto 0) := (others => '0');

    signal dispatch_src1_phys : std_logic_vector(4 downto 0) := (others => '0');
    signal dispatch_src2_phys : std_logic_vector(4 downto 0) := (others => '0');
    signal read_dst_phys      : std_logic_vector(4 downto 0) := (others => '0');
    signal execute_dst_phys   : std_logic_vector(4 downto 0) := (others => '0');
    signal memory_dst_phys    : std_logic_vector(4 downto 0) := (others => '0');
    signal writeback_dst_phys : std_logic_vector(4 downto 0) := (others => '0');

    signal dispatch_dst_eff_size : std_logic_vector(1 downto 0) := (others => '0');
    signal dispatch_dst_phys    : std_logic_vector(4 downto 0) := (others => '0');
    signal dispatch_is_partial  : boolean := false;

    signal read_is_partial    : boolean := false;
    signal execute_is_partial : boolean := false;
    signal memory_is_partial  : boolean := false;
    signal writeback_is_partial : boolean := false;

    -- Check if physical registers match (for partial reg hazard)
    function phys_reg_matches(src_phys, dst_phys : std_logic_vector(4 downto 0)) return boolean is
    begin
        if dst_phys = REG_ZERO or dst_phys = REG_IMM then
            return false;
        end if;
        if is_gpr(dst_phys) then
            -- Compare physical GPR (bits 2:0)
            return src_phys(2 downto 0) = dst_phys(2 downto 0) and is_gpr(src_phys);
        end if;
        return false;
    end function;

begin

    src1_id <= get_src1(dispatch_uop);
    src2_id <= get_src2(dispatch_uop);
    dst_rd  <= get_dst(read_uop);
    dst_ex  <= get_dst(execute_uop);
    dst_mem <= get_dst(memory_uop);
    dst_wb  <= get_dst(writeback_uop);

    -- Extract op sizes from meta fields
    dispatch_op_size <= get_meta(dispatch_uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);
    read_op_size     <= get_meta(read_uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);
    execute_op_size  <= get_meta(execute_uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);
    memory_op_size   <= get_meta(memory_uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);
    writeback_op_size <= get_meta(writeback_uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);

    -- Effective sizes for phys_reg mapping:
    -- LD/ST: src1 is always a 32-bit address, never high-byte
    -- UOP_ADJ: meta size = delta (1/2/4), dst is always full address reg
    dispatch_src1_eff_size <= UOP_SIZE_32 when is_mem_uop(dispatch_uop) or
                                              is_adj_opcode(dispatch_uop) else
                             dispatch_op_size;
    read_dst_eff_size      <= UOP_SIZE_32 when is_adj_opcode(read_uop) else read_op_size;
    execute_dst_eff_size   <= UOP_SIZE_32 when is_adj_opcode(execute_uop) else execute_op_size;
    memory_dst_eff_size    <= UOP_SIZE_32 when is_adj_opcode(memory_uop) else memory_op_size;
    writeback_dst_eff_size <= UOP_SIZE_32 when is_adj_opcode(writeback_uop) else writeback_op_size;

    -- Compute physical registers (for 8-bit high byte mapping)
    dispatch_src1_phys <= get_phys_reg(src1_id, dispatch_src1_eff_size);
    dispatch_src2_phys <= get_phys_reg(src2_id, dispatch_op_size);
    read_dst_phys      <= get_phys_reg(dst_rd, read_dst_eff_size);
    execute_dst_phys   <= get_phys_reg(dst_ex, execute_dst_eff_size);
    memory_dst_phys    <= get_phys_reg(dst_mem, memory_dst_eff_size);
    writeback_dst_phys <= get_phys_reg(dst_wb, writeback_dst_eff_size);

    -- Dispatch destination physical register (for merge hazard)
    dispatch_dst_eff_size <= UOP_SIZE_32 when is_adj_opcode(dispatch_uop) else dispatch_op_size;
    dispatch_dst_phys    <= get_phys_reg(get_dst(dispatch_uop), dispatch_dst_eff_size);
    dispatch_is_partial  <= (dispatch_op_size = UOP_SIZE_8 or dispatch_op_size = UOP_SIZE_16)
                            and not is_adj_opcode(dispatch_uop);

    -- Check if writes are partial (8-bit or 16-bit)
    -- UOP_ADJ always writes full address register (not partial)
    read_is_partial    <= (read_op_size = UOP_SIZE_8 or read_op_size = UOP_SIZE_16)
                          and not is_adj_opcode(read_uop);
    execute_is_partial <= (execute_op_size = UOP_SIZE_8 or execute_op_size = UOP_SIZE_16)
                          and not is_adj_opcode(execute_uop);
    memory_is_partial  <= (memory_op_size = UOP_SIZE_8 or memory_op_size = UOP_SIZE_16)
                          and not is_adj_opcode(memory_uop);
    writeback_is_partial <= (writeback_op_size = UOP_SIZE_8 or writeback_op_size = UOP_SIZE_16)
                            and not is_adj_opcode(writeback_uop);

    -- Read stage dependencies (must stall - can't bypass, result not yet computed)
    src1_dep_rd  <= '1' when dispatch_valid = '1' and read_valid = '1' and
                          is_write_uop(read_uop) and reg_matches(src1_id, dst_rd) else '0';
    src2_dep_rd  <= '1' when dispatch_valid = '1' and read_valid = '1' and
                          is_write_uop(read_uop) and reg_matches(src2_id, dst_rd) else '0';

    -- Execute/Memory/Writeback dependencies (can bypass)
    src1_dep_ex  <= '1' when dispatch_valid = '1' and execute_valid = '1' and
                          is_write_uop(execute_uop) and reg_matches(src1_id, dst_ex) else '0';
    src1_dep_mem <= '1' when dispatch_valid = '1' and memory_valid = '1' and
                          is_write_uop(memory_uop) and reg_matches(src1_id, dst_mem) else '0';
    src1_dep_wb  <= '1' when dispatch_valid = '1' and writeback_valid = '1' and
                          is_write_uop(writeback_uop) and reg_matches(src1_id, dst_wb) else '0';

    src2_dep_ex  <= '1' when dispatch_valid = '1' and execute_valid = '1' and
                          is_write_uop(execute_uop) and reg_matches(src2_id, dst_ex) else '0';
    src2_dep_mem <= '1' when dispatch_valid = '1' and memory_valid = '1' and
                          is_write_uop(memory_uop) and reg_matches(src2_id, dst_mem) else '0';
    src2_dep_wb  <= '1' when dispatch_valid = '1' and writeback_valid = '1' and
                          is_write_uop(writeback_uop) and reg_matches(src2_id, dst_wb) else '0';

    forward_sel_src1 <= FWD_SEL_EX when src1_dep_ex = '1' else
                        FWD_SEL_MEM when src1_dep_mem = '1' else
                        FWD_SEL_WB when src1_dep_wb = '1' else
                        FWD_SEL_RF;

    forward_sel_src2 <= FWD_SEL_EX when src2_dep_ex = '1' else
                        FWD_SEL_MEM when src2_dep_mem = '1' else
                        FWD_SEL_WB when src2_dep_wb = '1' else
                        FWD_SEL_RF;

    -- Read stage hazard: must stall since result isn't computed yet
    read_hazard <= '1' when src1_dep_rd = '1' or src2_dep_rd = '1' else '0';

    -- Load-use hazard (exec stage): stall if dispatch reads from a load/IN in execute
    -- IN has same late-result issue: exec_stage.result = port address, not IO data
    load_use_hazard <= '1' when dispatch_valid = '1' and execute_valid = '1' and
                              (is_load_uop(execute_uop) or get_opcode(execute_uop) = UOP_IN) and
                              (src1_dep_ex = '1' or src2_dep_ex = '1') else '0';

    -- Load-use hazard (mem stage): stall if dispatch reads from a load/IN in memory
    -- Because mem_stage.result contains the address, not the loaded/IO data.
    -- The actual data is only available in wb_result (mem_resp_hold/io_data_hold).
    -- We must stall until the load/IN reaches writeback for correct forwarding.
    -- Covers both TEMP registers (multi-uop sequences) and GPR destinations
    -- (standalone loads like MOV moffs A0-A3 that write directly to EAX).
    -- UOP_IN has the same late-result pattern: exec_stage.result = port address,
    -- real I/O data only available at writeback via io_data_hold.
    load_mem_hazard <= '1' when dispatch_valid = '1' and memory_valid = '1' and
                              (is_load_uop(memory_uop) or get_opcode(memory_uop) = UOP_IN) and
                              (reg_matches(src1_id, dst_mem) or
                               reg_matches(src2_id, dst_mem)) else '0';

    mem_struct_hazard <= '1' when dispatch_valid = '1' and mem_inflight = '1' and
                                 is_mem_uop(dispatch_uop) else '0';

    branch_hazard <= '1' when execute_valid = '1' and is_branch_uop(execute_uop) else '0';

    -- Partial register hazard: stall if a partial write is in-flight and dispatch
    -- reads from the same physical GPR. This prevents incorrect bypass forwarding
    -- and stale dst_old_val reads. Must include WRITEBACK stage because the
    -- register file write is registered — the new value isn't visible until the
    -- cycle AFTER writeback. Without WB check, a same-cycle dispatch reads stale
    -- rf_rd_data (e.g., SETZ BL then SETNZ BH: BH write clobbers BL).
    partial_reg_hazard <= '1' when dispatch_valid = '1' and (
        -- Partial write in READ stage
        (read_valid = '1' and read_is_partial and is_write_uop(read_uop) and
         (phys_reg_matches(dispatch_src1_phys, read_dst_phys) or
          phys_reg_matches(dispatch_src2_phys, read_dst_phys))) or
        -- Partial write in EXECUTE stage
        (execute_valid = '1' and execute_is_partial and is_write_uop(execute_uop) and
         (phys_reg_matches(dispatch_src1_phys, execute_dst_phys) or
          phys_reg_matches(dispatch_src2_phys, execute_dst_phys))) or
        -- Partial write in MEMORY stage
        (memory_valid = '1' and memory_is_partial and is_write_uop(memory_uop) and
         (phys_reg_matches(dispatch_src1_phys, memory_dst_phys) or
          phys_reg_matches(dispatch_src2_phys, memory_dst_phys))) or
        -- Partial write in WRITEBACK stage (register file write not yet visible)
        (writeback_valid = '1' and writeback_is_partial and is_write_uop(writeback_uop) and
         (phys_reg_matches(dispatch_src1_phys, writeback_dst_phys) or
          phys_reg_matches(dispatch_src2_phys, writeback_dst_phys)))
    ) else '0';

    -- EFLAGS hazard: stall if dispatch reads EFLAGS and there's a flags-writing
    -- µop in read/execute/memory stages. WB stage not needed: regfile eflags
    -- write-through bypass makes the new value visible during the WB write cycle.
    eflags_hazard <= '1' when dispatch_valid = '1' and reads_eflags(dispatch_uop) and (
        (read_valid = '1' and writes_eflags(read_uop)) or
        (execute_valid = '1' and writes_eflags(execute_uop)) or
        (memory_valid = '1' and writes_eflags(memory_uop))
    ) else '0';

    -- Merge hazard: stall if dispatch is a partial write and the destination
    -- GPR has a pending write in the pipeline. The partial write needs the old
    -- value of the destination for merging (dispatch_dst_old_raw reads from
    -- register file). WB stage not needed: regfile write-through bypass makes
    -- the new value visible on read ports during the WB write cycle.
    merge_hazard <= '1' when dispatch_valid = '1' and dispatch_is_partial and
                           is_write_uop(dispatch_uop) and is_gpr(dispatch_dst_phys) and (
        (read_valid = '1' and is_write_uop(read_uop) and
         phys_reg_matches(dispatch_dst_phys, read_dst_phys)) or
        (execute_valid = '1' and is_write_uop(execute_uop) and
         phys_reg_matches(dispatch_dst_phys, execute_dst_phys)) or
        (memory_valid = '1' and is_write_uop(memory_uop) and
         phys_reg_matches(dispatch_dst_phys, memory_dst_phys))
    ) else '0';

    -- ECX implicit read hazard: SHLD/SHRD CL reads ECX for shift count
    -- Stall if there's a pending write to ECX in the pipeline
    ecx_implicit_hazard <= '1' when dispatch_valid = '1' and reads_ecx_implicit(dispatch_uop) and (
        (read_valid = '1' and is_write_uop(read_uop) and get_dst(read_uop) = UOP_REG_ECX) or
        (execute_valid = '1' and is_write_uop(execute_uop) and get_dst(execute_uop) = UOP_REG_ECX) or
        (memory_valid = '1' and is_write_uop(memory_uop) and get_dst(memory_uop) = UOP_REG_ECX)
    ) else '0';

    stall_dispatch <= '1' when read_hazard = '1' or
                              load_use_hazard = '1' or
                              load_mem_hazard = '1' or
                              mem_struct_hazard = '1' or
                              branch_hazard = '1' or
                              partial_reg_hazard = '1' or
                              merge_hazard = '1' or
                              eflags_hazard = '1' or
                              ecx_implicit_hazard = '1' else '0';

end architecture rtl;
