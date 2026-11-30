-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 CPU D-Cache
-- VHDL-2008
--
-- 4KB 2-way set-associative data cache
-- 32-byte lines, 64 sets, write-through policy
-- PIPT (physically indexed, physically tagged)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.cache_pkg.all;

entity dcache is
    generic (
        G_CACHE_SIZE     : natural := DCACHE_SIZE_BYTES;
        G_LINE_SIZE      : natural := DCACHE_LINE_BYTES;
        G_WAYS           : natural := DCACHE_WAYS;
        G_ENABLE_ASSERTS : boolean := true
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Lookup request (from controller)
        lookup_cmd      : in  dc_lookup_cmd_t;
        lookup_resp     : out dc_lookup_resp_t;

        -- Refill interface (from controller)
        refill_cmd      : in  dc_refill_cmd_t;
        refill_ready    : out std_logic;                    -- Ready to accept refill beat

        -- Invalidation interface
        inv_req         : in  cache_inv_req_t;

        -- Store update interface (write-through cache coherency)
        store_cmd       : in  dc_store_cmd_t;
        store_hit       : out std_logic;                    -- Line exists in cache

        -- LRU access update (for replacement policy)
        lru_update      : in  std_logic;
        lru_way         : in  std_logic;

        -- LRU victim way output (for controller to use on miss)
        victim_way      : out std_logic
    );
end entity dcache;

