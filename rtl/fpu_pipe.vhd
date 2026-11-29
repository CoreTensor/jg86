-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- FPU Execution State Machine (extracted from uop_pipeline.vhd)
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.uop_pkg.all;
use work.fpu_ucode_pkg.all;

entity fpu_pipe is
    port (
        clk              : in  std_logic;
        rst              : in  std_logic;

        -- Pipeline decode (combinational from exec_stage)
        fpu_op_valid     : in  std_logic;
        fpu_opcode       : in  std_logic_vector(7 downto 0);
        fpu_imm          : in  std_logic_vector(31 downto 0);
        exec_pc          : in  word_t;
        fpu_eff_addr     : in  word_t;

        -- FPU register file
        fpu_resp         : in  fpu_resp_t;
        fpu_cmd          : out fpu_cmd_t;

        -- FPU ALU
        fpu_alu_result   : in  fpu_alu_result_t;
        fpu_alu_op       : out fpu_alu_op_t;
        fpu_alu_a        : out fpu_reg_t;
        fpu_alu_b        : out fpu_reg_t;

        -- FPU sequencer
        fpu_seq_done     : in  std_logic;
        fpu_seq_output   : in  fpu_reg_t;
        fpu_seq_start    : out std_logic;
        fpu_seq_opcode   : out std_logic_vector(7 downto 0);

        -- AXI memory feedback (from axi_gen process)
        ar_for_fpu       : in  std_logic;
        aw_for_fpu       : in  std_logic;
        axi_rdata        : in  word_t;
        axi_rvalid       : in  std_logic;
        axi_bvalid       : in  std_logic;

        -- FPU memory requests (to axi_gen process)
        fpu_mem_rd_req   : out std_logic;
        fpu_mem_wr_req   : out std_logic;
        fpu_mem_addr     : out word_t;
        fpu_mem_wr_data  : out word_t;

        -- GPR interface (FSTSW AX)
        rf_rd_data_a     : in  word_t;
        rf_eflags_out    : in  word_t;
        fpu_gpr_rd_req   : out std_logic;
        fpu_gpr_wr_en    : out std_logic;
        fpu_gpr_wr_data  : out word_t;

        -- EFLAGS write (FCOMI/FUCOMI)
        fpu_eflags_wr_en   : out std_logic;
        fpu_eflags_wr_data : out word_t;

        -- FPU pipelined addsub control
        fpu_addsub_start  : out std_logic;
        fpu_addsub_op     : out fpu_alu_op_t;
        fpu_addsub_done   : in  std_logic;
        fpu_addsub_result : in  fpu_alu_result_t;

        -- FPU iterative div/sqrt control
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

        -- Status outputs
        fpu_stall        : out std_logic;
        fpu_is_idle         : out std_logic
    );
end entity fpu_pipe;

architecture rtl of fpu_pipe is

    type fpu_state_t is (
        FPU_IDLE,           -- No FPU operation in progress
        FPU_ARITH_EXEC,     -- Single-cycle ALU operation (ABS/NEG/XEXAM only)
        FPU_ADDSUB_WAIT,    -- Waiting for pipelined add/sub/cmp/frndint
        FPU_DIV_WAIT,       -- Waiting for iterative divider
        FPU_SQRT_WAIT,      -- Waiting for iterative sqrt
        FPU_MUL_WAIT,       -- Waiting for pipelined multiplier
        FPU_SEQ_WAIT,       -- Waiting for sequencer (transcendentals)
        FPU_MEM_RD1,        -- Memory load: first dword
        FPU_MEM_RD1_WAIT,   -- Memory load: wait for first dword
        FPU_MEM_RD2,        -- Memory load: second dword (64-bit)
        FPU_MEM_RD2_WAIT,   -- Memory load: wait for second dword
        FPU_MEM_RD3,        -- Memory load: third word (80-bit)
        FPU_MEM_RD3_WAIT,   -- Memory load: wait for third word
        FPU_MEM_CONV,       -- Memory load: convert and push
        FPU_MEM_ARITH,      -- Memory load with arithmetic: set up ALU
        FPU_MEM_WR1,        -- Memory store: first dword
        FPU_MEM_WR1_WAIT,   -- Memory store: wait for first dword
        FPU_MEM_WR2,        -- Memory store: second dword (64-bit)
        FPU_MEM_WR2_WAIT,   -- Memory store: wait for second dword
        FPU_MEM_WR3,        -- Memory store: third word (80-bit)
        FPU_MEM_WR3_WAIT,   -- Memory store: wait for third word
        FPU_XCHG_SETUP,     -- FXCH: set up read index for ST(i)
        FPU_XCHG1,          -- FXCH: first write (ST(0) to ST(i))
        FPU_XCHG2,          -- FXCH: write ST(i) to ST(0) after first write
        FPU_STSW_AX_RD,     -- FNSTSW AX: wait for EAX read
        FPU_STENV_WR,        -- FNSTENV: mux env dword, issue AXI write
        FPU_STENV_WR_WAIT,   -- FNSTENV: wait for AXI write response
        FPU_LDENV_RD,        -- FLDENV: issue AXI read
        FPU_LDENV_RD_WAIT    -- FLDENV: wait for AXI read response
    );

    signal fpu_state        : fpu_state_t := FPU_IDLE;
    signal fpu_active_pc    : word_t := (others => '1');
    signal fpu_mem_addr_i   : word_t := (others => '0');
    signal fpu_mem_dword1   : word_t := (others => '0');
    signal fpu_mem_dword2   : word_t := (others => '0');
    signal fpu_mem_word3    : std_logic_vector(15 downto 0) := (others => '0');
    signal fpu_mem_size     : std_logic_vector(3 downto 0) := (others => '0');
    signal fpu_mem_alu_op   : std_logic_vector(3 downto 0) := (others => '0');
    signal fpu_mem_swap_ops : std_logic := '0';
    signal fpu_ctrl_subop   : std_logic_vector(7 downto 0) := (others => '0');
    signal fpu_conv_result  : fpu_reg_t := (others => '0');
    signal fpu_store_data   : fpu_reg_t := (others => '0');
    signal fpu_wr_conv      : fpu_reg_t := (others => '0');
    signal fpu_cmd_r        : fpu_cmd_t := FPU_CMD_RESET;
    signal fpu_alu_op_r     : fpu_alu_op_t := FPU_OP_NOP;
    signal fpu_alu_a_r      : fpu_reg_t := (others => '0');
    signal fpu_alu_b_r      : fpu_reg_t := (others => '0');
    signal fpu_seq_start_r  : std_logic := '0';
    signal fpu_seq_opcode_r : std_logic_vector(7 downto 0) := (others => '0');
    signal fpu_addsub_start_r : std_logic := '0';
    signal fpu_addsub_op_r   : fpu_alu_op_t := FPU_OP_NOP;
    signal fpu_div_start_r  : std_logic := '0';
    signal fpu_sqrt_start_r : std_logic := '0';
    signal fpu_mul_start_r  : std_logic := '0';
    signal fpu_cmp_eflags_r : std_logic := '0';
    signal fpu_xchg_data    : fpu_reg_t := (others => '0');
    signal fpu_env_step     : unsigned(2 downto 0) := (others => '0');
    signal fpu_env_cw       : std_logic_vector(15 downto 0) := (others => '0');
    signal fpu_env_sw       : std_logic_vector(15 downto 0) := (others => '0');

