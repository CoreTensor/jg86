-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU D-Cache Controller
-- VHDL-2008
--
-- Handles D-cache lookups, miss handling, and refill coordination.
-- Integrates dcache data path with write buffer and arbiter.
--
-- Multi-core coherency support:
--   - Snoop interface for foreign write invalidation
--   - LOCK reads check D-cache first, forward from cache if hit
--   - Write-through policy ensures memory is always up to date

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.cache_pkg.all;

entity dcache_ctrl is
    generic (
        G_ENABLE_ASSERTS : boolean := true
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Executor Interface
        ---------------------------------------------------------------------------
        exec_req        : in  dcache_req_t;                 -- Load/store request
        exec_resp       : out dcache_resp_t;                -- Response (hit/data/ready)
        exec_ready      : out std_logic;                    -- Ready to accept new request
        exec_uncached   : in  std_logic;                    -- Bypass cache (MMIO, PCD)
        exec_lock       : in  std_logic;                    -- LOCK prefix (exclusive access)

        ---------------------------------------------------------------------------
        -- Snoop Interface (from coherency controller)
        ---------------------------------------------------------------------------
        snoop_req       : in  std_logic;                    -- Snoop request valid
        snoop_addr      : in  word_t;                       -- Address to snoop
        snoop_inv       : in  std_logic;                    -- Invalidate line
        snoop_ack       : out std_logic;                    -- Snoop acknowledged

        ---------------------------------------------------------------------------
        -- D-Cache Data Path Interface
        ---------------------------------------------------------------------------
        -- Lookup
        dc_lookup_cmd   : out dc_lookup_cmd_t;
        dc_lookup_resp  : in  dc_lookup_resp_t;

        -- Refill
        dc_refill_cmd   : out dc_refill_cmd_t;
        dc_refill_ready : in  std_logic;

        -- LRU update
        dc_lru_update   : out std_logic;
        dc_lru_way      : out std_logic;

        -- Get LRU victim way for set
        dc_victim_way   : in  std_logic;

        -- Invalidation (for write-through coherency)
        dc_inv_req      : out std_logic;
        dc_inv_addr     : out word_t;

        -- Store update (for write-through coherency)
        dc_store_cmd    : out dc_store_cmd_t;
        dc_store_hit    : in  std_logic;

        ---------------------------------------------------------------------------
        -- Write Buffer Interface
        ---------------------------------------------------------------------------
        wb_wr_cmd       : out wb_wr_cmd_t;
        wb_wr_ready     : in  std_logic;

        -- Forwarding lookup
        wb_fwd_addr     : out word_t;
        wb_fwd_resp     : in  wb_fwd_resp_t;

        -- Drain status (for LOCK synchronization)
        wb_drain_complete : in  std_logic;

        ---------------------------------------------------------------------------
        -- Memory Interface (to arbiter)
        ---------------------------------------------------------------------------
        mem_rd_cmd      : out mem_rd_cmd_t;
        mem_rd_resp     : in  mem_rd_resp_t;

        -- Uncached read/write (bypasses cache)
        uc_wr_cmd       : out uc_wr_cmd_t;
        uc_wr_resp      : in  uc_wr_resp_t;

        uc_rd_cmd       : out uc_rd_cmd_t;
        uc_rd_resp      : in  uc_rd_resp_t
    );
end entity dcache_ctrl;

