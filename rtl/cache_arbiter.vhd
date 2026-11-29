-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Cache Arbiter
-- VHDL-2008
--
-- Unified memory arbiter handling:
-- - I-cache refill
-- - D-cache refill
-- - Write buffer drain
-- - Page walker
-- - Uncached executor accesses
--
-- Priority (high to low):
-- 1. Page walker (rare; yields to a pending refill after MAX_WALKER_BEATS grants)
-- 2. I-cache refill
-- 3. D-cache refill (data path critical)
-- 4. Write buffer drain (background)
-- 5. Uncached accesses (lowest priority)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.paging_pkg.all;
use work.cache_pkg.all;

entity cache_arbiter is
    generic (
        G_ENABLE_ASSERTS : boolean := true
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- I-Cache Refill Interface
        ---------------------------------------------------------------------------
        ic_refill_req   : in  std_logic;
        ic_refill_addr  : in  phys_addr_t;                   -- Word-aligned physical address (36-bit)
        ic_refill_ack   : out std_logic;                    -- Request accepted
        ic_refill_data  : out word_t;                       -- Refill data beat
        ic_refill_valid : out std_logic;                    -- Data valid
        ic_refill_last  : out std_logic;                    -- Last beat

        ---------------------------------------------------------------------------
        -- D-Cache Refill Interface
        ---------------------------------------------------------------------------
        dc_refill_cmd   : in  mem_rd_cmd_t;
        dc_refill_ack   : out std_logic;
        dc_refill_data  : out word_t;
        dc_refill_valid : out std_logic;
        dc_refill_last  : out std_logic;

        ---------------------------------------------------------------------------
        -- Write Buffer Interface
        ---------------------------------------------------------------------------
        wb_wr_cmd       : in  wb_mem_cmd_t;
        wb_wr_resp      : out wb_mem_resp_t;

        ---------------------------------------------------------------------------
        -- Uncached D-Cache Controller Interface
        ---------------------------------------------------------------------------
        uc_rd_cmd       : in  uc_rd_cmd_t;
        uc_rd_resp      : out uc_rd_resp_t;

        uc_wr_cmd       : in  uc_wr_cmd_t;
        uc_wr_resp      : out uc_wr_resp_t;

        -- Bus lock hold: blocks other masters during multi-transaction atomics
        uc_bus_lock_hold : in  std_logic;

        -- Page walker bus lock: blocks other cores during A/D bit write-back
        ptw_bus_lock     : in  std_logic;

        ---------------------------------------------------------------------------
        -- Page Walker Interface (AXI4)
        ---------------------------------------------------------------------------
        axi_mmu_out     : in  axi4_master_out_t;
        axi_mmu_in      : out axi4_slave_out_t;

        ---------------------------------------------------------------------------
        -- Memory Interface (AXI4)
        ---------------------------------------------------------------------------
        axi_mem_out     : out axi4_master_out_t;
        axi_mem_in      : in  axi4_slave_out_t;

        -- Bus lock hold output: interconnect must block other masters when asserted
        bus_lock_hold   : out std_logic
    );
end entity cache_arbiter;

