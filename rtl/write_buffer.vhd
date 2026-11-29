-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Write Buffer
-- VHDL-2008
--
-- 4-entry write buffer with coalescing and store-to-load forwarding.
-- Write-through policy: all writes go to memory via this buffer.
-- x86 TSO compliance: loads can see pending stores (forwarding).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.cache_pkg.all;

entity write_buffer is
    generic (
        G_ENTRIES        : natural := WB_ENTRIES;
        G_ENABLE_ASSERTS : boolean := true
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Write request from controller (store operations)
        wr_cmd          : in  wb_wr_cmd_t;
        wr_resp         : out wb_wr_resp_t;

        -- Load forwarding lookup (combinatorial)
        fwd_addr        : in  word_t;
        fwd_resp        : out wb_fwd_resp_t;

        -- Drain control
        drain_req       : in  std_logic;
        drain_complete  : out std_logic;

        -- Memory write interface (to arbiter)
        mem_wr_cmd      : out wb_mem_cmd_t;
        mem_wr_resp     : in  wb_mem_resp_t
    );
end entity write_buffer;

architecture rtl of write_buffer is

    ---------------------------------------------------------------------------
    -- Write Buffer Storage
    ---------------------------------------------------------------------------
    signal entries_r    : wb_array_t := (others => WB_ENTRY_EMPTY);
    signal head_r       : unsigned(1 downto 0) := (others => '0');  -- Read pointer
    signal tail_r       : unsigned(1 downto 0) := (others => '0');  -- Write pointer
    signal count_r      : unsigned(2 downto 0) := (others => '0');  -- Entry count

    ---------------------------------------------------------------------------
    -- State Machine
    ---------------------------------------------------------------------------
    signal state_r      : wb_state_t := WB_IDLE;

    ---------------------------------------------------------------------------
    -- Internal Signals
    ---------------------------------------------------------------------------
    signal full         : std_logic := '0';
    signal empty        : std_logic := '0';
    signal coalesce_hit : std_logic := '0';
    signal coalesce_idx : natural range 0 to G_ENTRIES - 1 := 0;
    signal wr_ack_r     : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Status Signals
    ---------------------------------------------------------------------------
    full  <= '1' when count_r = G_ENTRIES else '0';
    empty <= '1' when count_r = 0 else '0';

    wr_resp.ready  <= not full;
    wr_resp.ack    <= wr_ack_r;
    drain_complete <= '1' when empty = '1' and state_r = WB_IDLE else '0';

    ---------------------------------------------------------------------------
    -- Coalescing Logic (combinatorial)
    -- Check if new write can merge with existing entry (same word address)
    -- IMPORTANT: Don't coalesce with head entry when it's being drained
    -- (WB_WRITE or WB_WRITE_WAIT state) - that entry is already committed to memory
    ---------------------------------------------------------------------------
    process(all)
        variable match : std_logic;
        variable is_draining_head : std_logic;
        variable search_idx : unsigned(1 downto 0);
    begin
        coalesce_hit <= '0';
        coalesce_idx <= 0;

        if rst = '1' then
            null;
        else
            -- Check if we're draining the head entry
            is_draining_head := '0';
            if state_r = WB_WRITE or state_r = WB_WRITE_WAIT then
                is_draining_head := '1';
            end if;

            -- Search from most recent to oldest: tail-1 down to head
            for i in 0 to G_ENTRIES - 1 loop
                search_idx := tail_r - 1 - to_unsigned(i, 2);
                match := '0';
                if entries_r(safe_to_nat(search_idx)).valid = '1' then
                    -- Match on word-aligned address (bits 31:2)
                    if entries_r(safe_to_nat(search_idx)).addr(31 downto 2) = wr_cmd.addr(31 downto 2) then
                        -- Don't coalesce with head entry if it's being drained
                        if is_draining_head = '1' and safe_to_nat(search_idx) = safe_to_nat(head_r) then
                            match := '0';
                        else
                            match := '1';
                        end if;
                    end if;
                end if;

                if match = '1' then
                    coalesce_hit <= '1';
                    coalesce_idx <= safe_to_nat(search_idx);
                    exit;  -- Most recent match wins
                end if;
            end loop;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Store-to-Load Forwarding (combinatorial CAM lookup)
    -- x86 requires loads to see pending stores to same address
    -- Merge all matching pending stores in age order (oldest -> newest)
    ---------------------------------------------------------------------------
    process(all)
        variable fwd_match : std_logic;
        variable search_idx : unsigned(1 downto 0);
        variable merged_data : word_t;
        variable merged_strb : std_logic_vector(3 downto 0);
    begin
        fwd_resp.hit  <= '0';
        fwd_resp.data <= (others => '0');
        fwd_resp.strb <= "0000";
        fwd_match := '0';
        merged_data := (others => '0');
        merged_strb := "0000";

        if rst = '1' then
            null;
        else
            -- Walk from oldest (head) to newest (tail-1), merging bytes
            for i in 0 to G_ENTRIES - 1 loop
                search_idx := head_r + to_unsigned(i, 2);
                if entries_r(safe_to_nat(search_idx)).valid = '1' then
                    -- Match on word-aligned address (bits 31:2)
                    if entries_r(safe_to_nat(search_idx)).addr(31 downto 2) = fwd_addr(31 downto 2) then
                        fwd_match := '1';
                        merged_data := merge_bytes(merged_data,
                                                  entries_r(safe_to_nat(search_idx)).data,
                                                  entries_r(safe_to_nat(search_idx)).byte_en);
                        merged_strb := merged_strb or entries_r(safe_to_nat(search_idx)).byte_en;
                    end if;
                end if;
            end loop;

            if fwd_match = '1' then
                fwd_resp.hit  <= '1';
                fwd_resp.data <= merged_data;
                fwd_resp.strb <= merged_strb;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Memory Write Output (head entry)
    ---------------------------------------------------------------------------
    mem_wr_cmd.req  <= entries_r(safe_to_nat(head_r)).valid when rst = '0' and state_r = WB_WRITE else '0';
    mem_wr_cmd.addr <= entries_r(safe_to_nat(head_r)).addr when rst = '0' else (others => '0');
    mem_wr_cmd.data <= entries_r(safe_to_nat(head_r)).data when rst = '0' else (others => '0');
    mem_wr_cmd.strb <= entries_r(safe_to_nat(head_r)).byte_en when rst = '0' else (others => '0');

    ---------------------------------------------------------------------------
    -- Main Sequential Logic
    ---------------------------------------------------------------------------
    process(clk)
        variable new_data : word_t;
        variable new_strb : std_logic_vector(3 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Reset all entries
                for i in 0 to G_ENTRIES - 1 loop
                    entries_r(i) <= WB_ENTRY_EMPTY;
                end loop;
                head_r   <= (others => '0');
                tail_r   <= (others => '0');
                count_r  <= (others => '0');
                state_r  <= WB_IDLE;
                wr_ack_r <= '0';

            else
                -- Default: clear wr_ack (single-cycle pulse)
                wr_ack_r <= '0';

                ---------------------------------------------------------------
                -- Write Acceptance Logic
                ---------------------------------------------------------------
                if wr_cmd.req = '1' and full = '0' then
                    -- Generate ack pulse
                    wr_ack_r <= '1';
                    if coalesce_hit = '1' then
                        -- Coalesce: merge bytes into existing entry
                        new_data := merge_bytes(entries_r(coalesce_idx).data,
                                               wr_cmd.data, wr_cmd.strb);
                        new_strb := entries_r(coalesce_idx).byte_en or wr_cmd.strb;

                        entries_r(coalesce_idx).data    <= new_data;
                        entries_r(coalesce_idx).byte_en <= new_strb;
                    else
                        -- New entry at tail
                        entries_r(safe_to_nat(tail_r)).valid   <= '1';
                        entries_r(safe_to_nat(tail_r)).addr    <= wr_cmd.addr;
                        entries_r(safe_to_nat(tail_r)).data    <= wr_cmd.data;
                        entries_r(safe_to_nat(tail_r)).byte_en <= wr_cmd.strb;

                        tail_r  <= tail_r + 1;
                        count_r <= count_r + 1;
                    end if;
                end if;

                ---------------------------------------------------------------
                -- State Machine for Memory Writes
                -- Auto-drains when entries exist (no explicit drain_req needed)
                -- drain_req is used by executor for fence ops to block until empty
                ---------------------------------------------------------------
                case state_r is
                    when WB_IDLE =>
                        -- Start draining if entries exist (auto-drain)
                        if empty = '0' then
                            state_r <= WB_WRITE;
                        end if;

                    when WB_WRITE =>
                        -- mem_wr_cmd.req is asserted in this state
                        -- Wait for arbiter to accept write
                        if mem_wr_resp.ack = '1' then
                            state_r <= WB_WRITE_WAIT;
                        end if;

                    when WB_WRITE_WAIT =>
                        -- Wait for write response
                        if mem_wr_resp.done = '1' then
                            -- Retire entry
                            entries_r(safe_to_nat(head_r)).valid <= '0';
                            head_r  <= head_r + 1;
                            count_r <= count_r - 1;

                            -- Continue draining if entries remain (auto-drain)
                            if count_r > 1 then
                                state_r <= WB_WRITE;
                            else
                                state_r <= WB_IDLE;
                            end if;
                        end if;
                end case;

                ---------------------------------------------------------------
                -- Concurrent write acceptance during drain
                -- (adjusting count for simultaneous add/remove)
                ---------------------------------------------------------------
                if wr_cmd.req = '1' and full = '0' and coalesce_hit = '0' then
                    if state_r = WB_WRITE_WAIT and mem_wr_resp.done = '1' then
                        -- Simultaneous add and remove: count stays same
                        -- (count_r already decremented above, add back)
                        count_r <= count_r;  -- Net zero change
                    end if;
                end if;

            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions (for verification)
    ---------------------------------------------------------------------------
    -- synthesis translate_off
    gen_asserts: if G_ENABLE_ASSERTS generate
        -- psl default clock is rising_edge(clk);

        -- Buffer never overflows
        -- psl assert never (wr_cmd.req and full and not coalesce_hit);

        -- Head/tail consistency with count
        -- psl assert always (count_r <= G_ENTRIES);

        -- Valid entries between head and tail
        -- psl cover {wr_cmd.req and wr_resp.ready};  -- Write accepted
        -- psl cover {coalesce_hit};                   -- Coalescing occurred
        -- psl cover {fwd_resp.hit};                   -- Store-to-load forward
        -- psl cover {drain_req and drain_complete}; -- Drain completed
    end generate;
    -- synthesis translate_on

end architecture rtl;