begin

    -- Combinational status outputs
    fpu_stall <= '1' when fpu_state /= FPU_IDLE else '0';
    fpu_is_idle  <= '1' when fpu_state = FPU_IDLE else '0';

    -- Port-to-internal wiring
    fpu_cmd      <= fpu_cmd_r;
    fpu_alu_op   <= fpu_alu_op_r;
    fpu_alu_a    <= fpu_alu_a_r;
    fpu_alu_b    <= fpu_alu_b_r;
    fpu_seq_start  <= fpu_seq_start_r;
    fpu_seq_opcode <= fpu_seq_opcode_r;
    fpu_addsub_start <= fpu_addsub_start_r;
    fpu_addsub_op    <= fpu_addsub_op_r;
    fpu_div_start  <= fpu_div_start_r;
    fpu_sqrt_start <= fpu_sqrt_start_r;
    fpu_mul_start  <= fpu_mul_start_r;
    fpu_mem_addr   <= fpu_mem_addr_i;

    ---------------------------------------------------------------------------
    -- FPU Execution State Machine
    ---------------------------------------------------------------------------
    fpu_fsm_proc : process(clk)
        variable alu_op_v   : std_logic_vector(3 downto 0);
        variable st_idx_v   : std_logic_vector(2 downto 0);
        variable pop_cnt_v  : std_logic_vector(1 downto 0);
        variable mem_size_v : std_logic_vector(3 downto 0);
        variable subop_v    : std_logic_vector(7 downto 0);
        variable swap_v     : std_logic;
        variable dst_st0_v  : std_logic;
        variable cmp_eflags_v : std_logic;
        variable fpu_cmd_v  : fpu_cmd_t;
        variable operand_a  : fpu_reg_t;
        variable operand_b  : fpu_reg_t;
        variable new_top    : unsigned(2 downto 0);
        variable conv_result_v : fpu_reg_t;
        variable phys_idx   : unsigned(2 downto 0);
        variable tw_new     : std_logic_vector(15 downto 0);
        variable fcmov_cond : std_logic_vector(2 downto 0);
        variable cond_met   : boolean;

        -- Helper: set a 2-bit field in 16-bit tag word by register index.
        -- Replaces dynamic slices tw(idx*2+1 downto idx*2) which crash
        -- GHDL synthesis (non-static slice bounds).
        procedure set_tw_field(
            variable tw  : inout std_logic_vector(15 downto 0);
            constant idx : in    unsigned(2 downto 0);
            constant val : in    std_logic_vector(1 downto 0)
        ) is
        begin
            case safe_to_nat(idx) is
                when 0 => tw(1 downto 0) := val;
                when 1 => tw(3 downto 2) := val;
                when 2 => tw(5 downto 4) := val;
                when 3 => tw(7 downto 6) := val;
                when 4 => tw(9 downto 8) := val;
                when 5 => tw(11 downto 10) := val;
                when 6 => tw(13 downto 12) := val;
                when 7 => tw(15 downto 14) := val;
                when others => null;
            end case;
        end procedure;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fpu_state <= FPU_IDLE;
                fpu_cmd_r <= FPU_CMD_RESET;
                fpu_alu_op_r <= FPU_OP_NOP;
                fpu_alu_a_r <= (others => '0');
                fpu_alu_b_r <= (others => '0');
                fpu_seq_start_r <= '0';
                fpu_seq_opcode_r <= (others => '0');
                fpu_addsub_start_r <= '0';
                fpu_addsub_op_r <= FPU_OP_NOP;
                fpu_div_start_r <= '0';
                fpu_sqrt_start_r <= '0';
                fpu_mul_start_r <= '0';
                fpu_mem_addr_i <= (others => '0');
                fpu_mem_dword1 <= (others => '0');
                fpu_mem_dword2 <= (others => '0');
                fpu_mem_word3 <= (others => '0');
                fpu_mem_size <= (others => '0');
                fpu_mem_alu_op <= (others => '0');
                fpu_conv_result <= (others => '0');
                fpu_store_data <= (others => '0');
                fpu_eflags_wr_en <= '0';
                fpu_eflags_wr_data <= (others => '0');
                fpu_cmp_eflags_r <= '0';
                fpu_gpr_wr_en <= '0';
                fpu_gpr_wr_data <= (others => '0');
                fpu_gpr_rd_req <= '0';
                fpu_mem_rd_req <= '0';
                fpu_mem_wr_req <= '0';
                fpu_mem_wr_data <= (others => '0');
                fpu_env_step <= (others => '0');
                fpu_env_cw <= (others => '0');
                fpu_env_sw <= (others => '0');
            else
                -- Default: clear single-cycle strobes
                fpu_cmd_v := fpu_cmd_r;
                fpu_cmd_v.init := '0';
                fpu_cmd_v.reg_wr_en := '0';
                fpu_cmd_v.top_wr_en := '0';
                fpu_cmd_v.cw_wr_en := '0';
                fpu_cmd_v.sw_wr_en := '0';
                fpu_cmd_v.tw_wr_en := '0';
                fpu_seq_start_r <= '0';
                fpu_addsub_start_r <= '0';
                fpu_div_start_r <= '0';
                fpu_sqrt_start_r <= '0';
                fpu_mul_start_r <= '0';

                -- Clear single-cycle EFLAGS write strobe
                fpu_eflags_wr_en <= '0';

                -- Clear single-cycle GPR write strobe (FSTSW AX)
                fpu_gpr_wr_en <= '0';

                -- Extract FPU imm fields
                alu_op_v := fpu_imm(FPU_IMM_ALU_OP_HI downto FPU_IMM_ALU_OP_LO);
                st_idx_v := fpu_imm(FPU_IMM_ST_IDX_HI downto FPU_IMM_ST_IDX_LO);
                pop_cnt_v := fpu_imm(FPU_IMM_POP_CNT_HI downto FPU_IMM_POP_CNT_LO);
                mem_size_v := fpu_imm(FPU_IMM_MEM_SZ_HI downto FPU_IMM_MEM_SZ_LO);
                subop_v := fpu_imm(FPU_IMM_SUBOP_HI downto FPU_IMM_SUBOP_LO);
                swap_v := fpu_imm(FPU_IMM_SWAP_OPS);
                dst_st0_v := fpu_imm(FPU_IMM_DST_ST0);
                cmp_eflags_v := fpu_imm(FPU_IMM_CMP_EFLAGS);

                case fpu_state is
                    when FPU_IDLE =>
                        -- Cleanup from previous op (overridden when dispatching)
                        fpu_alu_op_r <= FPU_OP_NOP;
                        fpu_active_pc <= (others => '1');

                        if fpu_op_valid = '1' then
                            -- Record the PC of this uop
                            fpu_active_pc <= exec_pc;
                            -- synthesis translate_off
                            report "PIPE: FPU op starting, opcode=" & to_hstring(fpu_opcode) &
                                   " pc=" & to_hstring(exec_pc) &
                                   " eff_addr=" & to_hstring(fpu_eff_addr) &
                                   " mem_size=" & to_hstring(mem_size_v);
                            -- synthesis translate_on
                            -- Set up read address for ST(i): physical index = (TOP + st_idx) mod 8
                            fpu_cmd_v.reg_rd_idx := std_logic_vector(
                                unsigned(fpu_resp.top) + unsigned(st_idx_v));

                            case fpu_opcode is
                                when UOP_FPU_ARITH =>
                                    -- Single-cycle ALU operation
                                    -- Operands: ST(0) and ST(i) (or swapped)
                                    if swap_v = '1' then
                                        operand_a := fpu_resp.reg_rd_data;  -- ST(i)
                                        operand_b := fpu_resp.st0_data;     -- ST(0)
                                    else
                                        operand_a := fpu_resp.st0_data;     -- ST(0)
                                        operand_b := fpu_resp.reg_rd_data;  -- ST(i)
                                    end if;
                                    fpu_alu_a_r <= operand_a;
                                    fpu_alu_b_r <= operand_b;
                                    -- Convert alu_op_v to fpu_alu_op_t
                                    case alu_op_v is
                                        when FPU_ALU_ADD   => fpu_alu_op_r <= FPU_OP_ADD;
                                        when FPU_ALU_SUB   => fpu_alu_op_r <= FPU_OP_SUB;
                                        when FPU_ALU_MUL   => fpu_alu_op_r <= FPU_OP_MUL;
                                        when FPU_ALU_DIV   => fpu_alu_op_r <= FPU_OP_DIV;
                                        when FPU_ALU_SQRT  => fpu_alu_op_r <= FPU_OP_SQRT;
                                        when FPU_ALU_ABS   => fpu_alu_op_r <= FPU_OP_ABS;
                                        when FPU_ALU_NEG   => fpu_alu_op_r <= FPU_OP_NEG;
                                        when FPU_ALU_CMP   => fpu_alu_op_r <= FPU_OP_CMP;
                                        when FPU_ALU_XEXAM => fpu_alu_op_r <= FPU_OP_XEXAM;
                                        when FPU_ALU_RNDINT=> fpu_alu_op_r <= FPU_OP_FRNDINT;
                                        when FPU_ALU_TST   =>
                                            fpu_alu_op_r <= FPU_OP_CMP;
                                            fpu_alu_b_r <= EXT80_POS_ZERO;  -- FTST: compare ST(0) with 0.0
                                        when others        => fpu_alu_op_r <= FPU_OP_NOP;
                                    end case;
                                    -- Latch cmp_eflags for FCOMI/FUCOMI
                                    fpu_cmp_eflags_r <= cmp_eflags_v;
                                    -- Route to pipelined/iterative units
                                    if alu_op_v = FPU_ALU_DIV then
                                        fpu_div_start_r <= '1';
                                        fpu_state <= FPU_DIV_WAIT;
                                    elsif alu_op_v = FPU_ALU_SQRT then
                                        fpu_sqrt_start_r <= '1';
                                        fpu_state <= FPU_SQRT_WAIT;
                                    elsif alu_op_v = FPU_ALU_MUL then
                                        fpu_mul_start_r <= '1';
                                        fpu_state <= FPU_MUL_WAIT;
                                    elsif alu_op_v = FPU_ALU_ADD or alu_op_v = FPU_ALU_SUB or
                                          alu_op_v = FPU_ALU_CMP or alu_op_v = FPU_ALU_TST or
                                          alu_op_v = FPU_ALU_RNDINT then
                                        fpu_addsub_start_r <= '1';
                                        -- Direct mapping from alu_op_v (not stale fpu_alu_op_r signal)
                                        case alu_op_v is
                                            when FPU_ALU_ADD    => fpu_addsub_op_r <= FPU_OP_ADD;
                                            when FPU_ALU_SUB    => fpu_addsub_op_r <= FPU_OP_SUB;
                                            when FPU_ALU_CMP | FPU_ALU_TST => fpu_addsub_op_r <= FPU_OP_CMP;
                                            when FPU_ALU_RNDINT => fpu_addsub_op_r <= FPU_OP_FRNDINT;
                                            when others         => fpu_addsub_op_r <= FPU_OP_ADD;
                                        end case;
                                        fpu_state <= FPU_ADDSUB_WAIT;
                                    else
                                        -- ABS/NEG/XEXAM: single-cycle via fpu_alu
                                        fpu_state <= FPU_ARITH_EXEC;
                                    end if;

                                when UOP_FPU_SEQ =>
                                    -- Multi-cycle sequencer operation
                                    fpu_alu_a_r <= fpu_resp.st0_data;
                                    fpu_alu_b_r <= fpu_resp.st1_data;
                                    fpu_seq_opcode_r <= subop_v;
                                    fpu_seq_start_r <= '1';
                                    fpu_state <= FPU_SEQ_WAIT;

                                when UOP_FPU_LD =>
                                    -- Memory load: use captured effective address
                                    fpu_mem_addr_i <= fpu_eff_addr;
                                    fpu_mem_size <= mem_size_v;
                                    fpu_mem_alu_op <= alu_op_v;  -- Latch ALU op for use in FPU_MEM_CONV/ARITH
                                    fpu_mem_swap_ops <= swap_v;  -- Latch swap flag for FSUBR/FDIVR
                                    -- synthesis translate_off
                                    report "UOP_FPU_LD: eff_addr=" & to_hstring(fpu_eff_addr) &
                                           " mem_size=" & to_hstring(mem_size_v) &
                                           " swap=" & std_logic'image(swap_v);
                                    -- synthesis translate_on
                                    fpu_state <= FPU_MEM_RD1;

                                when UOP_FPU_ST =>
                                    -- Memory store: use captured effective address
                                    fpu_mem_addr_i <= fpu_eff_addr;
                                    fpu_mem_size <= mem_size_v;
                                    fpu_store_data <= fpu_resp.st0_data;
                                    -- synthesis translate_off
                                    report "UOP_FPU_ST: eff_addr=" & to_hstring(fpu_eff_addr) &
                                           " st0_data=" & to_hstring(fpu_resp.st0_data);
                                    -- synthesis translate_on
                                    fpu_state <= FPU_MEM_WR1;

                                when UOP_FPU_LDST =>
                                    -- FLD ST(i): copy ST(i) to push onto stack
                                    fpu_conv_result <= fpu_resp.reg_rd_data;
                                    -- Push: decrement TOP and write
                                    new_top := unsigned(fpu_resp.top) - 1;
                                    fpu_cmd_v.top_wr_en := '1';
                                    fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                    fpu_cmd_v.reg_wr_en := '1';
                                    fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                    fpu_cmd_v.reg_wr_data := fpu_resp.reg_rd_data;
                                    -- Mark new_top as valid in tag word
                                    tw_new := fpu_resp.tw;
                                    set_tw_field(tw_new, new_top, "00");
                                    fpu_cmd_v.tw_wr_en := '1';
                                    fpu_cmd_v.tw_wr_data := tw_new;
                                    fpu_state <= FPU_IDLE;

                                when UOP_FPU_CTRL =>
                                    -- Control operations
                                    -- synthesis translate_off
                                    report "PIPE: UOP_FPU_CTRL detected, subop=" & to_hstring(subop_v);
                                    -- synthesis translate_on
                                    case subop_v is
                                        when FPU_CTRL_INIT =>
                                            fpu_cmd_v.init := '1';
                                            -- synthesis translate_off
                                            report "PIPE: FINIT -> FPU_IDLE";
                                            -- synthesis translate_on
                                        when FPU_CTRL_LDCW =>
                                            -- Load control word from memory - use FPU mem read path
                                            fpu_mem_addr_i <= fpu_eff_addr;
                                            fpu_mem_size <= mem_size_v;
                                            fpu_ctrl_subop <= FPU_CTRL_LDCW;
                                            fpu_mem_alu_op <= (others => '0');  -- Clear ALU op - this is ctrl, not arith
                                            -- synthesis translate_off
                                            report "PIPE: FLDCW reading CW from addr=" & to_hstring(fpu_eff_addr);
                                            -- synthesis translate_on
                                            fpu_state <= FPU_MEM_RD1;
                                        when FPU_CTRL_STCW =>
                                            -- Store control word to memory (raw 16-bit write)
                                            fpu_mem_addr_i <= fpu_eff_addr;
                                            fpu_mem_size <= FPU_MEM_SIZE_16INT;
                                            fpu_mem_wr_data <= x"0000" & fpu_resp.cw;
                                            fpu_mem_wr_req <= '1';
                                            -- synthesis translate_off
                                            report "PIPE: FNSTCW storing CW=" & to_hstring(fpu_resp.cw) &
                                                   " to addr=" & to_hstring(fpu_eff_addr);
                                            -- synthesis translate_on
                                            fpu_state <= FPU_MEM_WR1_WAIT;
                                        when FPU_CTRL_STENV =>
                                            -- FNSTENV: Store full FPU environment
                                            -- 28-byte (32-bit mode): 7 dwords at 4-byte offsets
                                            -- 14-byte (16-bit mode): 7 words packed into 4 dwords
                                            fpu_mem_addr_i <= fpu_eff_addr;
                                            fpu_mem_size <= mem_size_v;
                                            fpu_env_step <= (others => '0');
                                            -- synthesis translate_off
                                            report "PIPE: FNSTENV starting at addr=" & to_hstring(fpu_eff_addr) &
                                                   " mem_size=" & to_hstring(mem_size_v);
                                            -- synthesis translate_on
                                            fpu_state <= FPU_STENV_WR;
                                        when FPU_CTRL_LDENV =>
                                            -- FLDENV: Load FPU environment (CW, SW, TW)
                                            -- 28-byte (32-bit mode): 3 dword reads
                                            -- 14-byte (16-bit mode): 2 dword reads (CW+SW packed, TW)
                                            fpu_mem_addr_i <= fpu_eff_addr;
                                            fpu_mem_size <= mem_size_v;
                                            fpu_env_step <= (others => '0');
                                            -- synthesis translate_off
                                            report "PIPE: FLDENV starting at addr=" & to_hstring(fpu_eff_addr) &
                                                   " mem_size=" & to_hstring(mem_size_v);
                                            -- synthesis translate_on
                                            fpu_state <= FPU_LDENV_RD;
                                        when FPU_CTRL_CLEX =>
                                            -- Clear exceptions in status word
                                            fpu_cmd_v.sw_wr_en := '1';
                                            fpu_cmd_v.sw_wr_data := fpu_resp.sw and x"7F00";
                                        when FPU_CTRL_STSW_AX =>
                                            -- FNSTSW AX: store status word to AX (with EAX merge)
                                            -- Need to read EAX first, so request GPR read and wait
                                            fpu_gpr_rd_req <= '1';
                                            fpu_state <= FPU_STSW_AX_RD;
                                            -- synthesis translate_off
                                            report "PIPE: FNSTSW AX requesting EAX read, sw=" & to_hstring(fpu_resp.sw);
                                            -- synthesis translate_on
                                        -- Constant load operations (FLD1, FLDZ, FLDPI, etc.)
                                        when FPU_CTRL_FLD1 =>
                                            new_top := unsigned(fpu_resp.top) - 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_en := '1';
                                            fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_data := CONST_ONE;
                                            -- Mark new_top as valid in tag word
                                            tw_new := fpu_resp.tw;
                                            set_tw_field(tw_new, new_top, "00");
                                            fpu_cmd_v.tw_wr_en := '1';
                                            fpu_cmd_v.tw_wr_data := tw_new;
                                            -- synthesis translate_off
                                            report "PIPE: FLD1 old_top=" & to_hstring(fpu_resp.top) &
                                                   " new_top=" & to_hstring(std_logic_vector(new_top));
                                            -- synthesis translate_on
                                        when FPU_CTRL_FLDZ =>
                                            new_top := unsigned(fpu_resp.top) - 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_en := '1';
                                            fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_data := CONST_ZERO;
                                            tw_new := fpu_resp.tw;
                                            set_tw_field(tw_new, new_top, "00");
                                            fpu_cmd_v.tw_wr_en := '1';
                                            fpu_cmd_v.tw_wr_data := tw_new;
                                        when FPU_CTRL_FLDPI =>
                                            new_top := unsigned(fpu_resp.top) - 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_en := '1';
                                            fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_data := CONST_PI;
                                            tw_new := fpu_resp.tw;
                                            set_tw_field(tw_new, new_top, "00");
                                            fpu_cmd_v.tw_wr_en := '1';
                                            fpu_cmd_v.tw_wr_data := tw_new;
                                            -- synthesis translate_off
                                            report "PIPE: FLDPI old_top=" & to_hstring(fpu_resp.top) &
                                                   " new_top=" & to_hstring(std_logic_vector(new_top));
                                            -- synthesis translate_on
                                        when FPU_CTRL_FLDL2E =>
                                            new_top := unsigned(fpu_resp.top) - 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_en := '1';
                                            fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_data := CONST_LOG2_E;
                                            tw_new := fpu_resp.tw;
                                            set_tw_field(tw_new, new_top, "00");
                                            fpu_cmd_v.tw_wr_en := '1';
                                            fpu_cmd_v.tw_wr_data := tw_new;
                                        when FPU_CTRL_FLDL2T =>
                                            new_top := unsigned(fpu_resp.top) - 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_en := '1';
                                            fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_data := CONST_LOG2_10;
                                            tw_new := fpu_resp.tw;
                                            set_tw_field(tw_new, new_top, "00");
                                            fpu_cmd_v.tw_wr_en := '1';
                                            fpu_cmd_v.tw_wr_data := tw_new;
                                        when FPU_CTRL_FLDLN2 =>
                                            new_top := unsigned(fpu_resp.top) - 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_en := '1';
                                            fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_data := CONST_LN2;
                                            tw_new := fpu_resp.tw;
                                            set_tw_field(tw_new, new_top, "00");
                                            fpu_cmd_v.tw_wr_en := '1';
                                            fpu_cmd_v.tw_wr_data := tw_new;
                                        when FPU_CTRL_FLDLG2 =>
                                            new_top := unsigned(fpu_resp.top) - 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_en := '1';
                                            fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                            fpu_cmd_v.reg_wr_data := CONST_LOG10_2;
                                            tw_new := fpu_resp.tw;
                                            set_tw_field(tw_new, new_top, "00");
                                            fpu_cmd_v.tw_wr_en := '1';
                                            fpu_cmd_v.tw_wr_data := tw_new;
                                        when others =>
                                            null;
                                    end case;
                                    -- STCW/STENV/LDCW/LDENV/STSW_AX go to special states, others return to FPU_IDLE
                                    if subop_v /= FPU_CTRL_STCW and subop_v /= FPU_CTRL_STENV and
                                       subop_v /= FPU_CTRL_LDCW and subop_v /= FPU_CTRL_LDENV and
                                       subop_v /= FPU_CTRL_STSW_AX then
                                        fpu_state <= FPU_IDLE;
                                    end if;

                                when UOP_FPU_STACK =>
                                    -- Stack operations
                                    -- synthesis translate_off
                                    report "PIPE: UOP_FPU_STACK, subop=" & to_hstring(subop_v) &
                                           " st_idx=" & to_hstring(st_idx_v);
                                    -- synthesis translate_on
                                    case subop_v is
                                        when FPU_STK_INCSTP =>
                                            new_top := unsigned(fpu_resp.top) + 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                        when FPU_STK_DECSTP =>
                                            new_top := unsigned(fpu_resp.top) - 1;
                                            fpu_cmd_v.top_wr_en := '1';
                                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                        when FPU_STK_FREE =>
                                            -- Mark ST(i) as empty in tag word
                                            -- Tag word: 2 bits per register, "11" = empty
                                            -- Physical index = (TOP + st_idx) mod 8
                                            phys_idx := unsigned(fpu_resp.top) + unsigned(st_idx_v);
                                            tw_new := fpu_resp.tw;
                                            set_tw_field(tw_new, phys_idx, "11");
                                            fpu_cmd_v.tw_wr_en := '1';
                                            fpu_cmd_v.tw_wr_data := tw_new;
                                            -- synthesis translate_off
                                            report "PIPE: FFREE st_idx=" & to_hstring(st_idx_v) &
                                                   " phys_idx=" & integer'image(safe_to_nat(phys_idx)) &
                                                   " old_tw=" & to_hstring(fpu_resp.tw) &
                                                   " new_tw=" & to_hstring(tw_new);
                                            -- synthesis translate_on
                                        when FPU_STK_XCHG =>
                                            -- Exchange ST(0) and ST(i)
                                            -- First we need to read ST(i), which requires setting up the read index
                                            -- The read index was already set at the start of FPU_IDLE
                                            -- but that value won't be visible to fpu_resp until next cycle.
                                            -- So transition to FPU_XCHG_SETUP to let the read complete.
                                            fpu_state <= FPU_XCHG_SETUP;
                                        when others =>
                                            null;
                                    end case;
                                    if subop_v /= FPU_STK_XCHG then
                                        fpu_state <= FPU_IDLE;
                                    end if;

                                when UOP_FPU_WAIT =>
                                    -- FWAIT: check for pending exceptions
                                    -- For now, just pass through
                                    fpu_state <= FPU_IDLE;

                                when UOP_FPU_CMP =>
                                    -- Compare: set status word C3/C2/C0
                                    fpu_alu_a_r <= fpu_resp.st0_data;
                                    fpu_alu_b_r <= fpu_resp.reg_rd_data;
                                    fpu_alu_op_r <= FPU_OP_CMP;
                                    fpu_cmp_eflags_r <= '0';  -- FCOM: don't write EFLAGS
                                    fpu_addsub_start_r <= '1';
                                    fpu_addsub_op_r <= FPU_OP_CMP;
                                    fpu_state <= FPU_ADDSUB_WAIT;

                                when UOP_FPU_CMPI =>
                                    -- Compare and set EFLAGS (FCOMI/FUCOMI)
                                    fpu_alu_a_r <= fpu_resp.st0_data;
                                    fpu_alu_b_r <= fpu_resp.reg_rd_data;
                                    fpu_alu_op_r <= FPU_OP_CMP;
                                    fpu_cmp_eflags_r <= '1';  -- Signal EFLAGS write in FPU_ADDSUB_WAIT
                                    fpu_addsub_start_r <= '1';
                                    fpu_addsub_op_r <= FPU_OP_CMP;
                                    fpu_state <= FPU_ADDSUB_WAIT;

                                when UOP_FPU_CMOV =>
                                    -- Conditional move based on EFLAGS
                                    -- subop[2:0] encodes condition:
                                    --   000 = FCMOVB  (CF=1)
                                    --   001 = FCMOVE  (ZF=1)
                                    --   010 = FCMOVBE (CF=1 or ZF=1)
                                    --   011 = FCMOVU  (PF=1)
                                    --   100 = FCMOVNB (CF=0)
                                    --   101 = FCMOVNE (ZF=0)
                                    --   110 = FCMOVNBE(CF=0 and ZF=0)
                                    --   111 = FCMOVNU (PF=0)
                                    fcmov_cond := subop_v(2 downto 0);
                                    case fcmov_cond is
                                        when "000" => cond_met := rf_eflags_out(FLAG_CF) = '1';          -- FCMOVB
                                        when "001" => cond_met := rf_eflags_out(FLAG_ZF) = '1';          -- FCMOVE
                                        when "010" => cond_met := rf_eflags_out(FLAG_CF) = '1' or        -- FCMOVBE
                                                                  rf_eflags_out(FLAG_ZF) = '1';
                                        when "011" => cond_met := rf_eflags_out(FLAG_PF) = '1';          -- FCMOVU
                                        when "100" => cond_met := rf_eflags_out(FLAG_CF) = '0';          -- FCMOVNB
                                        when "101" => cond_met := rf_eflags_out(FLAG_ZF) = '0';          -- FCMOVNE
                                        when "110" => cond_met := rf_eflags_out(FLAG_CF) = '0' and       -- FCMOVNBE
                                                                  rf_eflags_out(FLAG_ZF) = '0';
                                        when "111" => cond_met := rf_eflags_out(FLAG_PF) = '0';          -- FCMOVNU
                                        when others => cond_met := false;
                                    end case;
                                    -- If condition true, copy ST(i) to ST(0)
                                    if cond_met then
                                        fpu_cmd_v.reg_wr_en := '1';
                                        fpu_cmd_v.reg_wr_idx := fpu_resp.top;
                                        fpu_cmd_v.reg_wr_data := fpu_resp.reg_rd_data;
                                        -- synthesis translate_off
                                        report "PIPE: FCMOV cond=" & to_hstring(fcmov_cond) &
                                               " MET, copying ST(" & to_hstring(st_idx_v) & ") to ST(0)";
                                        -- synthesis translate_on
                                    else
                                        -- synthesis translate_off
                                        report "PIPE: FCMOV cond=" & to_hstring(fcmov_cond) &
                                               " NOT met, no copy";
                                        -- synthesis translate_on
                                    end if;
                                    fpu_state <= FPU_IDLE;

                                when others =>
                                    fpu_state <= FPU_IDLE;
                            end case;
                        end if;

                    when FPU_ARITH_EXEC =>
                        -- ALU result available, write back
                        -- Skip register write for compares/examine (only update status word)
                        if fpu_alu_op_r /= FPU_OP_CMP and fpu_alu_op_r /= FPU_OP_TST and
                           fpu_alu_op_r /= FPU_OP_XEXAM then
                            if dst_st0_v = '1' then
                                -- Write result to ST(0)
                                fpu_cmd_v.reg_wr_en := '1';
                                fpu_cmd_v.reg_wr_idx := fpu_resp.top;
                                fpu_cmd_v.reg_wr_data := fpu_alu_result.value;
                            else
                                -- Write result to ST(i)
                                -- Physical index = (TOP + st_idx) mod 8
                                fpu_cmd_v.reg_wr_en := '1';
                                fpu_cmd_v.reg_wr_idx := std_logic_vector(
                                    unsigned(fpu_resp.top) + unsigned(st_idx_v));
                                fpu_cmd_v.reg_wr_data := fpu_alu_result.value;
                            end if;
                        end if;
                        -- Handle pop count
                        if pop_cnt_v /= "00" then
                            new_top := unsigned(fpu_resp.top) + unsigned(pop_cnt_v);
                            fpu_cmd_v.top_wr_en := '1';
                            fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                        end if;
                        -- Update comparison flags in status word
                        -- Check fpu_alu_op_r (not just fpu_opcode) to catch memory-form compares
                        -- which use UOP_FPU_LD with fpu_mem_alu_op=FPU_ALU_CMP
                        -- synthesis translate_off
                        report "FPU_ARITH_EXEC: fpu_alu_op_r=" & fpu_alu_op_t'image(fpu_alu_op_r) &
                               " alu_result.c3=" & std_logic'image(fpu_alu_result.c3) &
                               " c2=" & std_logic'image(fpu_alu_result.c2) &
                               " c0=" & std_logic'image(fpu_alu_result.c0);
                        -- synthesis translate_on
                        if fpu_alu_op_r = FPU_OP_CMP or fpu_alu_op_r = FPU_OP_TST then
                            -- Compare/test: update C3/C2/C0 in status word
                            -- synthesis translate_off
                            report "FPU_ARITH_EXEC: updating SW for CMP/TST, cmp_eflags=" &
                                   std_logic'image(fpu_cmp_eflags_r);
                            -- synthesis translate_on
                            fpu_cmd_v.sw_wr_en := '1';
                            fpu_cmd_v.sw_wr_data := fpu_resp.sw;
                            fpu_cmd_v.sw_wr_data(FPU_SW_C3) := fpu_alu_result.c3;
                            fpu_cmd_v.sw_wr_data(FPU_SW_C2) := fpu_alu_result.c2;
                            fpu_cmd_v.sw_wr_data(FPU_SW_C0) := fpu_alu_result.c0;

                            -- FCOMI/FUCOMI: also write EFLAGS
                            -- FPU condition codes map to EFLAGS:
                            --   C3=0, C2=0, C0=0 (GT): ZF=0, PF=0, CF=0
                            --   C3=0, C2=0, C0=1 (LT): ZF=0, PF=0, CF=1
                            --   C3=1, C2=0, C0=0 (EQ): ZF=1, PF=0, CF=0
                            --   C3=1, C2=1, C0=1 (UN): ZF=1, PF=1, CF=1
                            if fpu_cmp_eflags_r = '1' then
                                -- FCOMI/FUCOMI: write EFLAGS
                                fpu_eflags_wr_en <= '1';
                                fpu_eflags_wr_data <= rf_eflags_out;  -- Start with current EFLAGS
                                fpu_eflags_wr_data(FLAG_ZF) <= fpu_alu_result.c3;  -- ZF = C3
                                fpu_eflags_wr_data(FLAG_PF) <= fpu_alu_result.c2;  -- PF = C2
                                fpu_eflags_wr_data(FLAG_CF) <= fpu_alu_result.c0;  -- CF = C0
                                -- synthesis translate_off
                                report "FPU_ARITH_EXEC: FCOMI writing EFLAGS, c3=" &
                                       std_logic'image(fpu_alu_result.c3) &
                                       " c0=" & std_logic'image(fpu_alu_result.c0) &
                                       " old_eflags=" & to_hstring(rf_eflags_out);
                                -- synthesis translate_on
                            end if;
                        elsif fpu_alu_op_r = FPU_OP_XEXAM then
                            -- FXAM: update all four condition codes C3/C2/C1/C0
                            -- synthesis translate_off
                            report "FPU_ARITH_EXEC: updating SW for FXAM, c3=" &
                                   std_logic'image(fpu_alu_result.c3) &
                                   " c2=" & std_logic'image(fpu_alu_result.c2) &
                                   " c1=" & std_logic'image(fpu_alu_result.c1) &
                                   " c0=" & std_logic'image(fpu_alu_result.c0);
                            -- synthesis translate_on
                            fpu_cmd_v.sw_wr_en := '1';
                            fpu_cmd_v.sw_wr_data := fpu_resp.sw;
                            fpu_cmd_v.sw_wr_data(FPU_SW_C3) := fpu_alu_result.c3;
                            fpu_cmd_v.sw_wr_data(FPU_SW_C2) := fpu_alu_result.c2;
                            fpu_cmd_v.sw_wr_data(FPU_SW_C1) := fpu_alu_result.c1;
                            fpu_cmd_v.sw_wr_data(FPU_SW_C0) := fpu_alu_result.c0;
                        end if;
                        fpu_state <= FPU_IDLE;

                    when FPU_XCHG2 =>
                        -- FXCH second write: ST(i) to ST(0)
                        fpu_cmd_v.reg_wr_en := '1';
                        fpu_cmd_v.reg_wr_idx := fpu_resp.top;
                        fpu_cmd_v.reg_wr_data := fpu_xchg_data;
                        -- synthesis translate_off
                        report "PIPE: FXCH second write, data=" & to_hstring(fpu_xchg_data) &
                               " to idx=" & to_hstring(fpu_resp.top);
                        -- synthesis translate_on
                        fpu_state <= FPU_IDLE;

                    when FPU_XCHG_SETUP =>
                        -- FXCH setup: the read index was set in FPU_IDLE
                        -- Now fpu_resp.reg_rd_data has the correct ST(i) value
                        -- Save it and do the first write
                        fpu_xchg_data <= fpu_resp.reg_rd_data;
                        -- First write: ST(0) to ST(i) position
                        fpu_cmd_v.reg_wr_en := '1';
                        fpu_cmd_v.reg_wr_idx := std_logic_vector(
                            unsigned(fpu_resp.top) + unsigned(st_idx_v));
                        fpu_cmd_v.reg_wr_data := fpu_resp.st0_data;
                        -- synthesis translate_off
                        report "PIPE: FXCH_SETUP, st0=" & to_hstring(fpu_resp.st0_data) &
                               " st_i=" & to_hstring(fpu_resp.reg_rd_data);
                        -- synthesis translate_on
                        fpu_state <= FPU_XCHG2;

                    when FPU_XCHG1 =>
                        -- FXCH first write complete, do second write
                        -- (This state not currently used, reserved for future)
                        fpu_state <= FPU_XCHG2;

                    when FPU_STSW_AX_RD =>
                        -- FNSTSW AX: EAX read is now available in rf_rd_data_a
                        -- Merge FPU SW into low 16 bits, preserve upper 16 bits
                        fpu_gpr_wr_en <= '1';
                        fpu_gpr_wr_data <= rf_rd_data_a(31 downto 16) & fpu_resp.sw;
                        fpu_gpr_rd_req <= '0';  -- Clear read request
                        -- synthesis translate_off
                        report "PIPE: FNSTSW AX: sw=" & to_hstring(fpu_resp.sw) &
                               " eax=" & to_hstring(rf_rd_data_a) &
                               " result=" & to_hstring(rf_rd_data_a(31 downto 16) & fpu_resp.sw);
                        -- synthesis translate_on
                        fpu_state <= FPU_IDLE;

                    when FPU_DIV_WAIT =>
                        -- Wait for iterative divider to complete
                        if fpu_div_done = '1' then
                            fpu_cmd_v.reg_wr_en := '1';
                            fpu_cmd_v.reg_wr_data := fpu_div_result;
                            if dst_st0_v = '1' then
                                fpu_cmd_v.reg_wr_idx := fpu_resp.top;
                            else
                                fpu_cmd_v.reg_wr_idx := std_logic_vector(
                                    unsigned(fpu_resp.top) + unsigned(st_idx_v));
                            end if;
                            -- Merge exception flags into status word (sticky OR)
                            fpu_cmd_v.sw_wr_en := '1';
                            fpu_cmd_v.sw_wr_data := fpu_resp.sw;
                            fpu_cmd_v.sw_wr_data(FPU_SW_IE) := fpu_resp.sw(FPU_SW_IE) or fpu_div_flags.ie;
                            fpu_cmd_v.sw_wr_data(FPU_SW_DE) := fpu_resp.sw(FPU_SW_DE) or fpu_div_flags.de;
                            fpu_cmd_v.sw_wr_data(FPU_SW_ZE) := fpu_resp.sw(FPU_SW_ZE) or fpu_div_flags.ze;
                            fpu_cmd_v.sw_wr_data(FPU_SW_OE) := fpu_resp.sw(FPU_SW_OE) or fpu_div_flags.oe;
                            fpu_cmd_v.sw_wr_data(FPU_SW_UE) := fpu_resp.sw(FPU_SW_UE) or fpu_div_flags.ue;
                            fpu_cmd_v.sw_wr_data(FPU_SW_PE) := fpu_resp.sw(FPU_SW_PE) or fpu_div_flags.pe;
                            -- Handle pop count
                            if pop_cnt_v /= "00" then
                                new_top := unsigned(fpu_resp.top) + unsigned(pop_cnt_v);
                                fpu_cmd_v.top_wr_en := '1';
                                fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                            end if;
                            fpu_state <= FPU_IDLE;
                        end if;

                    when FPU_SQRT_WAIT =>
                        -- Wait for iterative sqrt to complete
                        if fpu_sqrt_done = '1' then
                            fpu_cmd_v.reg_wr_en := '1';
                            fpu_cmd_v.reg_wr_data := fpu_sqrt_result;
                            if dst_st0_v = '1' then
                                fpu_cmd_v.reg_wr_idx := fpu_resp.top;
                            else
                                fpu_cmd_v.reg_wr_idx := std_logic_vector(
                                    unsigned(fpu_resp.top) + unsigned(st_idx_v));
                            end if;
                            -- Merge exception flags into status word (sticky OR)
                            fpu_cmd_v.sw_wr_en := '1';
                            fpu_cmd_v.sw_wr_data := fpu_resp.sw;
                            fpu_cmd_v.sw_wr_data(FPU_SW_IE) := fpu_resp.sw(FPU_SW_IE) or fpu_sqrt_flags.ie;
                            fpu_cmd_v.sw_wr_data(FPU_SW_DE) := fpu_resp.sw(FPU_SW_DE) or fpu_sqrt_flags.de;
                            fpu_cmd_v.sw_wr_data(FPU_SW_ZE) := fpu_resp.sw(FPU_SW_ZE) or fpu_sqrt_flags.ze;
                            fpu_cmd_v.sw_wr_data(FPU_SW_OE) := fpu_resp.sw(FPU_SW_OE) or fpu_sqrt_flags.oe;
                            fpu_cmd_v.sw_wr_data(FPU_SW_UE) := fpu_resp.sw(FPU_SW_UE) or fpu_sqrt_flags.ue;
                            fpu_cmd_v.sw_wr_data(FPU_SW_PE) := fpu_resp.sw(FPU_SW_PE) or fpu_sqrt_flags.pe;
                            -- Handle pop count
                            if pop_cnt_v /= "00" then
                                new_top := unsigned(fpu_resp.top) + unsigned(pop_cnt_v);
                                fpu_cmd_v.top_wr_en := '1';
                                fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                            end if;
                            fpu_state <= FPU_IDLE;
                        end if;

                    when FPU_ADDSUB_WAIT =>
                        -- Wait for pipelined add/sub/cmp/frndint to complete
                        if fpu_addsub_done = '1' then
                            -- CMP/TST: update condition codes, no register write
                            if fpu_addsub_op_r = FPU_OP_CMP or fpu_addsub_op_r = FPU_OP_TST then
                                fpu_cmd_v.sw_wr_en := '1';
                                fpu_cmd_v.sw_wr_data := fpu_resp.sw;
                                fpu_cmd_v.sw_wr_data(FPU_SW_C3) := fpu_addsub_result.c3;
                                fpu_cmd_v.sw_wr_data(FPU_SW_C2) := fpu_addsub_result.c2;
                                fpu_cmd_v.sw_wr_data(FPU_SW_C0) := fpu_addsub_result.c0;
                                -- FCOMI/FUCOMI: also write EFLAGS
                                if fpu_cmp_eflags_r = '1' then
                                    fpu_eflags_wr_en <= '1';
                                    fpu_eflags_wr_data <= rf_eflags_out;
                                    fpu_eflags_wr_data(FLAG_ZF) <= fpu_addsub_result.c3;
                                    fpu_eflags_wr_data(FLAG_PF) <= fpu_addsub_result.c2;
                                    fpu_eflags_wr_data(FLAG_CF) <= fpu_addsub_result.c0;
                                end if;
                            else
                                -- ADD/SUB/FRNDINT: write result to register
                                fpu_cmd_v.reg_wr_en := '1';
                                fpu_cmd_v.reg_wr_data := fpu_addsub_result.value;
                                if dst_st0_v = '1' then
                                    fpu_cmd_v.reg_wr_idx := fpu_resp.top;
                                else
                                    fpu_cmd_v.reg_wr_idx := std_logic_vector(
                                        unsigned(fpu_resp.top) + unsigned(st_idx_v));
                                end if;
                            end if;
                            -- Merge exception flags into status word (sticky OR)
                            fpu_cmd_v.sw_wr_en := '1';
                            fpu_cmd_v.sw_wr_data := fpu_resp.sw;
                            -- Preserve C3/C2/C0 from CMP path above
                            if fpu_addsub_op_r = FPU_OP_CMP or fpu_addsub_op_r = FPU_OP_TST then
                                fpu_cmd_v.sw_wr_data(FPU_SW_C3) := fpu_addsub_result.c3;
                                fpu_cmd_v.sw_wr_data(FPU_SW_C2) := fpu_addsub_result.c2;
                                fpu_cmd_v.sw_wr_data(FPU_SW_C0) := fpu_addsub_result.c0;
                            end if;
                            fpu_cmd_v.sw_wr_data(FPU_SW_IE) := fpu_resp.sw(FPU_SW_IE) or fpu_addsub_result.flags.ie;
                            fpu_cmd_v.sw_wr_data(FPU_SW_DE) := fpu_resp.sw(FPU_SW_DE) or fpu_addsub_result.flags.de;
                            fpu_cmd_v.sw_wr_data(FPU_SW_ZE) := fpu_resp.sw(FPU_SW_ZE) or fpu_addsub_result.flags.ze;
                            fpu_cmd_v.sw_wr_data(FPU_SW_OE) := fpu_resp.sw(FPU_SW_OE) or fpu_addsub_result.flags.oe;
                            fpu_cmd_v.sw_wr_data(FPU_SW_UE) := fpu_resp.sw(FPU_SW_UE) or fpu_addsub_result.flags.ue;
                            fpu_cmd_v.sw_wr_data(FPU_SW_PE) := fpu_resp.sw(FPU_SW_PE) or fpu_addsub_result.flags.pe;
                            -- Handle pop count
                            if pop_cnt_v /= "00" then
                                new_top := unsigned(fpu_resp.top) + unsigned(pop_cnt_v);
                                fpu_cmd_v.top_wr_en := '1';
                                fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                            end if;
                            fpu_state <= FPU_IDLE;
                        end if;

                    when FPU_MUL_WAIT =>
                        -- Wait for pipelined multiplier to complete
                        if fpu_mul_done = '1' then
                            fpu_cmd_v.reg_wr_en := '1';
                            fpu_cmd_v.reg_wr_data := fpu_mul_result;
                            if dst_st0_v = '1' then
                                fpu_cmd_v.reg_wr_idx := fpu_resp.top;
                            else
                                fpu_cmd_v.reg_wr_idx := std_logic_vector(
                                    unsigned(fpu_resp.top) + unsigned(st_idx_v));
                            end if;
                            -- Merge exception flags into status word (sticky OR)
                            fpu_cmd_v.sw_wr_en := '1';
                            fpu_cmd_v.sw_wr_data := fpu_resp.sw;
                            fpu_cmd_v.sw_wr_data(FPU_SW_IE) := fpu_resp.sw(FPU_SW_IE) or fpu_mul_flags.ie;
                            fpu_cmd_v.sw_wr_data(FPU_SW_DE) := fpu_resp.sw(FPU_SW_DE) or fpu_mul_flags.de;
                            fpu_cmd_v.sw_wr_data(FPU_SW_ZE) := fpu_resp.sw(FPU_SW_ZE) or fpu_mul_flags.ze;
                            fpu_cmd_v.sw_wr_data(FPU_SW_OE) := fpu_resp.sw(FPU_SW_OE) or fpu_mul_flags.oe;
                            fpu_cmd_v.sw_wr_data(FPU_SW_UE) := fpu_resp.sw(FPU_SW_UE) or fpu_mul_flags.ue;
                            fpu_cmd_v.sw_wr_data(FPU_SW_PE) := fpu_resp.sw(FPU_SW_PE) or fpu_mul_flags.pe;
                            -- Handle pop count
                            if pop_cnt_v /= "00" then
                                new_top := unsigned(fpu_resp.top) + unsigned(pop_cnt_v);
                                fpu_cmd_v.top_wr_en := '1';
                                fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                            end if;
                            fpu_state <= FPU_IDLE;
                        end if;

                    when FPU_SEQ_WAIT =>
                        -- Wait for sequencer to complete
                        if fpu_seq_done = '1' then
                            -- Write result to ST(0)
                            fpu_cmd_v.reg_wr_en := '1';
                            fpu_cmd_v.reg_wr_idx := fpu_resp.top;
                            fpu_cmd_v.reg_wr_data := fpu_seq_output;
                            fpu_state <= FPU_IDLE;
                        end if;

                    when FPU_MEM_RD1 =>
                        -- Issue first memory read
                        -- Set request signal, main AXI logic will issue the read
                        fpu_mem_rd_req <= '1';
                        -- synthesis translate_off
                        report "FPU_MEM_RD1: requesting read from addr=" & to_hstring(fpu_mem_addr_i);
                        -- synthesis translate_on
                        fpu_state <= FPU_MEM_RD1_WAIT;

                    when FPU_MEM_RD1_WAIT =>
                        -- Wait for memory response
                        fpu_mem_rd_req <= '0';  -- Clear request after transition
                        if ar_for_fpu = '1' and axi_rvalid = '1' then
                            fpu_mem_dword1 <= axi_rdata;
                            -- synthesis translate_off
                            report "FPU_MEM_RD1: got data=" & to_hstring(axi_rdata);
                            -- synthesis translate_on
                            if fpu_mem_size = FPU_MEM_SIZE_32FP or
                               fpu_mem_size = FPU_MEM_SIZE_32INT or
                               fpu_mem_size = FPU_MEM_SIZE_16INT then
                                -- 16 or 32-bit: convert and done
                                fpu_state <= FPU_MEM_CONV;
                            else
                                -- 64-bit or 80-bit: need more reads
                                fpu_mem_addr_i <= std_logic_vector(unsigned(fpu_mem_addr_i) + 4);
                                fpu_state <= FPU_MEM_RD2;
                            end if;
                        end if;

                    when FPU_MEM_RD2 =>
                        fpu_mem_rd_req <= '1';  -- Request second read
                        fpu_state <= FPU_MEM_RD2_WAIT;

                    when FPU_MEM_RD2_WAIT =>
                        fpu_mem_rd_req <= '0';  -- Clear request
                        if ar_for_fpu = '1' and axi_rvalid = '1' then
                            fpu_mem_dword2 <= axi_rdata;
                            if fpu_mem_size = FPU_MEM_SIZE_64FP or
                               fpu_mem_size = FPU_MEM_SIZE_64INT then
                                -- 64-bit: convert and done
                                fpu_state <= FPU_MEM_CONV;
                            else
                                -- 80-bit: need third read
                                fpu_mem_addr_i <= std_logic_vector(unsigned(fpu_mem_addr_i) + 4);
                                fpu_state <= FPU_MEM_RD3;
                            end if;
                        end if;

                    when FPU_MEM_RD3 =>
                        fpu_mem_rd_req <= '1';  -- Request third read
                        fpu_state <= FPU_MEM_RD3_WAIT;

                    when FPU_MEM_RD3_WAIT =>
                        fpu_mem_rd_req <= '0';  -- Clear request
                        if ar_for_fpu = '1' and axi_rvalid = '1' then
                            fpu_mem_word3 <= axi_rdata(15 downto 0);
                            fpu_state <= FPU_MEM_CONV;
                        end if;

                    when FPU_MEM_CONV =>
                        -- Convert loaded value to ext80 format (use variable for same-cycle use)
                        case fpu_mem_size is
                            when FPU_MEM_SIZE_32FP =>
                                conv_result_v := float32_to_ext80(fpu_mem_dword1);
                            when FPU_MEM_SIZE_64FP =>
                                conv_result_v := float64_to_ext80(fpu_mem_dword2 & fpu_mem_dword1);
                            when FPU_MEM_SIZE_80FP =>
                                conv_result_v := fpu_mem_word3 & fpu_mem_dword2 & fpu_mem_dword1;
                            when FPU_MEM_SIZE_16INT =>
                                conv_result_v := int16_to_ext80(fpu_mem_dword1(15 downto 0));
                            when FPU_MEM_SIZE_32INT =>
                                conv_result_v := int32_to_ext80(fpu_mem_dword1);
                            when FPU_MEM_SIZE_64INT =>
                                conv_result_v := int64_to_ext80(fpu_mem_dword2 & fpu_mem_dword1);
                            when FPU_MEM_SIZE_80BCD =>
                                conv_result_v := bcd80_to_ext80(fpu_mem_word3 & fpu_mem_dword2 & fpu_mem_dword1);
                            when others =>
                                conv_result_v := (others => '0');
                        end case;
                        -- Store to signal for FPU_MEM_ARITH (next cycle)
                        fpu_conv_result <= conv_result_v;
                        -- Check if this is a memory-form arithmetic (alu_op != NONE) or pure load (alu_op = NONE)
                        -- Use latched fpu_mem_alu_op since alu_op_v may be corrupted by next uop
                        -- synthesis translate_off
                        report "FPU_MEM_CONV: fpu_mem_alu_op=" & to_hstring(fpu_mem_alu_op) &
                               " conv_result=" & to_hstring(conv_result_v);
                        -- synthesis translate_on
                        if fpu_mem_alu_op /= FPU_ALU_NONE then
                            -- Memory-form arithmetic: go to FPU_MEM_ARITH
                            -- synthesis translate_off
                            report "FPU_MEM_CONV: going to FPU_MEM_ARITH";
                            -- synthesis translate_on
                            fpu_state <= FPU_MEM_ARITH;
                        else
                            -- Check if this is FLDCW/FLDENV (control word load) vs pure FLD
                            if fpu_ctrl_subop = FPU_CTRL_LDCW then
                                -- FLDCW/FLDENV: Set control word from loaded memory value
                                fpu_cmd_v.cw_wr_en := '1';
                                fpu_cmd_v.cw_wr_data := fpu_mem_dword1(15 downto 0);  -- Use raw 16-bit value
                                -- Clear ctrl subop for next operation
                                fpu_ctrl_subop <= (others => '0');
                            else
                                -- Pure FLD: Push onto FPU stack
                                new_top := unsigned(fpu_resp.top) - 1;
                                fpu_cmd_v.top_wr_en := '1';
                                fpu_cmd_v.top_wr_data := std_logic_vector(new_top);
                                fpu_cmd_v.reg_wr_en := '1';
                                fpu_cmd_v.reg_wr_idx := std_logic_vector(new_top);
                                fpu_cmd_v.reg_wr_data := conv_result_v;  -- Use variable for immediate value
                                -- Mark new_top as valid in tag word
                                tw_new := fpu_resp.tw;
                                set_tw_field(tw_new, new_top, "00");
                                fpu_cmd_v.tw_wr_en := '1';
                                fpu_cmd_v.tw_wr_data := tw_new;
                            end if;
                            fpu_state <= FPU_IDLE;
                        end if;

                    when FPU_MEM_ARITH =>
                        -- Memory-form arithmetic: ST(0) op [mem] (or swapped for FSUBR/FDIVR)
                        -- Set up ALU: operand_a = ST(0), operand_b = loaded value
                        -- For FSUBR/FDIVR (swap_ops=1), swap operands
                        if fpu_mem_swap_ops = '1' then
                            fpu_alu_a_r <= fpu_conv_result;  -- [mem]
                            fpu_alu_b_r <= fpu_resp.st0_data;     -- ST(0)
                        else
                            fpu_alu_a_r <= fpu_resp.st0_data;     -- ST(0)
                            fpu_alu_b_r <= fpu_conv_result;  -- [mem]
                        end if;
                        -- Convert latched fpu_mem_alu_op to fpu_alu_op_t
                        -- (alu_op_v may be corrupted by next uop during multi-cycle mem ops)
                        case fpu_mem_alu_op is
                            when FPU_ALU_ADD   => fpu_alu_op_r <= FPU_OP_ADD;
                            when FPU_ALU_SUB   => fpu_alu_op_r <= FPU_OP_SUB;
                            when FPU_ALU_MUL   => fpu_alu_op_r <= FPU_OP_MUL;
                            when FPU_ALU_DIV   => fpu_alu_op_r <= FPU_OP_DIV;
                            when FPU_ALU_CMP   => fpu_alu_op_r <= FPU_OP_CMP;
                            when others        => fpu_alu_op_r <= FPU_OP_ADD;
                        end case;
                        -- synthesis translate_off
                        report "FPU_MEM_ARITH: st0=" & to_hstring(fpu_resp.st0_data) &
                               " mem_val=" & to_hstring(fpu_conv_result) &
                               " alu_op=" & to_hstring("000" & fpu_mem_alu_op) &
                               " swap=" & std_logic'image(fpu_mem_swap_ops);
                        -- synthesis translate_on
                        -- Route to pipelined/iterative units
                        if fpu_mem_alu_op = FPU_ALU_DIV then
                            fpu_div_start_r <= '1';
                            fpu_state <= FPU_DIV_WAIT;
                        elsif fpu_mem_alu_op = FPU_ALU_MUL then
                            fpu_mul_start_r <= '1';
                            fpu_state <= FPU_MUL_WAIT;
                        elsif fpu_mem_alu_op = FPU_ALU_ADD or fpu_mem_alu_op = FPU_ALU_SUB or
                              fpu_mem_alu_op = FPU_ALU_CMP then
                            fpu_addsub_start_r <= '1';
                            -- Direct mapping from fpu_mem_alu_op (not stale fpu_alu_op_r signal)
                            case fpu_mem_alu_op is
                                when FPU_ALU_ADD => fpu_addsub_op_r <= FPU_OP_ADD;
                                when FPU_ALU_SUB => fpu_addsub_op_r <= FPU_OP_SUB;
                                when FPU_ALU_CMP => fpu_addsub_op_r <= FPU_OP_CMP;
                                when others      => fpu_addsub_op_r <= FPU_OP_ADD;
                            end case;
                            fpu_state <= FPU_ADDSUB_WAIT;
                        else
                            fpu_state <= FPU_ARITH_EXEC;
                        end if;

                    when FPU_MEM_WR1 =>
                        -- Convert ST(0) to target format and write first dword
                        case fpu_mem_size is
                            when FPU_MEM_SIZE_32FP =>
                                fpu_mem_wr_data <= ext80_to_float32(fpu_store_data);
                            when FPU_MEM_SIZE_64FP =>
                                fpu_wr_conv <= x"0000" & ext80_to_float64(fpu_store_data);
                                fpu_mem_wr_data <= ext80_to_float64(fpu_store_data)(31 downto 0);
                            when FPU_MEM_SIZE_80FP =>
                                fpu_wr_conv <= fpu_store_data;
                                fpu_mem_wr_data <= fpu_store_data(31 downto 0);
                            when FPU_MEM_SIZE_16INT =>
                                fpu_mem_wr_data <= x"0000" & ext80_to_int16(fpu_store_data);
                            when FPU_MEM_SIZE_32INT =>
                                fpu_mem_wr_data <= ext80_to_int32(fpu_store_data);
                            when FPU_MEM_SIZE_64INT =>
                                fpu_wr_conv <= x"0000" & ext80_to_int64(fpu_store_data);
                                fpu_mem_wr_data <= ext80_to_int64(fpu_store_data)(31 downto 0);
                            when FPU_MEM_SIZE_80BCD =>
                                fpu_wr_conv <= ext80_to_bcd80(fpu_store_data);
                                fpu_mem_wr_data <= ext80_to_bcd80(fpu_store_data)(31 downto 0);
                            when others =>
                                fpu_mem_wr_data <= (others => '0');
                        end case;
                        fpu_mem_wr_req <= '1';
                        fpu_state <= FPU_MEM_WR1_WAIT;

                    when FPU_MEM_WR1_WAIT =>
                        -- Keep wr_req asserted until AXI gen accepts it (sets aw_for_fpu)
                        if aw_for_fpu = '1' then
                            fpu_mem_wr_req <= '0';
                        end if;
                        -- Wait for AXI write to complete (bvalid received when aw_for_fpu=1)
                        if aw_for_fpu = '1' and axi_bvalid = '1' then
                            -- synthesis translate_off
                            report "FPU_MEM_WR1_WAIT: write complete to addr=" & to_hstring(fpu_mem_addr_i);
                            -- synthesis translate_on
                            if fpu_mem_size = FPU_MEM_SIZE_32FP or
                               fpu_mem_size = FPU_MEM_SIZE_32INT or
                               fpu_mem_size = FPU_MEM_SIZE_16INT then
                                fpu_state <= FPU_IDLE;
                            else
                                fpu_mem_addr_i <= std_logic_vector(unsigned(fpu_mem_addr_i) + 4);
                                fpu_state <= FPU_MEM_WR2;
                            end if;
                        end if;

                    when FPU_MEM_WR2 =>
                        -- Write second dword
                        case fpu_mem_size is
                            when FPU_MEM_SIZE_64FP =>
                                fpu_mem_wr_data <= fpu_wr_conv(63 downto 32);
                            when FPU_MEM_SIZE_64INT =>
                                fpu_mem_wr_data <= fpu_wr_conv(63 downto 32);
                            when FPU_MEM_SIZE_80FP =>
                                fpu_mem_wr_data <= fpu_wr_conv(63 downto 32);
                            when FPU_MEM_SIZE_80BCD =>
                                fpu_mem_wr_data <= fpu_wr_conv(63 downto 32);
                            when others =>
                                fpu_mem_wr_data <= (others => '0');
                        end case;
                        fpu_mem_wr_req <= '1';
                        fpu_state <= FPU_MEM_WR2_WAIT;

                    when FPU_MEM_WR2_WAIT =>
                        -- Keep wr_req asserted until AXI gen accepts it (sets aw_for_fpu)
                        if aw_for_fpu = '1' then
                            fpu_mem_wr_req <= '0';
                        end if;
                        -- Wait for AXI write to complete (bvalid received when aw_for_fpu=1)
                        if aw_for_fpu = '1' and axi_bvalid = '1' then
                            -- synthesis translate_off
                            report "FPU_MEM_WR2_WAIT: write complete to addr=" & to_hstring(fpu_mem_addr_i);
                            -- synthesis translate_on
                            if fpu_mem_size = FPU_MEM_SIZE_64FP or
                               fpu_mem_size = FPU_MEM_SIZE_64INT then
                                fpu_state <= FPU_IDLE;
                            else
                                fpu_mem_addr_i <= std_logic_vector(unsigned(fpu_mem_addr_i) + 4);
                                fpu_state <= FPU_MEM_WR3;
                            end if;
                        end if;

                    when FPU_MEM_WR3 =>
                        -- Write third word (80-bit only)
                        fpu_mem_wr_data <= x"0000" & fpu_wr_conv(79 downto 64);
                        fpu_mem_wr_req <= '1';
                        fpu_state <= FPU_MEM_WR3_WAIT;

                    when FPU_MEM_WR3_WAIT =>
                        -- Keep wr_req asserted until AXI gen accepts it (sets aw_for_fpu)
                        if aw_for_fpu = '1' then
                            fpu_mem_wr_req <= '0';
                        end if;
                        -- Wait for AXI write to complete (bvalid received when aw_for_fpu=1)
                        if aw_for_fpu = '1' and axi_bvalid = '1' then
                            -- synthesis translate_off
                            report "FPU_MEM_WR3_WAIT: write complete to addr=" & to_hstring(fpu_mem_addr_i);
                            -- synthesis translate_on
                            fpu_state <= FPU_IDLE;
                        end if;

                    when FPU_STENV_WR =>
                        -- FNSTENV: mux write data based on step and format
                        if fpu_mem_size = FPU_MEM_SIZE_14ENV then
                            -- 14-byte (16-bit mode): 2 words packed per dword
                            case safe_to_nat(fpu_env_step) is
                                when 0 => fpu_mem_wr_data <= fpu_resp.sw & fpu_resp.cw;
                                when 1 => fpu_mem_wr_data <= x"0000" & fpu_resp.tw;  -- FIP:TW
                                when others => fpu_mem_wr_data <= (others => '0');    -- FCS:FDP, FDS:pad
                            end case;
                        else
                            -- 28-byte (32-bit mode): one value per dword
                            case safe_to_nat(fpu_env_step) is
                                when 0 => fpu_mem_wr_data <= x"0000" & fpu_resp.cw;
                                when 1 => fpu_mem_wr_data <= x"0000" & fpu_resp.sw;
                                when 2 => fpu_mem_wr_data <= x"0000" & fpu_resp.tw;
                                when others => fpu_mem_wr_data <= (others => '0');  -- FIP/FCS/FDP/FDS
                            end case;
                        end if;
                        fpu_mem_wr_req <= '1';
                        fpu_state <= FPU_STENV_WR_WAIT;

                    when FPU_STENV_WR_WAIT =>
                        -- FNSTENV: wait for AXI write response
                        if aw_for_fpu = '1' then
                            fpu_mem_wr_req <= '0';
                        end if;
                        if aw_for_fpu = '1' and axi_bvalid = '1' then
                            -- 14-byte: 4 writes (step 0-3), 28-byte: 7 writes (step 0-6)
                            if (fpu_mem_size = FPU_MEM_SIZE_14ENV and fpu_env_step = 3) or
                               (fpu_mem_size /= FPU_MEM_SIZE_14ENV and fpu_env_step = 6) then
                                -- All writes done; mask all CW exceptions per x87 spec
                                fpu_cmd_v.cw_wr_en := '1';
                                fpu_cmd_v.cw_wr_data := fpu_resp.cw;
                                fpu_cmd_v.cw_wr_data(5 downto 0) := "111111";
                                fpu_state <= FPU_IDLE;
                            else
                                fpu_env_step <= fpu_env_step + 1;
                                fpu_mem_addr_i <= std_logic_vector(unsigned(fpu_mem_addr_i) + 4);
                                fpu_state <= FPU_STENV_WR;
                            end if;
                        end if;

                    when FPU_LDENV_RD =>
                        -- FLDENV: issue AXI read
                        fpu_mem_rd_req <= '1';
                        fpu_state <= FPU_LDENV_RD_WAIT;

                    when FPU_LDENV_RD_WAIT =>
                        -- FLDENV: wait for AXI read response
                        fpu_mem_rd_req <= '0';
                        if ar_for_fpu = '1' and axi_rvalid = '1' then
                            if fpu_mem_size = FPU_MEM_SIZE_14ENV then
                                -- 14-byte (16-bit mode): packed format
                                case safe_to_nat(fpu_env_step) is
                                    when 0 =>
                                        -- dword at +0 = SW:CW (upper 16 = SW, lower 16 = CW)
                                        fpu_env_cw <= axi_rdata(15 downto 0);
                                        fpu_env_sw <= axi_rdata(31 downto 16);
                                        fpu_env_step <= fpu_env_step + 1;
                                        fpu_mem_addr_i <= std_logic_vector(unsigned(fpu_mem_addr_i) + 4);
                                        fpu_state <= FPU_LDENV_RD;
                                    when 1 =>
                                        -- dword at +4 = FIP:TW (lower 16 = TW)
                                        -- Apply CW, SW, TW, TOP
                                        fpu_cmd_v.cw_wr_en := '1';
                                        fpu_cmd_v.cw_wr_data := fpu_env_cw;
                                        fpu_cmd_v.sw_wr_en := '1';
                                        fpu_cmd_v.sw_wr_data := fpu_env_sw;
                                        fpu_cmd_v.tw_wr_en := '1';
                                        fpu_cmd_v.tw_wr_data := axi_rdata(15 downto 0);
                                        fpu_cmd_v.top_wr_en := '1';
                                        fpu_cmd_v.top_wr_data := fpu_env_sw(13 downto 11);
                                        fpu_ctrl_subop <= (others => '0');
                                        fpu_state <= FPU_IDLE;
                                    when others =>
                                        fpu_state <= FPU_IDLE;
                                end case;
                            else
                                -- 28-byte (32-bit mode): one value per dword
                                case safe_to_nat(fpu_env_step) is
                                    when 0 =>
                                        -- Latch CW
                                        fpu_env_cw <= axi_rdata(15 downto 0);
                                        fpu_env_step <= fpu_env_step + 1;
                                        fpu_mem_addr_i <= std_logic_vector(unsigned(fpu_mem_addr_i) + 4);
                                        fpu_state <= FPU_LDENV_RD;
                                    when 1 =>
                                        -- Latch SW
                                        fpu_env_sw <= axi_rdata(15 downto 0);
                                        fpu_env_step <= fpu_env_step + 1;
                                        fpu_mem_addr_i <= std_logic_vector(unsigned(fpu_mem_addr_i) + 4);
                                        fpu_state <= FPU_LDENV_RD;
                                    when 2 =>
                                        -- Apply CW, SW, TW, TOP
                                        fpu_cmd_v.cw_wr_en := '1';
                                        fpu_cmd_v.cw_wr_data := fpu_env_cw;
                                        fpu_cmd_v.sw_wr_en := '1';
                                        fpu_cmd_v.sw_wr_data := fpu_env_sw;
                                        fpu_cmd_v.tw_wr_en := '1';
                                        fpu_cmd_v.tw_wr_data := axi_rdata(15 downto 0);
                                        fpu_cmd_v.top_wr_en := '1';
                                        fpu_cmd_v.top_wr_data := fpu_env_sw(13 downto 11);
                                        fpu_ctrl_subop <= (others => '0');
                                        fpu_state <= FPU_IDLE;
                                    when others =>
                                        fpu_state <= FPU_IDLE;
                                end case;
                            end if;
                        end if;

                end case;

                fpu_cmd_r <= fpu_cmd_v;
            end if;
        end if;
    end process;

end architecture rtl;
