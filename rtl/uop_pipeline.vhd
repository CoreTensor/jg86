-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Micro-Operation Pipeline (Phase 2 Skeleton)
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.cache_pkg.all;
use work.uop_pkg.all;
use work.decode_pkg.all;
use work.paging_pkg.all;
use work.fpu_ucode_pkg.all;
use work.frontend_pkg.apply_write_mask;

entity uop_pipeline is
    port (
        clk              : in  std_logic;
        rst              : in  std_logic;
        external_flush   : in  std_logic;

        -- µop queue interface
        uop_q_valid      : in  std_logic;
        uop_q_data       : in  uop_t;
        uop_q_pc         : in  word_t;
        uop_q_len        : in  unsigned(3 downto 0);
        uop_q_addr       : in  word_t;       -- Effective address for memory ops
        uop_q_rd_en      : out std_logic;

        -- Register file interface (GPRs + EIP/EFLAGS)
        rf_rd_req        : out rf_read_req_t;
        rf_rd_resp       : in  rf_read_resp_t;
        rf_wr            : out rf_write_t;
        rf_eip_we        : out std_logic;
        rf_eip_in        : out word_t;
        rf_eip_out       : in  word_t;
        rf_eflags_we     : out std_logic;
        rf_eflags_in     : out word_t;
        rf_eflags_out    : in  word_t;

        -- Current Privilege Level (from segment file CS[1:0])
        cpl_in           : in  std_logic_vector(1 downto 0);

        -- ALU interface
        alu_req          : out alu_req_t;
        alu_resp         : in  alu_resp_t;

        -- AXI4 Memory Interface (D-access)
        axi_m2s          : out axi4_master_out_t;
        axi_s2m          : in  axi4_slave_out_t;
        mem_op_size_out  : out std_logic_vector(1 downto 0);

        -- I/O port interface
        io_req           : out io_req_t;
        io_resp          : in  io_resp_t;

        -- Segment file interface (for STSEG/LDSEG)
        seg_rd_addr      : out seg_addr_t;
        seg_rd_sel       : in  std_logic_vector(15 downto 0);
        seg_wr_en        : out std_logic;
        seg_wr_addr      : out seg_addr_t;
        seg_wr_sel       : out std_logic_vector(15 downto 0);

        -- Control register file interface (for RDCR/WRCR)
        cr_rd_addr       : out cr_addr_t;
        cr_rd_data       : in  word_t;
        cr_wr_en         : out std_logic;
        cr_wr_addr       : out cr_addr_t;
        cr_wr_data       : out word_t;

        -- Debug register file interface (for RDDR/WRDR)
        dr_rd_addr       : out dr_addr_t;
        dr_rd_data       : in  word_t;
        dr_wr_en         : out std_logic;
        dr_wr_addr       : out dr_addr_t;
        dr_wr_data       : out word_t;

        -- Performance counter interface (for RDTSC/RDPMC)
        tsc_in           : in  std_logic_vector(63 downto 0);
        pmc0_in          : in  std_logic_vector(39 downto 0);
        pmc1_in          : in  std_logic_vector(39 downto 0);

        -- FPU register file interface
        fpu_cmd          : out fpu_cmd_t;
        fpu_resp         : in  fpu_resp_t;

        -- FPU ALU interface
        fpu_alu_op       : out fpu_alu_op_t;
        fpu_alu_a        : out fpu_reg_t;
        fpu_alu_b        : out fpu_reg_t;
        fpu_alu_cw       : out std_logic_vector(15 downto 0);
        fpu_alu_result   : in  fpu_alu_result_t;

        -- FPU pipelined addsub interface
        fpu_addsub_start  : out std_logic;
        fpu_addsub_op     : out fpu_alu_op_t;
        fpu_addsub_done   : in  std_logic;
        fpu_addsub_result : in  fpu_alu_result_t;

        -- FPU iterative div/sqrt interface
        fpu_div_start    : out std_logic;
        fpu_div_done     : in  std_logic;
        fpu_div_result   : in  fpu_reg_t;
        fpu_div_flags    : in  fpu_exception_t;
        fpu_sqrt_start   : out std_logic;
        fpu_sqrt_done    : in  std_logic;
        fpu_sqrt_result  : in  fpu_reg_t;
        fpu_sqrt_flags   : in  fpu_exception_t;
        fpu_mul_start    : out std_logic;
        fpu_mul_done     : in  std_logic;
        fpu_mul_result   : in  fpu_reg_t;
        fpu_mul_flags    : in  fpu_exception_t;

        -- FPU sequencer interface
        fpu_seq_start    : out std_logic;
        fpu_seq_opcode   : out std_logic_vector(7 downto 0);
        fpu_seq_input_a  : out fpu_reg_t;
        fpu_seq_input_b  : out fpu_reg_t;
        fpu_seq_done     : in  std_logic;
        fpu_seq_busy     : in  std_logic;
        fpu_seq_output   : in  fpu_reg_t;
        fpu_seq_output_b : in  fpu_reg_t;
        fpu_seq_cc_c2    : in  std_logic;

        -- MMU translation interface
        paging_en        : in  std_logic;
        mmu_req          : out mmu_req_t;
        mmu_resp         : in  mmu_resp_t;
        -- Page fault output (to exception_ctrl)
        pf_pending       : out std_logic;
        pf_linear        : out word_t;
        pf_error_out     : out pf_error_t;

        -- Write buffer drain interface (for MFENCE/SFENCE)
        wb_drain_req     : out std_logic;
        wb_empty         : in  std_logic;

        -- Cache flush interface (for INVD/WBINVD)
        cache_flush_req  : out std_logic;

        -- CLFLUSH interface (line invalidation + broadcast)
        cache_inv_req    : out std_logic;
        cache_inv_addr   : out word_t;
        clflush_bcast_req  : out std_logic;
        clflush_bcast_addr : out word_t;
        clflush_bcast_ack  : in  std_logic := '1';

        -- Control outputs
        redirect_valid   : out std_logic;
        redirect_eip     : out word_t;
        pipeline_flush   : out std_logic;

        -- Executor interface (legacy co-processor)
        exec_issue       : out std_logic;  -- Pulse to start executor on UOP_EXECUTOR
        exec_done        : in  std_logic;  -- Executor completion
        exec_fifo_empty  : in  std_logic;  -- No pending executor payload

        -- TF (Trap Flag) single-step trap output
        -- Pulses high when FPU instruction completes with TF=1
        db_trap          : out std_logic;
        -- Debug breakpoint check outputs
        dbg_eip          : out word_t;
        dbg_eip_valid    : out std_logic;
        dbg_mem_addr     : out word_t;
        dbg_mem_valid    : out std_logic;
        dbg_mem_write    : out std_logic;
        -- Synchronization
        pipeline_empty   : out std_logic  -- '1' when FPU pipeline is idle
    );
end entity uop_pipeline;

architecture rtl of uop_pipeline is

    signal dispatch_stage : dispatch_read_t := DISPATCH_READ_RESET;
    signal read_stage     : read_execute_t := READ_EXECUTE_RESET;
    signal exec_stage     : execute_memory_t := EXECUTE_MEMORY_RESET;
    signal mem_stage      : memory_writeback_t := MEMORY_WRITEBACK_RESET;

    signal wb_stage       : memory_writeback_t := MEMORY_WRITEBACK_RESET;

    signal dispatch_accept : std_logic := '0';
    signal stall_dispatch  : std_logic := '0';

    signal fwd_sel_src1    : std_logic_vector(1 downto 0) := (others => '0');
    signal fwd_sel_src2    : std_logic_vector(1 downto 0) := (others => '0');
    signal src1_raw        : word_t := (others => '0');
    signal src2_raw        : word_t := (others => '0');
    signal src1_bypass     : word_t := (others => '0');
    signal src2_bypass     : word_t := (others => '0');

    signal temp_rd_addr_a  : std_logic_vector(2 downto 0) := (others => '0');
    signal temp_rd_addr_b  : std_logic_vector(2 downto 0) := (others => '0');
    signal temp_rd_data_a  : word_t := (others => '0');
    signal temp_rd_data_b  : word_t := (others => '0');
    signal temp_wr_en      : std_logic := '0';
    signal temp_wr_addr    : std_logic_vector(2 downto 0) := (others => '0');
    signal temp_wr_data    : word_t := (others => '0');
    signal temp_wr2_en     : std_logic := '0';
    signal temp_wr2_addr   : std_logic_vector(2 downto 0) := (others => '0');
    signal temp_wr2_data   : word_t := (others => '0');

    -- AXI4 state management (driven by uop_mem_iface sub-entity)
    signal axi_m2s_i       : axi4_master_out_t := AXI4_MASTER_OUT_INIT;
    signal dbg_arvalid     : std_logic := '0';
    signal dbg_eip_r       : word_t := (others => '0');
    signal dbg_eip_valid_r : std_logic := '0';
    signal dbg_mem_addr_r  : word_t := (others => '0');
    signal dbg_mem_valid_r : std_logic := '0';
    signal dbg_mem_write_r : std_logic := '0';
    signal ar_pending      : std_logic := '0';
    signal ar_for_fpu      : std_logic := '0';
    signal aw_pending      : std_logic := '0';
    signal aw_for_fpu      : std_logic := '0';
    signal w_pending       : std_logic := '0';

    -- MMU state (driven by uop_mem_iface sub-entity)
    signal mmu_pending     : std_logic := '0';
    signal mmu_trans_req_r : std_logic := '0';
    signal mmu_faulted     : std_logic := '0';
    signal mmu_linear_r    : word_t := (others => '0');
    signal mmu_error_r     : pf_error_t := PF_ERROR_ZERO;
    signal mmu_is_write_r  : std_logic := '0';
    signal mem_resp_hold   : word_t := (others => '0');
    signal mem_rd_offset   : std_logic_vector(1 downto 0) := "00";
    signal mem_rd_size     : std_logic_vector(1 downto 0) := "00";
    signal mem_inflight_i  : std_logic := '0';
    signal io_pending      : std_logic := '0';
    signal io_done         : std_logic := '0';
    signal io_data_hold    : word_t := (others => '0');

    signal op_size         : std_logic_vector(1 downto 0) := (others => '0');
    signal mem_op_size     : std_logic_vector(1 downto 0) := (others => '0');
    signal dispatch_imm    : word_t := (others => '0');
    signal mem_stage_hold  : std_logic := '0';
    signal fence_stall     : std_logic := '0';
    signal clflush_stall   : std_logic := '0';
    signal clflush_active  : std_logic := '0';  -- Tracks broadcast phase
    signal branch_taken_i  : std_logic := '0';
    signal exec_hold       : std_logic := '0';
    signal exec_started    : std_logic := '0';
    signal exec_issue_r    : std_logic := '0';
    signal adj_dual_i      : std_logic := '0';
    signal adj_secondary_i : word_t := (others => '0');
    signal branch_target_i : word_t := (others => '0');
    signal instr_next_pc   : word_t := (others => '0');

    -- Bit test (BT/BTS/BTR/BTC) signals
    signal bt_cf_out       : std_logic := '0';
    signal bt_bit_pos      : natural range 0 to 31 := 0;
    signal is_bt_uop       : boolean := false;

    -- Generic result for migrated instructions (one shared signal)
    signal migrated_result_i : word_t := (others => '0');
    signal is_migrated_uop   : boolean := false;

    -- BCD arithmetic: custom flags (overrides ALU flags in next_flags)
    signal bcd_flags_i     : word_t := (others => '0');
    signal is_bcd_uop      : boolean := false;

    -- Pre-computed shared intermediates for split processes
    signal adj_delta_s   : unsigned(31 downto 0) := (others => '0');
    signal dec_ctr_s     : unsigned(31 downto 0) := (others => '0');
    signal bcd_result_i  : word_t := (others => '0');

    -- Partial register (8-bit) write support
    signal dispatch_op_size     : std_logic_vector(1 downto 0) := (others => '0');
    signal dispatch_src1_size   : std_logic_vector(1 downto 0) := (others => '0');
    signal dispatch_src2_size   : std_logic_vector(1 downto 0) := (others => '0');
    signal dispatch_dst_size    : std_logic_vector(1 downto 0) := (others => '0');
    signal wb_dst_size          : std_logic_vector(1 downto 0) := (others => '0');
    signal dispatch_is_high     : boolean := false;
    signal dispatch_write_mask  : std_logic_vector(3 downto 0) := (others => '0');
    signal dispatch_dst_phys    : std_logic_vector(4 downto 0) := (others => '0');
    signal dispatch_needs_merge : std_logic := '0';
    signal dispatch_dst_old_raw : word_t := (others => '0');
    signal dispatch_src1_is_gpr : std_logic := '0';

    -- SHLD/SHRD operand routing signals
    signal read_stage_imm    : word_t := (others => '0');
    signal read_stage_ctrl   : std_logic_vector(7 downto 0) := (others => '0');
    signal is_shld_shrd      : boolean := false;
    signal dispatch_is_shld_shrd_cl : boolean := false;
    signal dispatch_ctrl     : std_logic_vector(7 downto 0) := (others => '0');
    signal read_stage_ecx    : word_t := (others => '0');  -- ECX value for SHLD/SHRD CL

    -- LDFLAGS (POPF) privilege masking signals
    signal ldflags_masked_result : word_t := (others => '0');
    signal wb_op_size        : std_logic_vector(1 downto 0) := (others => '0');  -- derived from wb_stage.uop
    signal adj_dual_wb       : std_logic := '0';

    -- Segment operation signals (STSEG/LDSEG)
    signal dispatch_is_stseg : boolean := false;
    signal stseg_seg_idx     : seg_addr_t := (others => '0');
    -- CR/DR read signals (RDCR/RDDR)
    signal dispatch_is_rdcr  : boolean := false;
    signal dispatch_is_rddr  : boolean := false;
    signal exec_barrier      : std_logic := '0';
    signal exec_done_hold    : std_logic := '0';

    ---------------------------------------------------------------------------
    -- FPU Execution State Machine (in fpu_pipe entity)
    ---------------------------------------------------------------------------
    signal fpu_stall        : std_logic := '0';
    signal fpu_is_idle         : std_logic := '0';
    signal fpu_op_valid     : std_logic := '0';
    signal fpu_opcode       : std_logic_vector(7 downto 0) := (others => '0');
    signal fpu_imm          : std_logic_vector(31 downto 0) := (others => '0');
    signal fpu_eff_addr     : word_t := (others => '0');  -- Effective address for FPU mem ops
    signal mem_eff_addr     : word_t := (others => '0');  -- Captured effective address for LD/ST with USE_EFFADDR
    signal use_mem_eff_addr : std_logic := '0';           -- Flag: use mem_eff_addr for next LD/ST
    signal fpu_new_op       : std_logic := '0';           -- True when exec_stage has a new FPU µop

    -- FPU memory access request signals (from fpu_pipe)
    signal fpu_mem_addr     : word_t := (others => '0');
    signal fpu_mem_rd_req   : std_logic := '0';  -- FPU wants memory read
    signal fpu_mem_wr_req   : std_logic := '0';  -- FPU wants memory write
    signal fpu_mem_wr_data  : word_t := (others => '0');  -- FPU write data (current dword)

    -- FPU ALU operands (from fpu_pipe, fan out to entity ports + fpu_seq_input)
    signal fpu_alu_a_i      : fpu_reg_t := (others => '0');
    signal fpu_alu_b_i      : fpu_reg_t := (others => '0');

    -- FPU EFLAGS write signals (for FCOMI/FUCOMI, from fpu_pipe)
    signal fpu_eflags_wr_en   : std_logic := '0';
    signal fpu_eflags_wr_data : word_t := (others => '0');

    -- FPU FSTSW AX: GPR write signals (from fpu_pipe)
    signal fpu_gpr_wr_en    : std_logic := '0';
    signal fpu_gpr_wr_data  : word_t := (others => '0');
    signal fpu_gpr_rd_req   : std_logic := '0';  -- Override rf_rd_req.addr_a to read EAX

    -- Helper: convert 5-bit reg ID to 3-bit GPR address
    -- Note: is_gpr, is_temp, is_mem_uop, is_branch_uop, is_write_uop are in uop_pkg

