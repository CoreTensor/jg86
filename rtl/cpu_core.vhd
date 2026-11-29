-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Core
-- VHDL-2008
-- Integrates: regfile, ALU, decoder, executor, microcode ROM, fetch_ctrl, icache, ifetch_buffer
-- Split architecture: decoder (front-end) + executor (back-end)
-- Correct fetch path: Memory <- Arbiter <- I-Cache <- fetch_ctrl <- ifetch_buffer <- Decoder

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.decode_pkg.all;
use work.paging_pkg.all;
use work.frontend_pkg.all;
use work.cache_pkg.all;
use work.uop_pkg.all;

entity cpu_core is
    generic (
        -- Core identity for multi-core SoC
        G_CORE_ID   : natural := 0;
        G_NUM_CORES : natural := 1;
        -- Reset vector configuration
        -- For Intel-spec compliance: G_RESET_CS_BASE=0xFFFF0000, G_RESET_CS_SEL=0xF000, G_RESET_EIP=0x0000FFF0
        -- For test harness: G_RESET_CS_BASE=0x00000000, G_RESET_CS_SEL=0x0000, G_RESET_EIP=0x00000000
        G_RESET_CS_BASE : std_logic_vector(31 downto 0) := x"FFFF0000";
        G_RESET_CS_SEL  : std_logic_vector(15 downto 0) := x"F000";
        G_RESET_EIP     : std_logic_vector(31 downto 0) := x"0000FFF0"
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- AXI4 master interface (to memory)
        axi_mem_out : out axi4_master_out_t;
        axi_mem_in  : in  axi4_slave_out_t;

        -- A20 Gate control (0 = disabled/wrapped, 1 = enabled)
        a20_enable  : in  std_logic := '1';

        -- Status outputs
        halted      : out std_logic;
        eip_out     : out word_t;
        eflags_out  : out word_t;

        -- Debug outputs for difftest (expose GPRs for self-checking tests)
        dbg_eax_out : out word_t;
        dbg_ebx_out : out word_t;
        dbg_ecx_out : out word_t;
        dbg_edx_out : out word_t;
        dbg_esi_out : out word_t;
        dbg_edi_out : out word_t;
        dbg_ebp_out : out word_t;
        dbg_esp_out : out word_t;

        -- Debug outputs for control registers
        dbg_cr0_out : out word_t;
        dbg_cr2_out : out word_t;
        dbg_cr3_out : out word_t;
        dbg_cr4_out : out word_t;
        -- GDTR/IDTR debug outputs
        dbg_gdtr_base  : out word_t;
        dbg_gdtr_limit : out std_logic_vector(15 downto 0);
        dbg_idtr_base  : out word_t;
        dbg_idtr_limit : out std_logic_vector(15 downto 0);

        -- I/O bus interface (separate from Wishbone memory bus)
        io_addr     : out std_logic_vector(15 downto 0);
        io_data_out : out word_t;
        io_data_in  : in  word_t := (others => '0');
        io_read     : out std_logic;
        io_write    : out std_logic;
        io_ready    : in  std_logic := '1';

        -- Bus lock interface for multi-core SoC
        -- Assert during atomic operations (LOCK prefix, CMPXCHG8B)
        -- SoC interconnect should block other masters when asserted
        bus_lock_hold : out std_logic;

        -- Snoop interface for multi-core cache coherency
        -- Coherency controller broadcasts write transactions for invalidation
        snoop_req     : in  std_logic := '0';            -- Snoop request valid
        snoop_addr    : in  word_t := (others => '0');   -- Address to snoop
        snoop_inv     : in  std_logic := '0';            -- Invalidate line
        snoop_ack     : out std_logic;                   -- Snoop acknowledged

        -- CLFLUSH broadcast interface (multi-core)
        clflush_req   : out std_logic;                   -- CLFLUSH broadcast request
        clflush_addr  : out word_t;                      -- CLFLUSH address
        clflush_ack   : in  std_logic := '1';            -- Broadcast acknowledged

        -- External interrupt interface
        intr        : in  std_logic := '0';              -- Maskable interrupt request (active high)
        intr_vector : in  std_logic_vector(7 downto 0) := x"00";  -- Interrupt vector (0-255)
        nmi         : in  std_logic := '0';              -- Non-maskable interrupt (edge-triggered)
        intr_ack    : out std_logic                      -- Interrupt acknowledged
    );
end entity cpu_core;