architecture rtl of cache_arbiter is

    ---------------------------------------------------------------------------
    -- Arbiter State Machine
    ---------------------------------------------------------------------------
    signal arb_state_r      : arb_state_t := ARB_IDLE;

    ---------------------------------------------------------------------------
    -- Fairness Counter (limits consecutive page walker beats)
    ---------------------------------------------------------------------------
    signal walker_beats_r   : unsigned(2 downto 0) := (others => '0');
    constant MAX_WALKER_BEATS : natural := 4;

    ---------------------------------------------------------------------------
    -- Burst Beat Counter (for multi-beat refills)
    ---------------------------------------------------------------------------
    signal beat_count_r     : unsigned(2 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Latched Request Address (for burst address generation)
    ---------------------------------------------------------------------------
    signal burst_addr_r     : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- D-cache read pending flag (waiting for single-beat response)
    ---------------------------------------------------------------------------
    signal dc_read_pending_r : std_logic := '0';

    ---------------------------------------------------------------------------
    -- D-cache refill output registers (for timing)
    ---------------------------------------------------------------------------
    signal dc_refill_data_r  : word_t := (others => '0');
    signal dc_refill_valid_r : std_logic := '0';
    signal dc_refill_last_r  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Write buffer transaction type latch
    -- (needed because requester de-asserts during wait phase)
    ---------------------------------------------------------------------------
    type wb_client_t is (WB_CLIENT_WRITEBUF, WB_CLIENT_UC_WR, WB_CLIENT_UC_RD);
    signal wb_client_r : wb_client_t := WB_CLIENT_WRITEBUF;

    ---------------------------------------------------------------------------
    -- Registered ack for bus_lock_hold mode (breaks delta cycle loop)
    -- When bus_lock_hold='1', the combinatorial uc_rd_resp.ack <= arready path
    -- causes delta cycle explosion because dcache_ctrl sees ack immediately
    -- but rvalid comes 1 cycle later, causing req to stay high.
    ---------------------------------------------------------------------------
    signal uc_rd_ack_r : std_logic := '0';
    signal uc_wr_ack_r : std_logic := '0';

    ---------------------------------------------------------------------------
    -- I-cache AR handshake tracking
    -- Keeps arvalid asserted until arready is received
    ---------------------------------------------------------------------------
    signal ic_ar_done_r : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Bus Lock Hold Output
    -- Pass through to interconnect - blocks other masters during CMPXCHG8B
    ---------------------------------------------------------------------------
    bus_lock_hold <= uc_bus_lock_hold or ptw_bus_lock;

    ---------------------------------------------------------------------------
    -- Arbiter State Machine
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                arb_state_r       <= ARB_IDLE;
                walker_beats_r    <= (others => '0');
                beat_count_r      <= (others => '0');
                burst_addr_r      <= (others => '0');
                dc_read_pending_r <= '0';
                wb_client_r       <= WB_CLIENT_WRITEBUF;
                uc_rd_ack_r       <= '0';
                uc_wr_ack_r       <= '0';

            else
                -- Register acks for bus_lock_hold mode to break delta cycle loop
                -- Only assert registered ack when transitioning to ARB_WRITEBUF
                if uc_bus_lock_hold = '1' and arb_state_r = ARB_IDLE then
                    if uc_wr_cmd.req = '1' then
                        uc_wr_ack_r <= axi_mem_in.awready and axi_mem_in.wready;
                    else
                        uc_wr_ack_r <= '0';
                    end if;
                    if uc_rd_cmd.req = '1' then
                        uc_rd_ack_r <= axi_mem_in.arready;
                    else
                        uc_rd_ack_r <= '0';
                    end if;
                else
                    uc_rd_ack_r <= '0';
                    uc_wr_ack_r <= '0';
                end if;

                case arb_state_r is
                    -------------------------------------------------------
                    when ARB_IDLE =>
                        -- Clear D-cache refill outputs when idle
                        dc_refill_valid_r <= '0';
                        dc_refill_last_r  <= '0';


                        -- Priority-based arbitration
                        -- IMPORTANT: When bus_lock_hold is active (CMPXCHG8B in progress),
                        -- only service uncached requests to maintain atomicity.
                        -- Other masters must wait until the atomic operation completes.
                        if uc_bus_lock_hold = '1' then
                            -- Bus lock active: only service uncached operations
                            if uc_wr_cmd.req = '1' then
                                arb_state_r <= ARB_WRITEBUF;
                                wb_client_r <= WB_CLIENT_UC_WR;
                                -- synthesis translate_off
                                report "ARB: bus_lock uc_wr -> ARB_WRITEBUF";
                                -- synthesis translate_on
                            elsif uc_rd_cmd.req = '1' then
                                arb_state_r <= ARB_WRITEBUF;
                                wb_client_r <= WB_CLIENT_UC_RD;
                                -- synthesis translate_off
                                report "ARB: bus_lock uc_rd -> ARB_WRITEBUF addr=" & to_hstring(uc_rd_cmd.addr);
                                -- synthesis translate_on
                            end if;
                            -- All other requesters (walker, icache, dcache, writebuf) are blocked
                        elsif axi_mmu_out.arvalid = '1' or axi_mmu_out.awvalid = '1' then
                            -- Page walker (with fairness limit)
                            if walker_beats_r < MAX_WALKER_BEATS or
                               (ic_refill_req = '0' and dc_refill_cmd.req = '0') then
                                arb_state_r    <= ARB_WALKER;
                                walker_beats_r <= walker_beats_r + 1;
                            elsif ic_refill_req = '1' then
                                arb_state_r    <= ARB_ICACHE;
                                walker_beats_r <= (others => '0');
                                beat_count_r   <= (others => '0');
                                burst_addr_r   <= ic_refill_addr(31 downto 0);
                            elsif dc_refill_cmd.req = '1' then
                                arb_state_r       <= ARB_DCACHE;
                                walker_beats_r    <= (others => '0');
                                beat_count_r      <= (others => '0');
                                burst_addr_r      <= dc_refill_cmd.addr;
                                -- If arready=1, first request accepted, mark pending
                                dc_read_pending_r <= axi_mem_in.arready;
                            end if;
                        elsif ic_refill_req = '1' then
                            arb_state_r    <= ARB_ICACHE;
                            walker_beats_r <= (others => '0');
                            beat_count_r   <= (others => '0');
                            burst_addr_r   <= ic_refill_addr(31 downto 0);
                        elsif dc_refill_cmd.req = '1' then
                            arb_state_r       <= ARB_DCACHE;
                            walker_beats_r    <= (others => '0');
                            beat_count_r      <= (others => '0');
                            burst_addr_r      <= dc_refill_cmd.addr;
                            -- If arready=1, first request accepted, mark pending
                            dc_read_pending_r <= axi_mem_in.arready;
                        elsif wb_wr_cmd.req = '1' then
                            arb_state_r <= ARB_WRITEBUF;
                            wb_client_r <= WB_CLIENT_WRITEBUF;
                        elsif uc_wr_cmd.req = '1' then
                            arb_state_r <= ARB_WRITEBUF;
                            wb_client_r <= WB_CLIENT_UC_WR;
                        elsif uc_rd_cmd.req = '1' then
                            arb_state_r <= ARB_WRITEBUF;
                            wb_client_r <= WB_CLIENT_UC_RD;
                        end if;

                    -------------------------------------------------------
                    when ARB_WALKER =>
                        -- Wait for page walk transaction to complete
                        if axi_mem_in.rvalid = '1' or axi_mem_in.bvalid = '1' then
                            arb_state_r <= ARB_IDLE;
                        end if;

                    -------------------------------------------------------
                    when ARB_ICACHE =>
                        -- I-cache refill: single-beat read (4 bytes)
                        -- Track AR handshake completion
                        if ic_ar_done_r = '0' and axi_mem_in.arready = '1' then
                            ic_ar_done_r <= '1';
                        end if;
                        -- Handle data response
                        if axi_mem_in.rvalid = '1' then
                            -- Single beat - done after first response
                            arb_state_r <= ARB_IDLE;
                            ic_ar_done_r <= '0';
                        end if;

                    -------------------------------------------------------
                    when ARB_DCACHE =>
                        -- D-cache refill: 8 single-beat reads
                        -- (burst mode for HyperRAM can be added later)
                        -- Clear outputs by default
                        dc_refill_valid_r <= '0';
                        dc_refill_last_r  <= '0';

                        if dc_read_pending_r = '0' then
                            -- Issue read, mark as pending when accepted
                            if axi_mem_in.arready = '1' then
                                dc_read_pending_r <= '1';
                            end if;
                        else
                            -- Wait for response
                            if axi_mem_in.rvalid = '1' then
                                dc_read_pending_r <= '0';
                                -- Register the output
                                dc_refill_data_r  <= axi_mem_in.rdata;
                                dc_refill_valid_r <= '1';
                                if beat_count_r = 7 then
                                    dc_refill_last_r <= '1';
                                    arb_state_r <= ARB_IDLE;
                                else
                                    beat_count_r <= beat_count_r + 1;
                                    burst_addr_r <= std_logic_vector(unsigned(burst_addr_r) + 4);
                                end if;
                            end if;
                        end if;

                    -------------------------------------------------------
                    when ARB_WRITEBUF =>
                        -- Write buffer / uncached: single beat
                        if axi_mem_in.bvalid = '1' or axi_mem_in.rvalid = '1' then
                            arb_state_r <= ARB_IDLE;
                        end if;

                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Combinatorial Output Mux
    ---------------------------------------------------------------------------
    process(all)
        -- Issue AXI4 single-beat read (AR channel + rready)
        procedure issue_ar(
            addr       : std_logic_vector(63 downto 0);
            prot       : std_logic_vector(2 downto 0);
            cache_attr : std_logic_vector(3 downto 0) := AXI4_CACHE_DEVICE_NON_BUF;
            lock_val   : std_logic := '0'
        ) is
        begin
            axi_mem_out.arvalid <= '1';
            axi_mem_out.araddr  <= addr;
            axi_mem_out.arlen   <= AXI4_LEN_1;
            axi_mem_out.arsize  <= AXI4_SIZE_4;
            axi_mem_out.arburst <= AXI4_BURST_INCR;
            axi_mem_out.arprot  <= prot;
            axi_mem_out.arcache <= cache_attr;
            axi_mem_out.arlock  <= lock_val;
            axi_mem_out.rready  <= '1';
        end procedure;

        -- Issue AXI4 single-beat write (AW + W channels + bready)
        procedure issue_aw_w(
            addr       : std_logic_vector(63 downto 0);
            data       : std_logic_vector(31 downto 0);
            strb       : std_logic_vector(3 downto 0);
            prot       : std_logic_vector(2 downto 0);
            cache_attr : std_logic_vector(3 downto 0) := AXI4_CACHE_DEVICE_NON_BUF;
            lock_val   : std_logic := '0'
        ) is
        begin
            axi_mem_out.awvalid <= '1';
            axi_mem_out.awaddr  <= addr;
            axi_mem_out.awlen   <= AXI4_LEN_1;
            axi_mem_out.awsize  <= AXI4_SIZE_4;
            axi_mem_out.awburst <= AXI4_BURST_INCR;
            axi_mem_out.awprot  <= prot;
            axi_mem_out.awcache <= cache_attr;
            axi_mem_out.awlock  <= lock_val;
            axi_mem_out.wvalid  <= '1';
            axi_mem_out.wdata   <= data;
            axi_mem_out.wstrb   <= strb;
            axi_mem_out.wlast   <= '1';
            axi_mem_out.bready  <= '1';
        end procedure;
    begin
        -- Default outputs
        axi_mem_out     <= AXI4_MASTER_OUT_INIT;
        axi_mmu_in      <= AXI4_SLAVE_OUT_INIT;

        ic_refill_ack   <= '0';
        ic_refill_data  <= (others => '0');
        ic_refill_valid <= '0';
        ic_refill_last  <= '0';

        dc_refill_ack   <= '0';
        dc_refill_data  <= (others => '0');
        dc_refill_valid <= '0';
        dc_refill_last  <= '0';

        wb_wr_resp.ack  <= '0';
        wb_wr_resp.done <= '0';

        uc_rd_resp.ack   <= '0';
        uc_rd_resp.data  <= (others => '0');
        uc_rd_resp.valid <= '0';
        uc_wr_resp.ack   <= '0';
        uc_wr_resp.done  <= '0';

        case arb_state_r is
            -----------------------------------------------------------
            when ARB_IDLE =>
                -- Combinatorial grants for low latency
                -- IMPORTANT: When bus_lock_hold is active (CMPXCHG8B in progress),
                -- only service uncached requests to maintain atomicity.
                if uc_bus_lock_hold = '1' then
                    -- Bus lock active: only service uncached operations
                    -- Use REGISTERED acks to break delta cycle loop:
                    -- Combinatorial ack causes loop because dcache_ctrl sees ack
                    -- immediately but rvalid comes 1 cycle later.
                    if uc_wr_cmd.req = '1' then
                        issue_aw_w((63 downto 32 => '0') & uc_wr_cmd.addr, uc_wr_cmd.data,
                                   uc_wr_cmd.strb, AXI4_PROT_UNPRIV_SEC_DATA,
                                   AXI4_CACHE_DEVICE_NON_BUF, uc_wr_cmd.lock);
                        uc_wr_resp.ack <= uc_wr_ack_r;  -- Registered to break loop
                    elsif uc_rd_cmd.req = '1' then
                        issue_ar((63 downto 32 => '0') & uc_rd_cmd.addr,
                                 AXI4_PROT_UNPRIV_SEC_DATA,
                                 AXI4_CACHE_DEVICE_NON_BUF, uc_rd_cmd.lock);
                        uc_rd_resp.ack <= uc_rd_ack_r;  -- Registered to break loop
                    end if;
                    -- All other requesters blocked during bus lock
                elsif axi_mmu_out.arvalid = '1' or axi_mmu_out.awvalid = '1' then
                    if walker_beats_r < MAX_WALKER_BEATS or
                       (ic_refill_req = '0' and dc_refill_cmd.req = '0') then
                        -- Page walker gets bus
                        axi_mem_out <= axi_mmu_out;
                        axi_mmu_in  <= axi_mem_in;
                    elsif ic_refill_req = '1' then
                        issue_ar(phys_to_addr64(ic_refill_addr),
                                 AXI4_PROT_UNPRIV_SEC_INST);
                        ic_refill_ack <= axi_mem_in.arready;
                    elsif dc_refill_cmd.req = '1' then
                        issue_ar((63 downto 32 => '0') & dc_refill_cmd.addr,
                                 AXI4_PROT_UNPRIV_SEC_DATA);
                        dc_refill_ack <= axi_mem_in.arready;
                    end if;
                elsif ic_refill_req = '1' then
                    issue_ar(phys_to_addr64(ic_refill_addr),
                             AXI4_PROT_UNPRIV_SEC_INST);
                    ic_refill_ack <= axi_mem_in.arready;
                elsif dc_refill_cmd.req = '1' then
                    issue_ar((63 downto 32 => '0') & dc_refill_cmd.addr,
                             AXI4_PROT_UNPRIV_SEC_DATA);
                    dc_refill_ack <= axi_mem_in.arready;
                elsif wb_wr_cmd.req = '1' then
                    issue_aw_w((63 downto 32 => '0') & wb_wr_cmd.addr, wb_wr_cmd.data,
                               wb_wr_cmd.strb, AXI4_PROT_UNPRIV_SEC_DATA);
                    wb_wr_resp.ack <= axi_mem_in.awready and axi_mem_in.wready;
                elsif uc_wr_cmd.req = '1' then
                    issue_aw_w((63 downto 32 => '0') & uc_wr_cmd.addr, uc_wr_cmd.data,
                               uc_wr_cmd.strb, AXI4_PROT_UNPRIV_SEC_DATA,
                               AXI4_CACHE_DEVICE_NON_BUF, uc_wr_cmd.lock);
                    uc_wr_resp.ack <= axi_mem_in.awready and axi_mem_in.wready;
                elsif uc_rd_cmd.req = '1' then
                    issue_ar((63 downto 32 => '0') & uc_rd_cmd.addr,
                             AXI4_PROT_UNPRIV_SEC_DATA,
                             AXI4_CACHE_DEVICE_NON_BUF, uc_rd_cmd.lock);
                    uc_rd_resp.ack <= axi_mem_in.arready;
                end if;

            -----------------------------------------------------------
            when ARB_WALKER =>
                -- Page walker transaction in progress
                axi_mem_out <= axi_mmu_out;
                axi_mmu_in  <= axi_mem_in;

            -----------------------------------------------------------
            when ARB_ICACHE =>
                -- I-cache refill: hold AR until handshake, then wait for data
                -- Must keep arvalid asserted until arready is received
                axi_mem_out.rready <= '1';
                if ic_ar_done_r = '0' then
                    issue_ar((63 downto 32 => '0') & burst_addr_r,
                             AXI4_PROT_UNPRIV_SEC_INST);
                    ic_refill_ack <= axi_mem_in.arready;
                end if;
                ic_refill_data  <= axi_mem_in.rdata;
                ic_refill_valid <= axi_mem_in.rvalid;
                ic_refill_last  <= axi_mem_in.rvalid;  -- Single beat is always last

            -----------------------------------------------------------
            when ARB_DCACHE =>
                -- D-cache refill: 8 single-beat reads
                -- Only issue read when not waiting for response
                axi_mem_out.rready <= '1';
                if dc_read_pending_r = '0' then
                    issue_ar((63 downto 32 => '0') & burst_addr_r,
                             AXI4_PROT_UNPRIV_SEC_DATA);
                end if;

            -----------------------------------------------------------
            when ARB_WRITEBUF =>
                -- Write buffer or uncached transaction
                -- Use latched client type (requester de-asserts during wait)
                case wb_client_r is
                    when WB_CLIENT_WRITEBUF =>
                        -- Write buffer transaction
                        axi_mem_out.bready <= '1';
                        wb_wr_resp.done <= axi_mem_in.bvalid;
                    when WB_CLIENT_UC_WR =>
                        -- Uncached write response
                        axi_mem_out.bready <= '1';
                        uc_wr_resp.done <= axi_mem_in.bvalid;
                    when WB_CLIENT_UC_RD =>
                        -- Uncached read response
                        axi_mem_out.rready <= '1';
                        uc_rd_resp.data  <= axi_mem_in.rdata;
                        uc_rd_resp.valid <= axi_mem_in.rvalid;
                end case;

        end case;

        -- D-cache refill outputs use registered signals for correct timing
        dc_refill_data  <= dc_refill_data_r;
        dc_refill_valid <= dc_refill_valid_r;
        dc_refill_last  <= dc_refill_last_r;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- synthesis translate_off
    gen_asserts: if G_ENABLE_ASSERTS generate
        -- psl default clock is rising_edge(clk);

        -- Only one transaction type active
        -- psl assert always (arb_state_r /= ARB_IDLE) ->
        --     onehot0({axi_mem_out.arvalid, axi_mem_out.awvalid});

        -- Fairness counter bounded
        -- psl assert always (walker_beats_r <= MAX_WALKER_BEATS + 1);

        -- Coverage
        -- psl cover {arb_state_r = ARB_ICACHE};     -- I-cache refill
        -- psl cover {arb_state_r = ARB_DCACHE};     -- D-cache refill
        -- psl cover {arb_state_r = ARB_WRITEBUF};   -- Write buffer
        -- psl cover {arb_state_r = ARB_WALKER};     -- Page walker
    end generate;
    -- synthesis translate_on

end architecture rtl;