architecture rtl of dcache is

    ---------------------------------------------------------------------------
    -- Constants
    ---------------------------------------------------------------------------
    constant NUM_SETS   : natural := G_CACHE_SIZE / G_WAYS / G_LINE_SIZE;
    constant WORDS_PER_LINE : natural := G_LINE_SIZE / 4;

    ---------------------------------------------------------------------------
    -- Tag Array (2 ways x 64 sets)
    ---------------------------------------------------------------------------
    type tag_array_t is array (0 to NUM_SETS - 1) of dcache_tag_t;
    signal tags_way0_r  : tag_array_t := (others => (others => '0'));
    signal tags_way1_r  : tag_array_t := (others => (others => '0'));

    ---------------------------------------------------------------------------
    -- Valid Array (2 ways x 64 sets)
    ---------------------------------------------------------------------------
    type valid_array_t is array (0 to NUM_SETS - 1) of std_logic;
    signal valid_way0_r : valid_array_t := (others => '0');
    signal valid_way1_r : valid_array_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Data Array (2 ways x 64 sets x 8 words)
    -- Organized as (way, set, word) for efficient refill
    ---------------------------------------------------------------------------
    type word_array_t is array (0 to WORDS_PER_LINE - 1) of word_t;
    type set_array_t is array (0 to NUM_SETS - 1) of word_array_t;
    signal data_way0_r  : set_array_t := (others => (others => (others => '0')));
    signal data_way1_r  : set_array_t := (others => (others => (others => '0')));

    ---------------------------------------------------------------------------
    -- LRU Array (1 bit per set: 0=way0 is LRU, 1=way1 is LRU)
    ---------------------------------------------------------------------------
    signal lru_r        : std_logic_vector(NUM_SETS - 1 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Address Decode
    ---------------------------------------------------------------------------
    signal addr_tag     : dcache_tag_t := (others => '0');
    signal addr_index   : unsigned(DCACHE_INDEX_BITS - 1 downto 0) := (others => '0');
    signal addr_word    : unsigned(2 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Hit Detection (combinatorial)
    ---------------------------------------------------------------------------
    signal hit_way0     : std_logic := '0';
    signal hit_way1     : std_logic := '0';
    signal hit_any      : std_logic := '0';
    signal hit_way_sel  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Store Hit Detection (combinatorial, uses store_addr)
    ---------------------------------------------------------------------------
    signal store_hit_way0 : std_logic := '0';
    signal store_hit_way1 : std_logic := '0';
    signal store_hit_any  : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Address Field Extraction
    ---------------------------------------------------------------------------
    addr_tag   <= (others => '0') when rst = '1' else get_dcache_tag(lookup_cmd.addr);
    addr_index <= unsigned(get_dcache_index(lookup_cmd.addr));
    addr_word  <= unsigned(lookup_cmd.addr(4 downto 2));

    ---------------------------------------------------------------------------
    -- Hit Detection (combinatorial)
    ---------------------------------------------------------------------------
    process(all)
        variable idx : natural;
    begin
        idx := safe_to_nat(addr_index);

        -- Way 0 hit check
        if valid_way0_r(idx) = '1' and tags_way0_r(idx) = addr_tag then
            hit_way0 <= '1';
        else
            hit_way0 <= '0';
        end if;

        -- Way 1 hit check
        if valid_way1_r(idx) = '1' and tags_way1_r(idx) = addr_tag then
            hit_way1 <= '1';
        else
            hit_way1 <= '0';
        end if;
    end process;

    hit_any     <= hit_way0 or hit_way1;
    hit_way_sel <= hit_way1;  -- 0 if way0 hit, 1 if way1 hit

    -- Output hit signals
    lookup_resp.hit  <= hit_any when lookup_cmd.req = '1' else '0';
    lookup_resp.way  <= hit_way_sel;

    -- Victim way output (LRU way for current lookup address set)
    victim_way  <= lru_r(safe_to_nat(addr_index));

    ---------------------------------------------------------------------------
    -- Store Hit Detection (uses store_addr, independent of lookup_addr)
    ---------------------------------------------------------------------------
    process(all)
        variable sidx : natural;
        variable stag : dcache_tag_t;
    begin
        if rst = '1' then
            store_hit_way0 <= '0';
            store_hit_way1 <= '0';
        else
            sidx := safe_to_nat(unsigned(get_dcache_index(store_cmd.addr)));
            stag := get_dcache_tag(store_cmd.addr);

            -- Way 0 hit check
            if valid_way0_r(sidx) = '1' and tags_way0_r(sidx) = stag then
                store_hit_way0 <= '1';
            else
                store_hit_way0 <= '0';
            end if;

            -- Way 1 hit check
            if valid_way1_r(sidx) = '1' and tags_way1_r(sidx) = stag then
                store_hit_way1 <= '1';
            else
                store_hit_way1 <= '0';
            end if;
        end if;
    end process;

    store_hit_any <= store_hit_way0 or store_hit_way1;
    store_hit     <= store_hit_any when store_cmd.req = '1' else '0';

    ---------------------------------------------------------------------------
    -- Refill Ready (SRAM always ready - no stall conditions)
    ---------------------------------------------------------------------------
    refill_ready <= '1';

    ---------------------------------------------------------------------------
    -- Data Output Mux (combinatorial)
    ---------------------------------------------------------------------------
    process(all)
        variable idx  : natural;
        variable widx : natural;
    begin
        if rst = '1' then
            lookup_resp.data <= (others => '0');
        else
            idx  := safe_to_nat(addr_index);
            widx := safe_to_nat(addr_word);

            if hit_way1 = '1' then
                lookup_resp.data <= data_way1_r(idx)(widx);
            else
                lookup_resp.data <= data_way0_r(idx)(widx);
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Sequential Logic
    ---------------------------------------------------------------------------
    process(clk)
        variable idx       : natural;
        variable beat_idx  : natural;
        variable inv_idx   : natural;
        variable inv_tag   : dcache_tag_t;
        variable store_idx : natural;
        variable store_word: natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Clear all valid bits
                for i in 0 to NUM_SETS - 1 loop
                    valid_way0_r(i) <= '0';
                    valid_way1_r(i) <= '0';
                    lru_r(i)        <= '0';
                end loop;

            else
                ---------------------------------------------------------------
                -- Flush All (WBINVD, CR3 write)
                ---------------------------------------------------------------
                if inv_req.flush_all = '1' then
                    for i in 0 to NUM_SETS - 1 loop
                        valid_way0_r(i) <= '0';
                        valid_way1_r(i) <= '0';
                    end loop;
                end if;

                ---------------------------------------------------------------
                -- Single Line Invalidate (INVLPG, CLFLUSH)
                ---------------------------------------------------------------
                if inv_req.inv_line = '1' and inv_req.flush_all = '0' then
                    inv_idx := safe_to_nat(unsigned(get_dcache_index(inv_req.addr)));
                    inv_tag := get_dcache_tag(inv_req.addr);

                    -- Invalidate matching line in either way
                    if tags_way0_r(inv_idx) = inv_tag then
                        valid_way0_r(inv_idx) <= '0';
                        -- synthesis translate_off
                        report "DCACHE: INV way0 idx=" & integer'image(inv_idx) & " addr=" & to_hstring(inv_req.addr);
                        -- synthesis translate_on
                    end if;
                    if tags_way1_r(inv_idx) = inv_tag then
                        valid_way1_r(inv_idx) <= '0';
                        -- synthesis translate_off
                        report "DCACHE: INV way1 idx=" & integer'image(inv_idx) & " addr=" & to_hstring(inv_req.addr);
                        -- synthesis translate_on
                    end if;
                end if;

                ---------------------------------------------------------------
                -- Refill Data Write
                ---------------------------------------------------------------
                if refill_cmd.valid = '1' then
                    idx      := safe_to_nat(unsigned(get_dcache_index(refill_cmd.addr)));
                    beat_idx := safe_to_nat(refill_cmd.beat);

                    if refill_cmd.way = '0' then
                        data_way0_r(idx)(beat_idx) <= refill_cmd.data;

                        -- Set valid and tag on last beat
                        if refill_cmd.last = '1' then
                            tags_way0_r(idx)  <= get_dcache_tag(refill_cmd.addr);
                            valid_way0_r(idx) <= '1';
                        end if;
                    else
                        data_way1_r(idx)(beat_idx) <= refill_cmd.data;

                        -- Set valid and tag on last beat
                        if refill_cmd.last = '1' then
                            tags_way1_r(idx)  <= get_dcache_tag(refill_cmd.addr);
                            valid_way1_r(idx) <= '1';
                        end if;
                    end if;
                end if;

                ---------------------------------------------------------------
                -- Store Update (write-through cache coherency)
                -- Update cache in-place on store hit to maintain coherency
                ---------------------------------------------------------------
                if store_cmd.req = '1' then
                    store_idx  := safe_to_nat(unsigned(get_dcache_index(store_cmd.addr)));
                    store_word := safe_to_nat(unsigned(store_cmd.addr(4 downto 2)));

                    -- Update way 0 if hit (single whole-word assignment
                    -- to avoid GHDL slice-assignment scheduling issues)
                    if store_hit_way0 = '1' then
                        data_way0_r(store_idx)(store_word) <=
                            merge_bytes(data_way0_r(store_idx)(store_word),
                                        store_cmd.data, store_cmd.strb);
                    end if;

                    -- Update way 1 if hit
                    if store_hit_way1 = '1' then
                        data_way1_r(store_idx)(store_word) <=
                            merge_bytes(data_way1_r(store_idx)(store_word),
                                        store_cmd.data, store_cmd.strb);
                    end if;
                end if;

                ---------------------------------------------------------------
                -- LRU Update on Access
                ---------------------------------------------------------------
                if lru_update = '1' then
                    idx := safe_to_nat(addr_index);
                    -- Mark the OTHER way as LRU (accessed way is MRU)
                    lru_r(idx) <= not lru_way;
                end if;

            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- synthesis translate_off
    gen_asserts: if G_ENABLE_ASSERTS generate
        -- psl default clock is rising_edge(clk);

        -- Never hit both ways simultaneously
        -- psl assert never (hit_way0 and hit_way1);

        -- Refill completes correctly
        -- psl assert always (refill_cmd.valid and refill_cmd.last) -> (refill_cmd.beat = 7);

        -- Coverage
        -- psl cover {lookup_cmd.req and lookup_resp.hit};           -- Cache hit
        -- psl cover {lookup_cmd.req and not lookup_resp.hit};       -- Cache miss
        -- psl cover {inv_req.inv_line};                             -- Line invalidate
        -- psl cover {inv_req.flush_all};                            -- Full flush
    end generate;
    -- synthesis translate_on

end architecture rtl;
