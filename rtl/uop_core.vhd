-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 CPU Micro-Operation Core (Phase 4 Integration Shell)
-- VHDL-2008
--
-- Integrates: uop_rom, uop_sequencer, uop_queue, uop_pipeline
-- Connects to: regfile, ALU, segfile, control_regs, mem_align_ctrl, exception_ctrl
-- This is the RISC-µop execution backend, replacing executor.vhd

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.decode_pkg.all;
use work.frontend_pkg.all;
use work.uop_pkg.all;
use work.uop_rom_pkg.all;
use work.paging_pkg.all;

entity uop_core is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Decoded Instruction Input (from decoder via decoded_fifo)
        ---------------------------------------------------------------------------
        dec_fifo_wr_en  : in  std_logic;
        dec_fifo_wr_data: in  decoded_instr_t;
        dec_fifo_full   : out std_logic;

        ---------------------------------------------------------------------------
        -- Register File Interface (2R2W + EIP/EFLAGS)
        ---------------------------------------------------------------------------
        rf_rd_req       : out rf_read_req_t;
        rf_rd_resp      : in  rf_read_resp_t;
        rf_wr           : out rf_write_t;
        rf_eip_we       : out std_logic;
        rf_eip_in       : out word_t;
        rf_eip_out      : in  word_t;
        rf_eflags_we    : out std_logic;
        rf_eflags_in    : out word_t;
        rf_eflags_out   : in  word_t;

        ---------------------------------------------------------------------------
        -- ALU Interface
        ---------------------------------------------------------------------------
        alu_req         : out alu_req_t;
        alu_resp        : in  alu_resp_t;

        ---------------------------------------------------------------------------
        -- AXI4 Memory Interface (D-access to MIG/interconnect)
        ---------------------------------------------------------------------------
        axi_m2s         : out axi4_master_out_t;
        axi_s2m         : in  axi4_slave_out_t;
        mem_op_size_out : out std_logic_vector(1 downto 0);

        ---------------------------------------------------------------------------
        -- MMU Translation Interface
        ---------------------------------------------------------------------------
        paging_en        : in  std_logic;
        mmu_req          : out mmu_req_t;
        mmu_resp         : in  mmu_resp_t;
        -- Page fault output (to exception_ctrl)
        pf_pending       : out std_logic;
        pf_linear        : out word_t;
        pf_error_out     : out pf_error_t;

        ---------------------------------------------------------------------------
        -- I/O Port Interface
        ---------------------------------------------------------------------------
        io_req          : out io_req_t;
        io_resp         : in  io_resp_t;

        ---------------------------------------------------------------------------
        -- Segment File Interface
        ---------------------------------------------------------------------------
        seg_rd_addr     : out seg_addr_t;
        seg_rd_base     : in  word_t;
        seg_rd_sel      : in  std_logic_vector(15 downto 0);  -- Segment selector (for STSEG)
        seg_wr_en       : out std_logic;
        seg_wr_addr     : out seg_addr_t;
        seg_wr_sel      : out std_logic_vector(15 downto 0);
        cpl_in          : in  std_logic_vector(1 downto 0);  -- Current Privilege Level

        ---------------------------------------------------------------------------
        -- Control Register File Interface
        ---------------------------------------------------------------------------
        cr_rd_addr      : out cr_addr_t;
        cr_rd_data      : in  word_t;
        cr_wr_en        : out std_logic;
        cr_wr_addr      : out cr_addr_t;
        cr_wr_data      : out word_t;

        ---------------------------------------------------------------------------
        -- Debug Register File Interface
        ---------------------------------------------------------------------------
        dr_rd_addr      : out dr_addr_t;
        dr_rd_data      : in  word_t;
        dr_wr_en        : out std_logic;
        dr_wr_addr      : out dr_addr_t;
        dr_wr_data      : out word_t;

        ---------------------------------------------------------------------------
        -- Performance Counter Interface (for RDTSC/RDPMC)
        ---------------------------------------------------------------------------
        tsc_in          : in  std_logic_vector(63 downto 0);
        pmc0_in         : in  std_logic_vector(39 downto 0);
        pmc1_in         : in  std_logic_vector(39 downto 0);

        ---------------------------------------------------------------------------
        -- Microcode Legacy Escape (to existing microcode.vhd)
        ---------------------------------------------------------------------------
        ucode_addr      : out ucode_addr_t;
        ucode_start     : out std_logic;
        ucode_done      : in  std_logic;
        ucode_active    : in  std_logic;

        ---------------------------------------------------------------------------
        -- Write Buffer Drain Interface (for MFENCE/SFENCE)
        ---------------------------------------------------------------------------
        wb_drain_req    : out std_logic;
        wb_empty        : in  std_logic;

        ---------------------------------------------------------------------------
        -- Cache Flush Interface (for INVD/WBINVD)
        ---------------------------------------------------------------------------
        cache_flush_req : out std_logic;

        ---------------------------------------------------------------------------
        -- CLFLUSH Interface (line invalidation + broadcast)
        ---------------------------------------------------------------------------
        cache_inv_req      : out std_logic;
        cache_inv_addr     : out word_t;
        clflush_bcast_req  : out std_logic;
        clflush_bcast_addr : out word_t;
        clflush_bcast_ack  : in  std_logic := '1';

        ---------------------------------------------------------------------------
        -- Control Outputs
        ---------------------------------------------------------------------------
        redirect_valid  : out std_logic;
        redirect_eip    : out word_t;
        pipeline_flush  : out std_logic;

        ---------------------------------------------------------------------------
        -- Exception Interface (to exception_ctrl)
        ---------------------------------------------------------------------------
        exc_eip         : out word_t;

        ---------------------------------------------------------------------------
        -- FPU Register File Interface
        ---------------------------------------------------------------------------
        fpu_cmd         : out fpu_cmd_t;
        fpu_resp        : in  fpu_resp_t;

        ---------------------------------------------------------------------------
        -- FPU ALU Interface
        ---------------------------------------------------------------------------
        fpu_alu_op      : out fpu_alu_op_t;
        fpu_alu_a       : out fpu_reg_t;
        fpu_alu_b       : out fpu_reg_t;
        fpu_alu_cw      : out std_logic_vector(15 downto 0);
        fpu_alu_result  : in  fpu_alu_result_t;

        ---------------------------------------------------------------------------
        -- FPU Pipelined Add/Sub/Cmp/FrndInt Interface
        ---------------------------------------------------------------------------
        fpu_addsub_start  : out std_logic;
        fpu_addsub_op     : out fpu_alu_op_t;
        fpu_addsub_done   : in  std_logic;
        fpu_addsub_result : in  fpu_alu_result_t;

        ---------------------------------------------------------------------------
        -- FPU Iterative Div/Sqrt Interface
        ---------------------------------------------------------------------------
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

        ---------------------------------------------------------------------------
        -- FPU Sequencer Interface
        ---------------------------------------------------------------------------
        fpu_seq_start   : out std_logic;
        fpu_seq_opcode  : out std_logic_vector(7 downto 0);
        fpu_seq_input_a : out fpu_reg_t;
        fpu_seq_input_b : out fpu_reg_t;
        fpu_seq_done    : in  std_logic;
        fpu_seq_busy    : in  std_logic;
        fpu_seq_output  : in  fpu_reg_t;
        fpu_seq_output_b: in  fpu_reg_t;
        fpu_seq_cc_c2   : in  std_logic;

        ---------------------------------------------------------------------------
        -- Synchronization
        ---------------------------------------------------------------------------
        pipeline_empty  : out std_logic;  -- '1' when all FPU ops complete
        dec_fifo_wr_ack : out std_logic;  -- Write ack for decoded instruction

        ---------------------------------------------------------------------------
        -- External Flush (from executor flush)
        ---------------------------------------------------------------------------
        external_flush  : in  std_logic;

        ---------------------------------------------------------------------------
        -- Executor Request/Response Interface (registered)
        ---------------------------------------------------------------------------
        exec_req_valid   : out std_logic;
        exec_req_ready   : in  std_logic;
        exec_req_payload : out decoded_instr_t;
        exec_resp_valid  : in  std_logic;
        exec_resp_ready  : out std_logic;
        exec_resp_status : in  std_logic_vector(1 downto 0);

        ---------------------------------------------------------------------------
        -- TF (Trap Flag) Single-Step
        ---------------------------------------------------------------------------
        db_trap         : out std_logic;  -- Pulse when FPU instr completes with TF=1

        ---------------------------------------------------------------------------
        -- Debug Outputs
        ---------------------------------------------------------------------------
        dbg_seq_state   : out std_logic_vector(4 downto 0);
        dbg_queue_count : out std_logic_vector(4 downto 0);
        dbg_pipe_valid  : out std_logic;
        dbg_eip         : out word_t;
        dbg_eip_valid   : out std_logic;
        dbg_mem_addr    : out word_t;
        dbg_mem_valid   : out std_logic;
        dbg_mem_write   : out std_logic
    );
