-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Micro-Operation Queue
-- 16-entry FIFO for µops between sequencer and pipeline
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.uop_pkg.all;

entity uop_queue is
    generic (
        DEPTH : natural := 16  -- Number of entries (power of 2)
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        flush       : in  std_logic;  -- Synchronous clear on pipeline flush

        -- Write interface (from sequencer)
        wr_data     : in  uop_t;
        wr_pc       : in  word_t;     -- x86 instruction PC
        wr_len      : in  unsigned(3 downto 0);  -- x86 instruction length
        wr_addr     : in  word_t;     -- Effective address (for memory ops)
        wr_en       : in  std_logic;
        full        : out std_logic;

        -- Read interface (to pipeline)
        rd_data     : out uop_t;
        rd_pc       : out word_t;
        rd_len      : out unsigned(3 downto 0);
        rd_addr     : out word_t;     -- Effective address (for memory ops)
        rd_en       : in  std_logic;
        empty       : out std_logic;
        valid       : out std_logic;

        -- Debug/status
        count       : out std_logic_vector(4 downto 0)  -- Number of entries
    );
end entity uop_queue;

architecture rtl of uop_queue is

    -- Combined entry: 72-bit µop + 32-bit PC + 4-bit length + 32-bit addr = 140 bits
    subtype entry_t is std_logic_vector(139 downto 0);
    type fifo_mem_t is array(0 to DEPTH-1) of entry_t;

    signal mem         : fifo_mem_t := (others => (others => '0'));
    signal wr_ptr      : unsigned(3 downto 0) := (others => '0');
    signal rd_ptr      : unsigned(3 downto 0) := (others => '0');
    signal count_i     : unsigned(4 downto 0) := (others => '0');

    signal full_i      : std_logic := '0';
    signal empty_i     : std_logic := '0';
    signal rd_entry    : entry_t := (others => '0');

begin

    -- Status flags
    full_i  <= '1' when count_i = to_unsigned(DEPTH, 5) else '0';
    empty_i <= '1' when count_i = to_unsigned(0, 5) else '0';

    full  <= full_i;
    empty <= empty_i;
    valid <= not empty_i;
    count <= std_logic_vector(count_i);

    -- Read output: [139:108]=addr, [107:104]=len, [103:72]=pc, [71:0]=uop
    rd_entry <= mem(safe_to_nat(rd_ptr));
    rd_data  <= rd_entry(71 downto 0);
    rd_pc    <= rd_entry(103 downto 72);
    rd_len   <= unsigned(rd_entry(107 downto 104));
    rd_addr  <= rd_entry(139 downto 108);

    -- FIFO control process
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or flush = '1' then
                wr_ptr  <= (others => '0');
                rd_ptr  <= (others => '0');
                count_i <= (others => '0');
            else
                -- Write operation
                if wr_en = '1' and full_i = '0' then
                    mem(safe_to_nat(wr_ptr)) <= wr_addr & std_logic_vector(wr_len) & wr_pc & wr_data;
                    wr_ptr <= wr_ptr + 1;
                end if;

                -- Read operation
                if rd_en = '1' and empty_i = '0' then
                    rd_ptr <= rd_ptr + 1;
                end if;

                -- Update count
                if wr_en = '1' and full_i = '0' and not (rd_en = '1' and empty_i = '0') then
                    -- Write only
                    count_i <= count_i + 1;
                elsif not (wr_en = '1' and full_i = '0') and rd_en = '1' and empty_i = '0' then
                    -- Read only
                    count_i <= count_i - 1;
                end if;
                -- Simultaneous read+write: count unchanged
            end if;
        end if;
    end process;

end architecture rtl;