architecture rtl of dcache_ctrl is

    ---------------------------------------------------------------------------
    -- State Machine
    ---------------------------------------------------------------------------
    type state_t is (
        ST_IDLE,            -- Ready for requests
        ST_LOOKUP,          -- Cache lookup in progress
        ST_FORWARD_CHECK,   -- Check write buffer for forwarding
        ST_HIT,             -- Cache hit - return data
        ST_MISS_REQ,        -- Request refill from memory
        ST_MISS_WAIT,       -- Wait for arbiter grant
        ST_REFILL,          -- Receiving refill data
        ST_REFILL_DONE,     -- Refill complete, return data
        ST_UC_READ_REQ,     -- Uncached read request
        ST_UC_READ_WAIT,    -- Wait for uncached read data
        ST_UC_WRITE_REQ,    -- Uncached write request
        ST_UC_WRITE_WAIT,   -- Wait for uncached write done
        ST_WRITE_BUFFER,    -- Writing to write buffer
        ST_WB_DRAIN_WAIT,   -- Wait for write buffer drain before LOCK read
        -- LOCK operation states (for multi-core coherency)
        ST_LOCK_LOOKUP,     -- LOCK read: check D-cache first
        ST_LOCK_CHECK,      -- LOCK read: evaluate cache hit
        ST_LOCK_HIT,        -- LOCK read: cache hit - return cached data
        -- Snoop handling states
        ST_SNOOP_INV        -- Processing snoop invalidation
    );

    signal state_r          : state_t := ST_IDLE;

    ---------------------------------------------------------------------------
    -- Request Latches
    ---------------------------------------------------------------------------
    signal req_addr_r       : word_t := (others => '0');
    signal req_wdata_r      : word_t := (others => '0');
    signal req_wstrb_r      : std_logic_vector(3 downto 0) := "0000";
    signal req_is_write_r   : std_logic := '0';
    signal req_uncached_r   : std_logic := '0';
    signal req_lock_r       : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Refill State
    ---------------------------------------------------------------------------
    signal refill_beat_r    : unsigned(2 downto 0) := (others => '0');
    signal refill_way_r     : std_logic := '0';
    signal refill_line_r    : dcache_line_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Snoop Handling
    ---------------------------------------------------------------------------
    signal snoop_addr_r     : word_t := (others => '0');
    signal snoop_ack_r      : std_logic := '0';

    ---------------------------------------------------------------------------
    -- LOCK Operation State
    -- For LOCK reads, we check D-cache first to get the most recent value
    -- (which may be newer than memory due to write-through latency)
    ---------------------------------------------------------------------------
    signal lock_cache_hit_r : std_logic := '0';
    signal lock_cache_data_r : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Data Assembly
    ---------------------------------------------------------------------------
    signal cache_data       : word_t := (others => '0');
    signal forward_data     : word_t := (others => '0');
    signal refill_fwd_data  : word_t := (others => '0');  -- Refill data merged with WB

    ---------------------------------------------------------------------------
    -- Latched WB Forward (capture at miss start, before WB drains)
    ---------------------------------------------------------------------------
    signal wb_fwd_hit_r     : std_logic := '0';
    signal wb_fwd_data_r    : word_t := (others => '0');
    signal wb_fwd_strb_r    : std_logic_vector(3 downto 0) := "0000";

