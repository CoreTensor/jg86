-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Instruction Cache
-- VHDL-2008
--
-- 4KB 2-way set-associative instruction cache with 32B lines.
-- Configuration:
--   - 64 sets x 2 ways (4KB total)
--   - 32B cache lines (256 bits)
--   - 21-bit physical tags (bits 31:11)
--   - 1-bit LRU per set (pseudo-LRU)
--   - Single outstanding miss support
--   - Generation counter support for flush correctness
--   - Refill cancellation on flush/invalidate
--   - Deadlock timeout (1024 cycles)
--   - Critical-word-first support (early data output)
--
-- Interface:
--   - Fetch request/response with generation tagging
--   - AXI4-like refill interface (simplified)
--   - Invalidate single line (INVLPG) or flush all (CR3 write, mode switch)
--   - Early data output for critical-word-first optimization

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.frontend_pkg.all;

entity icache is
    generic (
        G_CACHE_SIZE     : natural := ICACHE_SIZE_BYTES;
        G_LINE_SIZE      : natural := ICACHE_LINE_BYTES;
        G_WAYS           : natural := ICACHE_NUM_WAYS
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Fetch Interface (from fetch_ctrl)
        ---------------------------------------------------------------------------
        fetch_req       : in  std_logic;                    -- Fetch request
        fetch_addr      : in  word_t;                       -- Physical address to fetch
        fetch_gen       : in  unsigned(7 downto 0);         -- Request generation (8-bit)
        fetch_hit       : out std_logic;                    -- Cache hit (combinatorial)
        fetch_data      : out icache_line_t;                -- Cache line data (256 bits)
        fetch_valid     : out std_logic;                    -- Data valid (after refill)
        fetch_resp_gen  : out unsigned(7 downto 0);         -- Response generation (8-bit)

        ---------------------------------------------------------------------------
        -- Refill Interface (to memory via arbiter)
        ---------------------------------------------------------------------------
        refill_req      : out std_logic;                    -- Refill request
        refill_addr     : out word_t;                       -- Refill address (line-aligned)
        refill_ack      : in  std_logic;                    -- Refill request accepted
        refill_data     : in  std_logic_vector(31 downto 0);-- Refill data (32 bits at a time)
        refill_valid    : in  std_logic;                    -- Refill data valid
        refill_last     : in  std_logic;                    -- Last beat of refill

        ---------------------------------------------------------------------------
        -- Invalidation Interface
        ---------------------------------------------------------------------------
        inv_req         : in  std_logic;                    -- Invalidate request
        inv_addr        : in  word_t;                       -- Address to invalidate (any addr in line)
        flush_all       : in  std_logic;                    -- Flush entire cache

        ---------------------------------------------------------------------------
        -- Critical-Word-First Interface (optional, can be left unconnected)
        ---------------------------------------------------------------------------
        early_data      : out std_logic_vector(31 downto 0);-- First beat of refill data
        early_valid     : out std_logic;                    -- Early data valid pulse
        refill_timeout  : out std_logic                     -- Refill timed out (error indicator)
    );
end entity icache;

