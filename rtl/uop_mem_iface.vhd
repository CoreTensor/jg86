-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Memory Interface (AXI4 request generation)
-- VHDL-2008
-- Extracted from uop_pipeline.vhd axi_gen process

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.uop_pkg.all;
use work.paging_pkg.all;

entity uop_mem_iface is
    port (
        clk              : in  std_logic;
        rst              : in  std_logic;

        -- Execute stage inputs (broken out from execute_memory_t record)
        exec_valid       : in  std_logic;
        exec_uop         : in  uop_t;
        exec_addr        : in  word_t;
        exec_store_val   : in  word_t;

        -- Pipeline control
        mem_stage_hold   : in  std_logic;
        mem_op_size      : in  std_logic_vector(1 downto 0);
        paging_en        : in  std_logic;

        -- MMU translation interface
        mmu_trans_done   : in  std_logic;
        mmu_trans_fault  : in  std_logic;
        mmu_trans_phys   : in  phys_addr_t;
        mmu_trans_error  : in  pf_error_t;

        -- AXI4 slave response
        axi_s2m          : in  axi4_slave_out_t;

        -- FPU memory interface inputs
        fpu_mem_rd_req   : in  std_logic;
        fpu_mem_wr_req   : in  std_logic;
        fpu_mem_addr     : in  word_t;
        fpu_mem_wr_data  : in  word_t;

        -- I/O interface inputs
        io_ready         : in  std_logic;
        io_data_in       : in  word_t;

        -- AXI4 master output
        axi_m2s          : out axi4_master_out_t;

        -- I/O interface outputs
        io_addr          : out std_logic_vector(15 downto 0);
        io_data_out      : out word_t;
        io_read          : out std_logic;
        io_write         : out std_logic;
        io_pending_out   : out std_logic;
        io_done_out      : out std_logic;
        io_data_hold_out : out word_t;

        -- Memory state outputs (used by pipeline stages)
        ar_pending_out   : out std_logic;
        aw_pending_out   : out std_logic;
        w_pending_out    : out std_logic;
        mem_resp_hold_out: out word_t;
        mem_rd_offset_out: out std_logic_vector(1 downto 0);
        mem_rd_size_out  : out std_logic_vector(1 downto 0);

        -- MMU request outputs
        mmu_trans_req_out  : out std_logic;
        mmu_linear_out     : out word_t;
        mmu_is_write_out   : out std_logic;

        -- Page fault outputs
        pf_pending_out   : out std_logic;
        pf_error_out     : out pf_error_t;

        -- Internal state outputs (needed by FPU pipe and pipeline_empty)
        mmu_pending_out  : out std_logic;
        ar_for_fpu_out   : out std_logic;
        aw_for_fpu_out   : out std_logic;

        -- Debug outputs
        dbg_mem_valid    : out std_logic;
        dbg_mem_write    : out std_logic;
        dbg_mem_addr     : out word_t;
        dbg_arvalid_out  : out std_logic
    );
end entity uop_mem_iface;

architecture rtl of uop_mem_iface is

    signal axi_out_r       : axi4_master_out_t := AXI4_MASTER_OUT_INIT;
    signal dbg_arvalid     : std_logic := '0';
    signal dbg_mem_addr_r  : word_t := (others => '0');
    signal dbg_mem_valid_r : std_logic := '0';
    signal dbg_mem_write_r : std_logic := '0';
    signal ar_pending      : std_logic := '0';
    signal ar_for_fpu      : std_logic := '0';
    signal aw_pending      : std_logic := '0';
    signal aw_for_fpu      : std_logic := '0';
    signal w_pending       : std_logic := '0';

    -- MMU translation state
    signal mmu_pending     : std_logic := '0';
    signal mmu_translated  : std_logic := '0';
    signal mmu_phys_addr_r : phys_addr_t := (others => '0');
    signal mmu_trans_req_r : std_logic := '0';
    signal mmu_faulted     : std_logic := '0';
    signal mmu_linear_r    : word_t := (others => '0');
    signal mmu_error_r     : pf_error_t := PF_ERROR_ZERO;
    signal mmu_is_fpu      : std_logic := '0';
    signal mmu_is_write_r  : std_logic := '0';
    signal mem_resp_hold   : word_t := (others => '0');
    signal mem_rd_offset   : std_logic_vector(1 downto 0) := "00";
    signal mem_rd_size     : std_logic_vector(1 downto 0) := "00";
    signal io_pending      : std_logic := '0';
    signal io_done         : std_logic := '0';
    signal io_data_hold    : word_t := (others => '0');

