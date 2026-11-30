-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Instruction Fetch Buffer
-- VHDL-2008
--
-- 32-byte circular stream buffer for instruction fetch.
-- Fed by I-cache lines, consumed 1-15 bytes per cycle by decoder.
--
-- Features:
--   - Partial fill from I-cache line at arbitrary offset
--   - Variable consumption (1-15 bytes per instruction)
--   - Flush on branch/exception
--   - Provides up to 15 bytes of lookahead for instruction decode

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.frontend_pkg.all;

entity ifetch_buffer is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Fill Interface (from I-cache)
        ---------------------------------------------------------------------------
        fill_en         : in  std_logic;                    -- Fill request
        fill_data       : in  icache_line_t;                -- 32-byte cache line (256 bits)
        fill_offset     : in  icache_offset_t;              -- Starting offset within line (0-31)
        fill_valid_bytes: in  unsigned(5 downto 0);         -- Number of valid bytes (1-32)

        ---------------------------------------------------------------------------
        -- Consume Interface (to decoder)
        ---------------------------------------------------------------------------
        consume_bytes   : in  unsigned(3 downto 0);         -- Bytes to consume (1-15)
        consume_en      : in  std_logic;                    -- Consume enable
        consume_ack     : out std_logic;                    -- Consume acknowledged (registered)

        ---------------------------------------------------------------------------
        -- Output Interface (to decoder) - combinatorial
        ---------------------------------------------------------------------------
        -- Provides 15 bytes starting from read pointer for instruction decode
        out_data        : out std_logic_vector(119 downto 0);  -- 15 bytes (120 bits)
        out_valid_bytes : out unsigned(5 downto 0);            -- Number of valid bytes available

        ---------------------------------------------------------------------------
        -- Control Interface
        ---------------------------------------------------------------------------
        flush           : in  std_logic;                    -- Flush buffer (branch/exception)
        empty           : out std_logic;                    -- Buffer empty
        full            : out std_logic;                    -- Buffer full (cannot fill more)
        bytes_avail     : out unsigned(5 downto 0)          -- Bytes available in buffer
    );
end entity ifetch_buffer;

architecture rtl of ifetch_buffer is

    ---------------------------------------------------------------------------
    -- Buffer Storage (32 bytes)
    ---------------------------------------------------------------------------
    type byte_array_t is array (0 to IFETCH_BUF_BYTES - 1) of byte_t;
    signal buffer_data : byte_array_t := (others => (others => '0'));

    ---------------------------------------------------------------------------
    -- Pointers and Counts
    ---------------------------------------------------------------------------
    -- Read pointer: where to start reading from
    signal rd_ptr : unsigned(IFETCH_BUF_PTR_BITS - 1 downto 0) := (others => '0');
    -- Write pointer: where to start writing to
    signal wr_ptr : unsigned(IFETCH_BUF_PTR_BITS - 1 downto 0) := (others => '0');
    -- Count of valid bytes in buffer
    signal count  : unsigned(5 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Internal Signals
    ---------------------------------------------------------------------------
    signal is_empty     : std_logic := '0';
    signal is_full      : std_logic := '0';
    signal consume_ack_r : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Status Outputs
    ---------------------------------------------------------------------------
    is_empty <= '1' when count = 0 else '0';
    is_full  <= '1' when count = IFETCH_BUF_BYTES else '0';

    empty       <= is_empty;
    full        <= is_full;
    bytes_avail <= count;
    out_valid_bytes <= count when count < 16 else to_unsigned(15, 6);
    consume_ack <= consume_ack_r;

    ---------------------------------------------------------------------------
    -- Output Data (combinatorial - provides 15 bytes from rd_ptr)
    ---------------------------------------------------------------------------
    process(all)
        variable idx : natural range 0 to IFETCH_BUF_BYTES - 1;
    begin
        for i in 0 to 14 loop
            -- Wrap pointer within buffer
            idx := safe_to_nat((rd_ptr + i) mod IFETCH_BUF_BYTES);
            out_data(i * 8 + 7 downto i * 8) <= buffer_data(idx);
        end loop;
    end process;

    ---------------------------------------------------------------------------
    -- Main Sequential Process
    ---------------------------------------------------------------------------
    process(clk)
        variable fill_bytes : natural range 0 to IFETCH_BUF_BYTES;
        variable consume_cnt : natural range 0 to 15;
        variable dst_idx : natural range 0 to IFETCH_BUF_BYTES - 1;
        variable new_count : unsigned(5 downto 0);
        variable line_byte_idx : natural range 0 to 31;
    begin
        if rising_edge(clk) then
            if rst = '1' or flush = '1' then
                -- Reset/flush: clear buffer
                rd_ptr <= (others => '0');
                wr_ptr <= (others => '0');
                count  <= (others => '0');
                buffer_data <= (others => (others => '0'));
                consume_ack_r <= '0';

            else
                -- Default: clear ack (single-cycle pulse)
                consume_ack_r <= '0';
                
                -- Handle consume first (updates rd_ptr and count)
                if consume_en = '1' and count > 0 then
                    consume_ack_r <= '1';
                    consume_cnt := safe_to_nat(consume_bytes);
                    -- Don't consume more than available
                    if consume_cnt > safe_to_nat(count) then
                        consume_cnt := safe_to_nat(count);
                    end if;
                    rd_ptr <= (rd_ptr + consume_cnt) mod IFETCH_BUF_BYTES;
                    count <= count - consume_cnt;
                end if;

                -- Handle fill (updates wr_ptr, count, and data)
                if fill_en = '1' then
                    fill_bytes := safe_to_nat(fill_valid_bytes);
                    new_count := count;

                    -- Account for consumed bytes if consuming same cycle
                    if consume_en = '1' and count > 0 then
                        consume_cnt := safe_to_nat(consume_bytes);
                        if consume_cnt > safe_to_nat(count) then
                            consume_cnt := safe_to_nat(count);
                        end if;
                        new_count := count - consume_cnt;
                    end if;

                    -- Don't fill more than space available
                    if fill_bytes > IFETCH_BUF_BYTES - safe_to_nat(new_count) then
                        fill_bytes := IFETCH_BUF_BYTES - safe_to_nat(new_count);
                    end if;

                    -- Copy bytes from cache line to buffer
                    for i in 0 to 31 loop
                        if i < fill_bytes then
                            -- Source index in cache line (starting from fill_offset)
                            line_byte_idx := (safe_to_nat(unsigned(fill_offset)) + i) mod 32;
                            -- Destination index in buffer
                            dst_idx := safe_to_nat((wr_ptr + i) mod IFETCH_BUF_BYTES);
                            -- Extract byte from cache line
                            buffer_data(dst_idx) <= fill_data(line_byte_idx * 8 + 7 downto line_byte_idx * 8);
                        end if;
                    end loop;

                    -- Update write pointer and count
                    wr_ptr <= (wr_ptr + fill_bytes) mod IFETCH_BUF_BYTES;
                    count <= new_count + fill_bytes;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);

    -- Count should never exceed buffer size
    -- psl assert always count <= IFETCH_BUF_BYTES;

    -- Empty flag consistency
    -- psl assert always (count = 0) <-> (empty = '1');

    -- Full flag consistency
    -- psl assert always (count = IFETCH_BUF_BYTES) <-> (full = '1');

    -- Consume should not exceed available bytes
    -- psl assert always (consume_en = '1') -> (consume_bytes <= count);

end architecture rtl;
