-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Decoded Instruction FIFO
-- VHDL-2008
--
-- Small FIFO (DEPTH entries) for decoded instructions between front-end and back-end.
-- Each entry is ~280 bits (decoded_instr_t record).
--
-- Features:
--   - Generic depth (default DECODED_FIFO_DEPTH = 4)
--   - Write when not full, read when not empty
--   - Flush on branch/exception
--   - Flow-through when empty and simultaneous write/read

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.decode_pkg.all;
use work.frontend_pkg.all;

entity decoded_fifo is
    generic (
        DEPTH : natural := DECODED_FIFO_DEPTH  -- Default 4 entries
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Write Interface (from front-end)
        ---------------------------------------------------------------------------
        wr_en           : in  std_logic;                    -- Write enable
        wr_data         : in  decoded_instr_t;              -- Decoded instruction to write
        wr_ack          : out std_logic;                    -- Write acknowledged (wr_en and not full)
        full            : out std_logic;                    -- FIFO full (cannot write)

        ---------------------------------------------------------------------------
        -- Read Interface (to back-end)
        ---------------------------------------------------------------------------
        rd_en           : in  std_logic;                    -- Read enable
        rd_data         : out decoded_instr_t;              -- Decoded instruction to read
        empty           : out std_logic;                    -- FIFO empty (cannot read)

        ---------------------------------------------------------------------------
        -- Control Interface
        ---------------------------------------------------------------------------
        flush           : in  std_logic;                    -- Flush FIFO (branch/exception)
        count           : out unsigned(2 downto 0)          -- Number of entries in FIFO
    );
end entity decoded_fifo;

architecture rtl of decoded_fifo is

    ---------------------------------------------------------------------------
    -- FIFO Storage
    ---------------------------------------------------------------------------
    type fifo_array_t is array (0 to DEPTH - 1) of decoded_instr_t;
    signal fifo_data : fifo_array_t := (others => DECODED_INSTR_RESET);

    ---------------------------------------------------------------------------
    -- Pointers and Count (sized from DEPTH generic)
    ---------------------------------------------------------------------------
    signal wr_ptr : natural range 0 to DEPTH - 1 := 0;
    signal rd_ptr : natural range 0 to DEPTH - 1 := 0;
    signal cnt    : natural range 0 to DEPTH := 0;

    ---------------------------------------------------------------------------
    -- Internal Status
    ---------------------------------------------------------------------------
    signal is_empty : std_logic := '0';
    signal is_full  : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Status Outputs
    ---------------------------------------------------------------------------
    is_empty <= '1' when cnt = 0 else '0';
    is_full  <= '1' when cnt = DEPTH else '0';

    empty  <= is_empty;
    full   <= is_full;
    count  <= to_unsigned(cnt, count'length);
    wr_ack <= wr_en and not is_full;  -- Acknowledge write when enabled and not full

    ---------------------------------------------------------------------------
    -- Read Data Output (combinatorial)
    ---------------------------------------------------------------------------
    -- When empty and writing, provide flow-through (bypass)
    rd_data <= wr_data when (is_empty = '1' and wr_en = '1') else
               fifo_data(rd_ptr);

    ---------------------------------------------------------------------------
    -- Main Sequential Process
    ---------------------------------------------------------------------------
    process(clk)
        variable do_write : boolean;
        variable do_read  : boolean;
    begin
        if rising_edge(clk) then
            if rst = '1' or flush = '1' then
                -- Reset/flush: clear FIFO
                wr_ptr <= 0;
                rd_ptr <= 0;
                cnt    <= 0;
                -- Note: Don't need to clear data, just pointers/count

            else
                -- Flow-through case: when empty and both wr_en and rd_en are active,
                -- data flows directly from wr_data to rd_data (combinatorially).
                -- In this case, don't store the data, just pass it through.
                if is_empty = '1' and wr_en = '1' and rd_en = '1' then
                    -- Flow-through: data already on rd_data via combinatorial path
                    -- Don't modify FIFO state (count stays 0)
                    null;
                else
                    do_write := wr_en = '1' and is_full = '0';
                    do_read  := rd_en = '1' and is_empty = '0';

                    -- Handle writes
                    if do_write then
                        fifo_data(wr_ptr) <= wr_data;
                        if wr_ptr = DEPTH - 1 then
                            wr_ptr <= 0;
                        else
                            wr_ptr <= wr_ptr + 1;
                        end if;
                    end if;

                    -- Handle reads
                    if do_read then
                        if rd_ptr = DEPTH - 1 then
                            rd_ptr <= 0;
                        else
                            rd_ptr <= rd_ptr + 1;
                        end if;
                    end if;

                    -- Update count
                    if do_write and not do_read then
                        cnt <= cnt + 1;
                    elsif do_read and not do_write then
                        cnt <= cnt - 1;
                    end if;
                    -- If both or neither, count stays same
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);

    -- Count should never exceed FIFO depth
    -- psl assert always cnt <= DEPTH;

    -- Empty flag consistency
    -- psl assert always (cnt = 0) <-> (empty = '1');

    -- Full flag consistency
    -- psl assert always (cnt = DEPTH) <-> (full = '1');

    -- Should not write when full
    -- psl assert always not (wr_en = '1' and full = '1' and flush = '0');

    -- Should not read when empty (unless flow-through)
    -- psl assert always not (rd_en = '1' and empty = '1' and wr_en = '0');

end architecture rtl;