architecture rtl of cpu_core is

    ---------------------------------------------------------------------------
    -- Register File Signals
    ---------------------------------------------------------------------------
    signal rf_rd_addr_a : reg_addr_t := (others => '0');
    signal rf_rd_data_a : word_t := (others => '0');
    signal rf_rd_addr_b : reg_addr_t := (others => '0');
    signal rf_rd_data_b : word_t := (others => '0');
    signal rf_wr_en     : std_logic := '0';
    signal rf_wr_addr   : reg_addr_t := (others => '0');
    signal rf_wr_data   : word_t := (others => '0');
    signal rf_wr2_en    : std_logic := '0';
    signal rf_wr2_addr  : reg_addr_t := (others => '0');
    signal rf_wr2_data  : word_t := (others => '0');
    signal rf_bypass_en : std_logic := '0';

    signal rf_eip_out   : word_t := (others => '0');
    signal rf_eip_in    : word_t := (others => '0');
    signal rf_eip_we    : std_logic := '0';

    signal rf_eflags_out : word_t := (others => '0');
    signal rf_eflags_in  : word_t := (others => '0');
    signal rf_eflags_we  : std_logic := '0';
    signal exec_eflags_in : word_t := (others => '0');  -- EFLAGS from executor
    signal exec_eflags_we : std_logic := '0';
    signal exec_eip_in    : word_t := (others => '0');  -- EIP from executor
    signal exec_eip_we    : std_logic := '0';

    -- Executor GPR read/write signals (before muxing)
    signal exec_rf_rd_addr_a : reg_addr_t := (others => '0');
    signal exec_rf_rd_addr_b : reg_addr_t := (others => '0');
    signal exec_rf_wr_en     : std_logic := '0';
    signal exec_rf_wr_addr   : reg_addr_t := (others => '0');
    signal exec_rf_wr_data   : word_t := (others => '0');
    signal exec_rf_wr2_en    : std_logic := '0';
    signal exec_rf_wr2_addr  : reg_addr_t := (others => '0');
    signal exec_rf_wr2_data  : word_t := (others => '0');

    -- Debug outputs from regfile
    signal rf_dbg_eax : word_t := (others => '0');
    signal rf_dbg_ebx : word_t := (others => '0');
    signal rf_dbg_ecx : word_t := (others => '0');
    signal rf_dbg_edx : word_t := (others => '0');
    signal rf_dbg_esi : word_t := (others => '0');
    signal rf_dbg_edi : word_t := (others => '0');
    signal rf_dbg_ebp : word_t := (others => '0');
    signal rf_dbg_esp : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- ALU Signals (from executor - legacy microcode path)
    ---------------------------------------------------------------------------
    signal alu_op           : alu_op_t := ALU_NOP;
    signal alu_a            : word_t := (others => '0');
    signal alu_b            : word_t := (others => '0');
    signal alu_cf_in        : std_logic := '0';
    signal alu_op_size      : std_logic_vector(1 downto 0) := (others => '0');  -- 00=8-bit, 01=16-bit, 10=32-bit
    -- ALU mux signals (select between executor and uop_pipeline)
    signal alu_mux_op       : alu_op_t := ALU_NOP;
    signal alu_mux_a        : word_t := (others => '0');
    signal alu_mux_b        : word_t := (others => '0');
    signal alu_mux_dividend_hi : word_t := (others => '0');
    signal alu_mux_cf_in    : std_logic := '0';
    signal alu_mux_op_size  : std_logic_vector(1 downto 0) := (others => '0');

    -- Registered multiply signals
    signal mul_start      : std_logic := '0';
    signal mul_done       : std_logic := '0';
    signal mul_busy       : std_logic := '0';
    signal mul_result     : word_t := (others => '0');
    signal mul_result_hi  : word_t := (others => '0');
    signal mul_is_signed  : std_logic := '0';

    -- Registered divide signals
    signal div_start      : std_logic := '0';
    signal div_done       : std_logic := '0';
    signal div_busy       : std_logic := '0';
    signal div_result     : word_t := (others => '0');
    signal div_result_hi  : word_t := (others => '0');
    signal div_error_seq  : std_logic := '0';
    signal div_is_signed  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Microcode ROM Signals
    ---------------------------------------------------------------------------
    signal ucode_addr   : ucode_addr_t := (others => '0');
    signal ucode_data   : uinstr_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Decode ROM Signals
    ---------------------------------------------------------------------------
    signal decode_addr        : decode_addr_t := (others => '0');
    signal decode_data        : decode_entry_t := (others => '0');
    signal decode_mode_16     : std_logic := '0';  -- 0=32-bit mode, 1=16-bit mode

    ---------------------------------------------------------------------------
    -- Segment Register File Signals
    ---------------------------------------------------------------------------
    signal seg_rd_addr  : seg_addr_t := (others => '0');
    signal exec_seg_rd_addr : seg_addr_t := (others => '0');
    signal seg_rd_sel   : std_logic_vector(15 downto 0) := (others => '0');
    signal seg_rd_base  : word_t := (others => '0');
    signal seg_rd_limit : std_logic_vector(19 downto 0) := (others => '0');
    signal seg_wr_en    : std_logic := '0';
    signal seg_wr_addr  : seg_addr_t := (others => '0');
    signal seg_wr_sel   : std_logic_vector(15 downto 0) := (others => '0');
    signal exec_seg_wr_en   : std_logic := '0';
    signal exec_seg_wr_addr : seg_addr_t := (others => '0');
    signal exec_seg_wr_sel  : std_logic_vector(15 downto 0) := (others => '0');
    signal seg_wr_desc_en : std_logic := '0';              -- PM descriptor write enable
    signal seg_wr_desc    : seg_desc_t := SEG_DESC_RESET;             -- PM descriptor to write
    signal cs_db          : std_logic := '0';              -- CS.D bit (default operand size)
    signal ss_db          : std_logic := '0';              -- SS.B bit (default stack size)

    -- CS segment info for fetch_ctrl
    signal cs_base        : word_t := (others => '0');
    signal cs_selector    : std_logic_vector(15 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Control Register Signals
    ---------------------------------------------------------------------------
    signal cr_rd_addr   : cr_addr_t := (others => '0');
    signal cr_rd_data   : word_t := (others => '0');
    signal cr_wr_en     : std_logic := '0';
    signal cr_wr_addr   : cr_addr_t := (others => '0');
    signal cr_wr_data   : word_t := (others => '0');

    signal cr0          : word_t := (others => '0');
    signal cr2          : word_t := (others => '0');
    signal cr3          : word_t := (others => '0');
    signal cr4          : word_t := (others => '0');

    -- Decoded mode signals from control registers
    signal cr_pe        : std_logic := '0';   -- Protected mode enable
    signal cr_pg        : std_logic := '0';   -- Paging enable
    signal cr_wp        : std_logic := '0';   -- Write protect
    signal cr_pae       : std_logic := '0';   -- Physical address extension
    signal cr_pse       : std_logic := '0';   -- Page size extensions
    signal cr_pge       : std_logic := '0';   -- Page global enable
    signal cr_em        : std_logic := '0';   -- FPU emulation (CR0.EM)
    signal cr_ts        : std_logic := '0';   -- Task switched (CR0.TS)
    signal cr_mp        : std_logic := '0';   -- Monitor coprocessor (CR0.MP)
    signal cr_ne        : std_logic := '0';   -- Numeric error (CR0.NE)

    ---------------------------------------------------------------------------
    -- Debug Register Signals
    ---------------------------------------------------------------------------
    signal dr_rd_addr   : dr_addr_t := (others => '0');
    signal dr_rd_data   : word_t := (others => '0');
    signal dr_wr_en     : std_logic := '0';
    signal dr_wr_addr   : dr_addr_t := (others => '0');
    signal dr_wr_data   : word_t := (others => '0');

    signal dr0          : word_t := (others => '0');
    signal dr1          : word_t := (others => '0');
    signal dr2          : word_t := (others => '0');
    signal dr3          : word_t := (others => '0');
    signal dr6          : word_t := (others => '0');
    signal dr7          : word_t := (others => '0');

    -- Breakpoint enable signals (from DR7)
    signal bp0_en       : std_logic := '0';
    signal bp1_en       : std_logic := '0';
    signal bp2_en       : std_logic := '0';
    signal bp3_en       : std_logic := '0';

    -- Hardware breakpoint comparison signals
    signal dbg_instr_match : std_logic := '0';  -- Instruction BP hit
    signal dbg_data_match  : std_logic := '0';  -- Data BP hit
    signal dbg_match_mask  : std_logic_vector(3 downto 0) := (others => '0');  -- Which BP(s) matched
    signal dr6_set_en      : std_logic := '0';  -- Set DR6.B0-B3 bits
    signal dr6_set_mask    : std_logic_vector(3 downto 0) := (others => '0');  -- Which bits to set
    signal dr6_set_bs      : std_logic := '0';  -- Set DR6.BS (single-step)

    ---------------------------------------------------------------------------
    -- FPU Interface Signals (using record types for clean modularity)
    ---------------------------------------------------------------------------
    signal fpu_resp : fpu_resp_t := FPU_RESP_RESET;

    ---------------------------------------------------------------------------
    -- FPU ALU Signals
    ---------------------------------------------------------------------------
    signal fpu_alu_result : fpu_alu_result_t := FPU_ALU_RESULT_ZERO;

    ---------------------------------------------------------------------------
    -- FPU Sequencer Signals (for transcendental operations)
    ---------------------------------------------------------------------------
    signal fpu_seq_start    : std_logic := '0';
    signal fpu_seq_done     : std_logic := '0';
    signal fpu_seq_output   : fpu_reg_t := (others => '0');
    signal fpu_seq_output_b : fpu_reg_t := (others => '0');
    signal fpu_seq_cc_c2    : std_logic := '0';
    signal fpu_seq_busy     : std_logic := '0';  -- Derived from start/done

    ---------------------------------------------------------------------------
    -- FPU Iterative Div/Sqrt Signals
    ---------------------------------------------------------------------------
    signal fpu_div_start    : std_logic := '0';
    signal fpu_div_done     : std_logic := '0';
    signal fpu_div_busy     : std_logic := '0';
    signal fpu_div_result   : fpu_reg_t := (others => '0');
    signal fpu_div_flags    : fpu_exception_t := FPU_EXC_NONE;
    signal fpu_sqrt_start   : std_logic := '0';
    signal fpu_sqrt_done    : std_logic := '0';
    signal fpu_sqrt_busy    : std_logic := '0';
    signal fpu_sqrt_result  : fpu_reg_t := (others => '0');
    signal fpu_sqrt_flags   : fpu_exception_t := FPU_EXC_NONE;
    signal fpu_mul_start    : std_logic := '0';
    signal fpu_mul_done     : std_logic := '0';
    signal fpu_mul_busy     : std_logic := '0';
    signal fpu_mul_result   : fpu_reg_t := (others => '0');
    signal fpu_mul_flags    : fpu_exception_t := FPU_EXC_NONE;

    -- FPU Pipelined Add/Sub/Cmp/FrndInt Signals
    signal fpu_addsub_start  : std_logic := '0';
    signal fpu_addsub_op     : fpu_alu_op_t := FPU_OP_NOP;
    signal fpu_addsub_done   : std_logic := '0';
    signal fpu_addsub_busy   : std_logic := '0';
    signal fpu_addsub_result : fpu_alu_result_t;
    -- Pipe-side addsub signals (from uop_core/uop_pipeline/fpu_pipe)
    signal pipe_addsub_start : std_logic := '0';
    signal pipe_addsub_op    : fpu_alu_op_t := FPU_OP_NOP;
    -- Sequencer-side addsub signals
    signal seq_addsub_start  : std_logic := '0';
    signal seq_addsub_op     : fpu_alu_op_t := FPU_OP_NOP;
    signal seq_addsub_a      : fpu_reg_t := (others => '0');
    signal seq_addsub_b      : fpu_reg_t := (others => '0');
    signal seq_addsub_rmode  : std_logic_vector(1 downto 0) := "00";
    -- Muxed inputs to fpu_addsub
    signal fpu_addsub_a_mux    : fpu_reg_t := (others => '0');
    signal fpu_addsub_b_mux    : fpu_reg_t := (others => '0');
    signal fpu_addsub_rmode_mux : std_logic_vector(1 downto 0) := "00";

    ---------------------------------------------------------------------------
    -- uop_core Signals (unified instruction pipeline)
    ---------------------------------------------------------------------------
    -- uop_core FPU interface (from uop_core to FPU hardware)
    signal uop_fpu_cmd        : fpu_cmd_t := FPU_CMD_RESET;
    signal uop_fpu_alu_op     : fpu_alu_op_t := FPU_OP_NOP;
    signal uop_fpu_alu_a      : fpu_reg_t := (others => '0');
    signal uop_fpu_alu_b      : fpu_reg_t := (others => '0');
    signal uop_fpu_alu_cw     : std_logic_vector(15 downto 0) := (others => '0');
    signal uop_fpu_seq_start  : std_logic := '0';
    signal uop_fpu_seq_opcode : std_logic_vector(7 downto 0) := (others => '0');
    signal uop_fpu_seq_in_a   : fpu_reg_t := (others => '0');
    signal uop_fpu_seq_in_b   : fpu_reg_t := (others => '0');

    -- uop_core control outputs
    signal uop_redirect_valid : std_logic := '0';
    signal uop_redirect_eip   : word_t := (others => '0');
    signal uop_pipeline_flush : std_logic := '0';
    signal uop_pipe_empty     : std_logic := '0';  -- uop pipeline idle
    signal exec_inflight      : std_logic := '0';  -- executor owns ALU while active

    -- uop_pipeline debug outputs (breakpoint checks)
    signal uop_dbg_eip        : word_t := (others => '0');
    signal uop_dbg_eip_valid  : std_logic := '0';
    signal uop_dbg_mem_addr   : word_t := (others => '0');
    signal uop_dbg_mem_valid  : std_logic := '0';
    signal uop_dbg_mem_write  : std_logic := '0';

    -- uop_core register file interface
    signal uop_rf_rd_req      : rf_read_req_t := RF_READ_REQ_RESET;
    signal uop_rf_wr          : rf_write_t := RF_WRITE_RESET;
    signal uop_rf_eip_we      : std_logic := '0';
    signal uop_rf_eip_in      : word_t := (others => '0');
    signal uop_rf_eflags_we   : std_logic := '0';
    signal uop_rf_eflags_in   : word_t := (others => '0');
    signal uop_rf_wr_en1_g     : std_logic := '0';
    signal uop_rf_wr_en2_g    : std_logic := '0';
    signal uop_rf_eip_we_g    : std_logic := '0';
    signal uop_rf_eflags_we_g : std_logic := '0';

    -- uop_core ALU interface
    signal uop_alu_req        : alu_req_t := ALU_REQ_RESET;
    signal alu_resp_i         : alu_resp_t := ALU_RESP_RESET;

    -- uop_core AXI interface
    signal uop_axi_m2s        : axi4_master_out_t := AXI4_MASTER_OUT_INIT;

    -- uop_core segment interface
    signal uop_seg_rd_addr    : seg_addr_t := (others => '0');
    signal uop_seg_wr_en      : std_logic := '0';
    signal uop_seg_wr_addr    : seg_addr_t := (others => '0');
    signal uop_seg_wr_sel     : std_logic_vector(15 downto 0) := (others => '0');

    -- uop_core CR/DR interface
    signal uop_cr_rd_addr     : cr_addr_t := (others => '0');
    signal uop_cr_wr_en       : std_logic := '0';
    signal uop_cr_wr_addr     : cr_addr_t := (others => '0');
    signal uop_cr_wr_data     : word_t := (others => '0');
    signal uop_dr_rd_addr     : dr_addr_t := (others => '0');
    signal uop_dr_wr_en       : std_logic := '0';
    signal uop_dr_wr_addr     : dr_addr_t := (others => '0');
    signal uop_dr_wr_data     : word_t := (others => '0');

    -- Executor CR/DR interface
    signal exec_cr_rd_addr    : cr_addr_t := (others => '0');
    signal exec_cr_wr_en      : std_logic := '0';
    signal exec_cr_wr_addr    : cr_addr_t := (others => '0');
    signal exec_cr_wr_data    : word_t := (others => '0');
    signal exec_dr_rd_addr    : dr_addr_t := (others => '0');
    signal exec_dr_wr_en      : std_logic := '0';
    signal exec_dr_wr_addr    : dr_addr_t := (others => '0');
    signal exec_dr_wr_data    : word_t := (others => '0');

    -- Performance counter interface (executor → uop pipeline)
    signal exec_tsc_out       : std_logic_vector(63 downto 0) := (others => '0');
    signal exec_pmc0_out      : std_logic_vector(39 downto 0) := (others => '0');
    signal exec_pmc1_out      : std_logic_vector(39 downto 0) := (others => '0');

    -- uop_core I/O interface
    signal uop_io_req         : io_req_t := IO_REQ_RESET;
    signal uop_io_resp        : io_resp_t := IO_RESP_RESET;

    -- uop_core microcode escape
    signal uop_ucode_addr     : ucode_addr_t := (others => '0');
    signal uop_ucode_start    : std_logic := '0';

    -- Instruction routing: all instructions go to uop_core
    signal instr_is_fpu       : std_logic := '0';  -- For #NM fault check only
    signal uop_fifo_wr_en     : std_logic := '0';
    signal uop_fifo_wr_ack    : std_logic := '0';
    signal uop_fifo_full      : std_logic := '0';

    -- CPU mode derived from CR0.PE
    signal cpu_mode     : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Descriptor Table Register Signals
    ---------------------------------------------------------------------------
    signal gdtr_wr : dtr_write_t := DTR_WRITE_RESET;
    signal gdtr_rd : dtr_read_t := DTR_READ_RESET;
    signal idtr_wr : dtr_write_t := DTR_WRITE_RESET;
    signal idtr_rd : dtr_read_t := DTR_READ_RESET;
    signal ldtr_wr : sys_seg_access_t := SYS_SEG_ACCESS_RESET;
    signal ldtr_rd : sys_seg_read_t := SYS_SEG_READ_RESET;
    signal tr_wr   : sys_seg_access_t := SYS_SEG_ACCESS_RESET;
    signal tr_rd   : sys_seg_read_t := SYS_SEG_READ_RESET;

    ---------------------------------------------------------------------------
    -- Internal AXI4 signals (before A20 masking)
    ---------------------------------------------------------------------------
    signal axi_exec_out  : axi4_master_out_t := AXI4_MASTER_OUT_INIT;  -- From executor (data accesses)

    ---------------------------------------------------------------------------
    -- Decoded Instruction Signals (decoder output)
    ---------------------------------------------------------------------------
    signal dec_out_wr_en   : std_logic := '0';
    signal dec_out_wr_data : decoded_instr_t := DECODED_INSTR_RESET;
    signal dec_in_wr_ack   : std_logic := '0';
    signal dec_in_full     : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Decoder (Front-End) Signals
    ---------------------------------------------------------------------------
    signal dec_flush         : std_logic := '0';
    signal dec_redirect_eip  : word_t := (others => '0');
    signal dec_redirect_valid: std_logic := '0';
    signal dec_stall         : std_logic := '0';
    signal dec_eip_out       : word_t := (others => '0');
    signal decoder_ud_error  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Executor (Back-End) Signals
    ---------------------------------------------------------------------------
    signal exec_flush        : std_logic := '0';
    signal exec_redirect_eip : word_t := (others => '0');
    signal exec_redirect_valid : std_logic := '0';
    signal exec_halted       : std_logic := '0';
    signal exec_tf_trap      : std_logic := '0';  -- TF single-step trap from executor
    signal exec_efer_nxe     : std_logic := '0';  -- EFER.NXE from executor
    signal exec_req_valid    : std_logic := '0';
    signal exec_req_ready    : std_logic := '0';
    signal exec_req_payload  : decoded_instr_t := DECODED_INSTR_RESET;
    signal exec_resp_valid   : std_logic := '0';
    signal exec_resp_ready   : std_logic := '0';
    signal exec_resp_status  : std_logic_vector(1 downto 0) := (others => '0');
    signal exec_req_fire     : std_logic := '0';
    signal exec_resp_fire    : std_logic := '0';

    ---------------------------------------------------------------------------
    -- SMC Detection Signals
    ---------------------------------------------------------------------------
    signal smc_flush            : std_logic := '0';
    signal combined_flush       : std_logic := '0';  -- exec_flush OR smc_flush
    signal prefetch_base_lin    : word_t := (others => '0');
    signal prefetch_end_lin     : word_t := (others => '0');
    signal prefetch_base_eip    : word_t := (others => '0');     -- EIP of oldest prefetched byte
    signal prefetch_valid       : std_logic := '0';
    signal dc_store_valid       : std_logic := '0';  -- Store committed this cycle
    signal pipeline_base_lin    : word_t := (others => '0');     -- Linear addr of committed EIP
    signal pipeline_valid       : std_logic := '0';  -- Pipeline has in-flight instructions
    signal smc_wb_wait_r        : std_logic := '0';  -- Stall fetch until WB drains after SMC

    ---------------------------------------------------------------------------
    -- I-Cache Signals
    ---------------------------------------------------------------------------
    signal icache_fetch_req   : std_logic := '0';
    signal icache_fetch_addr  : word_t := (others => '0');
    signal icache_fetch_gen   : unsigned(7 downto 0) := (others => '0');
    signal icache_fetch_hit   : std_logic := '0';
    signal icache_fetch_data  : icache_line_t := (others => '0');
    signal icache_fetch_valid : std_logic := '0';
    signal icache_fetch_resp_gen : unsigned(7 downto 0) := (others => '0');
    signal icache_refill_req  : std_logic := '0';
    signal icache_refill_addr : word_t := (others => '0');
    signal icache_refill_ack  : std_logic := '0';
    signal icache_refill_data : std_logic_vector(31 downto 0) := (others => '0');
    signal icache_refill_valid: std_logic := '0';
    signal icache_refill_last : std_logic := '0';
    signal icache_inv_req     : std_logic := '0';
    signal icache_inv_addr    : word_t := (others => '0');
    signal icache_flush_all   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Fetch Buffer Signals
    ---------------------------------------------------------------------------
    signal ifbuf_fill_en      : std_logic := '0';
    signal ifbuf_fill_data    : icache_line_t := (others => '0');
    signal ifbuf_fill_offset  : icache_offset_t := (others => '0');
    signal ifbuf_fill_valid_bytes : unsigned(5 downto 0) := (others => '0');
    signal ifbuf_consume_bytes: unsigned(3 downto 0) := (others => '0');
    signal ifbuf_consume_en   : std_logic := '0';
    signal ifbuf_consume_ack  : std_logic := '0';
    signal ifbuf_out_data     : std_logic_vector(119 downto 0) := (others => '0');
    signal ifbuf_out_valid_bytes : unsigned(5 downto 0) := (others => '0');
    signal ifbuf_flush        : std_logic := '0';
    signal ifbuf_empty        : std_logic := '0';
    signal ifbuf_full         : std_logic := '0';
    signal ifbuf_bytes_avail  : unsigned(5 downto 0) := (others => '0');

    -- Bus grant signal for executor (high when executor has bus ownership)
    signal exec_mem_grant : std_logic := '0';

    ---------------------------------------------------------------------------
    -- MMU Interface Signals
    ---------------------------------------------------------------------------
    -- Translation request (driven by uop pipeline)
    signal mmu_trans_req       : std_logic := '0';
    signal mmu_trans_linear    : word_t := (others => '0');
    signal mmu_trans_is_write  : std_logic := '0';
    signal mmu_trans_is_user   : std_logic := '0';

    -- Translation result (from MMU to uop pipeline)
    signal mmu_trans_done      : std_logic := '0';
    signal mmu_trans_fault     : std_logic := '0';
    signal mmu_trans_phys      : phys_addr_t := (others => '0');
    signal mmu_trans_error     : pf_error_t := PF_ERROR_ZERO;

    -- UOP pipeline MMU interface signals
    signal uop_mmu_req         : mmu_req_t := MMU_REQ_RESET;
    signal uop_pf_pending      : std_logic := '0';
    signal uop_pf_linear       : word_t := (others => '0');
    signal uop_pf_error        : pf_error_t := PF_ERROR_ZERO;

    -- TLB control
    signal mmu_invlpg_req      : std_logic := '0';
    signal mmu_invlpg_linear   : word_t := (others => '0');
    signal mmu_cr3_write       : std_logic := '0';

    -- I-TLB translation interface (for instruction fetch)
    signal itlb_trans_req      : std_logic := '0';
    signal itlb_trans_linear   : word_t := (others => '0');
    signal itlb_trans_is_user  : std_logic := '0';
    signal itlb_trans_done     : std_logic := '0';
    signal itlb_trans_fault    : std_logic := '0';
    signal itlb_trans_phys     : phys_addr_t := (others => '0');
    signal itlb_trans_error    : pf_error_t := PF_ERROR_ZERO;

    -- I-TLB refill controller outputs
    signal itlb_faulted        : std_logic := '0';
    signal itlb_fault_linear   : word_t := (others => '0');
    signal itlb_fault_error_r  : pf_error_t := PF_ERROR_ZERO;
    -- Muxed PF signals (D-TLB vs I-TLB)
    signal pf_error_code_mux   : word_t := (others => '0');
    signal pf_fault_addr_mux   : word_t := (others => '0');
    -- Translated refill signals (from itlb_refill_ctrl, to cache arbiter)
    signal ic_refill_req_phys  : std_logic := '0';
    signal ic_refill_addr_phys : phys_addr_t := (others => '0');

    -- MMU AXI4 interface (for page table walks)
    signal axi_mmu_out         : axi4_master_out_t := AXI4_MASTER_OUT_INIT;
    signal axi_mmu_in          : axi4_slave_out_t := AXI4_SLAVE_OUT_INIT;

    -- Internal combined bus (before A20 masking)
    signal axi_internal_out    : axi4_master_out_t := AXI4_MASTER_OUT_INIT;

    ---------------------------------------------------------------------------
    -- Cache Control Signals (executor -> caches)
    ---------------------------------------------------------------------------
    signal exec_dcache_flush   : std_logic := '0';   -- INVD/WBINVD: flush D-cache
    signal exec_icache_flush   : std_logic := '0';   -- INVD/WBINVD: flush I-cache
    signal uop_cache_flush     : std_logic := '0';   -- UOP pipeline INVD: flush both caches
    signal exec_dcache_inv     : std_logic := '0';   -- CLFLUSH: invalidate D-cache line
    signal exec_icache_inv     : std_logic := '0';   -- CLFLUSH: invalidate I-cache line
    signal exec_cache_inv_addr : word_t := (others => '0');      -- Address for line invalidation
    signal exec_wb_drain       : std_logic := '0';   -- WBINVD/MFENCE/SFENCE: drain write buffer
    signal uop_wb_drain        : std_logic := '0';   -- UOP pipeline fence: drain write buffer
    signal exec_wb_empty       : std_logic := '0';   -- Write buffer is empty
    signal exec_bus_lock_hold  : std_logic := '0';   -- CMPXCHG8B: hold bus lock across transactions
    signal bus_lock_hold_int   : std_logic := '0';   -- Bus lock output from cache arbiter
    signal mmu_ptw_bus_lock    : std_logic := '0';   -- Page walker A/D write-back bus lock

    -- CLFLUSH broadcast (executor -> entity port)
    signal exec_clflush_bcast_req  : std_logic := '0';
    signal exec_clflush_bcast_addr : word_t := (others => '0');

    -- CLFLUSH from uop pipeline
    signal uop_cache_inv       : std_logic := '0';
    signal uop_cache_inv_addr  : word_t := (others => '0');
    signal uop_clflush_bcast_req  : std_logic := '0';
    signal uop_clflush_bcast_addr : word_t := (others => '0');

    -- Internal snoop ack (from dcache_ctrl, used for icache inv and SMC)
    signal snoop_ack_int : std_logic := '0';

    ---------------------------------------------------------------------------
    -- D-Cache Signals (record-based)
    ---------------------------------------------------------------------------
    signal dc_lookup_cmd       : dc_lookup_cmd_t := DC_LOOKUP_CMD_RESET;
    signal dc_lookup_resp      : dc_lookup_resp_t := DC_LOOKUP_RESP_RESET;
    signal dc_refill_cmd       : dc_refill_cmd_t := DC_REFILL_CMD_RESET;
    signal dc_refill_ready     : std_logic := '0';
    signal dc_lru_update       : std_logic := '0';
    signal dc_lru_way          : std_logic := '0';
    signal dc_victim_way       : std_logic := '0';
    signal dc_inv_req          : std_logic := '0';
    signal dc_inv_addr         : word_t := (others => '0');
    signal dc_flush_all        : std_logic := '0';
    signal dc_ctrl_inv_req     : std_logic := '0';
    signal dc_ctrl_inv_addr    : word_t := (others => '0');
    signal dc_store_cmd        : dc_store_cmd_t := DC_STORE_CMD_RESET;
    signal dc_store_hit        : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Write Buffer Signals (record-based)
    ---------------------------------------------------------------------------
    signal wb_wr_cmd           : wb_wr_cmd_t := WB_WR_CMD_RESET;
    signal wb_wr_ready         : std_logic := '0';
    signal wb_wr_ack           : std_logic := '0';
    signal wb_fwd_addr         : word_t := (others => '0');
    signal wb_fwd_resp         : wb_fwd_resp_t := WB_FWD_RESP_RESET;
    signal wb_mem_wr_cmd       : wb_mem_cmd_t := WB_MEM_CMD_RESET;
    signal wb_mem_wr_resp      : wb_mem_resp_t := WB_MEM_RESP_RESET;
    signal wb_drain_complete   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- D-Cache Controller Signals
    ---------------------------------------------------------------------------
    signal dc_ctrl_req         : dcache_req_t := DCACHE_REQ_IDLE;
    signal dc_ctrl_resp        : dcache_resp_t := DCACHE_RESP_IDLE;
    signal dc_ctrl_ready       : std_logic := '0';
    signal dc_ctrl_uncached    : std_logic := '0';
    signal dc_mem_rd_cmd       : mem_rd_cmd_t := MEM_RD_CMD_RESET;
    signal dc_mem_rd_resp      : mem_rd_resp_t := MEM_RD_RESP_RESET;
    signal uc_rd_cmd           : uc_rd_cmd_t := UC_RD_CMD_RESET;
    signal uc_rd_resp          : uc_rd_resp_t := UC_RD_RESP_RESET;
    signal uc_wr_cmd           : uc_wr_cmd_t := UC_WR_CMD_RESET;
    signal uc_wr_resp          : uc_wr_resp_t := UC_WR_RESP_RESET;

    ---------------------------------------------------------------------------
    -- AXI-to-DCache Adapter Signals
    ---------------------------------------------------------------------------
    signal exec_axi_req_valid  : std_logic := '0';
    signal exec_axi_req_addr   : word_t := (others => '0');
    signal exec_axi_req_write  : std_logic := '0';
    signal exec_axi_req_wdata  : word_t := (others => '0');
    signal exec_axi_req_wstrb  : std_logic_vector(3 downto 0) := (others => '0');
    signal exec_axi_req_lock   : std_logic := '0';

    -- uop_core AXI request signals (extracted from uop_axi_m2s)
    signal uop_axi_req_valid   : std_logic := '0';
    signal uop_axi_req_addr    : word_t := (others => '0');
    signal uop_axi_req_write   : std_logic := '0';
    signal uop_axi_req_wdata   : word_t := (others => '0');
    signal uop_axi_req_wstrb   : std_logic_vector(3 downto 0) := (others => '0');

    -- Muxed AXI request to mem_align_ctrl
    signal mux_axi_req_valid   : std_logic := '0';
    signal mux_axi_req_addr    : word_t := (others => '0');
    signal mux_axi_req_write   : std_logic := '0';
    signal mux_axi_req_wdata   : word_t := (others => '0');
    signal mux_axi_req_wstrb   : std_logic_vector(3 downto 0) := (others => '0');
    signal mux_axi_req_lock    : std_logic := '0';
    signal mux_mem_op_size     : std_logic_vector(1 downto 0) := (others => '0');
    signal uop_axi_active      : std_logic := '0';  -- uop_core has active AXI request
    signal uop_mem_op_size     : std_logic_vector(1 downto 0) := (others => '0');  -- From uop_pipeline

    -- AXI response for executor (generated from dcache response)
    signal exec_axi_in         : axi4_slave_out_t := AXI4_SLAVE_OUT_INIT;

    ---------------------------------------------------------------------------
    -- Memory Alignment Controller Signals
    ---------------------------------------------------------------------------
    signal exec_mem_op_size    : std_logic_vector(1 downto 0) := (others => '0');  -- From executor
    signal mac_req_ready       : std_logic := '0';                      -- Ready to accept request
    signal mac_resp_valid      : std_logic := '0';                      -- Response valid
    signal mac_resp_data       : word_t := (others => '0');                         -- Assembled read data
    signal mac_dc_req_valid    : std_logic := '0';                      -- To dcache_ctrl
    signal mac_dc_req_addr     : word_t := (others => '0');
    signal mac_dc_req_data     : word_t := (others => '0');
    signal mac_dc_req_strb     : std_logic_vector(3 downto 0) := (others => '0');
    signal mac_dc_req_is_write : std_logic := '0';
    signal mac_dc_req_lock     : std_logic := '0';                      -- LOCK prefix to dcache_ctrl
    signal mac_resp_is_write   : std_logic := '0';                      -- Response was for write

    ---------------------------------------------------------------------------
    -- Exception Controller Signals
    ---------------------------------------------------------------------------
    signal exc_info            : exception_info_t := EXCEPTION_INFO_NONE;
    signal exc_pending         : std_logic := '0';
    signal exc_handling        : std_logic := '0';
    signal exc_clear           : std_logic := '0';
    signal iret_done           : std_logic := '0';
    signal db_error            : std_logic := '0';  -- Combined #DB to exception_ctrl
    signal db_error_exec       : std_logic := '0';  -- #DB from executor (TF trap, breakpoints)
    signal uop_db_trap         : std_logic := '0';  -- #DB from uop_pipeline (TF trap for FPU)
    signal of_error            : std_logic := '0';  -- #OF: Overflow (INTO)
    signal br_error            : std_logic := '0';  -- #BR: BOUND range exceeded
    signal mf_error            : std_logic := '0';  -- #MF: x87 FPU error
    signal gp_error            : std_logic := '0';
    signal gp_error_code       : word_t := (others => '0');
    signal ud_error            : std_logic := '0';  -- Combined #UD to exception_ctrl
    signal ud_error_exec       : std_logic := '0';  -- #UD from executor (real-mode checks)
    signal nm_error            : std_logic := '0';  -- Combined #NM to exception_ctrl
    signal nm_error_exec       : std_logic := '0';  -- #NM from executor
    signal fpu_nm_fault        : std_logic := '0';  -- #NM from FPU routing (CR0.EM/TS check)
    signal ss_error            : std_logic := '0';
    signal ss_error_code       : word_t := (others => '0');
    signal np_error            : std_logic := '0';
    signal np_error_code       : word_t := (others => '0');
    signal ts_error            : std_logic := '0';
    signal ts_error_code       : word_t := (others => '0');
    signal icache_resp_fault   : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Exception Source Signals
    ---------------------------------------------------------------------------
    -- I-cache page fault: driven by I-TLB when paging enabled
    icache_resp_fault <= itlb_faulted;

    -- #NM (Device Not Available): FPU instruction with CR0.EM=1 or CR0.TS=1
    -- Check at routing point before FPU instruction enters uop_pipeline
    -- Intel: #NM is a FAULT - raised BEFORE instruction executes
    fpu_nm_fault <= '1' when instr_is_fpu = '1' and dec_out_wr_en = '1' and
                            (cr_em = '1' or cr_ts = '1') else '0';

    -- Combined #UD from decoder (invalid opcodes) OR executor (real-mode checks)
    ud_error <= decoder_ud_error or ud_error_exec;

    -- Combined #NM from executor (currently unused) OR FPU routing check
    nm_error <= nm_error_exec or fpu_nm_fault;

    -- Combined #DB from executor (TF trap) OR uop_pipeline (TF trap for FPU) OR hardware BPs
    -- Gate pipeline sources with not (exc_pending or exc_handling) to prevent re-triggering
    -- during exception handling. exc_handling stays high from exc_clear until iret_done,
    -- covering the full window where pipeline hasn't been flushed yet.
    db_error <= db_error_exec or
                ((uop_db_trap or dbg_instr_match or dbg_data_match)
                 and not (exc_pending or exc_handling));

    -- DR6 update signals (for breakpoint hit status)
    dr6_set_en   <= (dbg_instr_match or dbg_data_match)
                    and not (exc_pending or exc_handling);
    dr6_set_mask <= dbg_match_mask;
    dr6_set_bs   <= exec_tf_trap or
                    (uop_db_trap and not (exc_pending or exc_handling));

    ---------------------------------------------------------------------------
    -- D-Cache Integration
    ---------------------------------------------------------------------------
    -- Connect write buffer empty status to executor
    exec_wb_empty <= wb_drain_complete;

    -- D-cache flush/invalidate control
    -- OR executor invalidation (CLFLUSH/CMPXCHG8B) with pipeline and controller invalidation
    dc_flush_all <= exec_dcache_flush or uop_cache_flush;
    dc_inv_req   <= exec_dcache_inv or uop_cache_inv or dc_ctrl_inv_req;
    dc_inv_addr  <= exec_cache_inv_addr when exec_dcache_inv = '1'
                    else uop_cache_inv_addr when uop_cache_inv = '1'
                    else dc_ctrl_inv_addr;

    ---------------------------------------------------------------------------
    -- AXI-to-DCache Adapter (via Memory Alignment Controller)
    -- Path: executor/uop_core AXI -> mem_align_ctrl -> dcache_ctrl
    ---------------------------------------------------------------------------
    -- Extract request from executor's AXI output
    exec_axi_req_valid <= axi_exec_out.arvalid or axi_exec_out.awvalid;
    exec_axi_req_write <= axi_exec_out.awvalid;
    exec_axi_req_addr  <= axi_exec_out.awaddr(31 downto 0) when axi_exec_out.awvalid = '1' else axi_exec_out.araddr(31 downto 0);
    exec_axi_req_wdata <= axi_exec_out.wdata;
    exec_axi_req_wstrb <= axi_exec_out.wstrb;
    exec_axi_req_lock  <= axi_exec_out.awlock when axi_exec_out.awvalid = '1' else axi_exec_out.arlock;

    -- Extract request from uop_core's AXI output (for FPU memory operations)
    uop_axi_req_valid <= uop_axi_m2s.arvalid or uop_axi_m2s.awvalid;
    uop_axi_req_write <= uop_axi_m2s.awvalid;
    uop_axi_req_addr  <= uop_axi_m2s.awaddr(31 downto 0) when uop_axi_m2s.awvalid = '1' else uop_axi_m2s.araddr(31 downto 0);
    uop_axi_req_wdata <= uop_axi_m2s.wdata;
    uop_axi_req_wstrb <= uop_axi_m2s.wstrb;

    -- AXI request arbitration: uop_core has priority when it has a valid request
    -- (executor should not issue requests while FPU is doing memory ops)
    uop_axi_active <= uop_axi_req_valid;

    mux_axi_req_valid <= uop_axi_req_valid or exec_axi_req_valid;
    mux_axi_req_addr  <= uop_axi_req_addr  when uop_axi_active = '1' else exec_axi_req_addr;
    mux_axi_req_write <= uop_axi_req_write when uop_axi_active = '1' else exec_axi_req_write;
    mux_axi_req_wdata <= uop_axi_req_wdata when uop_axi_active = '1' else exec_axi_req_wdata;
    mux_axi_req_wstrb <= uop_axi_req_wstrb when uop_axi_active = '1' else exec_axi_req_wstrb;
    mux_axi_req_lock  <= '0'               when uop_axi_active = '1' else exec_axi_req_lock;
    -- uop_core FPU uses 32-bit aligned accesses, executor provides its own size
    mux_mem_op_size   <= uop_mem_op_size   when uop_axi_active = '1' else exec_mem_op_size;

    ---------------------------------------------------------------------------
    -- Memory Alignment Controller
    -- Handles unaligned accesses that cross dword boundaries
    ---------------------------------------------------------------------------
    mem_align_ctrl_inst : entity work.mem_align_ctrl
        port map (
            clk             => clk,
            rst             => rst,
            -- Upstream from executor/uop_core (muxed)
            req_valid       => mux_axi_req_valid,
            req_addr        => mux_axi_req_addr,
            req_data        => mux_axi_req_wdata,
            req_strb        => mux_axi_req_wstrb,
            req_size        => mux_mem_op_size,
            req_is_write    => mux_axi_req_write,
            req_lock        => mux_axi_req_lock,
            req_ready       => mac_req_ready,
            resp_valid      => mac_resp_valid,
            resp_data       => mac_resp_data,
            resp_is_write   => mac_resp_is_write,
            -- Downstream to dcache_ctrl
            dc_req_valid    => mac_dc_req_valid,
            dc_req_addr     => mac_dc_req_addr,
            dc_req_data     => mac_dc_req_data,
            dc_req_strb     => mac_dc_req_strb,
            dc_req_is_write => mac_dc_req_is_write,
            dc_req_lock     => mac_dc_req_lock,
            dc_resp_ready   => dc_ctrl_resp.ready,
            dc_resp_data    => dc_ctrl_resp.rdata
        );

    -- Build dcache request from mem_align_ctrl output
    dc_ctrl_req.valid    <= mac_dc_req_valid;
    dc_ctrl_req.addr     <= mac_dc_req_addr;
    dc_ctrl_req.is_write <= mac_dc_req_is_write;
    dc_ctrl_req.wdata    <= mac_dc_req_data;
    dc_ctrl_req.wstrb    <= mac_dc_req_strb;
    dc_ctrl_req.lock     <= mac_dc_req_lock;

    -- Determine if access is uncacheable (MMIO range 0xFFFF_xxxx)
    -- Use the address from mem_align_ctrl (already aligned for current transaction)
    dc_ctrl_uncached <= '1' when mac_dc_req_addr(31 downto 16) = x"FFFF" else '0';

    -- Generate AXI response for executor from mem_align_ctrl response
    -- mac_resp_valid indicates full transaction complete (including split reassembly)
    exec_mem_grant <= mac_resp_valid;

    -- Generate AXI slave response signals for executor
    -- Response comes from mem_align_ctrl (which assembles split reads)
    process(all)
    begin
        -- Default: initialize to idle
        exec_axi_in <= AXI4_SLAVE_OUT_INIT;
        -- Ready when alignment controller can accept new requests
        exec_axi_in.arready <= mac_req_ready;
        exec_axi_in.awready <= mac_req_ready;
        exec_axi_in.wready  <= mac_req_ready;

        -- Generate read response (from assembled data for split reads)
        if mac_resp_valid = '1' and mac_resp_is_write = '0' then
            exec_axi_in.rvalid <= '1';
            exec_axi_in.rdata  <= mac_resp_data;
            exec_axi_in.rresp  <= AXI4_RESP_OKAY;
            exec_axi_in.rlast  <= '1';  -- Single-beat transfer
        end if;

        -- Generate write response
        if mac_resp_valid = '1' and mac_resp_is_write = '1' then
            exec_axi_in.bvalid <= '1';
            exec_axi_in.bresp  <= AXI4_RESP_OKAY;
        end if;
    end process;

    -- synthesis translate_off
    -- Debug: trace AXI mux for FPU memory operations (combinational - fires immediately on signal change)
    process(uop_axi_m2s.arvalid, uop_axi_m2s.awvalid, uop_axi_m2s.araddr)
    begin
        if uop_axi_m2s.arvalid = '1' or uop_axi_m2s.awvalid = '1' then
            report "CPU_AXI_MUX (comb): uop_axi_m2s.arvalid=" & std_logic'image(uop_axi_m2s.arvalid) &
                   " awvalid=" & std_logic'image(uop_axi_m2s.awvalid) &
                   " araddr=" & to_hstring(uop_axi_m2s.araddr);
        end if;
    end process;

    -- Debug: trace when mux_axi_req_valid changes
    process(mux_axi_req_valid, mux_axi_req_addr, uop_axi_active)
    begin
        if mux_axi_req_valid = '1' then
            report "CPU_AXI_MUX (comb): mux_req_valid=1 addr=" & to_hstring(mux_axi_req_addr) &
                   " uop_active=" & std_logic'image(uop_axi_active);
        end if;
    end process;
    -- synthesis translate_on

    ---------------------------------------------------------------------------
    -- D-Cache Data Path
    ---------------------------------------------------------------------------
    dcache_inst : entity work.dcache
        port map (
            clk             => clk,
            rst             => rst,
            lookup_cmd      => dc_lookup_cmd,
            lookup_resp     => dc_lookup_resp,
            refill_cmd      => dc_refill_cmd,
            refill_ready    => dc_refill_ready,
            inv_req         => (inv_line => dc_inv_req, flush_all => dc_flush_all, addr => dc_inv_addr),
            store_cmd       => dc_store_cmd,
            store_hit       => dc_store_hit,
            lru_update      => dc_lru_update,
            lru_way         => dc_lru_way,
            victim_way      => dc_victim_way
        );

    ---------------------------------------------------------------------------
    -- Write Buffer
    ---------------------------------------------------------------------------
    write_buffer_inst : entity work.write_buffer
        port map (
            clk             => clk,
            rst             => rst,
            wr_cmd          => wb_wr_cmd,
            wr_resp.ready   => wb_wr_ready,
            wr_resp.ack     => wb_wr_ack,
            fwd_addr        => wb_fwd_addr,
            fwd_resp        => wb_fwd_resp,
            drain_req       => exec_wb_drain or uop_wb_drain,
            drain_complete  => wb_drain_complete,
            mem_wr_cmd      => wb_mem_wr_cmd,
            mem_wr_resp     => wb_mem_wr_resp
        );

    ---------------------------------------------------------------------------
    -- D-Cache Controller
    ---------------------------------------------------------------------------
    dcache_ctrl_inst : entity work.dcache_ctrl
        port map (
            clk             => clk,
            rst             => rst,
            -- Executor interface
            exec_req        => dc_ctrl_req,
            exec_resp       => dc_ctrl_resp,
            exec_ready      => dc_ctrl_ready,
            exec_uncached   => dc_ctrl_uncached,
            exec_lock       => mac_dc_req_lock,
            -- Snoop interface (multi-core coherency)
            snoop_req       => snoop_req,
            snoop_addr      => snoop_addr,
            snoop_inv       => snoop_inv,
            snoop_ack       => snoop_ack_int,
            -- D-cache data path
            dc_lookup_cmd   => dc_lookup_cmd,
            dc_lookup_resp  => dc_lookup_resp,
            dc_refill_cmd   => dc_refill_cmd,
            dc_refill_ready => dc_refill_ready,
            dc_lru_update   => dc_lru_update,
            dc_lru_way      => dc_lru_way,
            dc_victim_way   => dc_victim_way,
            dc_inv_req      => dc_ctrl_inv_req,
            dc_inv_addr     => dc_ctrl_inv_addr,
            dc_store_cmd    => dc_store_cmd,
            dc_store_hit    => dc_store_hit,
            -- Write buffer interface
            wb_wr_cmd       => wb_wr_cmd,
            wb_wr_ready     => wb_wr_ready,
            wb_fwd_addr     => wb_fwd_addr,
            wb_fwd_resp     => wb_fwd_resp,
            wb_drain_complete => wb_drain_complete,
            -- Memory interface (to arbiter for refill)
            mem_rd_cmd      => dc_mem_rd_cmd,
            mem_rd_resp     => dc_mem_rd_resp,
            -- Uncached memory interface
            uc_wr_cmd       => uc_wr_cmd,
            uc_wr_resp      => uc_wr_resp,
            uc_rd_cmd       => uc_rd_cmd,
            uc_rd_resp      => uc_rd_resp
        );

    ---------------------------------------------------------------------------
    -- Cache Arbiter
    ---------------------------------------------------------------------------
    cache_arbiter_inst : entity work.cache_arbiter
        port map (
            clk             => clk,
            rst             => rst,
            -- I-cache refill interface (through I-TLB translation)
            ic_refill_req   => ic_refill_req_phys,
            ic_refill_addr  => ic_refill_addr_phys,
            ic_refill_ack   => icache_refill_ack,
            ic_refill_data  => icache_refill_data,
            ic_refill_valid => icache_refill_valid,
            ic_refill_last  => icache_refill_last,
            -- D-cache refill interface
            dc_refill_cmd   => dc_mem_rd_cmd,
            dc_refill_ack   => dc_mem_rd_resp.ack,
            dc_refill_data  => dc_mem_rd_resp.data,
            dc_refill_valid => dc_mem_rd_resp.valid,
            dc_refill_last  => dc_mem_rd_resp.last,
            -- Write buffer interface
            wb_wr_cmd       => wb_mem_wr_cmd,
            wb_wr_resp      => wb_mem_wr_resp,
            -- Uncached interface
            uc_rd_cmd       => uc_rd_cmd,
            uc_rd_resp      => uc_rd_resp,
            uc_wr_cmd       => uc_wr_cmd,
            uc_wr_resp      => uc_wr_resp,
            uc_bus_lock_hold => exec_bus_lock_hold,
            ptw_bus_lock    => mmu_ptw_bus_lock,
            -- Page walker interface
            axi_mmu_out     => axi_mmu_out,
            axi_mmu_in      => axi_mmu_in,
            -- Memory interface
            axi_mem_out     => axi_internal_out,
            axi_mem_in      => axi_mem_in,
            bus_lock_hold   => bus_lock_hold_int
        );

    ---------------------------------------------------------------------------
    -- A20 Gate Address Masking
    ---------------------------------------------------------------------------
    -- In real mode, addresses wrap at 1MB (20 bits)
    -- A20 disabled: mask bit 20 to 0 (address wraps at 1MB)
    -- A20 enabled: bit 20 passes through
    process(all)
        variable masked_araddr : std_logic_vector(63 downto 0);
        variable masked_awaddr : std_logic_vector(63 downto 0);
    begin
        -- Start with internal bus addresses
        masked_araddr := axi_internal_out.araddr;
        masked_awaddr := axi_internal_out.awaddr;

        -- Apply A20 mask: when A20 disabled, clear bit 20
        if a20_enable = '0' then
            masked_araddr(20) := '0';
            masked_awaddr(20) := '0';
        end if;

        -- Copy all fields from internal bus, with masked addresses
        axi_mem_out <= axi_internal_out;
        axi_mem_out.araddr <= masked_araddr;
        axi_mem_out.awaddr <= masked_awaddr;
    end process;

    ---------------------------------------------------------------------------
    -- Register File
    ---------------------------------------------------------------------------
    regfile_inst : entity work.regfile
        port map (
            clk        => clk,
            rst        => rst,
            rd_addr_a  => rf_rd_addr_a,
            rd_data_a  => rf_rd_data_a,
            rd_addr_b  => rf_rd_addr_b,
            rd_data_b  => rf_rd_data_b,
            wr_en      => rf_wr_en,
            wr_addr    => rf_wr_addr,
            wr_data    => rf_wr_data,
            wr2_en     => rf_wr2_en,
            wr2_addr   => rf_wr2_addr,
            wr2_data   => rf_wr2_data,
            bypass_en  => rf_bypass_en,
            eip_out    => rf_eip_out,
            eip_in     => rf_eip_in,
            eip_we     => rf_eip_we,
            eflags_out => rf_eflags_out,
            eflags_in  => rf_eflags_in,
            eflags_we  => rf_eflags_we,
            dbg_eax    => rf_dbg_eax,
            dbg_ebx    => rf_dbg_ebx,
            dbg_ecx    => rf_dbg_ecx,
            dbg_edx    => rf_dbg_edx,
            dbg_esi    => rf_dbg_esi,
            dbg_edi    => rf_dbg_edi,
            dbg_ebp    => rf_dbg_ebp,
            dbg_esp    => rf_dbg_esp
        );

    ---------------------------------------------------------------------------
    -- Gate uop_pipeline writes when CPU is halted
    ---------------------------------------------------------------------------
    uop_rf_wr_en1_g     <= uop_rf_wr.en and not exec_halted;
    uop_rf_wr_en2_g    <= uop_rf_wr.en2 and not exec_halted;
    uop_rf_eip_we_g    <= uop_rf_eip_we and not exec_halted;
    uop_rf_eflags_we_g <= uop_rf_eflags_we and not exec_halted;

    -- Write-through bypass only for uop pipeline writes (not executor)
    rf_bypass_en <= uop_rf_wr_en1_g or uop_rf_wr_en2_g or uop_rf_eflags_we_g;

    ---------------------------------------------------------------------------
    -- EIP write mux: executor OR uop_pipeline
    ---------------------------------------------------------------------------
    rf_eip_we <= uop_rf_eip_we_g or exec_eip_we;
    rf_eip_in <= uop_rf_eip_in when uop_rf_eip_we_g = '1' else exec_eip_in;

    ---------------------------------------------------------------------------
    -- EFLAGS write mux: executor OR uop_pipeline
    ---------------------------------------------------------------------------
    rf_eflags_we <= uop_rf_eflags_we_g or exec_eflags_we;
    rf_eflags_in <= uop_rf_eflags_in when uop_rf_eflags_we_g = '1' else exec_eflags_in;

    ---------------------------------------------------------------------------
    -- GPR read address mux: uop_pipeline has priority when it needs GPR read
    -- (FSTSW AX needs to read EAX via uop_pipeline)
    ---------------------------------------------------------------------------
    rf_rd_addr_a <= uop_rf_rd_req.addr_a when uop_rf_rd_req.sel = '1' else exec_rf_rd_addr_a;
    rf_rd_addr_b <= uop_rf_rd_req.addr_b when uop_rf_rd_req.sel = '1' else exec_rf_rd_addr_b;

    ---------------------------------------------------------------------------
    -- GPR write arbitration: allow up to two writes per cycle.
    -- Prefer preserving uop_pipeline writes, but ensure executor writes are not dropped.
    -- If both sides attempt >2 writes total, executor is prioritized and an assertion fires.
    ---------------------------------------------------------------------------
    process(all)
        variable wr1_en_v   : std_logic;
        variable wr2_en_v   : std_logic;
        variable wr1_addr_v : reg_addr_t;
        variable wr2_addr_v : reg_addr_t;
        variable wr1_data_v : word_t;
        variable wr2_data_v : word_t;
        variable conflict_v : std_logic;
    begin
        wr1_en_v := '0';
        wr2_en_v := '0';
        wr1_addr_v := (others => '0');
        wr2_addr_v := (others => '0');
        wr1_data_v := (others => '0');
        wr2_data_v := (others => '0');
        conflict_v := '0';

        -- Seed with uop_pipeline writes
        if uop_rf_wr_en1_g = '1' then
            wr1_en_v := '1';
            wr1_addr_v := uop_rf_wr.addr;
            wr1_data_v := uop_rf_wr.data;
        end if;
        if uop_rf_wr_en2_g = '1' then
            if wr1_en_v = '0' then
                wr1_en_v := '1';
                wr1_addr_v := uop_rf_wr.addr2;
                wr1_data_v := uop_rf_wr.data2;
            elsif wr2_en_v = '0' then
                wr2_en_v := '1';
                wr2_addr_v := uop_rf_wr.addr2;
                wr2_data_v := uop_rf_wr.data2;
            else
                conflict_v := '1';
            end if;
        end if;

        -- Place executor writes into any free slot (prefer wr1, then wr2)
        if exec_rf_wr_en = '1' then
            if wr1_en_v = '0' then
                wr1_en_v := '1';
                wr1_addr_v := exec_rf_wr_addr;
                wr1_data_v := exec_rf_wr_data;
            elsif wr2_en_v = '0' then
                wr2_en_v := '1';
                wr2_addr_v := exec_rf_wr_addr;
                wr2_data_v := exec_rf_wr_data;
            else
                conflict_v := '1';
                -- Executor has priority in conflict
                wr1_en_v := '1';
                wr1_addr_v := exec_rf_wr_addr;
                wr1_data_v := exec_rf_wr_data;
            end if;
        end if;
        if exec_rf_wr2_en = '1' then
            if wr1_en_v = '0' then
                wr1_en_v := '1';
                wr1_addr_v := exec_rf_wr2_addr;
                wr1_data_v := exec_rf_wr2_data;
            elsif wr2_en_v = '0' then
                wr2_en_v := '1';
                wr2_addr_v := exec_rf_wr2_addr;
                wr2_data_v := exec_rf_wr2_data;
            else
                conflict_v := '1';
                -- Executor has priority in conflict
                wr2_en_v := '1';
                wr2_addr_v := exec_rf_wr2_addr;
                wr2_data_v := exec_rf_wr2_data;
            end if;
        end if;

        rf_wr_en   <= wr1_en_v;
        rf_wr_addr <= wr1_addr_v;
        rf_wr_data <= wr1_data_v;
        rf_wr2_en   <= wr2_en_v;
        rf_wr2_addr <= wr2_addr_v;
        rf_wr2_data <= wr2_data_v;

        -- synthesis translate_off
        if conflict_v = '1' then
            report "GPR write conflict: executor and uop_pipeline exceeded 2 writes" severity warning;
        end if;
        -- synthesis translate_on
    end process;

    ---------------------------------------------------------------------------
    -- ALU input mux: uop_pipeline (when active) OR executor (when active)
    -- Executor handles microcode-based ops; uop_pipeline handles FPU/ALU ops
    ---------------------------------------------------------------------------
    alu_mux_op <= alu_op when exec_inflight = '1' else
                  uop_alu_req.op when uop_pipe_empty = '0' else
                  alu_op;
    alu_mux_a <= alu_a when exec_inflight = '1' else
                 uop_alu_req.a when uop_pipe_empty = '0' else
                 alu_a;
    alu_mux_b <= alu_b when exec_inflight = '1' else
                 uop_alu_req.b when uop_pipe_empty = '0' else
                 alu_b;
    alu_mux_dividend_hi <= uop_alu_req.dividend_hi when uop_pipe_empty = '0' else
                           rf_dbg_edx;
    alu_mux_cf_in <= alu_cf_in when exec_inflight = '1' else
                     uop_alu_req.cf_in when uop_pipe_empty = '0' else
                     alu_cf_in;
    alu_mux_op_size <= alu_op_size when exec_inflight = '1' else
                       uop_alu_req.op_size when uop_pipe_empty = '0' else
                       alu_op_size;

    ---------------------------------------------------------------------------
    -- ALU
    ---------------------------------------------------------------------------
    alu_inst : entity work.alu
        port map (
            op          => alu_mux_op,
            a           => alu_mux_a,
            b           => alu_mux_b,
            dividend_hi => alu_mux_dividend_hi,
            cf_in       => alu_mux_cf_in,
            op_size     => alu_mux_op_size,
            result      => alu_resp_i.result,
            result_hi   => alu_resp_i.result_hi,
            cf_out      => alu_resp_i.cf,
            zf_out      => alu_resp_i.zf,
            sf_out      => alu_resp_i.sf,
            of_out      => alu_resp_i.of_flag,
            pf_out      => alu_resp_i.pf,
            af_out      => alu_resp_i.af
        );

    ---------------------------------------------------------------------------
    -- Registered Integer Multiply
    ---------------------------------------------------------------------------
    mul_is_signed <= '1' when alu_mux_op = ALU_IMUL else '0';

    mul_inst : entity work.jg86_mul
        port map (
            clk       => clk,
            rst       => rst,
            start     => mul_start,
            is_signed => mul_is_signed,
            op_size   => alu_mux_op_size,
            a         => alu_mux_a,
            b         => alu_mux_b,
            result_lo => mul_result,
            result_hi => mul_result_hi,
            done      => mul_done,
            busy      => mul_busy
        );

    ---------------------------------------------------------------------------
    -- Registered Integer Divide
    ---------------------------------------------------------------------------
    div_is_signed <= '1' when alu_mux_op = ALU_IDIV else '0';

    div_inst : entity work.jg86_div
        port map (
            clk         => clk,
            rst         => rst,
            start       => div_start,
            is_signed   => div_is_signed,
            op_size     => alu_mux_op_size,
            a           => alu_mux_a,
            b           => alu_mux_b,
            dividend_hi => alu_mux_dividend_hi,
            result_lo   => div_result,
            result_hi   => div_result_hi,
            div_error   => div_error_seq,
            done        => div_done,
            busy        => div_busy
        );

    ---------------------------------------------------------------------------
    -- Executor in-flight tracking (owns ALU during UOP_EXECUTOR)
    ---------------------------------------------------------------------------
    exec_inflight_proc : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                exec_inflight <= '0';
            elsif exec_req_fire = '1' then
                exec_inflight <= '1';
            elsif exec_resp_fire = '1' then
                exec_inflight <= '0';
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Microcode ROM
    ---------------------------------------------------------------------------
    ucode_rom_inst : entity work.microcode_rom
        port map (
            clk  => clk,
            addr => ucode_addr,
            data => ucode_data
        );

    ---------------------------------------------------------------------------
    -- Decode ROM (unified 16/32-bit mode, internal mux)
    ---------------------------------------------------------------------------
    decode_rom_inst : entity work.decode_rom
        port map (
            clk     => clk,
            addr    => decode_addr,
            mode_16 => decode_mode_16,
            data    => decode_data
        );

    ---------------------------------------------------------------------------
    -- Control Registers (CR0, CR2, CR3, CR4)
    ---------------------------------------------------------------------------
    control_regs_inst : entity work.control_regs
        port map (
            clk      => clk,
            rst      => rst,
            rd_addr  => cr_rd_addr,
            rd_data  => cr_rd_data,
            wr_en    => cr_wr_en,
            wr_addr  => cr_wr_addr,
            wr_data  => cr_wr_data,
            cr0_out  => cr0,
            cr2_out  => cr2,
            cr3_out  => cr3,
            cr4_out  => cr4,
            pe_out   => cr_pe,
            pg_out   => cr_pg,
            wp_out   => cr_wp,
            pae_out  => cr_pae,
            pse_out  => cr_pse,
            pge_out  => cr_pge,
            em_out   => cr_em,
            ts_out   => cr_ts,
            mp_out   => cr_mp,
            ne_out   => cr_ne
        );

    ---------------------------------------------------------------------------
    -- Debug Registers (DR0-DR3, DR6, DR7)
    ---------------------------------------------------------------------------
    debug_regs_inst : entity work.debug_regs
        port map (
            clk          => clk,
            rst          => rst,
            rd_addr      => dr_rd_addr,
            rd_data      => dr_rd_data,
            wr_en        => dr_wr_en,
            wr_addr      => dr_wr_addr,
            wr_data      => dr_wr_data,
            dr0_out      => dr0,
            dr1_out      => dr1,
            dr2_out      => dr2,
            dr3_out      => dr3,
            dr6_out      => dr6,
            dr7_out      => dr7,
            bp0_en       => bp0_en,
            bp1_en       => bp1_en,
            bp2_en       => bp2_en,
            bp3_en       => bp3_en,
            bp0_rw       => open,  -- Used internally by comparison logic
            bp1_rw       => open,
            bp2_rw       => open,
            bp3_rw       => open,
            bp0_len      => open,
            bp1_len      => open,
            bp2_len      => open,
            bp3_len      => open,
            dr6_set_en   => dr6_set_en,
            dr6_set_mask => dr6_set_mask,
            dr6_set_bs   => dr6_set_bs,
            -- Instruction BP check: retire boundary from uop_pipeline
            check_eip       => uop_dbg_eip,
            check_eip_valid => uop_dbg_eip_valid and not rf_eflags_out(FLAG_RF),
            -- Data BP check: memory address being accessed (uop_pipeline)
            check_addr      => uop_dbg_mem_addr,
            check_addr_rw   => uop_dbg_mem_write,
            check_addr_valid=> uop_dbg_mem_valid and not rf_eflags_out(FLAG_RF),
            -- Match outputs
            bp_instr_match  => dbg_instr_match,
            bp_data_match   => dbg_data_match,
            bp_match_mask   => dbg_match_mask
        );

    -- CPU mode from CR0.PE (0 = real mode, 1 = protected mode)
    cpu_mode <= cr_pe;

    ---------------------------------------------------------------------------
    -- Descriptor Table Registers (GDTR, IDTR, LDTR, TR)
    ---------------------------------------------------------------------------
    descriptor_regs_inst : entity work.descriptor_regs
        port map (
            clk            => clk,
            rst            => rst,
            -- GDTR
            gdtr_wr        => gdtr_wr,
            gdtr_rd        => gdtr_rd,
            -- IDTR
            idtr_wr        => idtr_wr,
            idtr_rd        => idtr_rd,
            -- LDTR
            ldtr_wr        => ldtr_wr,
            ldtr_rd        => ldtr_rd,
            -- TR
            tr_wr          => tr_wr,
            tr_rd           => tr_rd
        );

    -- LDTR/TR now wired to sequencer (Phase 3.2)

    ---------------------------------------------------------------------------
    -- Segment File Arbitration (Executor vs uop pipeline)
    ---------------------------------------------------------------------------
    -- Executor owns segfile during UOP_EXECUTOR in-flight; otherwise uop pipeline can
    -- read/write segment selectors (MOV Sreg, r/m16 and MOV r/m16, Sreg).
    seg_rd_addr <= exec_seg_rd_addr when exec_inflight = '1' else uop_seg_rd_addr;

    seg_wr_mux : process(all)
    begin
        seg_wr_en   <= '0';
        seg_wr_addr <= SEG_NONE;
        seg_wr_sel  <= (others => '0');
        if exec_seg_wr_en = '1' or seg_wr_desc_en = '1' then
            seg_wr_en   <= exec_seg_wr_en;
            seg_wr_addr <= exec_seg_wr_addr;
            seg_wr_sel  <= exec_seg_wr_sel;
        elsif uop_seg_wr_en = '1' then
            seg_wr_en   <= '1';
            seg_wr_addr <= uop_seg_wr_addr;
            seg_wr_sel  <= uop_seg_wr_sel;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Control/Debug Register Arbitration (Executor vs uop pipeline)
    ---------------------------------------------------------------------------
    -- CR read: executor owns during exec_inflight, otherwise uop pipeline
    cr_rd_addr <= exec_cr_rd_addr when exec_inflight = '1' else uop_cr_rd_addr;
    -- CR write: executor has priority (exec_inflight), then uop pipeline
    cr_wr_en   <= exec_cr_wr_en   when exec_inflight = '1' else uop_cr_wr_en;
    cr_wr_addr <= exec_cr_wr_addr when exec_inflight = '1' else uop_cr_wr_addr;
    cr_wr_data <= exec_cr_wr_data when exec_inflight = '1' else uop_cr_wr_data;

    -- DR read: executor owns during exec_inflight, otherwise uop pipeline
    dr_rd_addr <= exec_dr_rd_addr when exec_inflight = '1' else uop_dr_rd_addr;
    -- DR write: executor has priority (exec_inflight), then uop pipeline
    dr_wr_en   <= exec_dr_wr_en   when exec_inflight = '1' else uop_dr_wr_en;
    dr_wr_addr <= exec_dr_wr_addr when exec_inflight = '1' else uop_dr_wr_addr;
    dr_wr_data <= exec_dr_wr_data when exec_inflight = '1' else uop_dr_wr_data;

    ---------------------------------------------------------------------------
    -- Segment Register File
    ---------------------------------------------------------------------------
    segfile_inst : entity work.segfile
        generic map (
            G_RESET_CS_BASE => G_RESET_CS_BASE,
            G_RESET_CS_SEL  => G_RESET_CS_SEL
        )
        port map (
            clk         => clk,
            rst         => rst,
            cpu_mode    => cpu_mode,        -- From CR0.PE
            rd_addr1    => seg_rd_addr,     -- From sequencer
            rd_sel1     => seg_rd_sel,      -- Selector (for PUSH seg)
            rd_base1    => seg_rd_base,     -- Base to addr_calc via sequencer
            rd_limit1   => seg_rd_limit,    -- Limit for segment checking
            rd_addr2    => SEG_CS,          -- Read CS for fetch_ctrl
            rd_sel2     => cs_selector,     -- CS selector
            rd_base2    => cs_base,         -- CS base
            wr_en       => seg_wr_en,       -- From sequencer (MOV Sreg)
            wr_addr     => seg_wr_addr,     -- Which segment to write
            wr_sel      => seg_wr_sel,      -- New selector value
            wr_desc_en  => seg_wr_desc_en,  -- From sequencer (PM descriptor write)
            wr_desc     => seg_wr_desc,     -- Descriptor from sequencer
            cs_db       => cs_db,           -- CS.D bit for default operand size
            ss_db       => ss_db            -- SS.B bit for default stack size
        );

    ---------------------------------------------------------------------------
    -- Memory Management Unit (MMU)
    ---------------------------------------------------------------------------
    -- Wire uop pipeline MMU translation signals to MMU
    mmu_trans_req      <= uop_mmu_req.req;
    mmu_trans_linear   <= uop_mmu_req.linear;
    mmu_trans_is_write <= uop_mmu_req.write;
    mmu_trans_is_user  <= uop_mmu_req.user;
    -- mmu_invlpg_req and mmu_invlpg_linear are driven by the sequencer
    mmu_cr3_write      <= '1' when cr_wr_en = '1' and cr_wr_addr = CR_3 else '0';

    mmu_inst : entity work.mmu
        port map (
            clk          => clk,
            rst          => rst,
            -- D-TLB translation request (from uop pipeline)
            trans_req    => mmu_trans_req,
            trans_linear => mmu_trans_linear,
            trans_is_write => mmu_trans_is_write,
            trans_is_user => mmu_trans_is_user,
            -- D-TLB translation result
            trans_done   => mmu_trans_done,
            trans_fault  => mmu_trans_fault,
            trans_ready  => open,
            trans_phys   => mmu_trans_phys,
            trans_error  => mmu_trans_error,
            -- I-TLB translation request (from fetch path)
            itrans_req    => itlb_trans_req,
            itrans_linear => itlb_trans_linear,
            itrans_is_user => itlb_trans_is_user,
            itrans_done   => itlb_trans_done,
            itrans_fault  => itlb_trans_fault,
            itrans_phys   => itlb_trans_phys,
            itrans_error  => itlb_trans_error,
            -- Control registers
            cr3          => cr3,
            paging_en    => cr_pg,           -- CR0.PG
            wp_en        => cr_wp,           -- CR0.WP
            pae_en       => cr_pae,          -- CR4.PAE
            pse_en       => cr_pse,          -- CR4.PSE
            pge_en       => cr_pge,          -- CR4.PGE
            -- TLB control
            invlpg_req   => mmu_invlpg_req,
            invlpg_linear => mmu_invlpg_linear,
            cr3_write    => mmu_cr3_write,
            nxe_en       => exec_efer_nxe,
            -- Bus lock for SMP-safe A/D write-back
            ptw_bus_lock => mmu_ptw_bus_lock,
            -- AXI4 interface (for page table walks)
            axi_out      => axi_mmu_out,
            axi_in       => axi_mmu_in
        );

    ---------------------------------------------------------------------------
    -- FPU (x87 Floating Point Unit)
    ---------------------------------------------------------------------------
    -- Minimal FPU for Linux context switching: state save/restore only
    -- Uses clean record-based interface (fpu_cmd_t, fpu_resp_t)
    -- Driven by uop_core (FPU instructions routed there)
    fpu_inst : entity work.fpu
        port map (
            clk  => clk,
            rst  => rst,
            cmd  => uop_fpu_cmd,
            resp => fpu_resp
        );

    ---------------------------------------------------------------------------
    -- FPU ALU (Floating Point Arithmetic Unit)
    ---------------------------------------------------------------------------
    -- Combinational FPU ALU dispatching to ext80 functions
    -- Driven by uop_core
    fpu_alu_inst : entity work.fpu_alu
        port map (
            op     => uop_fpu_alu_op,
            a      => uop_fpu_alu_a,
            b      => uop_fpu_alu_b,
            rmode  => uop_fpu_alu_cw(11 downto 10),  -- Rounding mode from CW
            result => fpu_alu_result
        );

    ---------------------------------------------------------------------------
    -- FPU Iterative Divider
    ---------------------------------------------------------------------------
    fpu_div_inst : entity work.fpu_div
        port map (
            clk    => clk,
            rst    => rst,
            start  => fpu_div_start,
            a      => uop_fpu_alu_a,
            b      => uop_fpu_alu_b,
            rmode  => uop_fpu_alu_cw(11 downto 10),
            result => fpu_div_result,
            flags  => fpu_div_flags,
            done   => fpu_div_done,
            busy   => fpu_div_busy
        );

    ---------------------------------------------------------------------------
    -- FPU Iterative Square Root
    ---------------------------------------------------------------------------
    fpu_sqrt_inst : entity work.fpu_sqrt
        port map (
            clk    => clk,
            rst    => rst,
            start  => fpu_sqrt_start,
            a      => uop_fpu_alu_a,
            rmode  => uop_fpu_alu_cw(11 downto 10),
            result => fpu_sqrt_result,
            flags  => fpu_sqrt_flags,
            done   => fpu_sqrt_done,
            busy   => fpu_sqrt_busy
        );

    ---------------------------------------------------------------------------
    -- FPU Pipelined Multiplier
    ---------------------------------------------------------------------------
    fpu_mul_inst : entity work.fpu_mul
        port map (
            clk    => clk,
            rst    => rst,
            start  => fpu_mul_start,
            a      => uop_fpu_alu_a,
            b      => uop_fpu_alu_b,
            rmode  => uop_fpu_alu_cw(11 downto 10),
            result => fpu_mul_result,
            flags  => fpu_mul_flags,
            done   => fpu_mul_done,
            busy   => fpu_mul_busy
        );

    ---------------------------------------------------------------------------
    -- FPU Pipelined Add/Sub/Cmp/FrndInt
    ---------------------------------------------------------------------------
    -- Shared between fpu_pipe and fpu_sequencer (mutually exclusive:
    -- sequencer only runs while fpu_pipe is in FPU_SEQ_WAIT).
    -- Mux: sequencer has priority when it drives start.
    -- Mux: sequencer has priority when it drives start (mutually exclusive with pipe)
    fpu_addsub_start    <= seq_addsub_start or pipe_addsub_start;
    fpu_addsub_op       <= seq_addsub_op when seq_addsub_start = '1' else pipe_addsub_op;
    fpu_addsub_a_mux    <= seq_addsub_a when seq_addsub_start = '1' else uop_fpu_alu_a;
    fpu_addsub_b_mux    <= seq_addsub_b when seq_addsub_start = '1' else uop_fpu_alu_b;
    fpu_addsub_rmode_mux <= seq_addsub_rmode when seq_addsub_start = '1' else uop_fpu_alu_cw(11 downto 10);

    fpu_addsub_inst : entity work.fpu_addsub
        port map (
            clk    => clk,
            rst    => rst,
            start  => fpu_addsub_start,
            op     => fpu_addsub_op,
            a      => fpu_addsub_a_mux,
            b      => fpu_addsub_b_mux,
            rmode  => fpu_addsub_rmode_mux,
            result => fpu_addsub_result,
            done   => fpu_addsub_done,
            busy   => fpu_addsub_busy
        );

    ---------------------------------------------------------------------------
    -- FPU Sequencer (Microsequencer for transcendental operations)
    ---------------------------------------------------------------------------
    -- Multi-cycle execution for FSIN, FCOS, FPTAN, FYL2X, etc.
    -- Driven by uop_core
    fpu_sequencer_inst : entity work.fpu_sequencer
        port map (
            clk      => clk,
            rst      => rst,
            start    => uop_fpu_seq_start,
            opcode   => uop_fpu_seq_opcode,
            input_a  => uop_fpu_seq_in_a,
            input_b  => uop_fpu_seq_in_b,
            done     => fpu_seq_done,
            output   => fpu_seq_output,
            output_b => fpu_seq_output_b,
            addsub_start  => seq_addsub_start,
            addsub_op     => seq_addsub_op,
            addsub_a      => seq_addsub_a,
            addsub_b      => seq_addsub_b,
            addsub_rmode  => seq_addsub_rmode,
            addsub_done   => fpu_addsub_done,
            addsub_result => fpu_addsub_result,
            cc_c2    => fpu_seq_cc_c2
        );

    ---------------------------------------------------------------------------
    -- Exception Controller
    ---------------------------------------------------------------------------
    -- Priority encoder and latch for exception handling
    -- All exception sources wired: div, db, of, br, ud, nm, df, mf, ts, np, ss, gp, pf
    -- Mux PF error code and fault address: I-TLB fault takes priority (instruction fetch)
    pf_error_code_mux <= pf_error_to_word(itlb_fault_error_r) when itlb_faulted = '1'
                         else pf_error_to_word(uop_pf_error);
    pf_fault_addr_mux <= itlb_fault_linear when itlb_faulted = '1'
                         else uop_pf_linear;

    exception_ctrl_inst : entity work.exception_ctrl
        port map (
            clk           => clk,
            rst           => rst,
            -- Exception sources from executor
            db_error      => db_error,       -- #DB from executor (debug traps)
            of_error      => of_error,       -- #OF from executor (INTO)
            br_error      => br_error,       -- #BR from executor (BOUND)
            ud_error      => ud_error,
            nm_error      => nm_error,       -- #NM from executor FPU check
            df_error      => '0',            -- #DF handled internally by exception_ctrl nested detection
            mf_error      => mf_error,       -- #MF from executor (FPU error)
            ts_error      => ts_error,       -- #TS from executor TSS validation
            ts_error_code => ts_error_code,
            np_error      => np_error,       -- #NP from executor segment load
            np_error_code => np_error_code,
            ss_error      => ss_error,       -- #SS from executor stack operations
            ss_error_code => ss_error_code,
            gp_error      => gp_error,       -- #GP from executor privilege checks
            gp_error_code => gp_error_code,
            pf_error      => uop_pf_pending or itlb_faulted,  -- #PF from D-TLB or I-TLB
            pf_error_code => pf_error_code_mux,
            pf_fault_addr => pf_fault_addr_mux,
            -- Control
            exc_clear     => exc_clear,
            iret_done     => iret_done,  -- From executor on IRET completion
            -- Output
            exc_info      => exc_info,
            exc_pending   => exc_pending,
            exc_handling  => exc_handling
        );

    ---------------------------------------------------------------------------
    -- I-Cache (4KB direct-mapped)
    ---------------------------------------------------------------------------
    icache_inst : entity work.icache
        port map (
            clk             => clk,
            rst             => rst,
            fetch_req       => icache_fetch_req,
            fetch_addr      => icache_fetch_addr,
            fetch_gen       => icache_fetch_gen,
            fetch_hit       => icache_fetch_hit,
            fetch_data      => icache_fetch_data,
            fetch_valid     => icache_fetch_valid,
            fetch_resp_gen  => icache_fetch_resp_gen,
            refill_req      => icache_refill_req,
            refill_addr     => icache_refill_addr,
            refill_ack      => icache_refill_ack,
            refill_data     => icache_refill_data,
            refill_valid    => icache_refill_valid,
            refill_last     => icache_refill_last,
            inv_req         => icache_inv_req,
            inv_addr        => icache_inv_addr,
            flush_all       => icache_flush_all
        );

    -- I-cache control: flush on CR3 write, mode switch, or INVD/WBINVD
    icache_flush_all <= mmu_cr3_write or exec_icache_flush or uop_cache_flush;
    -- I-cache invalidate: SMC detection, INVLPG, CLFLUSH, or cross-core snoop
    -- SMC must invalidate the icache line so refetch gets new bytes from memory
    -- Snoop invalidation ensures cross-core code modifications are visible
    icache_inv_req  <= smc_flush or mmu_invlpg_req or exec_icache_inv or uop_cache_inv or snoop_ack_int;
    icache_inv_addr <= dc_store_cmd.addr when smc_flush = '1'
                       else snoop_addr when snoop_ack_int = '1'
                       else exec_cache_inv_addr when exec_icache_inv = '1'
                       else uop_cache_inv_addr when uop_cache_inv = '1'
                       else mmu_invlpg_linear;

    -- Snoop ack to entity port (from dcache_ctrl)
    snoop_ack <= snoop_ack_int;

    -- CLFLUSH broadcast: executor + pipeline -> entity ports
    clflush_req  <= exec_clflush_bcast_req or uop_clflush_bcast_req;
    clflush_addr <= exec_clflush_bcast_addr when exec_clflush_bcast_req = '1'
                    else uop_clflush_bcast_addr;

    ---------------------------------------------------------------------------
    -- I-TLB Refill Controller
    ---------------------------------------------------------------------------
    itlb_refill_inst : entity work.itlb_refill_ctrl
        port map (
            clk           => clk,
            rst           => rst,
            flush         => combined_flush,
            paging_en     => cr_pg,
            is_user       => cs_selector(1),
            refill_req    => icache_refill_req,
            refill_addr   => icache_refill_addr,
            refill_ack    => icache_refill_ack,
            trans_req     => itlb_trans_req,
            trans_linear  => itlb_trans_linear,
            trans_is_user => itlb_trans_is_user,
            trans_done    => itlb_trans_done,
            trans_fault   => itlb_trans_fault,
            trans_phys    => itlb_trans_phys,
            trans_error   => itlb_trans_error,
            phys_req      => ic_refill_req_phys,
            phys_addr     => ic_refill_addr_phys,
            faulted       => itlb_faulted,
            fault_linear  => itlb_fault_linear,
            fault_error   => itlb_fault_error_r
        );

    ---------------------------------------------------------------------------
    -- Fetch Controller (manages I-cache -> ifetch_buffer flow)
    ---------------------------------------------------------------------------
    fetch_ctrl_inst : entity work.fetch_ctrl
        generic map (
            G_RESET_EIP => G_RESET_EIP
        )
        port map (
            clk             => clk,
            rst             => rst,
            redirect_eip    => dec_redirect_eip,
            redirect_valid  => dec_redirect_valid,
            flush           => combined_flush,
            smc_flush       => smc_flush,
            smc_eip         => rf_eip_out,
            cs_base         => cs_base,
            cs_selector     => cs_selector,
            mode_real       => not cpu_mode,  -- 1=real, 0=protected
            decode_eip      => dec_eip_out,
            icache_req_valid => icache_fetch_req,
            icache_req_addr  => icache_fetch_addr,
            icache_req_gen   => icache_fetch_gen,
            icache_resp_valid => icache_fetch_valid,
            icache_resp_data  => icache_fetch_data,
            icache_resp_gen   => icache_fetch_resp_gen,
            icache_resp_fault => icache_resp_fault,
            ifbuf_bytes_avail => ifbuf_bytes_avail,
            ifbuf_fill_data   => ifbuf_fill_data,
            ifbuf_fill_en     => ifbuf_fill_en,
            ifbuf_fill_offset => ifbuf_fill_offset,
            ifbuf_fill_valid_bytes => ifbuf_fill_valid_bytes,
            prefetch_base_linear => prefetch_base_lin,
            prefetch_end_linear  => prefetch_end_lin,
            prefetch_valid       => prefetch_valid,
            prefetch_base_eip    => prefetch_base_eip,
            halted_in        => exec_halted,
            smc_wb_stall     => smc_wb_wait_r
        );

    ---------------------------------------------------------------------------
    -- Fetch Buffer (32B stream buffer)
    ---------------------------------------------------------------------------
    ifetch_buffer_inst : entity work.ifetch_buffer
        port map (
            clk             => clk,
            rst             => rst,
            fill_en         => ifbuf_fill_en,
            fill_data       => ifbuf_fill_data,
            fill_offset     => ifbuf_fill_offset,
            fill_valid_bytes=> ifbuf_fill_valid_bytes,
            consume_bytes   => ifbuf_consume_bytes,
            consume_en      => ifbuf_consume_en,
            consume_ack     => ifbuf_consume_ack,
            out_data        => ifbuf_out_data,
            out_valid_bytes => ifbuf_out_valid_bytes,
            flush           => ifbuf_flush,
            empty           => ifbuf_empty,
            full            => ifbuf_full,
            bytes_avail     => ifbuf_bytes_avail
        );

    ---------------------------------------------------------------------------
    -- SMC Detection
    ---------------------------------------------------------------------------
    -- Store is valid (committed) when dcache_ctrl issues store request to dcache
    dc_store_valid <= dc_store_cmd.req;

    -- Pipeline base: linear address of committed EIP (cs_base + rf_eip_out)
    -- This covers all in-flight instructions: decode FIFO + executor
    pipeline_base_lin <= std_logic_vector(unsigned(cs_base) + unsigned(rf_eip_out));

    -- Pipeline is valid when CPU is running (not reset, not halted)
    pipeline_valid <= not rst and not exec_halted;

    -- SMC Detector: detects stores to in-flight instruction addresses
    smc_detector_inst : entity work.smc_detector
        port map (
            clk               => clk,
            rst               => rst,
            pipeline_base     => pipeline_base_lin,
            pipeline_end      => prefetch_end_lin,
            pipeline_valid    => pipeline_valid,
            store_addr        => dc_store_cmd.addr,
            store_strb        => dc_store_cmd.strb,
            store_valid       => dc_store_valid,
            snoop_store_addr  => snoop_addr,
            snoop_store_valid => snoop_ack_int,
            smc_flush         => smc_flush
        );

    ---------------------------------------------------------------------------
    -- SMC Write Buffer Drain Wait
    -- Stall fetch until write buffer drains after SMC detection
    -- This ensures modified bytes reach memory before refetch
    ---------------------------------------------------------------------------
    smc_wb_wait_proc : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                smc_wb_wait_r <= '0';
            elsif smc_flush = '1' then
                -- Start waiting for WB drain if WB not already empty
                if wb_drain_complete = '0' then
                    smc_wb_wait_r <= '1';
                end if;
            elsif smc_wb_wait_r = '1' and wb_drain_complete = '1' then
                -- WB drained, allow fetch to proceed
                smc_wb_wait_r <= '0';
            end if;
        end if;
    end process;

    -- Combined flush: executor flush OR uop_core flush OR SMC detection
    combined_flush <= exec_flush or uop_pipeline_flush or smc_flush;

    -- Fetch buffer flush on branch/exception/SMC
    ifbuf_flush <= combined_flush;

    ---------------------------------------------------------------------------
    -- FPU Sequencer Busy Derivation
    -- Sequencer is busy from start until done
    ---------------------------------------------------------------------------
    fpu_seq_busy_proc : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                fpu_seq_busy <= '0';
            elsif fpu_seq_start = '1' then
                fpu_seq_busy <= '1';
            elsif fpu_seq_done = '1' then
                fpu_seq_busy <= '0';
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Instruction Routing: all instructions to uop_core (sequencer dispatches to executor)
    ---------------------------------------------------------------------------
    -- Detect FPU instructions (INSTR_FPU from decoder) - for #NM fault check
    instr_is_fpu <= '1' when dec_out_wr_data.instr_id = INSTR_FPU else '0';

    -- All instructions routed to uop_core (sequencer handles executor dispatch)
    -- Block FPU instructions when #NM fault would fire (CR0.EM=1 or CR0.TS=1)
    uop_fifo_wr_en <= dec_out_wr_en when fpu_nm_fault = '0' or instr_is_fpu = '0' else '0';

    -- I/O port: all IO handled by uop pipeline
    io_addr     <= uop_io_req.addr;
    io_data_out <= uop_io_req.data_out;
    io_read     <= uop_io_req.rd;
    io_write    <= uop_io_req.wr;
    uop_io_resp <= (data_in => io_data_in, ready => io_ready);

    -- Decoder ack/full: direct from uop_core
    dec_in_wr_ack <= uop_fifo_wr_ack;
    dec_in_full <= uop_fifo_full;


    ---------------------------------------------------------------------------
    -- Decoder (Front-End) - uses ifetch_buffer interface
    ---------------------------------------------------------------------------
    decoder_inst : entity work.decoder
        generic map (
            G_RESET_EIP => G_RESET_EIP
        )
        port map (
            clk             => clk,
            rst             => rst,
            flush           => dec_flush,
            redirect_eip    => dec_redirect_eip,
            redirect_valid  => dec_redirect_valid,
            stall           => dec_stall,
            fifo_wr_en      => dec_out_wr_en,
            fifo_wr_data    => dec_out_wr_data,
            fifo_wr_ack     => dec_in_wr_ack,
            fifo_full       => dec_in_full,
            ifbuf_data      => ifbuf_out_data,
            ifbuf_valid_bytes => ifbuf_out_valid_bytes,
            ifbuf_consume_bytes => ifbuf_consume_bytes,
            ifbuf_consume_en => ifbuf_consume_en,
            ifbuf_consume_ack => ifbuf_consume_ack,
            decode_addr     => decode_addr,
            decode_data     => decode_data,
            decode_mode_16  => decode_mode_16,
            cs_db           => cs_db,
            cpu_mode        => cpu_mode,
            eip_out         => dec_eip_out,
            halted_in       => exec_halted,
            ud_error        => decoder_ud_error
        );

    -- Decoder gets flush/redirect from executor, uop_pipeline, or SMC
    dec_flush <= combined_flush;
    -- Decoder redirect: executor redirect takes priority, then uop, then SMC
    -- SMC restarts from the committed EIP (oldest in-flight instruction)
    dec_redirect_eip <= exec_redirect_eip when exec_redirect_valid = '1' else
                        uop_redirect_eip when uop_redirect_valid = '1' else
                        rf_eip_out;  -- SMC: restart from committed EIP
    dec_redirect_valid <= exec_redirect_valid or uop_redirect_valid or smc_flush;
    dec_stall <= dec_in_full;

    ---------------------------------------------------------------------------
    -- Executor (Back-End)
    ---------------------------------------------------------------------------
    executor_inst : entity work.executor
        generic map (
            G_CORE_ID   => G_CORE_ID,
            G_NUM_CORES => G_NUM_CORES
        )
        port map (
            clk             => clk,
            rst             => rst,
            exec_req_valid  => exec_req_valid,
            exec_req_ready  => exec_req_ready,
            exec_req_payload=> exec_req_payload,
            exec_resp_valid => exec_resp_valid,
            exec_resp_ready => exec_resp_ready,
            exec_resp_status=> exec_resp_status,
            pipe_empty      => uop_pipe_empty,
            flush           => exec_flush,
            redirect_eip    => exec_redirect_eip,
            redirect_valid  => exec_redirect_valid,
            rf_rd_addr_a    => exec_rf_rd_addr_a,
            rf_rd_data_a    => rf_rd_data_a,
            rf_rd_addr_b    => exec_rf_rd_addr_b,
            rf_rd_data_b    => rf_rd_data_b,
            rf_wr_en        => exec_rf_wr_en,
            rf_wr_addr      => exec_rf_wr_addr,
            rf_wr_data      => exec_rf_wr_data,
            rf_wr2_en       => exec_rf_wr2_en,
            rf_wr2_addr     => exec_rf_wr2_addr,
            rf_wr2_data     => exec_rf_wr2_data,
            eip_out         => rf_eip_out,
            eip_in          => exec_eip_in,
            eip_we          => exec_eip_we,
            eflags_out      => rf_eflags_out,
            eflags_in       => exec_eflags_in,
            eflags_we       => exec_eflags_we,
            alu_op          => alu_op,
            alu_a           => alu_a,
            alu_b           => alu_b,
            alu_cf_in       => alu_cf_in,
            alu_op_size     => alu_op_size,
            alu_result      => alu_resp_i.result,
            alu_result_hi   => alu_resp_i.result_hi,
            alu_cf_out      => alu_resp_i.cf,
            alu_zf_out      => alu_resp_i.zf,
            alu_sf_out      => alu_resp_i.sf,
            alu_of_out      => alu_resp_i.of_flag,
            alu_pf_out      => alu_resp_i.pf,
            alu_af_out      => alu_resp_i.af,
            mul_start       => mul_start,
            mul_done        => mul_done,
            mul_result      => mul_result,
            mul_result_hi   => mul_result_hi,
            div_start       => div_start,
            div_done        => div_done,
            div_result      => div_result,
            div_result_hi   => div_result_hi,
            div_error_in    => div_error_seq,
            ucode_addr      => ucode_addr,
            ucode_data      => ucode_data,
            axi_mem_out     => axi_exec_out,
            axi_mem_in      => exec_axi_in,
            mem_grant       => exec_mem_grant,
            bus_lock_hold   => exec_bus_lock_hold,
            seg_rd_addr     => exec_seg_rd_addr,
            seg_rd_sel      => seg_rd_sel,
            seg_rd_base     => seg_rd_base,
            seg_rd_limit    => seg_rd_limit,
            seg_wr_en       => exec_seg_wr_en,
            seg_wr_addr     => exec_seg_wr_addr,
            seg_wr_sel      => exec_seg_wr_sel,
            cs_selector     => cs_selector,
            cr_rd_addr      => exec_cr_rd_addr,
            cr_rd_data      => cr_rd_data,
            cr_wr_en        => exec_cr_wr_en,
            cr_wr_addr      => exec_cr_wr_addr,
            cr_wr_data      => exec_cr_wr_data,
            dr_rd_addr      => exec_dr_rd_addr,
            dr_rd_data      => dr_rd_data,
            dr_wr_en        => exec_dr_wr_en,
            dr_wr_addr      => exec_dr_wr_addr,
            dr_wr_data      => exec_dr_wr_data,
            gdtr_wr         => gdtr_wr,
            gdtr_rd         => gdtr_rd,
            idtr_wr         => idtr_wr,
            idtr_rd         => idtr_rd,
            seg_wr_desc_en  => seg_wr_desc_en,
            seg_wr_desc     => seg_wr_desc,
            cpu_mode        => cpu_mode,
            cs_db           => cs_db,
            cr_em           => cr_em,
            cr_ts           => cr_ts,
            fpu_resp        => fpu_resp,
            exc_info        => exc_info,
            exc_pending     => exc_pending,
            exc_clear       => exc_clear,
            db_error        => db_error_exec,
            of_error        => of_error,
            br_error        => br_error,
            mf_error        => mf_error,
            iret_done       => iret_done,
            gp_error        => gp_error,
            gp_error_code   => gp_error_code,
            ud_error        => ud_error_exec,
            nm_error        => nm_error_exec,
            ss_error        => ss_error,
            ss_error_code   => ss_error_code,
            np_error        => np_error,
            np_error_code   => np_error_code,
            ts_error        => ts_error,
            ts_error_code   => ts_error_code,
            ldtr_wr         => ldtr_wr,
            ldtr_rd         => ldtr_rd,
            tr_wr           => tr_wr,
            tr_rd           => tr_rd,
            invlpg_req      => mmu_invlpg_req,
            invlpg_linear   => mmu_invlpg_linear,
            -- Performance counters (for uop pipeline RDTSC/RDPMC)
            tsc_out          => exec_tsc_out,
            pmc0_out         => exec_pmc0_out,
            pmc1_out         => exec_pmc1_out,
            -- Cache control
            dcache_flush_all => exec_dcache_flush,
            icache_flush_all => exec_icache_flush,
            dcache_inv_line  => exec_dcache_inv,
            icache_inv_line  => exec_icache_inv,
            cache_inv_addr   => exec_cache_inv_addr,
            wb_drain_req     => exec_wb_drain,
            wb_empty         => exec_wb_empty,
            -- CLFLUSH broadcast
            clflush_bcast_req  => exec_clflush_bcast_req,
            clflush_bcast_addr => exec_clflush_bcast_addr,
            clflush_bcast_ack  => clflush_ack,
            -- Memory operand size for alignment controller
            mem_op_size      => exec_mem_op_size,
            -- External interrupt interface
            intr            => intr,
            intr_vector     => intr_vector,
            nmi             => nmi,
            intr_ack        => intr_ack,
            halted          => exec_halted,
            tf_trap         => exec_tf_trap,
            efer_nxe        => exec_efer_nxe
        );

    -- Halted status from executor
    halted <= exec_halted;

    ---------------------------------------------------------------------------
    -- uop_core (Unified Micro-Operation Pipeline)
    ---------------------------------------------------------------------------
    uop_core_inst : entity work.uop_core
        port map (
            clk             => clk,
            rst             => rst,
            -- Decoded instruction input (FPU instructions routed here)
            dec_fifo_wr_en  => uop_fifo_wr_en,
            dec_fifo_wr_data=> dec_out_wr_data,
            dec_fifo_full   => uop_fifo_full,
            -- Register file interface
            rf_rd_req       => uop_rf_rd_req,
            rf_rd_resp      => (data_a => rf_rd_data_a, data_b => rf_rd_data_b,
                                dbg_eax => rf_dbg_eax, dbg_ecx => rf_dbg_ecx,
                                dbg_edx => rf_dbg_edx),
            rf_wr           => uop_rf_wr,
            rf_eip_we       => uop_rf_eip_we,
            rf_eip_in       => uop_rf_eip_in,
            rf_eip_out      => rf_eip_out,
            rf_eflags_we    => uop_rf_eflags_we,
            rf_eflags_in    => uop_rf_eflags_in,
            rf_eflags_out   => rf_eflags_out,
            -- ALU interface
            alu_req         => uop_alu_req,
            alu_resp        => alu_resp_i,
            -- AXI4 memory interface (for FPU load/store)
            axi_m2s         => uop_axi_m2s,
            axi_s2m         => exec_axi_in,
            mem_op_size_out => uop_mem_op_size,
            -- MMU translation interface
            paging_en        => cr_pg,
            mmu_req          => uop_mmu_req,
            mmu_resp         => (done => mmu_trans_done, fault => mmu_trans_fault,
                                 phys => mmu_trans_phys, error => mmu_trans_error),
            pf_pending       => uop_pf_pending,
            pf_linear        => uop_pf_linear,
            pf_error_out     => uop_pf_error,
            -- I/O port interface
            io_req          => uop_io_req,
            io_resp         => uop_io_resp,
            -- Segment file interface
            seg_rd_addr     => uop_seg_rd_addr,
            seg_rd_base     => seg_rd_base,
            seg_rd_sel      => seg_rd_sel,
            seg_wr_en       => uop_seg_wr_en,
            seg_wr_addr     => uop_seg_wr_addr,
            seg_wr_sel      => uop_seg_wr_sel,
            -- Control register file interface
            cr_rd_addr      => uop_cr_rd_addr,
            cr_rd_data      => cr_rd_data,
            cr_wr_en        => uop_cr_wr_en,
            cr_wr_addr      => uop_cr_wr_addr,
            cr_wr_data      => uop_cr_wr_data,
            -- Debug register file interface
            dr_rd_addr      => uop_dr_rd_addr,
            dr_rd_data      => dr_rd_data,
            dr_wr_en        => uop_dr_wr_en,
            dr_wr_addr      => uop_dr_wr_addr,
            dr_wr_data      => uop_dr_wr_data,
            -- Performance counter interface
            tsc_in           => exec_tsc_out,
            pmc0_in          => exec_pmc0_out,
            pmc1_in          => exec_pmc1_out,
            -- Write buffer fence interface
            wb_drain_req     => uop_wb_drain,
            wb_empty         => wb_drain_complete,
            -- Cache flush
            cache_flush_req  => uop_cache_flush,
            -- CLFLUSH line invalidation + broadcast
            cache_inv_req    => uop_cache_inv,
            cache_inv_addr   => uop_cache_inv_addr,
            clflush_bcast_req  => uop_clflush_bcast_req,
            clflush_bcast_addr => uop_clflush_bcast_addr,
            clflush_bcast_ack  => clflush_ack,
            cpl_in          => cs_selector(1 downto 0),
            -- Microcode escape (unused - FPU handled directly)
            ucode_addr      => uop_ucode_addr,
            ucode_start     => uop_ucode_start,
            ucode_done      => '1',  -- Never busy
            ucode_active    => '0',  -- Never active
            -- Control outputs
            redirect_valid  => uop_redirect_valid,
            redirect_eip    => uop_redirect_eip,
            pipeline_flush  => uop_pipeline_flush,
            -- Synchronization
            pipeline_empty  => uop_pipe_empty,
            dec_fifo_wr_ack => uop_fifo_wr_ack,
            -- External flush (from executor)
            external_flush  => exec_flush or exec_halted,
            -- Executor request/response
            exec_req_valid  => exec_req_valid,
            exec_req_ready  => exec_req_ready,
            exec_req_payload=> exec_req_payload,
            exec_resp_valid => exec_resp_valid,
            exec_resp_ready => exec_resp_ready,
            exec_resp_status=> exec_resp_status,
            -- TF single-step trap
            db_trap         => uop_db_trap,
            -- Exception interface
            exc_eip         => open,
            -- FPU interface (uop_core drives FPU hardware)
            fpu_cmd         => uop_fpu_cmd,
            fpu_resp        => fpu_resp,
            -- FPU ALU interface
            fpu_alu_op      => uop_fpu_alu_op,
            fpu_alu_a       => uop_fpu_alu_a,
            fpu_alu_b       => uop_fpu_alu_b,
            fpu_alu_cw      => uop_fpu_alu_cw,
            fpu_alu_result  => fpu_alu_result,
            -- FPU pipelined addsub interface
            fpu_addsub_start  => pipe_addsub_start,
            fpu_addsub_op     => pipe_addsub_op,
            fpu_addsub_done   => fpu_addsub_done,
            fpu_addsub_result => fpu_addsub_result,
            -- FPU iterative div/sqrt interface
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
            -- FPU sequencer interface
            fpu_seq_start   => uop_fpu_seq_start,
            fpu_seq_opcode  => uop_fpu_seq_opcode,
            fpu_seq_input_a => uop_fpu_seq_in_a,
            fpu_seq_input_b => uop_fpu_seq_in_b,
            fpu_seq_done    => fpu_seq_done,
            fpu_seq_busy    => fpu_seq_busy,
            fpu_seq_output  => fpu_seq_output,
            fpu_seq_output_b=> fpu_seq_output_b,
            fpu_seq_cc_c2   => fpu_seq_cc_c2,
            -- Debug outputs
            dbg_seq_state   => open,
            dbg_queue_count => open,
            dbg_pipe_valid  => open,
            dbg_eip         => uop_dbg_eip,
            dbg_eip_valid   => uop_dbg_eip_valid,
            dbg_mem_addr    => uop_dbg_mem_addr,
            dbg_mem_valid   => uop_dbg_mem_valid,
            dbg_mem_write   => uop_dbg_mem_write
        );

    exec_req_fire  <= exec_req_valid and exec_req_ready;
    exec_resp_fire <= exec_resp_valid and exec_resp_ready;

    ---------------------------------------------------------------------------
    -- Status Outputs
    ---------------------------------------------------------------------------
    eip_out    <= rf_eip_out;
    eflags_out <= rf_eflags_out;

    ---------------------------------------------------------------------------
    -- Debug Outputs (for difftest / self-checking tests)
    ---------------------------------------------------------------------------
    dbg_eax_out <= rf_dbg_eax;
    dbg_ebx_out <= rf_dbg_ebx;
    dbg_ecx_out <= rf_dbg_ecx;
    dbg_edx_out <= rf_dbg_edx;
    dbg_esi_out <= rf_dbg_esi;
    dbg_edi_out <= rf_dbg_edi;
    dbg_ebp_out <= rf_dbg_ebp;
    dbg_esp_out <= rf_dbg_esp;

    -- Control register debug outputs
    dbg_cr0_out <= cr0;
    dbg_cr2_out <= cr2;
    dbg_cr3_out <= cr3;
    dbg_cr4_out <= cr4;

    dbg_gdtr_base  <= gdtr_rd.base;
    dbg_gdtr_limit <= gdtr_rd.limit;
    dbg_idtr_base  <= idtr_rd.base;
    dbg_idtr_limit <= idtr_rd.limit;

    ---------------------------------------------------------------------------
    -- Protocol Assertions (VHDL-2008 concurrent assertions) — simulation only
    ---------------------------------------------------------------------------
    -- synthesis translate_off

    assert not (axi_mem_out.arvalid = '1' and axi_mem_out.rready = '0')
        report "PROTOCOL VIOLATION: AXI4 arvalid without rready"
        severity warning;

    assert not (axi_mem_out.awvalid = '1' and axi_mem_out.bready = '0')
        report "PROTOCOL VIOLATION: AXI4 awvalid without bready"
        severity warning;

    assert not (rst = '1' and halted = '1')
        report "PROTOCOL VIOLATION: CPU halted during reset"
        severity warning;

    protocol_check : process(clk)
        variable outstanding_reads  : natural := 0;
        variable outstanding_writes : natural := 0;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                outstanding_reads  := 0;
                outstanding_writes := 0;
            else
                if axi_mem_out.arvalid = '1' and axi_mem_in.arready = '1' then
                    outstanding_reads := outstanding_reads + 1;
                end if;

                if axi_mem_in.rvalid = '1' then
                    assert outstanding_reads > 0
                        report "PROTOCOL VIOLATION: AXI4 rvalid without outstanding read"
                        severity warning;
                    if outstanding_reads > 0 then
                        outstanding_reads := outstanding_reads - 1;
                    end if;
                end if;

                if axi_mem_out.awvalid = '1' and axi_mem_in.awready = '1' then
                    outstanding_writes := outstanding_writes + 1;
                end if;

                if axi_mem_in.bvalid = '1' then
                    assert outstanding_writes > 0
                        report "PROTOCOL VIOLATION: AXI4 bvalid without outstanding write"
                        severity warning;
                    if outstanding_writes > 0 then
                        outstanding_writes := outstanding_writes - 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- synthesis translate_on

    ---------------------------------------------------------------------------
    -- Bus Lock Output (for SoC interconnect - multi-core support)
    ---------------------------------------------------------------------------
    bus_lock_hold <= bus_lock_hold_int;

end architecture rtl;