end entity uop_core;

architecture rtl of uop_core is

    ---------------------------------------------------------------------------
    -- Internal Decoded FIFO Signals
    ---------------------------------------------------------------------------
    signal fifo_rd_en       : std_logic := '0';
    signal fifo_rd_data     : decoded_instr_t := DECODED_INSTR_RESET;
    signal fifo_empty       : std_logic := '0';
    signal fifo_flush       : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Executor FIFO (decoded_instr payload for UOP_EXECUTOR)
    ---------------------------------------------------------------------------
    signal exec_fifo_wr_en   : std_logic := '0';
    signal exec_fifo_wr_data : decoded_instr_t := DECODED_INSTR_RESET;
    signal exec_fifo_full    : std_logic := '0';
    signal exec_fifo_rd_en   : std_logic := '0';
    signal exec_fifo_rd_data : decoded_instr_t := DECODED_INSTR_RESET;
    signal exec_fifo_empty   : std_logic := '1';
    signal exec_issue        : std_logic := '0';
    signal exec_req_pending  : std_logic := '0';
    signal exec_inflight     : std_logic := '0';
    signal exec_req_valid_r  : std_logic := '0';
    signal exec_req_fire     : std_logic := '0';
    signal exec_resp_fire    : std_logic := '0';

    ---------------------------------------------------------------------------
    -- ROM Interface Signals
    ---------------------------------------------------------------------------
    signal rom_rd_addr      : std_logic_vector(9 downto 0) := (others => '0');
    signal rom_rd_data      : rom_entry_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Sequencer to Queue Signals
    ---------------------------------------------------------------------------
    signal seq_uop_wr_data  : uop_t := (others => '0');
    signal seq_uop_wr_pc    : word_t := (others => '0');
    signal seq_uop_wr_len   : unsigned(3 downto 0) := (others => '0');
    signal seq_uop_wr_addr  : word_t := (others => '0');
    signal seq_uop_wr_en    : std_logic := '0';
    signal seq_queue_full   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Queue to Pipeline Signals
    ---------------------------------------------------------------------------
    signal queue_rd_data    : uop_t := (others => '0');
    signal queue_rd_pc      : word_t := (others => '0');
    signal queue_rd_len     : unsigned(3 downto 0) := (others => '0');
    signal queue_rd_addr    : word_t := (others => '0');
    signal queue_rd_en      : std_logic := '0';
    signal queue_empty      : std_logic := '0';
    signal queue_valid      : std_logic := '0';
    signal queue_count      : std_logic_vector(4 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Pipeline Control Signals
    ---------------------------------------------------------------------------
    signal pipe_redirect_valid  : std_logic := '0';
    signal pipe_redirect_eip    : word_t := (others => '0');
    signal pipe_flush           : std_logic := '0';
    ---------------------------------------------------------------------------
    -- Internal flush (from pipeline or external)
    ---------------------------------------------------------------------------
    signal internal_flush   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Segment File Interface Signals (from pipeline)
    ---------------------------------------------------------------------------
    signal pipe_seg_rd_addr : seg_addr_t := (others => '0');
    signal pipe_seg_wr_en   : std_logic := '0';
    signal pipe_seg_wr_addr : seg_addr_t := (others => '0');
    signal pipe_seg_wr_sel  : std_logic_vector(15 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- CR/DR Interface Signals (from pipeline)
    ---------------------------------------------------------------------------
    signal pipe_cr_rd_addr  : cr_addr_t := (others => '0');
    signal pipe_cr_wr_en    : std_logic := '0';
    signal pipe_cr_wr_addr  : cr_addr_t := (others => '0');
    signal pipe_cr_wr_data  : word_t := (others => '0');
    signal pipe_dr_rd_addr  : dr_addr_t := (others => '0');
    signal pipe_dr_wr_en    : std_logic := '0';
    signal pipe_dr_wr_addr  : dr_addr_t := (others => '0');
    signal pipe_dr_wr_data  : word_t := (others => '0');

begin

    ---------------------------------------------------------------------------
    -- Decoded Instruction FIFO (2-entry, between decoder and sequencer)
    ---------------------------------------------------------------------------
    decoded_fifo_inst : entity work.decoded_fifo
        port map (
            clk         => clk,
            rst         => rst,
            wr_en       => dec_fifo_wr_en,
            wr_data     => dec_fifo_wr_data,
            wr_ack      => dec_fifo_wr_ack,
            full        => dec_fifo_full,
            rd_en       => fifo_rd_en,
            rd_data     => fifo_rd_data,
            empty       => fifo_empty,
            flush       => fifo_flush,
            count       => open
        );

    ---------------------------------------------------------------------------
    -- Executor FIFO (decoded_instr payload for UOP_EXECUTOR)
    ---------------------------------------------------------------------------
    exec_fifo_inst : entity work.decoded_fifo
        port map (
            clk         => clk,
            rst         => rst,
            wr_en       => exec_fifo_wr_en,
            wr_data     => exec_fifo_wr_data,
            wr_ack      => open,
            full        => exec_fifo_full,
            rd_en       => exec_fifo_rd_en,
            rd_data     => exec_fifo_rd_data,
            empty       => exec_fifo_empty,
            flush       => fifo_flush,
            count       => open
        );

    ---------------------------------------------------------------------------
    -- Micro-Operation Translation ROM (1024 x 128b)
    ---------------------------------------------------------------------------
    uop_rom_inst : entity work.uop_rom
        port map (
            clk         => clk,
            rd_addr     => rom_rd_addr,
            rd_data     => rom_rd_data
        );

    ---------------------------------------------------------------------------
    -- Micro-Operation Sequencer
    -- Translates decoded x86 instructions to µop stream
    ---------------------------------------------------------------------------
    uop_sequencer_inst : entity work.uop_sequencer
        port map (
            clk             => clk,
            rst             => rst,
            -- Input: decoded instruction FIFO
            dec_fifo_data   => fifo_rd_data,
            dec_fifo_empty  => fifo_empty,
            dec_fifo_rd_en  => fifo_rd_en,
            -- Output: µop queue
            uop_q_wr_data   => seq_uop_wr_data,
            uop_q_wr_pc     => seq_uop_wr_pc,
            uop_q_wr_len    => seq_uop_wr_len,
            uop_q_wr_addr   => seq_uop_wr_addr,
            uop_q_wr_en     => seq_uop_wr_en,
            uop_q_full      => seq_queue_full,
            -- ROM interface
            rom_rd_addr     => rom_rd_addr,
            rom_rd_data     => rom_rd_data,
            -- Pipeline control
            flush           => internal_flush,
            redirect_valid  => pipe_redirect_valid,
            redirect_pc     => pipe_redirect_eip,
            -- Microcode escape
            ucode_addr      => ucode_addr,
            ucode_start     => ucode_start,
            ucode_done      => ucode_done,
            ucode_active    => ucode_active,
            -- Executor µop queue
            exec_fifo_wr_en   => exec_fifo_wr_en,
            exec_fifo_wr_data => exec_fifo_wr_data,
            exec_fifo_full    => exec_fifo_full,
            exec_done         => exec_resp_fire,
            queue_empty       => queue_empty,
            pipe_empty        => pipeline_empty,
            -- Debug
            seq_state_out   => dbg_seq_state
        );

    ---------------------------------------------------------------------------
    -- Micro-Operation Queue (16-entry FIFO)
    ---------------------------------------------------------------------------
    uop_queue_inst : entity work.uop_queue
        generic map (
            DEPTH       => 16
        )
        port map (
            clk         => clk,
            rst         => rst,
            flush       => internal_flush,
            -- Write interface (from sequencer)
            wr_data     => seq_uop_wr_data,
            wr_pc       => seq_uop_wr_pc,
            wr_len      => seq_uop_wr_len,
            wr_addr     => seq_uop_wr_addr,
            wr_en       => seq_uop_wr_en,
            full        => seq_queue_full,
            -- Read interface (to pipeline)
            rd_data     => queue_rd_data,
            rd_pc       => queue_rd_pc,
            rd_len      => queue_rd_len,
            rd_addr     => queue_rd_addr,
            rd_en       => queue_rd_en,
            empty       => queue_empty,
            valid       => queue_valid,
            -- Debug
            count       => queue_count
        );

    ---------------------------------------------------------------------------
    -- Micro-Operation Pipeline (5-stage: DISPATCH/READ/EXECUTE/MEMORY/WRITEBACK)
    ---------------------------------------------------------------------------
    uop_pipeline_inst : entity work.uop_pipeline
        port map (
            clk              => clk,
            rst              => rst,
            external_flush   => external_flush,
            -- µop queue interface
            uop_q_valid      => queue_valid,
            uop_q_data       => queue_rd_data,
            uop_q_pc         => queue_rd_pc,
            uop_q_len        => queue_rd_len,
            uop_q_addr       => queue_rd_addr,
            uop_q_rd_en      => queue_rd_en,
            -- Register file interface
            rf_rd_req        => rf_rd_req,
            rf_rd_resp       => rf_rd_resp,
            rf_wr            => rf_wr,
            rf_eip_we        => rf_eip_we,
            rf_eip_in        => rf_eip_in,
            rf_eip_out       => rf_eip_out,
            rf_eflags_we     => rf_eflags_we,
            rf_eflags_in     => rf_eflags_in,
            rf_eflags_out    => rf_eflags_out,
            -- Current Privilege Level
            cpl_in           => cpl_in,
            -- ALU interface
            alu_req          => alu_req,
            alu_resp         => alu_resp,
            -- AXI4 memory interface
            axi_m2s          => axi_m2s,
            axi_s2m          => axi_s2m,
            mem_op_size_out  => mem_op_size_out,
            -- MMU translation interface
            paging_en        => paging_en,
            mmu_req          => mmu_req,
            mmu_resp         => mmu_resp,
            pf_pending       => pf_pending,
            pf_linear        => pf_linear,
            pf_error_out     => pf_error_out,
            -- I/O port interface
            io_req           => io_req,
            io_resp          => io_resp,
            -- Segment file interface
            seg_rd_addr      => pipe_seg_rd_addr,
            seg_rd_sel       => seg_rd_sel,
            seg_wr_en        => pipe_seg_wr_en,
            seg_wr_addr      => pipe_seg_wr_addr,
            seg_wr_sel       => pipe_seg_wr_sel,
            -- Control register file interface
            cr_rd_addr       => pipe_cr_rd_addr,
            cr_rd_data       => cr_rd_data,
            cr_wr_en         => pipe_cr_wr_en,
            cr_wr_addr       => pipe_cr_wr_addr,
            cr_wr_data       => pipe_cr_wr_data,
            -- Debug register file interface
            dr_rd_addr       => pipe_dr_rd_addr,
            dr_rd_data       => dr_rd_data,
            dr_wr_en         => pipe_dr_wr_en,
            dr_wr_addr       => pipe_dr_wr_addr,
            dr_wr_data       => pipe_dr_wr_data,
            -- Performance counter interface
            tsc_in           => tsc_in,
            pmc0_in          => pmc0_in,
            pmc1_in          => pmc1_in,
            -- FPU register file interface
            fpu_cmd          => fpu_cmd,
            fpu_resp         => fpu_resp,
            -- FPU ALU interface
            fpu_alu_op       => fpu_alu_op,
            fpu_alu_a        => fpu_alu_a,
            fpu_alu_b        => fpu_alu_b,
            fpu_alu_cw       => fpu_alu_cw,
            fpu_alu_result   => fpu_alu_result,
            -- FPU pipelined addsub interface
            fpu_addsub_start  => fpu_addsub_start,
            fpu_addsub_op     => fpu_addsub_op,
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
            fpu_seq_start    => fpu_seq_start,
            fpu_seq_opcode   => fpu_seq_opcode,
            fpu_seq_input_a  => fpu_seq_input_a,
            fpu_seq_input_b  => fpu_seq_input_b,
            fpu_seq_done     => fpu_seq_done,
            fpu_seq_busy     => fpu_seq_busy,
            fpu_seq_output   => fpu_seq_output,
            fpu_seq_output_b => fpu_seq_output_b,
            fpu_seq_cc_c2    => fpu_seq_cc_c2,
            -- Write buffer drain
            wb_drain_req     => wb_drain_req,
            wb_empty         => wb_empty,
            -- Cache flush
            cache_flush_req  => cache_flush_req,
            -- CLFLUSH line invalidation + broadcast
            cache_inv_req    => cache_inv_req,
            cache_inv_addr   => cache_inv_addr,
            clflush_bcast_req  => clflush_bcast_req,
            clflush_bcast_addr => clflush_bcast_addr,
            clflush_bcast_ack  => clflush_bcast_ack,
            -- Control outputs
            redirect_valid   => pipe_redirect_valid,
            redirect_eip     => pipe_redirect_eip,
            pipeline_flush   => pipe_flush,
            -- Executor interface (UOP_EXECUTOR tracking)
            exec_issue       => exec_issue,
            exec_done        => exec_resp_fire,
            exec_fifo_empty  => exec_fifo_empty,
            -- TF single-step trap
            db_trap          => db_trap,
            -- Debug breakpoint outputs
            dbg_eip          => dbg_eip,
            dbg_eip_valid    => dbg_eip_valid,
            dbg_mem_addr     => dbg_mem_addr,
            dbg_mem_valid    => dbg_mem_valid,
            dbg_mem_write    => dbg_mem_write,
            -- Synchronization
            pipeline_empty   => pipeline_empty
        );

    -- Wire segment file interface from pipeline to entity outputs
    seg_rd_addr <= pipe_seg_rd_addr;
    seg_wr_en <= pipe_seg_wr_en;
    seg_wr_addr <= pipe_seg_wr_addr;
    seg_wr_sel <= pipe_seg_wr_sel;

    -- Wire CR/DR file interface from pipeline to entity outputs
    cr_rd_addr <= pipe_cr_rd_addr;
    cr_wr_en <= pipe_cr_wr_en;
    cr_wr_addr <= pipe_cr_wr_addr;
    cr_wr_data <= pipe_cr_wr_data;
    dr_rd_addr <= pipe_dr_rd_addr;
    dr_wr_en <= pipe_dr_wr_en;
    dr_wr_addr <= pipe_dr_wr_addr;
    dr_wr_data <= pipe_dr_wr_data;

    ---------------------------------------------------------------------------
    -- Internal Flush Logic
    -- Flush on: pipeline redirect, external reset, or HLT
    ---------------------------------------------------------------------------
    internal_flush <= pipe_flush or external_flush or rst;
    fifo_flush <= internal_flush;

    ---------------------------------------------------------------------------
    -- Executor Request/Response (UOP_EXECUTOR)
    ---------------------------------------------------------------------------
    exec_req_fire  <= exec_req_valid_r and exec_req_ready;
    exec_resp_fire <= exec_resp_valid and exec_resp_ready;

    exec_req_valid <= exec_req_valid_r;
    exec_req_payload <= exec_fifo_rd_data;
    exec_resp_ready <= '1';

    exec_fifo_rd_en <= exec_req_fire;

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                exec_req_pending <= '0';
                exec_inflight    <= '0';
                exec_req_valid_r <= '0';
            else
                -- Latch a pending executor request when UOP_EXECUTOR reaches exec stage
                if exec_issue = '1' and exec_fifo_empty = '0' and exec_inflight = '0' then
                    exec_req_pending <= '1';
                end if;

                -- Drive valid when pending and not already in flight
                if exec_req_pending = '1' and exec_inflight = '0' then
                    exec_req_valid_r <= '1';
                else
                    exec_req_valid_r <= '0';
                end if;

                if exec_req_fire = '1' then
                    exec_req_pending <= '0';
                    exec_inflight    <= '1';
                    -- synthesis translate_off
                    report "UOP_EXECUTOR req: eip=" & to_hstring(exec_fifo_rd_data.eip) &
                           " instr_id=" & to_hstring(exec_fifo_rd_data.instr_id);
                    -- synthesis translate_on
                end if;

                if exec_resp_fire = '1' then
                    exec_inflight <= '0';
                    -- synthesis translate_off
                    report "UOP_EXECUTOR resp";
                    -- synthesis translate_on
                end if;
            end if;
        end if;
    end process;

    -- Assertions: response should only assert when a request is in flight
    -- synthesis translate_off
    process(clk)
    begin
        if rising_edge(clk) then
            if exec_resp_fire = '1' then
                assert exec_inflight = '1'
                    report "exec_resp asserted while exec_inflight=0" severity error;
            end if;
        end if;
    end process;
    -- synthesis translate_on

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    redirect_valid <= pipe_redirect_valid;
    redirect_eip   <= pipe_redirect_eip;
    pipeline_flush <= pipe_flush;
    -- exec_req/resp are driven above

    -- Segment read: driven by pipeline via pipe_seg_rd_addr (line 571)

    -- Exception interface (stub - expand when exception handling added)
    exc_eip <= queue_rd_pc;

    -- Debug outputs
    dbg_queue_count <= queue_count;
    dbg_pipe_valid <= queue_valid;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- synthesis translate_off
    -- psl default clock is rising_edge(clk);
    -- psl assert always (internal_flush -> next(queue_count = "00000" within 2 cycles))
    --     report "Queue should drain within 2 cycles after flush";
    -- psl assert always (seq_uop_wr_en and seq_queue_full) = '0'
    --     report "Sequencer should not write to full queue";
    -- synthesis translate_on

end architecture rtl;