begin

    ---------------------------------------------------------------------------
    -- Executor Ready Signal
    -- High when dcache_ctrl can accept a new request (in idle state)
    ---------------------------------------------------------------------------
    exec_ready <= '1' when state_r = ST_IDLE else '0';

    ---------------------------------------------------------------------------
    -- D-Cache Lookup Outputs
    -- Keep lookup_req high during ST_FORWARD_CHECK so hit signal remains valid
    -- Also used for LOCK lookup and snoop lookup
    ---------------------------------------------------------------------------
    dc_lookup_cmd.req  <= '1' when state_r = ST_LOOKUP or
                                    state_r = ST_FORWARD_CHECK or
                                    state_r = ST_LOCK_LOOKUP or
                                    state_r = ST_LOCK_CHECK or
                                    state_r = ST_SNOOP_INV else '0';
    -- Use snoop address during snoop states, otherwise request address
    dc_lookup_cmd.addr <= snoop_addr_r when state_r = ST_SNOOP_INV else req_addr_r;

    ---------------------------------------------------------------------------
    -- Snoop Acknowledge Output
    ---------------------------------------------------------------------------
    snoop_ack <= snoop_ack_r;

    ---------------------------------------------------------------------------
    -- D-Cache Refill Outputs
    ---------------------------------------------------------------------------
    dc_refill_cmd.req   <= '1' when state_r = ST_REFILL else '0';
    dc_refill_cmd.addr  <= get_line_addr(req_addr_r);
    dc_refill_cmd.way   <= refill_way_r;
    dc_refill_cmd.beat  <= refill_beat_r;
    -- Merge refill data with write buffer to maintain coherency
    dc_refill_cmd.data  <= merge_bytes(mem_rd_resp.data, wb_fwd_resp.data, wb_fwd_resp.strb) when wb_fwd_resp.hit = '1' else
                           mem_rd_resp.data;
    dc_refill_cmd.valid <= mem_rd_resp.valid when state_r = ST_REFILL else '0';
    dc_refill_cmd.last  <= mem_rd_resp.last when state_r = ST_REFILL else '0';

    ---------------------------------------------------------------------------
    -- Write Buffer Outputs
    ---------------------------------------------------------------------------
    wb_wr_cmd.req  <= '1' when state_r = ST_WRITE_BUFFER else '0';
    wb_wr_cmd.addr <= req_addr_r;
    wb_wr_cmd.data <= req_wdata_r;
    wb_wr_cmd.strb <= req_wstrb_r;

    -- Use incoming address in ST_IDLE to catch WB entries before they drain
    -- During refill, check each beat's address against the write buffer
    wb_fwd_addr <= exec_req.addr when state_r = ST_IDLE and exec_req.valid = '1' else
                   std_logic_vector(unsigned(get_line_addr(req_addr_r)) +
                                    resize(refill_beat_r & "00", 32)) when state_r = ST_REFILL else
                   req_addr_r;

    ---------------------------------------------------------------------------
    -- D-Cache Invalidation (write-through coherency + snoop)
    -- Invalidate cache line when:
    --   1. Uncached write completes (LOCK instructions)
    --   2. Snoop invalidation request (foreign core write)
    -- This ensures subsequent cached reads see the modified value
    ---------------------------------------------------------------------------
    dc_inv_req  <= '1' when (state_r = ST_UC_WRITE_WAIT and uc_wr_resp.done = '1') or
                            (state_r = ST_SNOOP_INV and snoop_inv = '1') else '0';
    dc_inv_addr <= snoop_addr_r when state_r = ST_SNOOP_INV else req_addr_r;

    ---------------------------------------------------------------------------
    -- D-Cache Store Update (write-through coherency)
    -- Update cache in-place on store to maintain coherency
    -- Same timing as old invalidation: when WB accepts the entry
    ---------------------------------------------------------------------------
    dc_store_cmd.req  <= '1' when state_r = ST_WRITE_BUFFER and wb_wr_ready = '1' else '0';
    dc_store_cmd.addr <= req_addr_r;
    dc_store_cmd.data <= req_wdata_r;
    dc_store_cmd.strb <= req_wstrb_r;

    ---------------------------------------------------------------------------
    -- Memory Read Outputs (for refill)
    ---------------------------------------------------------------------------
    mem_rd_cmd.req  <= '1' when state_r = ST_MISS_REQ or state_r = ST_MISS_WAIT else '0';
    mem_rd_cmd.addr <= get_line_addr(req_addr_r);

    ---------------------------------------------------------------------------
    -- Uncached Memory Outputs
    ---------------------------------------------------------------------------
    uc_rd_cmd.req  <= '1' when state_r = ST_UC_READ_REQ or state_r = ST_UC_READ_WAIT else '0';
    -- For back-to-back locked operations (CMPXCHG8B), the second request may arrive
    -- before we transition to ST_IDLE. Use incoming address when valid request present
    -- to ensure arbiter sees correct address immediately.
    uc_rd_cmd.addr <= exec_req.addr when exec_req.valid = '1' else req_addr_r;
    uc_rd_cmd.lock <= exec_lock when exec_req.valid = '1' else req_lock_r;

    uc_wr_cmd.req  <= '1' when state_r = ST_UC_WRITE_REQ or state_r = ST_UC_WRITE_WAIT else '0';
    uc_wr_cmd.addr <= req_addr_r;
    uc_wr_cmd.data <= req_wdata_r;
    uc_wr_cmd.strb <= req_wstrb_r;
    uc_wr_cmd.lock <= req_lock_r;

    ---------------------------------------------------------------------------
    -- LRU Update
    ---------------------------------------------------------------------------
    dc_lru_update <= '1' when state_r = ST_HIT or state_r = ST_REFILL_DONE else '0';
    dc_lru_way    <= dc_lookup_resp.way when state_r = ST_HIT else refill_way_r;

    ---------------------------------------------------------------------------
    -- Data Assembly with Write Buffer Forwarding
    -- Merge cache data with any pending store data
    ---------------------------------------------------------------------------
    process(all)
        variable word_idx : natural;
    begin
        -- Get word from refill line
        word_idx := get_word_offset(req_addr_r);
        cache_data <= refill_line_r((word_idx + 1) * 32 - 1 downto word_idx * 32);

        -- Merge with write buffer data if present
        -- Use LATCHED WB data for cache hits too (WB may drain between ST_IDLE and ST_HIT)
        if wb_fwd_hit_r = '1' then
            forward_data <= merge_bytes(dc_lookup_resp.data, wb_fwd_data_r, wb_fwd_strb_r);
        else
            forward_data <= dc_lookup_resp.data;
        end if;

        -- Merge refill data with write buffer for ST_REFILL_DONE
        -- Use LATCHED WB values (captured at miss start) to handle WB drain during refill
        if wb_fwd_hit_r = '1' then
            refill_fwd_data <= merge_bytes(cache_data, wb_fwd_data_r, wb_fwd_strb_r);
        else
            refill_fwd_data <= cache_data;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Response Output
    ---------------------------------------------------------------------------
    process(all)
    begin
        exec_resp <= DCACHE_RESP_IDLE;
        exec_resp.is_write <= req_is_write_r;  -- Always use latched write flag

        case state_r is
            when ST_HIT =>
                exec_resp.hit   <= '1';
                exec_resp.rdata <= forward_data;
                exec_resp.ready <= '1';

            when ST_REFILL_DONE =>
                exec_resp.hit   <= '1';
                exec_resp.rdata <= refill_fwd_data;  -- Merge with WB
                exec_resp.ready <= '1';

            when ST_UC_READ_WAIT =>
                if uc_rd_resp.valid = '1' then
                    exec_resp.hit   <= '1';
                    -- Merge with write buffer for TSO compliance
                    if wb_fwd_hit_r = '1' then
                        exec_resp.rdata <= merge_bytes(uc_rd_resp.data, wb_fwd_data_r, wb_fwd_strb_r);
                    else
                        exec_resp.rdata <= uc_rd_resp.data;
                    end if;
                    exec_resp.ready <= '1';
                end if;

            when ST_UC_WRITE_WAIT =>
                if uc_wr_resp.done = '1' then
                    exec_resp.hit   <= '1';
                    exec_resp.rdata <= (others => '0');
                    exec_resp.ready <= '1';
                end if;

            when ST_WRITE_BUFFER =>
                -- Write accepted when buffer is ready
                if wb_wr_ready = '1' then
                    exec_resp.hit   <= '1';
                    exec_resp.rdata <= (others => '0');
                    exec_resp.ready <= '1';
                end if;

            when ST_LOCK_HIT =>
                -- LOCK read hit D-cache - return cached data
                -- This is the key fix for multi-core coherency:
                -- D-cache has the most recent value (from write-through update)
                exec_resp.hit   <= '1';
                exec_resp.rdata <= lock_cache_data_r;
                exec_resp.ready <= '1';

            when others =>
                null;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Main State Machine
    ---------------------------------------------------------------------------
    process(clk)
        variable word_idx : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state_r        <= ST_IDLE;
                req_addr_r     <= (others => '0');
                req_wdata_r    <= (others => '0');
                req_wstrb_r    <= "0000";
                req_is_write_r <= '0';
                req_uncached_r <= '0';
                req_lock_r     <= '0';
                refill_beat_r  <= (others => '0');
                refill_way_r   <= '0';
                refill_line_r  <= (others => '0');
                wb_fwd_hit_r   <= '0';
                wb_fwd_data_r  <= (others => '0');
                wb_fwd_strb_r  <= "0000";
                -- Snoop state
                snoop_addr_r   <= (others => '0');
                snoop_ack_r    <= '0';
                -- LOCK state
                lock_cache_hit_r <= '0';
                lock_cache_data_r <= (others => '0');

            else
                -- Clear snoop ack by default (single-cycle pulse)
                snoop_ack_r <= '0';

                case state_r is
                    -----------------------------------------------------------
                    when ST_IDLE =>
                        -- Priority 1: Snoop requests from coherency controller
                        -- Must handle snoops even when no executor request
                        if snoop_req = '1' and snoop_inv = '1' then
                            snoop_addr_r <= snoop_addr;
                            state_r <= ST_SNOOP_INV;
                            -- synthesis translate_off
                            report "DCACHE: Snoop INV request addr=" & to_hstring(snoop_addr);
                            -- synthesis translate_on

                        -- Priority 2: Executor requests
                        elsif exec_req.valid = '1' then
                            -- synthesis translate_off
                            report "DCACHE: ST_IDLE recv addr=" & to_hstring(exec_req.addr) &
                                   " lock=" & std_logic'image(exec_lock) &
                                   " is_write=" & std_logic'image(exec_req.is_write);
                            -- synthesis translate_on
                            -- Latch request
                            req_addr_r     <= exec_req.addr;
                            req_wdata_r    <= exec_req.wdata;
                            req_wstrb_r    <= exec_req.wstrb;
                            req_is_write_r <= exec_req.is_write;
                            req_uncached_r <= exec_uncached or is_uncacheable(exec_req.addr);
                            req_lock_r     <= exec_lock;

                            -- Route to appropriate handler
                            if exec_uncached = '1' or is_uncacheable(exec_req.addr) = '1' then
                                -- Pure uncached access (MMIO, PCD)
                                wb_fwd_hit_r  <= wb_fwd_resp.hit;
                                wb_fwd_data_r <= wb_fwd_resp.data;
                                wb_fwd_strb_r <= wb_fwd_resp.strb;
                                if exec_req.is_write = '1' then
                                    state_r <= ST_UC_WRITE_REQ;
                                else
                                    state_r <= ST_UC_READ_REQ;
                                end if;
                            elsif exec_lock = '1' then
                                -- LOCK operation: special coherency path
                                -- 1. Wait for WB to drain
                                -- 2. Check D-cache (may have newer data than memory)
                                -- 3. If hit, use cached data; if miss, go to memory
                                wb_fwd_hit_r  <= wb_fwd_resp.hit;
                                wb_fwd_data_r <= wb_fwd_resp.data;
                                wb_fwd_strb_r <= wb_fwd_resp.strb;
                                if exec_req.is_write = '1' then
                                    state_r <= ST_UC_WRITE_REQ;
                                elsif wb_drain_complete = '0' then
                                    -- LOCK read must wait for WB to drain first
                                    state_r <= ST_WB_DRAIN_WAIT;
                                    -- synthesis translate_off
                                    report "DCACHE: LOCK read waiting for WB drain";
                                    -- synthesis translate_on
                                else
                                    -- WB already drained, check D-cache
                                    state_r <= ST_LOCK_LOOKUP;
                                    -- synthesis translate_off
                                    report "DCACHE: LOCK read -> LOCK_LOOKUP (WB empty)";
                                    -- synthesis translate_on
                                end if;
                            elsif exec_req.is_write = '1' then
                                -- Cached write - goes to write buffer (cache updated when WB accepts)
                                state_r <= ST_WRITE_BUFFER;
                            else
                                -- Cached read - lookup cache
                                -- Latch WB forward data NOW before entry gets drained
                                wb_fwd_hit_r  <= wb_fwd_resp.hit;
                                wb_fwd_data_r <= wb_fwd_resp.data;
                                wb_fwd_strb_r <= wb_fwd_resp.strb;
                                state_r <= ST_LOOKUP;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    when ST_LOOKUP =>
                        -- Cache lookup (combinatorial hit available)
                        state_r <= ST_FORWARD_CHECK;

                    -----------------------------------------------------------
                    when ST_FORWARD_CHECK =>
                        -- Check for hit and write buffer forwarding
                        if dc_lookup_resp.hit = '1' then
                            state_r <= ST_HIT;
                        elsif wb_fwd_hit_r = '1' and wb_fwd_strb_r = "1111" then
                            -- Cache miss but WB has full word - forward directly
                            -- Use latched WB signals (consistent with forward_data path)
                            state_r <= ST_HIT;
                        else
                            -- Miss - need refill
                            -- WB forward data was already latched in ST_IDLE
                            refill_beat_r <= (others => '0');
                            refill_way_r  <= dc_victim_way;  -- Use LRU victim
                            state_r       <= ST_MISS_REQ;
                        end if;

                    -----------------------------------------------------------
                    when ST_HIT =>
                        -- Hit - data returned via exec_resp
                        state_r <= ST_IDLE;

                    -----------------------------------------------------------
                    when ST_MISS_REQ =>
                        -- Request memory read from arbiter
                        -- Check ack immediately to avoid missing single-cycle pulse
                        if mem_rd_resp.ack = '1' then
                            state_r <= ST_REFILL;
                        else
                            state_r <= ST_MISS_WAIT;
                        end if;

                    -----------------------------------------------------------
                    when ST_MISS_WAIT =>
                        -- Wait for arbiter to grant
                        if mem_rd_resp.ack = '1' then
                            state_r <= ST_REFILL;
                        end if;

                    -----------------------------------------------------------
                    when ST_REFILL =>
                        -- Receive refill beats (only when dcache is ready)
                        if mem_rd_resp.valid = '1' and dc_refill_ready = '1' then
                            -- Store in line buffer, merging with write buffer if hit
                            -- This ensures pending stores to this cache line are visible
                            word_idx := to_integer(refill_beat_r);
                            if wb_fwd_resp.hit = '1' then
                                -- Merge memory data with write buffer data
                                refill_line_r((word_idx + 1) * 32 - 1 downto word_idx * 32) <=
                                    merge_bytes(mem_rd_resp.data, wb_fwd_resp.data, wb_fwd_resp.strb);
                            else
                                refill_line_r((word_idx + 1) * 32 - 1 downto word_idx * 32) <= mem_rd_resp.data;
                            end if;

                            if mem_rd_resp.last = '1' then
                                state_r <= ST_REFILL_DONE;
                            else
                                refill_beat_r <= refill_beat_r + 1;
                            end if;
                        end if;

                    -----------------------------------------------------------
                    when ST_REFILL_DONE =>
                        -- Refill complete - data returned via exec_resp
                        state_r <= ST_IDLE;

                    -----------------------------------------------------------
                    when ST_UC_READ_REQ =>
                        -- Uncached read request
                        state_r <= ST_UC_READ_WAIT;
                        -- synthesis translate_off
                        report "DCACHE: ST_UC_READ_REQ -> WAIT, addr=" & to_hstring(req_addr_r) &
                               " lock=" & std_logic'image(req_lock_r);
                        -- synthesis translate_on

                    -----------------------------------------------------------
                    when ST_UC_READ_WAIT =>
                        -- Wait for uncached read response
                        -- Note: We only check valid, not ack. The ack arrives 1 cycle before valid
                        -- (when arbiter is in ARB_IDLE accepting the request), then arbiter transitions
                        -- to ARB_WRITEBUF where valid arrives. Since the uncached path is single-threaded,
                        -- any valid we see must be for our request.
                        if uc_rd_resp.valid = '1' then
                            state_r <= ST_IDLE;
                            -- synthesis translate_off
                            report "DCACHE: ST_UC_READ_WAIT complete, addr=" & to_hstring(req_addr_r) &
                                   " mem_data=" & to_hstring(uc_rd_resp.data) &
                                   " wb_fwd_hit=" & std_logic'image(wb_fwd_hit_r) &
                                   " wb_fwd_data=" & to_hstring(wb_fwd_data_r) &
                                   " lock=" & std_logic'image(req_lock_r);
                            -- synthesis translate_on
                        end if;

                    -----------------------------------------------------------
                    when ST_UC_WRITE_REQ =>
                        -- Uncached write request
                        state_r <= ST_UC_WRITE_WAIT;

                    -----------------------------------------------------------
                    when ST_UC_WRITE_WAIT =>
                        -- Wait for uncached write response
                        if uc_wr_resp.done = '1' then
                            state_r <= ST_IDLE;
                        end if;

                    -----------------------------------------------------------
                    when ST_WRITE_BUFFER =>
                        -- Send to write buffer
                        if wb_wr_ready = '1' then
                            state_r <= ST_IDLE;
                        end if;

                    -----------------------------------------------------------
                    when ST_WB_DRAIN_WAIT =>
                        -- Wait for write buffer to drain before LOCK read
                        -- After drain, check D-cache for potentially newer data
                        if wb_drain_complete = '1' then
                            state_r <= ST_LOCK_LOOKUP;
                            -- synthesis translate_off
                            report "DCACHE: WB drained, proceeding to LOCK_LOOKUP";
                            -- synthesis translate_on
                        end if;

                    -----------------------------------------------------------
                    -- LOCK Operation States
                    -- These implement the coherent LOCK read path:
                    -- 1. D-cache may have newer data than memory (write-through latency)
                    -- 2. Check D-cache first; if hit, use cached data
                    -- 3. If miss, go to memory with exclusive access
                    -----------------------------------------------------------
                    when ST_LOCK_LOOKUP =>
                        -- D-cache lookup for LOCK read (takes 1 cycle for tag compare)
                        state_r <= ST_LOCK_CHECK;

                    -----------------------------------------------------------
                    when ST_LOCK_CHECK =>
                        -- Evaluate D-cache hit for LOCK operation
                        if dc_lookup_resp.hit = '1' then
                            -- D-cache hit! Use cached data (most recent due to write-through)
                            -- Also merge with any WB data that may still be pending
                            if wb_fwd_hit_r = '1' then
                                lock_cache_data_r <= merge_bytes(dc_lookup_resp.data, wb_fwd_data_r, wb_fwd_strb_r);
                            else
                                lock_cache_data_r <= dc_lookup_resp.data;
                            end if;
                            lock_cache_hit_r <= '1';
                            state_r <= ST_LOCK_HIT;
                            -- synthesis translate_off
                            report "DCACHE: LOCK_CHECK hit, data=" & to_hstring(dc_lookup_resp.data);
                            -- synthesis translate_on
                        else
                            -- D-cache miss, go to memory
                            state_r <= ST_UC_READ_REQ;
                            -- synthesis translate_off
                            report "DCACHE: LOCK_CHECK miss, going to UC_READ_REQ";
                            -- synthesis translate_on
                        end if;

                    -----------------------------------------------------------
                    when ST_LOCK_HIT =>
                        -- LOCK read hit D-cache - data returned via exec_resp
                        -- Clear hit flag and return to idle
                        lock_cache_hit_r <= '0';
                        state_r <= ST_IDLE;

                    -----------------------------------------------------------
                    -- Snoop Handling States
                    -- Process invalidation requests from coherency controller
                    -----------------------------------------------------------
                    when ST_SNOOP_INV =>
                        -- Invalidate the snooped line
                        -- dc_inv_req is asserted combinatorially when in this state
                        snoop_ack_r <= '1';
                        state_r <= ST_IDLE;
                        -- synthesis translate_off
                        report "DCACHE: Snoop INV complete, addr=" & to_hstring(snoop_addr_r);
                        -- synthesis translate_on

                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- synthesis translate_off
    gen_asserts: if G_ENABLE_ASSERTS generate
        -- psl default clock is rising_edge(clk);

        -- No request in non-idle states
        -- psl assert always (state_r /= ST_IDLE) -> (exec_req.valid = '0' or stable(req_addr_r));

        -- Refill beat sequence
        -- psl assert always (state_r = ST_REFILL and mem_rd_resp.valid) -> (refill_beat_r < 8);

        -- Coverage
        -- psl cover {state_r = ST_HIT};                -- Cache hit
        -- psl cover {state_r = ST_REFILL_DONE};        -- Miss serviced
        -- psl cover {state_r = ST_WRITE_BUFFER};       -- Cached write
        -- psl cover {state_r = ST_UC_READ_WAIT};       -- Uncached read
        -- psl cover {state_r = ST_UC_WRITE_WAIT};      -- Uncached write
        -- psl cover {wb_fwd_resp.hit = '1'};             -- Store-to-load forward
    end generate;
    -- synthesis translate_on

end architecture rtl;