begin

    -- Select uop_pipeline for GPR reads when:
    -- 1. FPU needs GPR read (FSTSW AX: fpu_gpr_rd_req)
    -- 2. Dispatch stage has valid µop that needs GPR reads
    rf_rd_req.sel <= '1' when fpu_gpr_rd_req = '1' else
                 '1' when dispatch_stage.valid = '1' and
                          (is_gpr(get_src1(dispatch_stage.uop)) or
                           is_gpr(get_src2(dispatch_stage.uop)) or
                           dispatch_needs_merge = '1') else
                 '0';

    op_size <= get_meta(read_stage.uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);
    mem_op_size <= get_meta(exec_stage.uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);
    dispatch_imm <= get_imm(dispatch_stage.uop);
    instr_next_pc <= std_logic_vector(unsigned(read_stage.pc) + resize(read_stage.instr_len, 32));

    -- SHLD/SHRD operand routing
    read_stage_imm <= get_imm(read_stage.uop);
    read_stage_ctrl <= get_control(read_stage.uop);
    is_shld_shrd <= get_opcode(read_stage.uop) = UOP_SHLD or
                    get_opcode(read_stage.uop) = UOP_SHRD;
    dispatch_ctrl <= get_control(dispatch_stage.uop);
    dispatch_is_shld_shrd_cl <= (get_opcode(dispatch_stage.uop) = UOP_SHLD or
                                 get_opcode(dispatch_stage.uop) = UOP_SHRD) and
                                dispatch_ctrl(UOP_CTRL_SHIFT_CL) = '1';

    -- Partial register write mask calculation at dispatch
    -- LDSEG (MOV Sreg, r/m16) is always 16-bit; STSEG uses meta_size (16 for mem, 16/32 for reg)
    dispatch_op_size <= UOP_SIZE_16 when get_opcode(dispatch_stage.uop) = UOP_LDSEG else
                        get_meta(dispatch_stage.uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);
    -- UOP_ADJ/PUSHADJ/POPADJ: meta size = delta (1/2/4), dst is always full address reg → use DWORD
    dispatch_dst_size <= UOP_SIZE_32 when is_adj_opcode(dispatch_stage.uop) else dispatch_op_size;
    dispatch_is_high <= is_high_byte_reg(get_dst(dispatch_stage.uop), dispatch_dst_size);
    dispatch_write_mask <= compute_write_mask(dispatch_dst_size, dispatch_is_high);
    dispatch_dst_phys <= get_phys_reg(get_dst(dispatch_stage.uop), dispatch_dst_size);
    dispatch_needs_merge <= '1' when dispatch_write_mask /= "1111" and
                                    is_gpr(dispatch_dst_phys) and
                                    is_write_uop(dispatch_stage.uop) else '0';

    -- STSEG detection and segment file read address
    -- For STSEG (MOV r/m16, Sreg): src1 contains segment index in low 3 bits
    dispatch_is_stseg <= get_opcode(dispatch_stage.uop) = UOP_STSEG;
    stseg_seg_idx <= get_seg_idx(get_src1(dispatch_stage.uop));
    seg_rd_addr <= stseg_seg_idx when dispatch_is_stseg else SEG_NONE;
    -- RDCR/RDDR detection: src1 contains register index in low 3 bits
    dispatch_is_rdcr <= get_opcode(dispatch_stage.uop) = UOP_RDCR;
    dispatch_is_rddr <= get_opcode(dispatch_stage.uop) = UOP_RDDR;
    cr_rd_addr <= get_seg_idx(get_src1(dispatch_stage.uop)) when dispatch_is_rdcr else (others => '0');
    dr_rd_addr <= get_seg_idx(get_src1(dispatch_stage.uop)) when dispatch_is_rddr else (others => '0');
    dispatch_src1_is_gpr <= '1' when is_gpr(get_src1(dispatch_stage.uop)) and
                                     not dispatch_is_stseg and
                                     not dispatch_is_rdcr and
                                     not dispatch_is_rddr else '0';
    exec_barrier <= '1' when read_stage.valid = '1' and
                             get_opcode(read_stage.uop) = UOP_EXECUTOR else '0';

    uop_hazard_inst : entity work.uop_hazard
        port map (
            dispatch_uop      => dispatch_stage.uop,
            dispatch_valid    => dispatch_stage.valid,
            read_uop          => read_stage.uop,
            read_valid        => read_stage.valid,
            execute_uop       => exec_stage.uop,
            execute_valid     => exec_stage.valid,
            memory_uop        => mem_stage.uop,
            memory_valid      => mem_stage.valid,
            writeback_uop     => wb_stage.uop,
            writeback_valid   => wb_stage.valid,
            mem_inflight      => mem_inflight_i,
            stall_dispatch    => stall_dispatch,
            forward_sel_src1  => fwd_sel_src1,
            forward_sel_src2  => fwd_sel_src2
        );

    uop_bypass_inst : entity work.uop_bypass
        port map (
            rf_src1      => src1_raw,
            rf_src2      => src2_raw,
            ex_valid     => exec_stage.valid,
            ex_dst       => get_dst(exec_stage.uop),
            ex_data      => exec_stage.result,
            mem_valid    => mem_stage.valid,
            mem_dst      => get_dst(mem_stage.uop),
            mem_data     => mem_stage.result,
            wb_valid     => wb_stage.valid,
            wb_dst       => get_dst(wb_stage.uop),
            wb_data      => wb_stage.result,
            fwd_sel_src1 => fwd_sel_src1,
            fwd_sel_src2 => fwd_sel_src2,
            op_a         => src1_bypass,
            op_b         => src2_bypass
        );

    temp_rf_inst : entity work.uop_temp_rf
        port map (
            clk       => clk,
            rst       => rst,
            rd_addr_a => temp_rd_addr_a,
            rd_data_a => temp_rd_data_a,
            rd_addr_b => temp_rd_addr_b,
            rd_data_b => temp_rd_data_b,
            wr_en     => temp_wr_en,
            wr_addr   => temp_wr_addr,
            wr_data   => temp_wr_data,
            wr2_en    => temp_wr2_en,
            wr2_addr  => temp_wr2_addr,
            wr2_data  => temp_wr2_data
        );

    -- Block dispatch when:
    --   1. Hazard detected (stall_dispatch)
    --   2. FPU is busy in exec_stage (fpu_stall)
    --   3. FPU µop is in earlier stages (fpu_new_op) - prevents re-reading from queue
    dispatch_accept <= uop_q_valid and not stall_dispatch and not fpu_stall and
                       not fpu_new_op and not exec_barrier;
    uop_q_rd_en <= dispatch_accept and not mem_stage_hold;

    -- For LD/ST/AGU, src1 is always a 32-bit address — never subject to high-byte remapping.
    -- Without this, STOSB with src1=EDI ("00111") at UOP_SIZE_8 would be remapped to EBX ("00011")
    -- because EDI's bit[2]=1 matches the high-byte encoding (BH).
    dispatch_src1_size <= UOP_SIZE_32 when is_mem_uop(dispatch_stage.uop) or
                                          is_adj_opcode(dispatch_stage.uop) else
                         dispatch_op_size;
    dispatch_src2_size <= UOP_SIZE_32 when is_adj_opcode(dispatch_stage.uop) else
                         dispatch_op_size;

    -- Use get_phys_reg to map high-byte registers (AH/CH/DH/BH) to their parent GPR (EAX/ECX/EDX/EBX)
    rf_rd_req.addr_a <= work.pkg_types.REG_EAX when fpu_gpr_rd_req = '1' else  -- FNSTSW AX: read EAX for merge
                    get_reg_idx(get_phys_reg(get_src1(dispatch_stage.uop), dispatch_src1_size)) when dispatch_src1_is_gpr = '1' else
                    get_reg_idx(dispatch_dst_phys) when dispatch_needs_merge = '1' and dispatch_src1_is_gpr = '0' else
                    (others => '0');
    rf_rd_req.addr_b <= get_reg_idx(get_phys_reg(get_src2(dispatch_stage.uop), dispatch_src2_size)) when is_gpr(get_src2(dispatch_stage.uop)) else
                    get_reg_idx(dispatch_dst_phys) when dispatch_needs_merge = '1' and not is_gpr(get_src2(dispatch_stage.uop)) else
                    (others => '0');

    temp_rd_addr_a <= get_reg_idx(get_src1(dispatch_stage.uop));
    temp_rd_addr_b <= get_reg_idx(get_src2(dispatch_stage.uop));

    -- For high-byte source reads (AH/CH/DH/BH), shift bits [15:8] down to [7:0]
    -- The register file read address was already mapped to the parent GPR via get_phys_reg
    src1_raw <= x"0000" & seg_rd_sel when dispatch_is_stseg else  -- STSEG: segment selector
                cr_rd_data when dispatch_is_rdcr else             -- RDCR: control register
                dr_rd_data when dispatch_is_rddr else             -- RDDR: debug register
                x"000000" & rf_rd_resp.data_a(15 downto 8) when is_gpr(get_src1(dispatch_stage.uop)) and
                    is_high_byte_reg(get_src1(dispatch_stage.uop), dispatch_src1_size) else
                rf_rd_resp.data_a when is_gpr(get_src1(dispatch_stage.uop)) else
                temp_rd_data_a when is_temp(get_src1(dispatch_stage.uop)) else
                dispatch_imm when get_src1(dispatch_stage.uop) = REG_IMM else
                rf_eip_out when get_src1(dispatch_stage.uop) = REG_EIP else
                rf_eflags_out when get_src1(dispatch_stage.uop) = REG_EFLAGS else
                (others => '0');
    src2_raw <= x"000000" & rf_rd_resp.data_b(15 downto 8) when is_gpr(get_src2(dispatch_stage.uop)) and
                    is_high_byte_reg(get_src2(dispatch_stage.uop), dispatch_src2_size) else
                rf_rd_resp.data_b when is_gpr(get_src2(dispatch_stage.uop)) else
                temp_rd_data_b when is_temp(get_src2(dispatch_stage.uop)) else
                dispatch_imm when get_src2(dispatch_stage.uop) = REG_IMM else
                rf_eip_out when get_src2(dispatch_stage.uop) = REG_EIP else
                rf_eflags_out when get_src2(dispatch_stage.uop) = REG_EFLAGS else
                (others => '0');

    -- Old dest value for partial register writes.
    -- When src1 or src2 reads the same physical register as dst, reuse that read port.
    -- For high-byte sources (AH/CH/DH/BH), src_bypass has been shifted to [7:0] — use
    -- rf_rd_data directly to get the full 32-bit value for merge.
    -- For non-high-byte sources, src_bypass includes forwarding from exec/mem/wb stages.
    dispatch_dst_old_raw <=
        -- src1 matches physical dest
        rf_rd_resp.data_a when dispatch_src1_is_gpr = '1' and
                          get_phys_reg(get_src1(dispatch_stage.uop), dispatch_src1_size) = dispatch_dst_phys and
                          is_high_byte_reg(get_src1(dispatch_stage.uop), dispatch_src1_size) else
        src1_bypass  when dispatch_src1_is_gpr = '1' and
                          get_phys_reg(get_src1(dispatch_stage.uop), dispatch_src1_size) = dispatch_dst_phys else
        -- src2 matches physical dest
        rf_rd_resp.data_b when get_phys_reg(get_src2(dispatch_stage.uop), dispatch_src2_size) = dispatch_dst_phys and
                          is_high_byte_reg(get_src2(dispatch_stage.uop), dispatch_src2_size) else
        src2_bypass  when get_phys_reg(get_src2(dispatch_stage.uop), dispatch_src2_size) = dispatch_dst_phys else
        -- Neither source matches dest — use free read port
        rf_rd_resp.data_a when dispatch_src1_is_gpr = '0' else
        rf_rd_resp.data_b when not is_gpr(get_src2(dispatch_stage.uop)) else
        src1_bypass;  -- Fallback

    -- Stall when:
    -- 1. New memory op in execute and pending AXI transaction
    -- 2. Load in memory waiting for AXI read (arvalid asserted OR ar_pending for response)
    -- 3. Store in memory waiting for AXI write response
    -- 4. I/O in execute and pending I/O
    exec_hold <= '1' when
                  (exec_stage.valid = '1' and get_opcode(exec_stage.uop) = UOP_EXECUTOR and
                   (exec_done = '0' or exec_done_hold = '1'))
                  else '0';

    -- MFENCE/SFENCE: stall until write buffer drains
    fence_stall <= '1' when exec_stage.valid = '1' and
                            get_opcode(exec_stage.uop) = UOP_FENCE and
                            wb_empty = '0' else '0';
    wb_drain_req <= '1' when exec_stage.valid = '1' and
                             get_opcode(exec_stage.uop) = UOP_FENCE else '0';

    -- INVD: pulse cache flush when UOP_INVD passes through exec stage
    cache_flush_req <= '1' when exec_stage.valid = '1' and
                                get_opcode(exec_stage.uop) = UOP_INVD and
                                mem_stage_hold = '0' else '0';

    -- CLFLUSH: cache line invalidation pulse (first cycle only) + broadcast
    cache_inv_req <= '1' when exec_stage.valid = '1' and
                              get_opcode(exec_stage.uop) = UOP_CLFLUSH and
                              clflush_active = '0' else '0';
    cache_inv_addr <= exec_stage.addr;
    clflush_bcast_req <= '1' when exec_stage.valid = '1' and
                                  get_opcode(exec_stage.uop) = UOP_CLFLUSH else '0';
    clflush_bcast_addr <= exec_stage.addr;
    clflush_stall <= '1' when exec_stage.valid = '1' and
                              get_opcode(exec_stage.uop) = UOP_CLFLUSH and
                              clflush_bcast_ack = '0' else '0';

    mem_stage_hold <= '1' when
                      (exec_stage.valid = '1' and is_mem_uop(exec_stage.uop) and
                       (ar_pending = '1' or aw_pending = '1' or w_pending = '1')) or
                      (mem_stage.valid = '1' and is_load_uop(mem_stage.uop) and
                       (axi_m2s_i.arvalid = '1' or ar_pending = '1')) or
                      (mem_stage.valid = '1' and is_store_uop(mem_stage.uop) and
                       (aw_pending = '1' or w_pending = '1' or
                        axi_m2s_i.awvalid = '1' or axi_m2s_i.wvalid = '1')) or
                      (exec_stage.valid = '1' and is_io_uop(exec_stage.uop) and io_done = '0') or
                      (fence_stall = '1') or
                      (clflush_stall = '1') or
                      (exec_hold = '1') or
                      (mmu_pending = '1')  -- Stall during MMU translation
                      else '0';

    ---------------------------------------------------------------------------
    -- CLFLUSH broadcast tracking
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                clflush_active <= '0';
            elsif clflush_bcast_ack = '1' then
                clflush_active <= '0';
            elsif exec_stage.valid = '1' and get_opcode(exec_stage.uop) = UOP_CLFLUSH and
                  clflush_active = '0' then
                clflush_active <= '1';
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Executor µop issue tracking
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                exec_started <= '0';
                exec_issue_r <= '0';
            else
                exec_issue_r <= '0';
                if exec_stage.valid = '1' and get_opcode(exec_stage.uop) = UOP_EXECUTOR then
                    if exec_started = '0' and exec_fifo_empty = '0' then
                        exec_issue_r <= '1';
                        exec_started <= '1';
                        -- synthesis translate_off
                        report "UOP_EXECUTOR issue: pc=" & to_hstring(exec_stage.pc);
                        -- synthesis translate_on
                    end if;
                else
                    exec_started <= '0';
                end if;
            end if;
        end if;
    end process;

    -- Hold executor stall for one extra cycle after exec_done to let EFLAGS/EIP updates retire.
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or pipeline_flush = '1' then
                exec_done_hold <= '0';
            elsif exec_stage.valid = '1' and get_opcode(exec_stage.uop) = UOP_EXECUTOR then
                exec_done_hold <= exec_done;
            else
                exec_done_hold <= '0';
            end if;
        end if;
    end process;

    -- Assertions: executor issue only when payload is present and exec stage is UOP_EXECUTOR
    -- synthesis translate_off
    process(clk)
    begin
        if rising_edge(clk) then
            if exec_issue_r = '1' then
                assert exec_fifo_empty = '0'
                    report "UOP_EXECUTOR issue while exec FIFO empty" severity error;
                assert exec_stage.valid = '1' and get_opcode(exec_stage.uop) = UOP_EXECUTOR
                    report "UOP_EXECUTOR issue without UOP_EXECUTOR in exec stage" severity error;
            end if;
        end if;
    end process;
    -- synthesis translate_on

    ---------------------------------------------------------------------------
    -- Pre-compute shared intermediates (adj_delta, dec_ctr)
    ---------------------------------------------------------------------------
    precompute_proc : process(all)
    begin
        case op_size is
            when UOP_SIZE_8  => adj_delta_s <= to_unsigned(1, 32);
            when UOP_SIZE_16 => adj_delta_s <= to_unsigned(2, 32);
            when others      => adj_delta_s <= to_unsigned(4, 32);
        end case;
        dec_ctr_s <= unsigned(read_stage.src1_val) - 1;
    end process;

    ---------------------------------------------------------------------------
    -- Branch evaluation + ADJ dual computation + branch target
    ---------------------------------------------------------------------------
    branch_eval_proc : process(all)
        variable opcode : std_logic_vector(7 downto 0);
        variable next_pc : unsigned(31 downto 0);
        variable branch_taken_v : std_logic;
        variable loop_cond_ok : std_logic;
        variable zf : std_logic;
        variable disp_val : unsigned(31 downto 0);
        variable disp_signed : signed(31 downto 0);
        variable adj_dual_v : std_logic;
        variable adj_secondary_raw : word_t;
        variable adj_secondary_mask : std_logic_vector(3 downto 0);
        variable df : std_logic;
    begin
        opcode := get_opcode(read_stage.uop);
        zf := rf_eflags_out(FLAG_ZF);
        df := rf_eflags_out(FLAG_DF);
        next_pc := unsigned(read_stage.pc) + resize(read_stage.instr_len, 32);
        branch_taken_v := '0';
        loop_cond_ok := '1';
        disp_val := unsigned(read_stage.src1_val);

        case opcode is
            when UOP_BR =>
                branch_taken_v := '1';
            when UOP_BRI =>
                branch_taken_v := '1';
            when UOP_CALL | UOP_CALLI | UOP_RET =>
                branch_taken_v := '1';
            when UOP_BRCC =>
                if eval_condition(get_branch_cond(read_stage.uop), rf_eflags_out) then
                    branch_taken_v := '1';
                end if;
            when UOP_BRCXZ =>
                -- Counter size depends on op_size: CX (16-bit) or ECX (32-bit)
                if op_size = UOP_SIZE_16 then
                    if read_stage.src1_val(15 downto 0) = x"0000" then
                        branch_taken_v := '1';
                    end if;
                else
                    if read_stage.src1_val = x"00000000" then
                        branch_taken_v := '1';
                    end if;
                end if;
            when UOP_LOOP =>
                if read_stage.uop(UOP_CTRL_LO + UOP_CTRL_LOOP_ZF) = '1' then
                    loop_cond_ok := '1' when eval_condition(get_branch_cond(read_stage.uop), rf_eflags_out) else '0';
                    if read_stage.uop(UOP_CTRL_LO + UOP_CTRL_LOOP_NE) = '1' then
                        loop_cond_ok := not loop_cond_ok;
                    end if;
                end if;
                -- Counter size depends on op_size: CX (16-bit) or ECX (32-bit)
                if op_size = UOP_SIZE_16 then
                    if dec_ctr_s(15 downto 0) /= x"0000" and loop_cond_ok = '1' then
                        branch_taken_v := '1';
                    end if;
                else
                    if dec_ctr_s /= 0 and loop_cond_ok = '1' then
                        branch_taken_v := '1';
                    end if;
                end if;
            when others =>
                branch_taken_v := '0';
        end case;

        if opcode = UOP_LOOP or opcode = UOP_BRCXZ then
            disp_val := unsigned(read_stage.src2_val);
        end if;
        disp_signed := signed(disp_val);

        adj_dual_v := '1' when opcode = UOP_ADJ and
                             get_control(read_stage.uop)(UOP_CTRL_LO + UOP_CTRL_ADJ_SI) = '1' and
                             get_control(read_stage.uop)(UOP_CTRL_LO + UOP_CTRL_ADJ_DI) = '1'
                      else '0';
        if adj_dual_v = '1' then
            if df = '1' or read_stage.uop(UOP_CTRL_LO + UOP_CTRL_ADJ_DEC) = '1' then
                adj_secondary_raw := std_logic_vector(unsigned(read_stage.src2_val) - adj_delta_s);
            else
                adj_secondary_raw := std_logic_vector(unsigned(read_stage.src2_val) + adj_delta_s);
            end if;
            if get_control(read_stage.uop)(UOP_CTRL_LO + UOP_CTRL_ADDR16) = '1' then
                adj_secondary_mask := "0011";
            else
                adj_secondary_mask := "1111";
            end if;
            adj_secondary_i <= apply_write_mask(read_stage.src2_val, adj_secondary_raw, adj_secondary_mask);
        else
            adj_secondary_i <= (others => '0');
        end if;
        adj_dual_i <= adj_dual_v;

        if branch_taken_v = '1' then
            case opcode is
                when UOP_BRCC | UOP_BR | UOP_LOOP | UOP_BRCXZ =>
                    -- PC-relative branches: target = next_pc + displacement
                    -- BR/BRCC: displacement in src1
                    -- LOOP/BRCXZ: displacement in src2 (set in disp_val above)
                    branch_target_i <= std_logic_vector(signed(std_logic_vector(next_pc)) + disp_signed);
                when others =>
                    -- BRI, CALL, CALLI, RET use absolute target in src1
                    branch_target_i <= read_stage.src1_val;
            end case;
        else
            branch_target_i <= alu_resp.result;
        end if;
        branch_taken_i <= branch_taken_v;
    end process;

    ---------------------------------------------------------------------------
    -- Migrated instruction result computation (BT, FLAG_OP, MOVZx, etc.)
    ---------------------------------------------------------------------------
    migrated_op_proc : process(all)
        variable opcode : std_logic_vector(7 downto 0);
    begin
        opcode := get_opcode(read_stage.uop);

        -- Bit Test (BT/BTS/BTR/BTC): test bit at position src2 in src1
        -- src1 = value to test/modify, src2 = bit offset
        -- bit position is masked to operand size (31 for dword, 15 for word, 7 for byte)
        case op_size is
            when UOP_SIZE_8  => bt_bit_pos <= safe_to_nat(unsigned(read_stage.src2_val(2 downto 0)));
            when UOP_SIZE_16 => bt_bit_pos <= safe_to_nat(unsigned(read_stage.src2_val(3 downto 0)));
            when others      => bt_bit_pos <= safe_to_nat(unsigned(read_stage.src2_val(4 downto 0)));
        end case;
        bt_cf_out <= read_stage.src1_val(bt_bit_pos);
        is_bt_uop <= opcode = UOP_BT or opcode = UOP_BTS or opcode = UOP_BTR or opcode = UOP_BTC;

        -- Migrated instruction result computation
        is_migrated_uop <= false;
        migrated_result_i <= (others => '0');
        case opcode is
            when UOP_FLAG_OP =>
                is_migrated_uop <= true;
                case read_stage_imm(7 downto 0) is
                    when OPCODE_CMC => migrated_result_i <= read_stage.src1_val xor EFLAGS_CF_MASK;
                    when OPCODE_CLC => migrated_result_i <= read_stage.src1_val and (not EFLAGS_CF_MASK);
                    when OPCODE_STC => migrated_result_i <= read_stage.src1_val or EFLAGS_CF_MASK;
                    when OPCODE_CLI => migrated_result_i <= read_stage.src1_val and (not EFLAGS_IF_MASK);
                    when OPCODE_STI => migrated_result_i <= read_stage.src1_val or EFLAGS_IF_MASK;
                    when OPCODE_CLD => migrated_result_i <= read_stage.src1_val and (not EFLAGS_DF_MASK);
                    when OPCODE_STD => migrated_result_i <= read_stage.src1_val or EFLAGS_DF_MASK;
                    when others     => migrated_result_i <= read_stage.src1_val;
                end case;
            when UOP_SAHF =>
                is_migrated_uop <= true;
                migrated_result_i <= read_stage.src2_val;
                migrated_result_i(FLAG_CF) <= read_stage.src1_val(8);
                migrated_result_i(FLAG_PF) <= read_stage.src1_val(10);
                migrated_result_i(FLAG_AF) <= read_stage.src1_val(12);
                migrated_result_i(FLAG_ZF) <= read_stage.src1_val(14);
                migrated_result_i(FLAG_SF) <= read_stage.src1_val(15);
            when UOP_LAHF =>
                is_migrated_uop <= true;
                migrated_result_i <= read_stage.src1_val(31 downto 16) &
                                     read_stage.src2_val(FLAG_SF) &
                                     read_stage.src2_val(FLAG_ZF) &
                                     '0' &
                                     read_stage.src2_val(FLAG_AF) &
                                     '0' &
                                     read_stage.src2_val(FLAG_PF) &
                                     '1' &
                                     read_stage.src2_val(FLAG_CF) &
                                     read_stage.src1_val(7 downto 0);
            when UOP_SALC =>
                is_migrated_uop <= true;
                if read_stage.src2_val(FLAG_CF) = '1' then
                    migrated_result_i <= read_stage.src1_val(31 downto 8) & x"FF";
                else
                    migrated_result_i <= read_stage.src1_val(31 downto 8) & x"00";
                end if;
            when UOP_CBW =>
                -- CBW/CWDE: sign-extend based on operand size
                is_migrated_uop <= true;
                case op_size is
                    when UOP_SIZE_16 =>
                        -- CBW: sign-extend AL -> AX, preserve upper 16 bits
                        if read_stage.src1_val(7) = '1' then
                            migrated_result_i <= read_stage.src1_val(31 downto 16) &
                                                 x"FF" & read_stage.src1_val(7 downto 0);
                        else
                            migrated_result_i <= read_stage.src1_val(31 downto 16) &
                                                 x"00" & read_stage.src1_val(7 downto 0);
                        end if;
                    when others =>
                        -- CWDE: sign-extend AX -> EAX
                        if read_stage.src1_val(15) = '1' then
                            migrated_result_i <= x"FFFF" & read_stage.src1_val(15 downto 0);
                        else
                            migrated_result_i <= x"0000" & read_stage.src1_val(15 downto 0);
                        end if;
                end case;
            when UOP_CWD =>
                -- CWD/CDQ: produce sign-extension for EDX
                is_migrated_uop <= true;
                case op_size is
                    when UOP_SIZE_16 =>
                        -- CWD: DX = sign(AX), preserve upper EDX
                        if read_stage.src1_val(15) = '1' then
                            migrated_result_i <= read_stage.src2_val(31 downto 16) & x"FFFF";
                        else
                            migrated_result_i <= read_stage.src2_val(31 downto 16) & x"0000";
                        end if;
                    when others =>
                        -- CDQ: EDX = sign(EAX)
                        if read_stage.src1_val(31) = '1' then
                            migrated_result_i <= x"FFFFFFFF";
                        else
                            migrated_result_i <= x"00000000";
                        end if;
                end case;
            when UOP_SETCC =>
                -- SETcc: evaluate condition -> 0 or 1
                -- src2 = EFLAGS, condition in ctrl field
                is_migrated_uop <= true;
                if eval_condition(get_branch_cond(read_stage.uop), read_stage.src2_val) then
                    migrated_result_i <= x"00000001";
                else
                    migrated_result_i <= x"00000000";
                end if;
            when UOP_CMOV =>
                -- CMOVcc: conditional move
                -- src1 = dst register (returned if condition NOT met)
                -- src2 = source register or T1 (returned if condition met)
                -- EFLAGS read via rf_eflags_out (hazard-safe: eflags_hazard stalls dispatch)
                is_migrated_uop <= true;
                if eval_condition(get_branch_cond(read_stage.uop), rf_eflags_out) then
                    migrated_result_i <= read_stage.src2_val;
                else
                    migrated_result_i <= read_stage.src1_val;
                end if;
            when UOP_MOVZX =>
                -- MOVZX: zero-extend byte or word to dword
                -- ctrl(0) = src_is_high_byte, ctrl(1) = word source
                is_migrated_uop <= true;
                if get_control(read_stage.uop)(UOP_CTRL_LO + 1) = '1' then
                    migrated_result_i <= x"0000" & read_stage.src1_val(15 downto 0);
                elsif get_control(read_stage.uop)(UOP_CTRL_LO) = '1' then
                    migrated_result_i <= x"000000" & read_stage.src1_val(15 downto 8);
                else
                    migrated_result_i <= x"000000" & read_stage.src1_val(7 downto 0);
                end if;
            when UOP_MOVSX =>
                -- MOVSX: sign-extend byte or word to dword
                -- ctrl(0) = src_is_high_byte, ctrl(1) = word source
                is_migrated_uop <= true;
                if get_control(read_stage.uop)(UOP_CTRL_LO + 1) = '1' then
                    if read_stage.src1_val(15) = '1' then
                        migrated_result_i <= x"FFFF" & read_stage.src1_val(15 downto 0);
                    else
                        migrated_result_i <= x"0000" & read_stage.src1_val(15 downto 0);
                    end if;
                elsif get_control(read_stage.uop)(UOP_CTRL_LO) = '1' then
                    if read_stage.src1_val(15) = '1' then
                        migrated_result_i <= x"FFFFFF" & read_stage.src1_val(15 downto 8);
                    else
                        migrated_result_i <= x"000000" & read_stage.src1_val(15 downto 8);
                    end if;
                else
                    if read_stage.src1_val(7) = '1' then
                        migrated_result_i <= x"FFFFFF" & read_stage.src1_val(7 downto 0);
                    else
                        migrated_result_i <= x"000000" & read_stage.src1_val(7 downto 0);
                    end if;
                end if;
            when UOP_LOOP =>
                is_migrated_uop <= true;
                migrated_result_i <= std_logic_vector(dec_ctr_s);
            when UOP_ADJ =>
                is_migrated_uop <= true;
                if rf_eflags_out(FLAG_DF) = '1' or read_stage.uop(UOP_CTRL_LO + UOP_CTRL_ADJ_DEC) = '1' then
                    migrated_result_i <= std_logic_vector(unsigned(read_stage.src1_val) - adj_delta_s);
                else
                    migrated_result_i <= std_logic_vector(unsigned(read_stage.src1_val) + adj_delta_s);
                end if;
                -- synthesis translate_off
                report "PIPE_DBG: UOP_ADJ src1=" & to_hstring(read_stage.src1_val) &
                       " delta=" & integer'image(to_integer(adj_delta_s)) &
                       " df=" & std_logic'image(rf_eflags_out(FLAG_DF)) &
                       " dst=" & to_hstring(get_dst(read_stage.uop)) &
                       " result=" & to_hstring(std_logic_vector(unsigned(read_stage.src1_val) + adj_delta_s));
                -- synthesis translate_on
            when UOP_BT | UOP_BTS | UOP_BTR | UOP_BTC =>
                is_migrated_uop <= true;
                case opcode is
                    when UOP_BT  => migrated_result_i <= read_stage.src1_val;
                    when UOP_BTS =>
                        migrated_result_i <= read_stage.src1_val or std_logic_vector(shift_left(to_unsigned(1, 32), bt_bit_pos));
                    when UOP_BTR =>
                        migrated_result_i <= read_stage.src1_val and not std_logic_vector(shift_left(to_unsigned(1, 32), bt_bit_pos));
                    when UOP_BTC =>
                        migrated_result_i <= read_stage.src1_val xor std_logic_vector(shift_left(to_unsigned(1, 32), bt_bit_pos));
                    when others =>
                        migrated_result_i <= read_stage.src1_val;
                end case;
            when UOP_PUSHADJ =>
                is_migrated_uop <= true;
                migrated_result_i <= std_logic_vector(unsigned(read_stage.src1_val) - adj_delta_s);
            when UOP_POPADJ =>
                is_migrated_uop <= true;
                migrated_result_i <= std_logic_vector(unsigned(read_stage.src1_val) + adj_delta_s);
            when UOP_RDTSC =>
                is_migrated_uop <= true;
                migrated_result_i <= tsc_in(31 downto 0);
            when UOP_RDPMC =>
                is_migrated_uop <= true;
                -- src1 = ECX selects counter
                if read_stage.src1_val = x"00000000" then
                    migrated_result_i <= pmc0_in(31 downto 0);
                else
                    migrated_result_i <= pmc1_in(31 downto 0);
                end if;
            when UOP_BCD =>
                is_migrated_uop <= true;
                migrated_result_i <= bcd_result_i;  -- from bcd_proc
            when others =>
                null;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- BCD arithmetic (DAA, DAS, AAA, AAS, AAM, AAD)
    ---------------------------------------------------------------------------
    bcd_proc : process(all)
        variable opcode : std_logic_vector(7 downto 0);
        variable bcd_al_v      : unsigned(7 downto 0);
        variable bcd_ah_v      : unsigned(7 downto 0);
        variable bcd_ax_v      : unsigned(15 downto 0);
        variable bcd_old_al_v  : unsigned(7 downto 0);
        variable bcd_old_cf_v  : std_logic;
        variable bcd_old_af_v  : std_logic;
        variable bcd_new_cf_v  : std_logic;
        variable bcd_new_af_v  : std_logic;
        variable bcd_imm8_v    : unsigned(7 downto 0);
        variable bcd_temp_v    : unsigned(15 downto 0);
        variable bcd_result_al : unsigned(7 downto 0);
        variable bcd_result_ah : unsigned(7 downto 0);
        variable bcd_subop_v   : std_logic_vector(2 downto 0);
        variable bcd_flags_v   : word_t;
    begin
        opcode := get_opcode(read_stage.uop);
        is_bcd_uop <= false;
        bcd_flags_i <= (others => '0');
        bcd_result_i <= (others => '0');

        if opcode = UOP_BCD then
            is_bcd_uop <= true;
            bcd_al_v := unsigned(read_stage.src1_val(7 downto 0));
            bcd_ah_v := unsigned(read_stage.src1_val(15 downto 8));
            bcd_ax_v := unsigned(read_stage.src1_val(15 downto 0));
            bcd_old_cf_v := rf_eflags_out(FLAG_CF);
            bcd_old_af_v := rf_eflags_out(FLAG_AF);
            bcd_imm8_v := unsigned(read_stage.src2_val(7 downto 0));
            bcd_new_cf_v := '0';
            bcd_new_af_v := '0';
            bcd_result_al := bcd_al_v;
            bcd_result_ah := bcd_ah_v;
            bcd_subop_v := get_control(read_stage.uop)(UOP_CTRL_LO + 2 downto UOP_CTRL_LO);
            case bcd_subop_v is
                when BCD_OP_DAA =>
                    bcd_old_al_v := bcd_al_v;
                    if (bcd_al_v(3 downto 0) > 9) or (bcd_old_af_v = '1') then
                        bcd_result_al := bcd_al_v + 6;
                        bcd_new_af_v := '1';
                    end if;
                    if (bcd_old_al_v > x"99") or (bcd_old_cf_v = '1') then
                        bcd_result_al := bcd_result_al + 16#60#;
                        bcd_new_cf_v := '1';
                    end if;
                when BCD_OP_DAS =>
                    bcd_old_al_v := bcd_al_v;
                    if (bcd_al_v(3 downto 0) > 9) or (bcd_old_af_v = '1') then
                        bcd_result_al := bcd_al_v - 6;
                        bcd_new_af_v := '1';
                    end if;
                    if (bcd_old_al_v > x"99") or (bcd_old_cf_v = '1') then
                        bcd_result_al := bcd_result_al - 16#60#;
                        bcd_new_cf_v := '1';
                    end if;
                when BCD_OP_AAA =>
                    if (bcd_al_v(3 downto 0) > 9) or (bcd_old_af_v = '1') then
                        bcd_temp_v := bcd_ax_v + 16#106#;
                        bcd_result_al := bcd_temp_v(7 downto 0) and x"0F";
                        bcd_result_ah := bcd_temp_v(15 downto 8);
                        bcd_new_af_v := '1';
                        bcd_new_cf_v := '1';
                    else
                        bcd_result_al := bcd_al_v and x"0F";
                    end if;
                when BCD_OP_AAS =>
                    if (bcd_al_v(3 downto 0) > 9) or (bcd_old_af_v = '1') then
                        bcd_temp_v := bcd_ax_v - 16#106#;
                        bcd_result_al := bcd_temp_v(7 downto 0) and x"0F";
                        bcd_result_ah := bcd_temp_v(15 downto 8);
                        bcd_new_af_v := '1';
                        bcd_new_cf_v := '1';
                    else
                        bcd_result_al := bcd_al_v and x"0F";
                    end if;
                when BCD_OP_AAM =>
                    if bcd_imm8_v /= 0 then
                        bcd_result_ah := bcd_al_v / bcd_imm8_v;
                        bcd_result_al := bcd_al_v mod bcd_imm8_v;
                    end if;
                when BCD_OP_AAD =>
                    bcd_temp_v := (bcd_ah_v * bcd_imm8_v) + bcd_al_v;
                    bcd_result_al := bcd_temp_v(7 downto 0);
                    bcd_result_ah := x"00";
                when others =>
                    null;
            end case;
            -- Result: preserve upper 16 bits, write AH:AL
            -- meta_size controls partial-write mask at writeback
            bcd_result_i <= read_stage.src1_val(31 downto 16) &
                             std_logic_vector(bcd_result_ah) &
                             std_logic_vector(bcd_result_al);
            -- Build BCD flags: start from current EFLAGS, update CF/PF/AF/ZF/SF
            bcd_flags_v := rf_eflags_out;
            bcd_flags_v(FLAG_CF) := bcd_new_cf_v;
            bcd_flags_v(FLAG_PF) := parity(std_logic_vector(bcd_result_al));
            bcd_flags_v(FLAG_AF) := bcd_new_af_v;
            if bcd_result_al = 0 then
                bcd_flags_v(FLAG_ZF) := '1';
            else
                bcd_flags_v(FLAG_ZF) := '0';
            end if;
            bcd_flags_v(FLAG_SF) := bcd_result_al(7);
            bcd_flags_i <= bcd_flags_v;
        end if;
    end process;

    process(clk)
        variable next_flags : word_t;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dispatch_stage <= DISPATCH_READ_RESET;
                read_stage <= READ_EXECUTE_RESET;
                exec_stage <= EXECUTE_MEMORY_RESET;
                mem_stage <= MEMORY_WRITEBACK_RESET;
                wb_stage <= MEMORY_WRITEBACK_RESET;
            else

                if dispatch_accept = '1' and mem_stage_hold = '0' then
                    dispatch_stage.valid <= '1';
                    dispatch_stage.uop <= uop_q_data;
                    dispatch_stage.pc <= uop_q_pc;
                    dispatch_stage.instr_len <= uop_q_len;
                    -- Capture effective address for FPU memory ops
                    if is_fpu_uop(uop_q_data) then
                        fpu_eff_addr <= uop_q_addr;
                    end if;
                    -- Capture effective address for LD/ST with UOP_CTRL_USE_EFFADDR
                    -- (GROUP1 memory ops use this to avoid AGU displacement bug)
                    -- Note: get_control returns (12 downto 5), so add UOP_CTRL_LO to access bit
                    if (get_opcode(uop_q_data) = UOP_LD or get_opcode(uop_q_data) = UOP_ST) and
                       get_control(uop_q_data)(UOP_CTRL_LO + UOP_CTRL_USE_EFFADDR) = '1' then
                        mem_eff_addr <= uop_q_addr;
                        use_mem_eff_addr <= '1';
                    else
                        use_mem_eff_addr <= '0';
                    end if;
                    -- Compute write mask for incoming uop
                    -- 8-bit MUL/DIV pack result into AX (AL=quot/prod_lo, AH=rem/prod_hi),
                    -- so they need a word-width write mask despite 8-bit operand size
                    if is_muldiv_uop(uop_q_data) and
                       get_meta(uop_q_data)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) = UOP_SIZE_8 then
                        dispatch_stage.dst_write_mask <= "0011";  -- Word: write AX
                    -- UOP_ADJ/PUSHADJ/POPADJ: meta size encodes delta (1/2/4), NOT register width.
                    -- Write mask must be address-width, not data-width.
                    -- ADDR16: 16-bit address mode → write mask "0011"
                    -- Otherwise: 32-bit address mode → write mask "1111"
                    elsif is_adj_opcode(uop_q_data) then
                        if get_control(uop_q_data)(UOP_CTRL_LO + UOP_CTRL_ADDR16) = '1' then
                            dispatch_stage.dst_write_mask <= "0011";  -- 16-bit write mask
                        else
                            dispatch_stage.dst_write_mask <= "1111";  -- 32-bit write mask
                        end if;
                    else
                        dispatch_stage.dst_write_mask <= compute_write_mask(
                            get_meta(uop_q_data)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO),
                            is_high_byte_reg(get_dst(uop_q_data),
                                            get_meta(uop_q_data)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO))
                        );
                    end if;
                elsif pipeline_flush = '1' then
                    dispatch_stage.valid <= '0';
                elsif stall_dispatch = '0' and mem_stage_hold = '0' and fpu_stall = '0' and
                      exec_barrier = '0' then
                    -- Stage propagation happening but no new dispatch - clear dispatch_stage
                    -- This prevents the same µop from being in multiple stages
                    dispatch_stage.valid <= '0';
                end if;

                if stall_dispatch = '0' and mem_stage_hold = '0' and fpu_stall = '0' then
                    if exec_barrier = '1' then
                        -- Insert a bubble behind UOP_EXECUTOR so flags update before dependent uops read.
                        read_stage.valid <= '0';
                    else
                        read_stage.valid <= dispatch_stage.valid;
                        read_stage.uop <= dispatch_stage.uop;
                        read_stage.pc <= dispatch_stage.pc;
                        read_stage.instr_len <= dispatch_stage.instr_len;
                        read_stage.src1_val <= src1_bypass;
                        read_stage.src2_val <= src2_bypass;
                        read_stage.div_hi_val <= rf_rd_resp.dbg_edx when is_div_uop(dispatch_stage.uop) else
                                               rf_rd_resp.dbg_eax when is_cmpxchg_uop(dispatch_stage.uop) else
                                               (others => '0');
                        read_stage.dst_write_mask <= dispatch_stage.dst_write_mask;
                        read_stage.dst_old_val <= dispatch_dst_old_raw;
                        -- Capture ECX for SHLD/SHRD CL via direct read port
                        read_stage_ecx <= rf_rd_resp.dbg_ecx when dispatch_is_shld_shrd_cl else
                                         (others => '0');
                    end if;
                elsif pipeline_flush = '1' then
                    read_stage.valid <= '0';
                elsif mem_stage_hold = '0' and fpu_stall = '0' then
                    -- Stalled but not holding: read stage advances to exec, insert bubble
                    read_stage.valid <= '0';
                end if;

                if pipeline_flush = '1' then
                    exec_stage.valid <= '0';
                elsif mem_stage_hold = '0' and fpu_stall = '0' then
                    exec_stage.valid <= read_stage.valid;
                    exec_stage.uop <= read_stage.uop;
                    exec_stage.pc <= read_stage.pc;
                    exec_stage.instr_len <= read_stage.instr_len;
                    if is_migrated_uop then
                        exec_stage.result <= migrated_result_i;
                    elsif is_cmpxchg_uop(read_stage.uop) then
                        -- CMPXCHG: SUB(dest, EAX) sets flags; ZF determines result
                        -- alu_zf_out = '1': equal → result = src2 (modrm_reg), write src to dest
                        -- alu_zf_out = '0': not equal → result = src1 (old dest), keep dest
                        -- synthesis translate_off
                        report "PIPE_CMPXCHG: src1(dest)=" & to_hstring(read_stage.src1_val) &
                               " src2(src)=" & to_hstring(read_stage.src2_val) &
                               " div_hi(EAX)=" & to_hstring(read_stage.div_hi_val) &
                               " alu_a=" & to_hstring(alu_req.a) &
                               " alu_b=" & to_hstring(alu_req.b) &
                               " alu_result=" & to_hstring(alu_resp.result) &
                               " zf=" & std_logic'image(alu_resp.zf) &
                               " pf=" & std_logic'image(alu_resp.pf) &
                               " dst=" & to_hstring("000" & get_dst(read_stage.uop));
                        -- synthesis translate_on
                        if alu_resp.zf = '1' then
                            exec_stage.result <= read_stage.src2_val;
                        else
                            exec_stage.result <= read_stage.src1_val;
                        end if;
                    else
                        -- Apply 16-bit address masking for ADDR16 control bit
                        if get_control(read_stage.uop)(UOP_CTRL_LO + UOP_CTRL_ADDR16) = '1' then
                            exec_stage.result <= x"0000" & alu_resp.result(15 downto 0);
                        else
                            exec_stage.result <= alu_resp.result;
                        end if;
                    end if;
                    -- CMPXCHG result_hi = new EAX: equal→EAX(unchanged), not equal→src1(dest)
                    -- For 8/16-bit, merge with old EAX to preserve upper bits (rf_wr2 has no mask)
                    if adj_dual_i = '1' then
                        exec_stage.result_hi <= adj_secondary_i;
                    elsif is_cmpxchg_uop(read_stage.uop) then
                        if alu_resp.zf = '1' then
                            exec_stage.result_hi <= read_stage.div_hi_val;  -- EAX unchanged
                        else
                            exec_stage.result_hi <= apply_write_mask(
                                read_stage.div_hi_val,   -- old EAX
                                read_stage.src1_val,     -- dest value → AL/AX/EAX
                                compute_write_mask(op_size, false));
                        end if;
                    elsif get_opcode(read_stage.uop) = UOP_RDTSC then
                        exec_stage.result_hi <= tsc_in(63 downto 32);
                    elsif get_opcode(read_stage.uop) = UOP_RDPMC then
                        if read_stage.src1_val = x"00000000" then
                            exec_stage.result_hi <= x"000000" & pmc0_in(39 downto 32);
                        else
                            exec_stage.result_hi <= x"000000" & pmc1_in(39 downto 32);
                        end if;
                    else
                        exec_stage.result_hi <= alu_resp.result_hi;
                    end if;
                    if is_control_uop(read_stage.uop) then
                        exec_stage.addr <= branch_target_i;
                    elsif (get_opcode(read_stage.uop) = UOP_LD or get_opcode(read_stage.uop) = UOP_ST) and
                          get_control(read_stage.uop)(UOP_CTRL_LO + UOP_CTRL_USE_EFFADDR) = '1' then
                        -- Use captured effective address for GROUP1 memory ops
                        exec_stage.addr <= mem_eff_addr;
                        -- synthesis translate_off
                        report "PIPE: LD/ST using captured eff_addr=" & to_hstring(mem_eff_addr);
                        -- synthesis translate_on
                    elsif (get_opcode(read_stage.uop) = UOP_LD or get_opcode(read_stage.uop) = UOP_ST or
                          get_opcode(read_stage.uop) = UOP_CLFLUSH) then
                        -- LD/ST/CLFLUSH with address in src1 (T0 from AGU): use src1_val directly.
                        -- Cannot use alu_resp.result because ALU masks operands by op_size,
                        -- which truncates the 32-bit address for byte/word memory ops.
                        if get_control(read_stage.uop)(UOP_CTRL_LO + UOP_CTRL_ADDR16) = '1' then
                            exec_stage.addr <= x"0000" & read_stage.src1_val(15 downto 0);
                        else
                            exec_stage.addr <= read_stage.src1_val;
                        end if;
                    elsif get_control(read_stage.uop)(UOP_CTRL_LO + UOP_CTRL_ADDR16) = '1' then
                        -- 16-bit address masking
                        exec_stage.addr <= x"0000" & alu_resp.result(15 downto 0);
                    else
                        exec_stage.addr <= alu_resp.result;
                    end if;
                    -- STFLAGS uses EFLAGS as store data; others use src2
                    -- PUSHFD (32-bit): mask VM (bit 17) and RF (bit 16) per Intel SDM
                    -- PUSHF (16-bit): only lower 16 bits stored, VM/RF in upper bits irrelevant
                    if get_opcode(read_stage.uop) = UOP_STFLAGS then
                        if op_size = UOP_SIZE_16 then
                            exec_stage.store_val <= rf_eflags_out;
                        else
                            exec_stage.store_val <= rf_eflags_out and x"00FCFFFF";
                        end if;
                    else
                        exec_stage.store_val <= read_stage.src2_val;
                        -- synthesis translate_off
                        if get_opcode(read_stage.uop) = UOP_ST then
                            report "PIPE_DBG: ST read->exec, capturing store_val=" & to_hstring(read_stage.src2_val);
                        end if;
                        -- synthesis translate_on
                    end if;
                    -- synthesis translate_off
                    if get_opcode(read_stage.uop) = UOP_ADD or get_opcode(read_stage.uop) = UOP_SUB then
                        report "PIPE_DBG: ALU read->exec, opcode=" & to_hstring(get_opcode(read_stage.uop)) &
                               " dst=" & to_hstring("000" & get_dst(read_stage.uop)) &
                               " src1=" & to_hstring(read_stage.src1_val) &
                               " src2=" & to_hstring(read_stage.src2_val) &
                               " result=" & to_hstring(alu_resp.result);
                    end if;
                    -- synthesis translate_on
                    exec_stage.branch_taken <= branch_taken_i;
                    exec_stage.dst_write_mask <= read_stage.dst_write_mask;
                    exec_stage.dst_old_val <= read_stage.dst_old_val;
                    -- synthesis translate_off
                    if get_opcode(read_stage.uop) = UOP_BRCC then
                        report "DBG_EXEC: BRCC taken=" & std_logic'image(branch_taken_i) &
                               " target=" & to_hstring(branch_target_i) &
                               " pc=" & to_hstring(read_stage.pc) &
                               " eflags=" & to_hstring(rf_eflags_out) &
                               " cond=" & to_hstring(get_branch_cond(read_stage.uop));
                    end if;
                    -- synthesis translate_on
                end if;

                next_flags := rf_eflags_out;
                -- BCD overrides all flags from pipeline computation
                if is_bcd_uop then
                    next_flags := bcd_flags_i;
                -- BT family only affects CF, not other flags
                elsif is_bt_uop then
                    next_flags(FLAG_CF) := bt_cf_out;
                else
                    next_flags(FLAG_CF) := alu_resp.cf;
                    next_flags(FLAG_ZF) := alu_resp.zf;
                    next_flags(FLAG_SF) := alu_resp.sf;
                    next_flags(FLAG_OF) := alu_resp.of_flag;
                    next_flags(FLAG_PF) := alu_resp.pf;
                    next_flags(FLAG_AF) := alu_resp.af;
                end if;
                exec_stage.flags_out <= next_flags;

                if external_flush = '1' then
                    mem_stage.valid <= '0';
                elsif mem_stage_hold = '0' then
                    mem_stage.valid <= exec_stage.valid;
                    mem_stage.uop <= exec_stage.uop;
                    mem_stage.pc <= exec_stage.pc;
                    mem_stage.instr_len <= exec_stage.instr_len;
                    mem_stage.result <= exec_stage.result;
                    mem_stage.result_hi <= exec_stage.result_hi;
                    mem_stage.addr <= exec_stage.addr;
                    mem_stage.flags_out <= exec_stage.flags_out;
                    mem_stage.branch_taken <= exec_stage.branch_taken;
                    mem_stage.dst_write_mask <= exec_stage.dst_write_mask;
                    mem_stage.dst_old_val <= exec_stage.dst_old_val;
                end if;

                if external_flush = '1' then
                    wb_stage.valid <= '0';
                elsif mem_stage_hold = '0' then
                    wb_stage <= mem_stage;
                    -- Override result for loads and I/O reads
                    if get_opcode(mem_stage.uop) = UOP_LD or get_opcode(mem_stage.uop) = UOP_LDFLAGS then
                        wb_stage.result <= mem_resp_hold;
                    elsif get_opcode(mem_stage.uop) = UOP_IN then
                        wb_stage.result <= io_data_hold;
                    end if;
                end if;
            end if;
        end if;
    end process;

    process(all)
        variable opcode : std_logic_vector(7 downto 0);
    begin
        alu_req <= ALU_REQ_RESET;
        opcode := get_opcode(read_stage.uop);
        case opcode is
            when UOP_ADD      => alu_req.op <= ALU_ADD;
            when UOP_ADC      => alu_req.op <= ALU_ADC;
            when UOP_SUB      => alu_req.op <= ALU_SUB;
            when UOP_SBB      => alu_req.op <= ALU_SBB;
            when UOP_AND      => alu_req.op <= ALU_AND;
            when UOP_OR       => alu_req.op <= ALU_OR;
            when UOP_XOR      => alu_req.op <= ALU_XOR;
            when UOP_CMP      => alu_req.op <= ALU_CMP;
            when UOP_TEST     => alu_req.op <= ALU_TEST;
            when UOP_NOT      => alu_req.op <= ALU_NOT;
            when UOP_NEG      => alu_req.op <= ALU_NEG;
            when UOP_INC      => alu_req.op <= ALU_INC;
            when UOP_DEC      => alu_req.op <= ALU_DEC;
            when UOP_SHL      => alu_req.op <= ALU_SHL;
            when UOP_SHR      => alu_req.op <= ALU_SHR;
            when UOP_SAR      => alu_req.op <= ALU_SAR;
            when UOP_ROL      => alu_req.op <= ALU_ROL;
            when UOP_ROR      => alu_req.op <= ALU_ROR;
            when UOP_RCL      => alu_req.op <= ALU_RCL;
            when UOP_RCR      => alu_req.op <= ALU_RCR;
            when UOP_SHLD     => alu_req.op <= ALU_SHLD;
            when UOP_SHRD     => alu_req.op <= ALU_SHRD;
            when UOP_MUL      => alu_req.op <= ALU_MUL;
            when UOP_IMUL     => alu_req.op <= ALU_IMUL;
            when UOP_IMUL2    => alu_req.op <= ALU_IMUL;  -- 2-operand uses same ALU op
            when UOP_DIV      => alu_req.op <= ALU_DIV;
            when UOP_IDIV     => alu_req.op <= ALU_IDIV;
            when UOP_BSF      => alu_req.op <= ALU_BSF;
            when UOP_BSR      => alu_req.op <= ALU_BSR;
            when UOP_BSWAP    => alu_req.op <= ALU_BSWAP;
            when UOP_CMPXCHG  => alu_req.op <= ALU_SUB;  -- CMP(dest, accum) = SUB for flags
            when UOP_AGU | UOP_LEA | UOP_LD | UOP_ST | UOP_BR | UOP_BRCC | UOP_LOOP | UOP_BRCXZ |
                 UOP_CALL | UOP_CALLI | UOP_RET | UOP_BRI | UOP_INSTRLEN |
                 UOP_BT | UOP_BTS | UOP_BTR | UOP_BTC | UOP_PUSHADJ | UOP_POPADJ =>
                alu_req.op <= ALU_ADD;
            when others       => alu_req.op <= ALU_NOP;
        end case;
        -- Operand A
        if get_opcode(read_stage.uop) /= UOP_INSTRLEN then
            alu_req.a <= read_stage.src1_val;
        else
            alu_req.a <= instr_next_pc;
        end if;
        -- Operand B
        if get_opcode(read_stage.uop) = UOP_INSTRLEN or
           get_opcode(read_stage.uop) = UOP_LD or
           get_opcode(read_stage.uop) = UOP_ST or
           get_opcode(read_stage.uop) = UOP_IN or
           get_opcode(read_stage.uop) = UOP_OUT then
            alu_req.b <= (others => '0');
        elsif is_cmpxchg_uop(read_stage.uop) then
            alu_req.b <= read_stage.div_hi_val;  -- EAX for CMPXCHG
        elsif is_shld_shrd and read_stage_ctrl(UOP_CTRL_SHIFT_CL) = '1' then
            alu_req.b <= read_stage_ecx;  -- ECX for SHLD/SHRD CL
        elsif is_shld_shrd then
            alu_req.b <= read_stage_imm;  -- imm for SHLD/SHRD imm
        else
            alu_req.b <= read_stage.src2_val;
        end if;
        -- Dividend high
        if is_div_uop(read_stage.uop) then
            alu_req.dividend_hi <= read_stage.div_hi_val;
        else
            alu_req.dividend_hi <= read_stage.src2_val;
        end if;
        alu_req.cf_in <= rf_eflags_out(FLAG_CF);
        alu_req.op_size <= op_size;
    end process;

    ---------------------------------------------------------------------------
    -- AXI4 Memory Interface (extracted sub-entity)
    ---------------------------------------------------------------------------
    mem_iface_inst : entity work.uop_mem_iface
        port map (
            clk              => clk,
            rst              => rst,
            exec_valid       => exec_stage.valid,
            exec_uop         => exec_stage.uop,
            exec_addr        => exec_stage.addr,
            exec_store_val   => exec_stage.store_val,
            mem_stage_hold   => mem_stage_hold,
            mem_op_size      => mem_op_size,
            paging_en        => paging_en,
            mmu_trans_done   => mmu_resp.done,
            mmu_trans_fault  => mmu_resp.fault,
            mmu_trans_phys   => mmu_resp.phys,
            mmu_trans_error  => mmu_resp.error,
            axi_s2m          => axi_s2m,
            fpu_mem_rd_req   => fpu_mem_rd_req,
            fpu_mem_wr_req   => fpu_mem_wr_req,
            fpu_mem_addr     => fpu_mem_addr,
            fpu_mem_wr_data  => fpu_mem_wr_data,
            io_ready         => io_resp.ready,
            io_data_in       => io_resp.data_in,
            axi_m2s          => axi_m2s_i,
            io_addr          => io_req.addr,
            io_data_out      => io_req.data_out,
            io_read          => io_req.rd,
            io_write         => io_req.wr,
            io_pending_out   => io_pending,
            io_done_out      => io_done,
            io_data_hold_out => io_data_hold,
            ar_pending_out   => ar_pending,
            aw_pending_out   => aw_pending,
            w_pending_out    => w_pending,
            mem_resp_hold_out=> mem_resp_hold,
            mem_rd_offset_out=> mem_rd_offset,
            mem_rd_size_out  => mem_rd_size,
            mmu_trans_req_out=> mmu_trans_req_r,
            mmu_linear_out   => mmu_linear_r,
            mmu_is_write_out => mmu_is_write_r,
            pf_pending_out   => mmu_faulted,
            pf_error_out     => mmu_error_r,
            mmu_pending_out  => mmu_pending,
            ar_for_fpu_out   => ar_for_fpu,
            aw_for_fpu_out   => aw_for_fpu,
            dbg_mem_valid    => dbg_mem_valid_r,
            dbg_mem_write    => dbg_mem_write_r,
            dbg_mem_addr     => dbg_mem_addr_r,
            dbg_arvalid_out  => dbg_arvalid
        );

    -- Drive AXI4 master output
    axi_m2s <= axi_m2s_i;
    -- Export memory operation size for mem_align_ctrl in cpu_core
    mem_op_size_out <= mem_op_size;

    -- MMU translation request outputs
    mmu_req <= (
        req    => mmu_trans_req_r,
        linear => mmu_linear_r,
        write  => mmu_is_write_r,
        user   => cpl_in(1)  -- CPL[1] = user mode (CPL=3)
    );

    -- Page fault outputs
    pf_pending   <= mmu_faulted;
    pf_linear    <= mmu_linear_r;
    pf_error_out <= mmu_error_r;

    -- Memory operation in-flight indicator
    mem_inflight_i <= ar_pending or aw_pending or w_pending or io_pending or
                      axi_m2s_i.arvalid or axi_m2s_i.awvalid or axi_m2s_i.wvalid;

    redirect_valid <= '1' when exec_stage.valid = '1' and exec_stage.branch_taken = '1' else '0';
    redirect_eip <= exec_stage.addr;
    pipeline_flush <= redirect_valid or external_flush;
    exec_issue <= exec_issue_r;

    ---------------------------------------------------------------------------
    -- FPU Interface Assignments
    ---------------------------------------------------------------------------
    -- FPU ALU CW and sequencer inputs (fan-out from fpu_pipe ALU operand outputs)
    fpu_alu_cw <= fpu_resp.cw;
    fpu_alu_a <= fpu_alu_a_i;
    fpu_alu_b <= fpu_alu_b_i;
    fpu_seq_input_a <= fpu_alu_a_i;
    fpu_seq_input_b <= fpu_alu_b_i;

    -- Detect FPU µop in exec stage
    fpu_op_valid <= '1' when exec_stage.valid = '1' and is_fpu_uop(exec_stage.uop) else '0';
    fpu_opcode <= get_opcode(exec_stage.uop);
    fpu_imm <= get_imm(exec_stage.uop);

    -- Detect FPU µop in earlier pipeline stages (dispatch or read, not exec)
    -- Used to block queue reads to prevent the same µop from being read multiple times
    fpu_new_op <= '1' when (dispatch_stage.valid = '1' and is_fpu_uop(dispatch_stage.uop)) or
                           (read_stage.valid = '1' and is_fpu_uop(read_stage.uop)) else '0';

    -- Pipeline empty: no µop in any stage, no pending memory/IO/MMU, and FPU idle
    -- mem_inflight_i already includes ar_pending, aw_pending, w_pending, io_pending
    pipeline_empty <= '1' when fpu_is_idle = '1' and fpu_op_valid = '0' and fpu_new_op = '0'
                               and dispatch_stage.valid = '0'
                               and read_stage.valid = '0'
                               and exec_stage.valid = '0'
                               and mem_stage.valid = '0'
                               and wb_stage.valid = '0'
                               and mem_inflight_i = '0'
                               and mmu_pending = '0' else '0';


    ---------------------------------------------------------------------------
    -- FPU Execution State Machine (fpu_pipe entity)
    ---------------------------------------------------------------------------
    fpu_pipe_inst : entity work.fpu_pipe
        port map (
            clk              => clk,
            rst              => rst,
            fpu_op_valid     => fpu_op_valid,
            fpu_opcode       => fpu_opcode,
            fpu_imm          => fpu_imm,
            exec_pc          => exec_stage.pc,
            fpu_eff_addr     => fpu_eff_addr,
            fpu_resp         => fpu_resp,
            fpu_cmd          => fpu_cmd,
            fpu_alu_result   => fpu_alu_result,
            fpu_alu_op       => fpu_alu_op,
            fpu_alu_a        => fpu_alu_a_i,
            fpu_alu_b        => fpu_alu_b_i,
            fpu_seq_done     => fpu_seq_done,
            fpu_seq_output   => fpu_seq_output,
            fpu_seq_start    => fpu_seq_start,
            fpu_seq_opcode   => fpu_seq_opcode,
            fpu_addsub_start  => fpu_addsub_start,
            fpu_addsub_op     => fpu_addsub_op,
            fpu_addsub_done   => fpu_addsub_done,
            fpu_addsub_result => fpu_addsub_result,
            fpu_div_start    => fpu_div_start,
            fpu_div_done     => fpu_div_done,
            fpu_div_result   => fpu_div_result,
            fpu_div_flags    => fpu_div_flags,
            fpu_sqrt_start   => fpu_sqrt_start,
            fpu_sqrt_done    => fpu_sqrt_done,
            fpu_sqrt_result  => fpu_sqrt_result,
            fpu_sqrt_flags   => fpu_sqrt_flags,
            fpu_mul_start    => fpu_mul_start,
            fpu_mul_done     => fpu_mul_done,
            fpu_mul_result   => fpu_mul_result,
            fpu_mul_flags    => fpu_mul_flags,
            ar_for_fpu       => ar_for_fpu,
            aw_for_fpu       => aw_for_fpu,
            axi_rdata        => axi_s2m.rdata,
            axi_rvalid       => axi_s2m.rvalid,
            axi_bvalid       => axi_s2m.bvalid,
            fpu_mem_rd_req   => fpu_mem_rd_req,
            fpu_mem_wr_req   => fpu_mem_wr_req,
            fpu_mem_addr     => fpu_mem_addr,
            fpu_mem_wr_data  => fpu_mem_wr_data,
            rf_rd_data_a     => rf_rd_resp.data_a,
            rf_eflags_out    => rf_eflags_out,
            fpu_gpr_rd_req   => fpu_gpr_rd_req,
            fpu_gpr_wr_en    => fpu_gpr_wr_en,
            fpu_gpr_wr_data  => fpu_gpr_wr_data,
            fpu_eflags_wr_en   => fpu_eflags_wr_en,
            fpu_eflags_wr_data => fpu_eflags_wr_data,
            fpu_stall        => fpu_stall,
            fpu_is_idle         => fpu_is_idle
        );

    -- Writeback with partial register merge
    -- For 8-bit high byte (AH/CH/DH/BH), we write to physical GPR (EAX/ECX/EDX/EBX)
    -- LDSEG writes to segment file, not GPR (even though dst encodes segment index)
    -- FPU FSTSW AX uses fpu_gpr_wr_en/fpu_gpr_wr_data to write EAX
    -- UOP_ADJ/PUSHADJ/POPADJ: meta size encodes delta (1/2/4), dst is always a full address register.
    -- Use DWORD size to prevent high-byte remapping (EDI bit[2]=1 matches BH encoding at SIZE_8).
    wb_dst_size <= UOP_SIZE_32 when is_adj_opcode(wb_stage.uop) else
                   get_meta(wb_stage.uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);
    rf_wr.en <= '1' when fpu_gpr_wr_en = '1' else
                '1' when wb_stage.valid = '1' and
                        is_gpr(get_phys_reg(get_dst(wb_stage.uop), wb_dst_size)) and
                        is_write_uop(wb_stage.uop) and
                        get_opcode(wb_stage.uop) /= UOP_LDSEG and
                        get_opcode(wb_stage.uop) /= UOP_WRCR and
                        get_opcode(wb_stage.uop) /= UOP_WRDR else '0';
    rf_wr.addr <= work.pkg_types.REG_EAX when fpu_gpr_wr_en = '1' else
                  get_reg_idx(get_phys_reg(get_dst(wb_stage.uop), wb_dst_size));
    rf_wr.data <= fpu_gpr_wr_data when fpu_gpr_wr_en = '1' else
                  apply_write_mask(wb_stage.dst_old_val, wb_stage.result, wb_stage.dst_write_mask);

    adj_dual_wb <= '1' when wb_stage.valid = '1' and
                           get_opcode(wb_stage.uop) = UOP_ADJ and
                           get_control(wb_stage.uop)(UOP_CTRL_LO + UOP_CTRL_ADJ_SI) = '1' and
                           get_control(wb_stage.uop)(UOP_CTRL_LO + UOP_CTRL_ADJ_DI) = '1'
                   else '0';

    rf_wr.en2 <= '1' when wb_stage.valid = '1' and is_muldiv_uop(wb_stage.uop) and
                         get_meta(wb_stage.uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO) /= UOP_SIZE_8 else
                 '1' when wb_stage.valid = '1' and is_cmpxchg_uop(wb_stage.uop) else
                 '1' when adj_dual_wb = '1' else
                 '1' when wb_stage.valid = '1' and
                          (get_opcode(wb_stage.uop) = UOP_RDTSC or
                           get_opcode(wb_stage.uop) = UOP_RDPMC) else
                 '0';
    rf_wr.addr2 <= work.pkg_types.REG_EAX when is_cmpxchg_uop(wb_stage.uop) else
                   get_reg_idx(get_phys_reg(get_src2(wb_stage.uop), UOP_SIZE_32)) when adj_dual_wb = '1' else
                   work.pkg_types.REG_EDX;
    rf_wr.data2 <= wb_stage.result_hi;

    temp_wr_en <= '1' when wb_stage.valid = '1' and is_temp(get_dst(wb_stage.uop)) and is_write_uop(wb_stage.uop) else '0';
    temp_wr_addr <= get_reg_idx(get_dst(wb_stage.uop));
    temp_wr_data <= wb_stage.result;
    temp_wr2_en <= '0';
    temp_wr2_addr <= (others => '0');
    temp_wr2_data <= (others => '0');

    -- synthesis translate_off
    debug_wb_trace : process(clk)
    begin
        if rising_edge(clk) then
            if wb_stage.valid = '1' then
                if is_adj_opcode(wb_stage.uop) then
                    report "DBG_WB: ADJ dst=" & to_hstring("000" & get_dst(wb_stage.uop)) &
                           " result=" & to_hstring(wb_stage.result) &
                           " old_val=" & to_hstring(wb_stage.dst_old_val) &
                           " mask=" & to_hstring(wb_stage.dst_write_mask) &
                           " pc=" & to_hstring(wb_stage.pc);
                end if;
                if get_opcode(wb_stage.uop) = UOP_BRCC then
                    report "DBG_WB: BRCC dst=" & to_hstring("000" & get_dst(wb_stage.uop)) &
                           " result=" & to_hstring(wb_stage.result) &
                           " pc=" & to_hstring(wb_stage.pc);
                end if;
            end if;
            if redirect_valid = '1' then
                report "DBG_WB: REDIRECT eip=" & to_hstring(redirect_eip) &
                       " flush=" & std_logic'image(pipeline_flush);
            end if;
        end if;
    end process debug_wb_trace;
    -- synthesis translate_on

    -- Segment file write for LDSEG (MOV Sreg, r/m16)
    -- dst contains segment index in low 3 bits, src1 contains selector value
    -- For real mode: base = selector << 4 is handled by segfile
    seg_wr_en <= '1' when wb_stage.valid = '1' and get_opcode(wb_stage.uop) = UOP_LDSEG else '0';
    seg_wr_addr <= get_seg_idx(get_dst(wb_stage.uop));
    seg_wr_sel <= wb_stage.result(15 downto 0);

    -- Control register file write for WRCR (MOV CRn, r32)
    -- dst contains CR index in low 3 bits, result contains GPR value
    cr_wr_en <= '1' when wb_stage.valid = '1' and get_opcode(wb_stage.uop) = UOP_WRCR else '0';
    cr_wr_addr <= get_seg_idx(get_dst(wb_stage.uop));
    cr_wr_data <= wb_stage.result;

    -- Debug register file write for WRDR (MOV DRn, r32)
    dr_wr_en <= '1' when wb_stage.valid = '1' and get_opcode(wb_stage.uop) = UOP_WRDR else '0';
    dr_wr_addr <= get_seg_idx(get_dst(wb_stage.uop));
    dr_wr_data <= wb_stage.result;

    -- Writeback operand size for LDFLAGS 16-bit vs 32-bit handling
    wb_op_size <= get_meta(wb_stage.uop)(UOP_META_SIZE_HI downto UOP_META_SIZE_LO);  -- derived from wb_stage record

    ---------------------------------------------------------------------------
    -- LDFLAGS (POPF) Privilege Masking
    -- Intel rules:
    --   VM (bit 17), RF (bit 16): Always preserved
    --   IOPL (bits 13:12): Only modifiable if CPL = 0
    --   IF (bit 9): Only modifiable if CPL <= IOPL
    --   16-bit POPF: Also preserve upper 16 bits of EFLAGS
    ---------------------------------------------------------------------------
    ldflags_mask_proc : process(all)
        variable cpl      : unsigned(1 downto 0);
        variable iopl     : unsigned(1 downto 0);
        variable preserve : word_t;
        variable new_val  : word_t;
    begin
        cpl  := unsigned(cpl_in);
        iopl := unsigned(rf_eflags_out(FLAG_IOPL_HI downto FLAG_IOPL_LO));
        new_val := wb_stage.result;
        preserve := (others => '0');

        -- VM (17) and RF (16): always preserve
        preserve(FLAG_VM) := '1';
        preserve(FLAG_RF) := '1';

        -- IOPL (13:12): preserve unless CPL = 0
        if cpl /= "00" then
            preserve(FLAG_IOPL_HI) := '1';
            preserve(FLAG_IOPL_LO) := '1';
        end if;

        -- IF (9): preserve unless CPL <= IOPL
        if cpl > iopl then
            preserve(FLAG_IF) := '1';
        end if;

        -- 16-bit POPF: also preserve upper 16 bits
        if wb_op_size = UOP_SIZE_16 then
            preserve(31 downto 16) := x"FFFF";
        end if;

        -- Apply mask: preserve bits from old EFLAGS, take rest from new value
        ldflags_masked_result <= (rf_eflags_out and preserve) or (new_val and not preserve);
    end process;

    rf_eip_we <= '1' when wb_stage.valid = '1' and
                         (get_dst(wb_stage.uop) = REG_EIP or
                          is_x86_boundary(wb_stage.uop)) else '0';
    rf_eip_in <= wb_stage.addr when is_control_uop(wb_stage.uop) and wb_stage.branch_taken = '1' else
                 std_logic_vector(unsigned(wb_stage.pc) + resize(wb_stage.instr_len, 32))
                 when is_control_uop(wb_stage.uop) else
                 wb_stage.result when get_dst(wb_stage.uop) = REG_EIP else
                 std_logic_vector(unsigned(wb_stage.pc) + resize(wb_stage.instr_len, 32));

    -- TF (single-step) trap: fires when FPU instruction completes with TF=1
    -- Signal to cpu_core to raise #DB after this instruction
    db_trap <= '1' when wb_stage.valid = '1' and is_x86_boundary(wb_stage.uop) and
                        rf_eflags_out(FLAG_TF) = '1' else '0';

    -- Debug breakpoint check outputs (retire boundary)
    dbg_eip_r       <= wb_stage.pc;
    dbg_eip_valid_r <= '1' when wb_stage.valid = '1' and is_x86_boundary(wb_stage.uop) else '0';

    dbg_eip       <= dbg_eip_r;
    dbg_eip_valid <= dbg_eip_valid_r;
    dbg_mem_addr  <= dbg_mem_addr_r;
    dbg_mem_valid <= dbg_mem_valid_r;
    dbg_mem_write <= dbg_mem_write_r;

    -- RF (Resume Flag) auto-clear: Intel SDM says RF=1 suppresses instruction BPs
    -- for one instruction, then auto-clears at the next x86 boundary
    rf_auto_clear_eflags_we : process(all)
        variable flags_wr  : std_logic;
        variable flags_val : word_t;
        variable rf_clear  : boolean;
    begin
        rf_clear := wb_stage.valid = '1' and is_x86_boundary(wb_stage.uop) and
                    rf_eflags_out(FLAG_RF) = '1';

        if fpu_eflags_wr_en = '1' then
            flags_wr  := '1';
            flags_val := fpu_eflags_wr_data;
        elsif wb_stage.valid = '1' and (get_dst(wb_stage.uop) = REG_EFLAGS or
                                        get_opcode(wb_stage.uop) = UOP_LDFLAGS or
                                        get_flags(wb_stage.uop) /= "0000") then
            flags_wr  := '1';
            if get_opcode(wb_stage.uop) = UOP_LDFLAGS then
                flags_val := ldflags_masked_result;
            elsif get_dst(wb_stage.uop) = REG_EFLAGS then
                flags_val := wb_stage.result;
            else
                flags_val := wb_stage.flags_out;
            end if;
        elsif rf_clear then
            -- No other flags write, but RF needs clearing
            flags_wr  := '1';
            flags_val := rf_eflags_out;
        else
            flags_wr  := '0';
            flags_val := rf_eflags_out;
        end if;

        -- Clear RF bit if this is an x86 boundary and RF is set
        if rf_clear then
            flags_val(FLAG_RF) := '0';
        end if;

        rf_eflags_we <= flags_wr;
        rf_eflags_in <= flags_val;
    end process;

    -- synthesis translate_off
    -- psl default clock is rising_edge(clk);
    -- psl assert always (pipeline_flush -> next(dispatch_stage.valid = '0'));
    -- psl assert always (pipeline_flush -> next(read_stage.valid = '0'));
    -- psl assert always (pipeline_flush -> next(exec_stage.valid = '0'));
    -- psl assert always (pipeline_flush -> next(mem_stage.valid = '0'));
    -- psl assert always (pipeline_flush -> next(wb_stage.valid = '0'));
    -- psl assert always (ar_pending = '1' -> axi_m2s_i.arvalid = '0');
    -- psl assert always (aw_pending = '1' -> axi_m2s_i.awvalid = '0');
    -- psl assert always (mem_stage_hold = '1' -> mem_stage.valid = '1');
    -- psl assert always (redirect_valid -> exec_stage.valid = '1');

    -- synthesis translate_on

end architecture rtl;