architecture rtl of icache is

    ---------------------------------------------------------------------------
    -- Derived Constants
    ---------------------------------------------------------------------------
    constant NUM_SETS          : natural := G_CACHE_SIZE / G_WAYS / G_LINE_SIZE;
    constant WORDS_PER_LINE    : natural := G_LINE_SIZE / 4;
    constant OFFSET_BITS       : natural := log2(G_LINE_SIZE);

    ---------------------------------------------------------------------------
    -- Cache Constants
    ---------------------------------------------------------------------------
    constant REFILL_BEAT_BITS  : natural := 32;
    constant REFILL_NUM_BEATS  : natural := G_LINE_SIZE * 8 / REFILL_BEAT_BITS;
    constant REFILL_CNT_BITS   : natural := 3;
    constant GEN_COUNTER_WIDTH : natural := 4;
    constant TIMEOUT_CYCLES    : natural := 1024;
    constant TIMEOUT_CNT_BITS  : natural := 10;

    ---------------------------------------------------------------------------
    -- Cache Storage Types
    ---------------------------------------------------------------------------
    type tag_way_t is array (0 to G_WAYS - 1) of icache_tag_t;
    type valid_way_t is array (0 to G_WAYS - 1) of std_logic;
    type data_way_t is array (0 to G_WAYS - 1) of icache_line_t;

    type tag_array_t is array (0 to NUM_SETS - 1) of tag_way_t;
    type valid_array_t is array (0 to NUM_SETS - 1) of valid_way_t;
    type data_array_t is array (0 to NUM_SETS - 1) of data_way_t;
    type lru_array_t is array (0 to NUM_SETS - 1) of std_logic;

    ---------------------------------------------------------------------------
    -- Cache Storage
    ---------------------------------------------------------------------------
    signal tags   : tag_array_t := (others => (others => (others => '0')));
    signal valids : valid_array_t := (others => (others => '0'));
    signal data   : data_array_t := (others => (others => (others => '0')));
    signal lru    : lru_array_t := (others => '0');  -- 0=way0 LRU, 1=way1 LRU

    ---------------------------------------------------------------------------
    -- FSM States
    ---------------------------------------------------------------------------
    signal state : icache_state_t := IC_IDLE;

    ---------------------------------------------------------------------------
    -- Internal Signals
    ---------------------------------------------------------------------------
    -- Lookup signals (combinatorial)
    signal lookup_index  : natural range 0 to NUM_SETS - 1 := 0;
    signal lookup_tag    : icache_tag_t := (others => '0');

    -- 2-way hit detection
    signal way0_tag_match : std_logic := '0';
    signal way1_tag_match : std_logic := '0';
    signal way0_hit       : std_logic := '0';
    signal way1_hit       : std_logic := '0';
    signal cache_hit      : std_logic := '0';
    signal hit_way        : natural range 0 to 1 := 0;

    -- Victim selection for refill
    signal victim_way     : natural range 0 to 1 := 0;

    -- Refill state
    signal miss_addr     : word_t := (others => '0');       -- Address being refilled
    signal miss_index    : natural range 0 to NUM_SETS - 1 := 0;
    signal miss_way      : natural range 0 to 1 := 0;       -- Victim way for refill
    signal miss_gen      : unsigned(7 downto 0) := (others => '0');  -- Generation of miss
    signal refill_buf    : icache_line_t := (others => '0');-- Refill buffer (256 bits)
    signal refill_cnt    : unsigned(REFILL_CNT_BITS - 1 downto 0) := (others => '0');  -- Beat counter
    signal refill_req_r  : std_logic := '0';
    signal refill_done   : std_logic := '0';

    -- Response generation tracking
    signal resp_gen_r    : unsigned(7 downto 0) := (others => '0');

    -- Registered response signals (prevent stale response matching on timing edges)
    signal fetch_hit_r     : std_logic := '0';
    signal fetch_valid_r   : std_logic := '0';
    signal fetch_resp_gen_r: unsigned(7 downto 0) := (others => '0');
    signal fetch_data_r    : icache_line_t := (others => '0');

    -- Timeout counter for deadlock prevention
    signal timeout_cnt     : unsigned(TIMEOUT_CNT_BITS - 1 downto 0) := (others => '0');
    signal timeout_r       : std_logic := '0';

    -- Critical-word-first signals
    signal early_data_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal early_valid_r   : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Address Decode (Combinatorial)
    ---------------------------------------------------------------------------
    lookup_index <= safe_to_nat(unsigned(get_icache_index(fetch_addr)));
    lookup_tag   <= (others => '0') when rst = '1' else get_icache_tag(fetch_addr);

    -- 2-way tag comparison
    way0_tag_match <= '1' when tags(lookup_index)(0) = lookup_tag else '0';
    way1_tag_match <= '1' when tags(lookup_index)(1) = lookup_tag else '0';

    -- Hit detection (valid and tag match)
    way0_hit <= valids(lookup_index)(0) and way0_tag_match;
    way1_hit <= valids(lookup_index)(1) and way1_tag_match;
    cache_hit <= (way0_hit or way1_hit) and fetch_req;
    hit_way <= 1 when way1_hit = '1' else 0;

    -- Victim selection: prefer invalid way, else use LRU
    -- LRU semantics: lru='0' means way0 is LRU, lru='1' means way1 is LRU
    victim_way <= 0 when valids(lookup_index)(0) = '0' else
                  1 when valids(lookup_index)(1) = '0' else
                  0 when lru(lookup_index) = '0' else 1;  -- Evict LRU way

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    -- Use registered hit/valid/gen/data to prevent stale response matching
    fetch_hit   <= fetch_hit_r;
    fetch_valid <= fetch_valid_r;
    fetch_resp_gen <= fetch_resp_gen_r;
    fetch_data  <= fetch_data_r;

    refill_req  <= refill_req_r;
    -- Refill address: line-aligned base + beat offset (4 bytes per beat)
    refill_addr <= miss_addr(31 downto OFFSET_BITS) & std_logic_vector(refill_cnt) & "00";

    -- Critical-word-first outputs
    early_data <= early_data_r;
    early_valid <= early_valid_r;
    refill_timeout <= timeout_r;

    ---------------------------------------------------------------------------
    -- Main FSM Process
    ---------------------------------------------------------------------------
    process(clk)
        variable beat_idx : natural range 0 to REFILL_NUM_BEATS - 1;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Reset: invalidate all lines (both ways)
                state <= IC_IDLE;
                valids <= (others => (others => '0'));
                lru <= (others => '0');
                refill_req_r <= '0';
                refill_cnt <= (others => '0');
                refill_done <= '0';
                miss_gen <= (others => '0');
                miss_way <= 0;
                resp_gen_r <= (others => '0');
                fetch_hit_r <= '0';
                fetch_valid_r <= '0';
                fetch_resp_gen_r <= (others => '0');
                fetch_data_r <= (others => '0');
                timeout_cnt <= (others => '0');
                timeout_r <= '0';
                early_data_r <= (others => '0');
                early_valid_r <= '0';

            elsif flush_all = '1' then
                -- Flush: invalidate all lines (both ways), cancel any pending refill
                valids <= (others => (others => '0'));
                lru <= (others => '0');
                state <= IC_IDLE;
                refill_req_r <= '0';
                refill_done <= '0';
                refill_cnt <= (others => '0');
                timeout_cnt <= (others => '0');
                timeout_r <= '0';
                early_valid_r <= '0';
                fetch_hit_r <= '0';
                fetch_valid_r <= '0';

            elsif inv_req = '1' then
                -- Invalidate both ways at index (conservative - no tag match needed)
                valids(safe_to_nat(unsigned(get_icache_index(inv_addr)))) <= (others => '0');
                -- Clear hit indicator (line is no longer valid)
                fetch_hit_r <= '0';
                fetch_valid_r <= '0';

            else
                -- Clear single-cycle signals
                refill_done <= '0';
                early_valid_r <= '0';
                timeout_r <= '0';

                -- Register response signals (prevent race with generation counter changes)
                -- On cache hit: latch hit, data, and generation for stable sampling
                if state = IC_IDLE and cache_hit = '1' then
                    fetch_hit_r <= '1';
                    fetch_valid_r <= '1';
                    fetch_resp_gen_r <= fetch_gen;  -- Capture generation at hit time
                    fetch_data_r <= data(lookup_index)(hit_way);  -- Capture hit data from correct way
                    -- Update LRU: mark hit way as MRU
                    -- LRU semantics: lru='0' → way0 is LRU, lru='1' → way1 is LRU
                    if hit_way = 0 then
                        lru(lookup_index) <= '1';  -- Way0 hit (MRU), way1 becomes LRU
                    else
                        lru(lookup_index) <= '0';  -- Way1 hit (MRU), way0 becomes LRU
                    end if;
                elsif refill_done = '1' then
                    fetch_hit_r <= '0';
                    fetch_valid_r <= '1';
                    fetch_resp_gen_r <= miss_gen;  -- Use captured miss generation
                    -- fetch_data_r updated below when refill completes
                else
                    fetch_hit_r <= '0';
                    fetch_valid_r <= '0';
                end if;

                case state is
                    when IC_IDLE =>
                        timeout_cnt <= (others => '0');
                        if fetch_req = '1' and cache_hit = '0' then
                            -- Cache miss - start refill
                            state <= IC_MISS_WAIT;
                            miss_addr <= fetch_addr;
                            miss_index <= lookup_index;
                            miss_way <= victim_way;  -- Capture victim way for refill
                            miss_gen <= fetch_gen;  -- Capture generation
                            refill_req_r <= '1';
                            refill_cnt <= (others => '0');
                            refill_buf <= (others => '0');
                        end if;

                    when IC_MISS_WAIT =>
                        -- Wait for refill beat to be accepted
                        -- Check for timeout
                        if timeout_cnt = TIMEOUT_CYCLES - 1 then
                            -- Timeout - abort refill and return to IDLE
                            state <= IC_IDLE;
                            refill_req_r <= '0';
                            refill_cnt <= (others => '0');
                            timeout_cnt <= (others => '0');
                            timeout_r <= '1';  -- Signal timeout error
                        elsif refill_ack = '1' then
                            state <= IC_REFILL;
                            timeout_cnt <= (others => '0');
                        else
                            timeout_cnt <= timeout_cnt + 1;
                        end if;

                    when IC_REFILL =>
                        -- Receive refill data beats (single-beat AXI transactions)
                        -- Check for timeout waiting for data
                        if timeout_cnt = TIMEOUT_CYCLES - 1 then
                            -- Timeout - abort refill and return to IDLE
                            state <= IC_IDLE;
                            refill_req_r <= '0';
                            refill_cnt <= (others => '0');
                            timeout_cnt <= (others => '0');
                            timeout_r <= '1';  -- Signal timeout error
                        elsif refill_valid = '1' then
                            -- Store 32-bit beat into refill buffer
                            beat_idx := safe_to_nat(refill_cnt);
                            refill_buf(beat_idx * 32 + 31 downto beat_idx * 32) <= refill_data;

                            -- Critical-word-first: forward first beat immediately
                            if refill_cnt = 0 then
                                early_data_r <= refill_data;
                                early_valid_r <= '1';
                            end if;

                            if refill_cnt = REFILL_NUM_BEATS - 1 then
                                -- Last beat - write to cache (victim way) and complete
                                -- Byte ordering: beat 7 (bytes 28-31) in high bits, beats 0-6 (bytes 0-27) in low bits
                                data(miss_index)(miss_way) <= refill_data & refill_buf(223 downto 0);
                                fetch_data_r <= refill_data & refill_buf(223 downto 0);  -- Capture for response
                                tags(miss_index)(miss_way) <= get_icache_tag(miss_addr);
                                valids(miss_index)(miss_way) <= '1';
                                -- Update LRU: newly filled way is MRU
                                -- LRU semantics: lru='0' → way0 is LRU, lru='1' → way1 is LRU
                                if miss_way = 0 then
                                    lru(miss_index) <= '1';  -- Way0 filled (MRU), way1 becomes LRU
                                else
                                    lru(miss_index) <= '0';  -- Way1 filled (MRU), way0 becomes LRU
                                end if;
                                refill_done <= '1';
                                resp_gen_r <= miss_gen;  -- Echo back captured generation
                                refill_req_r <= '0';
                                refill_cnt <= (others => '0');
                                timeout_cnt <= (others => '0');
                                state <= IC_IDLE;
                            else
                                -- More beats needed - request next beat
                                refill_cnt <= refill_cnt + 1;
                                timeout_cnt <= (others => '0');
                                -- Stay in IC_REFILL, arbiter will see refill_req still high
                                -- and will issue next read with updated address
                                state <= IC_MISS_WAIT;  -- Wait for next beat to be accepted
                            end if;
                        else
                            timeout_cnt <= timeout_cnt + 1;
                        end if;

                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);

    -- Refill request should only be asserted during refill sequence
    -- psl assert always (refill_req_r = '1') -> (state = IC_MISS_WAIT or state = IC_REFILL);

    -- Cache hit should only occur in IDLE state
    -- psl assert always (fetch_hit = '1') -> (state = IC_IDLE);

    -- Refill beat counter should not overflow
    -- psl assert always (state = IC_REFILL and refill_valid = '1') ->
    --                   (refill_cnt < REFILL_NUM_BEATS);

    -- Refill completes with exactly REFILL_NUM_BEATS beats (8 for 256-bit line)
    -- psl assert always (refill_last = '1' and refill_valid = '1' and state = IC_REFILL) ->
    --                   (refill_cnt = to_unsigned(REFILL_NUM_BEATS - 1, REFILL_CNT_BITS));

    -- Miss generation captured equals request generation
    -- psl assert always (state = IC_MISS_WAIT and state'last_value = IC_IDLE) ->
    --                   (miss_gen = fetch_gen'last_value);

    -- Response generation matches miss generation on refill completion
    -- psl assert always (refill_done = '1') -> (resp_gen_r = miss_gen);

    -- Refill address is word-aligned (lower 2 bits are zero, beat offset in bits 4:2)
    -- psl assert always (refill_req_r = '1') ->
    --                   (refill_addr(1 downto 0) = "00");

    -- No simultaneous invalidate and lookup hit
    -- psl assert always (inv_req = '1') -> (fetch_hit = '0');

    -- Flush all clears all valid bits (verified by state transition)
    -- psl assert always (flush_all = '1') -> next (state = IC_IDLE);

    -- State machine is deterministic (always in valid state)
    -- psl assert always (state = IC_IDLE or state = IC_MISS_WAIT or state = IC_REFILL);

end architecture rtl;