begin

    axi_gen : process(clk)
        variable is_load  : boolean;
        variable is_store : boolean;
        variable size_enc : std_logic_vector(2 downto 0);
        variable strb_enc : std_logic_vector(3 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                axi_out_r <= AXI4_MASTER_OUT_INIT;
                io_addr <= (others => '0');
                io_data_out <= (others => '0');
                io_read <= '0';
                io_write <= '0';
                dbg_mem_valid_r <= '0';
                dbg_mem_write_r <= '0';
                dbg_mem_addr_r <= (others => '0');
                io_pending <= '0';
                io_done <= '0';
                io_data_hold <= (others => '0');
                ar_pending <= '0';
                aw_pending <= '0';
                w_pending <= '0';
                mem_resp_hold <= (others => '0');
                mmu_pending <= '0';
                mmu_translated <= '0';
                mmu_trans_req_r <= '0';
                mmu_faulted <= '0';
                mmu_phys_addr_r <= (others => '0');
                mmu_linear_r <= (others => '0');
                mmu_error_r <= PF_ERROR_ZERO;
                mmu_is_fpu <= '0';
                mmu_is_write_r <= '0';
            else
                is_load  := exec_valid = '1' and (get_opcode(exec_uop) = UOP_LD or
                                                        get_opcode(exec_uop) = UOP_LDFLAGS);
                is_store := exec_valid = '1' and (get_opcode(exec_uop) = UOP_ST or
                                                        get_opcode(exec_uop) = UOP_STFLAGS);
                io_read <= '0';
                io_write <= '0';
                -- Clear io_done when I/O uop advances out of exec (mem_stage_hold released)
                if mem_stage_hold = '0' then
                    io_done <= '0';
                end if;
                -- Clear MMU translation state when uop advances out of exec
                if mem_stage_hold = '0' then
                    mmu_faulted <= '0';
                    mmu_translated <= '0';
                end if;

                -- MMU translation request (one-cycle pulse)
                mmu_trans_req_r <= '0';  -- Default: deassert

                -- MMU translation: initiate when LD/ST enters exec with paging enabled
                -- Only start if not already pending, translated, or faulted
                if paging_en = '1' and mmu_pending = '0' and
                   mmu_translated = '0' and mmu_faulted = '0' then
                    if (is_load or is_store) then
                        mmu_trans_req_r <= '1';
                        mmu_pending <= '1';
                        mmu_is_fpu <= '0';
                        mmu_linear_r <= exec_addr;
                        if is_store then
                            mmu_is_write_r <= '1';
                        else
                            mmu_is_write_r <= '0';
                        end if;
                    elsif fpu_mem_rd_req = '1' or fpu_mem_wr_req = '1' then
                        mmu_trans_req_r <= '1';
                        mmu_pending <= '1';
                        mmu_is_fpu <= '1';
                        mmu_linear_r <= fpu_mem_addr;
                        mmu_is_write_r <= fpu_mem_wr_req;
                    end if;
                end if;

                -- MMU translation response
                if mmu_pending = '1' and mmu_trans_done = '1' then
                    mmu_pending <= '0';
                    if mmu_trans_fault = '1' then
                        -- Page fault: suppress AXI issue
                        mmu_faulted <= '1';
                        mmu_error_r <= mmu_trans_error;
                    else
                        -- Translation succeeded: latch physical address
                        mmu_phys_addr_r <= mmu_trans_phys;
                        mmu_translated <= '1';
                    end if;
                end if;

                -- Preserve AXI valid signals until handshake completes
                -- (arvalid cleared in handshake section when arready received)
                axi_out_r.arvalid <= axi_out_r.arvalid;
                axi_out_r.awvalid <= axi_out_r.awvalid;
                axi_out_r.wvalid  <= axi_out_r.wvalid;
                dbg_arvalid <= axi_out_r.arvalid;  -- Debug: mirror current arvalid

                -- Encode operand size to AXI4 AxSIZE
                case mem_op_size is
                    when UOP_SIZE_8  => size_enc := AXI4_SIZE_1; strb_enc := "0001";
                    when UOP_SIZE_16 => size_enc := AXI4_SIZE_2; strb_enc := "0011";
                    when others      => size_enc := AXI4_SIZE_4; strb_enc := "1111";
                end case;

                -- Read request: assert arvalid when load and no pending transaction
                -- When paging enabled, require translation to be complete (mmu_translated='1')
                if is_load and ar_pending = '0' and axi_out_r.arvalid = '0' and
                   (paging_en = '0' or mmu_translated = '1') then
                    axi_out_r.araddr  <= phys_to_addr64(mmu_phys_addr_r) when paging_en = '1'
                                         else (63 downto 32 => '0') & exec_addr;
                    axi_out_r.arsize  <= size_enc;
                    axi_out_r.arlen   <= AXI4_LEN_1;  -- Single beat
                    axi_out_r.arburst <= AXI4_BURST_INCR;
                    axi_out_r.arvalid <= '1';
                    axi_out_r.rready  <= '1';
                    ar_for_fpu <= '0';  -- Regular load
                    -- Capture address offset and size for read data alignment
                    mem_rd_offset <= exec_addr(1 downto 0);
                    mem_rd_size   <= mem_op_size;
                    dbg_mem_valid_r <= '1';
                    dbg_mem_write_r <= '0';
                    dbg_mem_addr_r <= exec_addr;
                -- FPU memory read request
                elsif fpu_mem_rd_req = '1' and ar_pending = '0' and axi_out_r.arvalid = '0' and
                      (paging_en = '0' or mmu_translated = '1') then
                    axi_out_r.araddr  <= phys_to_addr64(mmu_phys_addr_r) when paging_en = '1'
                                         else (63 downto 32 => '0') & fpu_mem_addr;
                    axi_out_r.arsize  <= AXI4_SIZE_4;  -- Always 32-bit reads
                    axi_out_r.arlen   <= AXI4_LEN_1;   -- Single beat
                    axi_out_r.arburst <= AXI4_BURST_INCR;
                    axi_out_r.arvalid <= '1';
                    dbg_arvalid <= '1';  -- Debug: mirror
                    axi_out_r.rready  <= '1';
                    ar_for_fpu <= '1';  -- FPU load
                    -- synthesis translate_off
                    report "PIPE: FPU AXI read SETTING arvalid=1, araddr=" & to_hstring(fpu_mem_addr) &
                           " OLD_arvalid=" & std_logic'image(axi_out_r.arvalid);
                    -- synthesis translate_on
                elsif fpu_mem_rd_req = '1' then
                    -- Debug: why isn't FPU read request being issued?
                    -- synthesis translate_off
                    report "PIPE: FPU rd_req blocked: ar_pending=" & std_logic'image(ar_pending) &
                           " arvalid=" & std_logic'image(axi_out_r.arvalid);
                    -- synthesis translate_on
                end if;

                -- Write request: assert awvalid + wvalid when store and no pending transaction
                if is_store and aw_pending = '0' and w_pending = '0' and
                   axi_out_r.awvalid = '0' and axi_out_r.wvalid = '0' and
                   (paging_en = '0' or mmu_translated = '1') then
                    axi_out_r.awaddr  <= phys_to_addr64(mmu_phys_addr_r) when paging_en = '1'
                                         else (63 downto 32 => '0') & exec_addr;
                    axi_out_r.awsize  <= size_enc;
                    axi_out_r.awlen   <= AXI4_LEN_1;  -- Single beat
                    axi_out_r.awburst <= AXI4_BURST_INCR;
                    axi_out_r.awvalid <= '1';
                    axi_out_r.wdata   <= exec_store_val;
                    axi_out_r.wstrb   <= strb_enc;
                    -- synthesis translate_off
                    report "PIPE_DBG: ST issuing write, addr=" & to_hstring(exec_addr) &
                           " data=" & to_hstring(exec_store_val);
                    -- synthesis translate_on
                    axi_out_r.wlast   <= '1';  -- Single beat, always last
                    axi_out_r.wvalid  <= '1';
                    axi_out_r.bready  <= '1';
                    aw_for_fpu <= '0';  -- Regular store
                    dbg_mem_valid_r <= '1';
                    dbg_mem_write_r <= '1';
                    dbg_mem_addr_r <= exec_addr;
                -- FPU memory write request
                elsif fpu_mem_wr_req = '1' and aw_pending = '0' and w_pending = '0' and
                      axi_out_r.awvalid = '0' and axi_out_r.wvalid = '0' and
                      (paging_en = '0' or mmu_translated = '1') then
                    axi_out_r.awaddr  <= phys_to_addr64(mmu_phys_addr_r) when paging_en = '1'
                                         else (63 downto 32 => '0') & fpu_mem_addr;
                    axi_out_r.awsize  <= AXI4_SIZE_4;  -- Always 32-bit writes
                    axi_out_r.awlen   <= AXI4_LEN_1;   -- Single beat
                    axi_out_r.awburst <= AXI4_BURST_INCR;
                    axi_out_r.awvalid <= '1';
                    axi_out_r.wdata   <= fpu_mem_wr_data;
                    axi_out_r.wstrb   <= "1111";       -- Full 32-bit write
                    axi_out_r.wlast   <= '1';          -- Single beat, always last
                    axi_out_r.wvalid  <= '1';
                    axi_out_r.bready  <= '1';
                    aw_for_fpu <= '1';  -- FPU store
                end if;

                -- AXI4 Read channel handshake
                if ar_pending = '0' and axi_out_r.arvalid = '1' and axi_s2m.arready = '1' then
                    ar_pending <= '1';
                    axi_out_r.arvalid <= '0';
                    dbg_arvalid <= '0';  -- Debug: mirror
                    -- synthesis translate_off
                    report "PIPE: AXI handshake CLEARING arvalid, OLD_arvalid=" &
                           std_logic'image(axi_out_r.arvalid) &
                           " araddr=" & to_hstring(axi_out_r.araddr);
                    -- synthesis translate_on
                end if;
                if ar_pending = '1' and axi_s2m.rvalid = '1' then
                    -- mem_align_ctrl is the single source of lane steering.
                    -- It returns right-justified data for aligned reads and assembles split reads.
                    mem_resp_hold <= axi_s2m.rdata;
                    ar_pending <= '0';
                    -- Clear translated flag for FPU reads so next dword gets fresh translation
                    if ar_for_fpu = '1' then
                        mmu_translated <= '0';
                    end if;
                    ar_for_fpu <= '0';  -- Clear FPU flag when read completes
                    -- synthesis translate_off
                    report "PIPE_DBG: LD response, rdata=" & to_hstring(axi_s2m.rdata) &
                           " araddr_was=" & to_hstring(axi_out_r.araddr) &
                           " rd_offset=" & to_hstring("00" & mem_rd_offset) &
                           " rd_size=" & to_hstring("00" & mem_rd_size);
                    -- synthesis translate_on
                end if;

                -- AXI4 Write address channel handshake
                if aw_pending = '0' and axi_out_r.awvalid = '1' and axi_s2m.awready = '1' then
                    aw_pending <= '1';
                    axi_out_r.awvalid <= '0';
                end if;

                -- AXI4 Write data channel handshake
                if w_pending = '0' and axi_out_r.wvalid = '1' and axi_s2m.wready = '1' then
                    w_pending <= '1';
                    axi_out_r.wvalid <= '0';
                end if;

                -- AXI4 Write response handshake
                if (aw_pending = '1' or w_pending = '1') and axi_s2m.bvalid = '1' then
                    aw_pending <= '0';
                    w_pending <= '0';
                    -- Clear translated flag for FPU writes so next dword gets fresh translation
                    if aw_for_fpu = '1' then
                        mmu_translated <= '0';
                    end if;
                    aw_for_fpu <= '0';  -- Clear FPU flag when write completes
                end if;

                -- Clear rready after read data received
                if axi_s2m.rvalid = '1' and axi_out_r.rready = '1' then
                    axi_out_r.rready <= '0';
                end if;

                -- Clear bready after write response received
                if axi_s2m.bvalid = '1' and axi_out_r.bready = '1' then
                    axi_out_r.bready <= '0';
                end if;

                if exec_valid = '1' and is_io_uop(exec_uop) then
                    if io_pending = '0' and io_done = '0' then
                        -- Issue I/O request
                        if exec_uop(UOP_CTRL_LO + UOP_CTRL_IO_IMM) = '1' then
                            io_addr <= x"00" & exec_addr(7 downto 0);
                        else
                            io_addr <= exec_addr(15 downto 0);
                        end if;
                        io_data_out <= exec_store_val;
                        if get_opcode(exec_uop) = UOP_IN then
                            io_read <= '1';
                        else
                            io_write <= '1';
                        end if;
                        io_pending <= '1';
                    elsif io_pending = '1' and io_ready = '1' then
                        -- I/O response received
                        io_pending <= '0';
                        io_done <= '1';
                        io_data_hold <= io_data_in;
                    end if;
                elsif io_pending = '1' and io_ready = '1' then
                    io_pending <= '0';
                    io_done <= '1';
                    io_data_hold <= io_data_in;
                end if;
            end if;
        end if;
    end process;

    -- synthesis translate_off
    -- Debug: trace AXI state around FPU operations
    debug_axi_trace : process(clk)
        variable fpu_trace_count : integer := 0;
        variable in_fpu_mem : boolean := false;
    begin
        if rising_edge(clk) then
            -- Start tracing when FPU issues a memory read request
            if fpu_mem_rd_req = '1' and not in_fpu_mem then
                in_fpu_mem := true;
                fpu_trace_count := 0;
            end if;

            -- Trace for 20 cycles after entering FPU memory state
            if in_fpu_mem and fpu_trace_count < 20 then
                report "PIPE_AXI[" & integer'image(fpu_trace_count) & "]: " &
                       " arvalid=" & std_logic'image(axi_out_r.arvalid) &
                       " dbg_arvalid=" & std_logic'image(dbg_arvalid) &
                       " ar_pending=" & std_logic'image(ar_pending) &
                       " arready=" & std_logic'image(axi_s2m.arready) &
                       " rd_req=" & std_logic'image(fpu_mem_rd_req);
                fpu_trace_count := fpu_trace_count + 1;
            end if;
        end if;
    end process debug_axi_trace;
    -- synthesis translate_on

    -- Combinational output assignments
    axi_m2s <= axi_out_r;
    mmu_trans_req_out <= mmu_trans_req_r;
    mmu_linear_out <= mmu_linear_r;
    mmu_is_write_out <= mmu_is_write_r;
    pf_pending_out <= mmu_faulted;
    pf_error_out <= mmu_error_r;
    io_pending_out <= io_pending;
    io_done_out <= io_done;
    io_data_hold_out <= io_data_hold;
    ar_pending_out <= ar_pending;
    aw_pending_out <= aw_pending;
    w_pending_out <= w_pending;
    mem_resp_hold_out <= mem_resp_hold;
    mem_rd_offset_out <= mem_rd_offset;
    mem_rd_size_out <= mem_rd_size;
    dbg_mem_valid <= dbg_mem_valid_r;
    dbg_mem_write <= dbg_mem_write_r;
    dbg_mem_addr <= dbg_mem_addr_r;
    dbg_arvalid_out <= dbg_arvalid;
    mmu_pending_out <= mmu_pending;
    ar_for_fpu_out <= ar_for_fpu;
    aw_for_fpu_out <= aw_for_fpu;

end architecture rtl;
