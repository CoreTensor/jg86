-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Self-Modifying Code (SMC) Detector
-- VHDL-2008
--
-- Detects when stores hit prefetched instruction addresses (i686 compliance).
-- Triggers flush when store overlaps with instruction fetch buffer contents.
--
-- i686 spec mandates automatic detection when stores hit prefetched instruction
-- addresses. This module snoops committed stores and compares against the
-- current prefetch buffer address range.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity smc_detector is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -----------------------------------------------------------------------
        -- Pipeline Range (linear addresses)
        -----------------------------------------------------------------------
        pipeline_base   : in  word_t;    -- Linear addr of oldest in-flight byte (committed EIP)
        pipeline_end    : in  word_t;    -- Linear addr of next byte to fetch
        pipeline_valid  : in  std_logic; -- Pipeline has in-flight instructions

        -----------------------------------------------------------------------
        -- Store Snoop (from dcache path)
        -----------------------------------------------------------------------
        store_addr      : in  word_t;    -- Linear store address (dword-aligned)
        store_strb      : in  std_logic_vector(3 downto 0); -- Byte strobes
        store_valid     : in  std_logic; -- Store committed this cycle

        -----------------------------------------------------------------------
        -- Cross-Core Snoop Store (from snoop controller via dcache)
        -----------------------------------------------------------------------
        snoop_store_addr  : in  word_t := (others => '0');   -- Snoop store address
        snoop_store_valid : in  std_logic := '0';            -- Snoop store this cycle

        -----------------------------------------------------------------------
        -- Output
        -----------------------------------------------------------------------
        smc_flush       : out std_logic  -- Trigger pipeline flush (combinational, 1-cycle pulse)
    );
end entity smc_detector;

architecture rtl of smc_detector is

    -- Store address range (computed from base addr + strobe)
    signal store_start : unsigned(31 downto 0) := (others => '0');  -- First byte of store
    signal store_end   : unsigned(31 downto 0) := (others => '0');  -- Byte after last byte of store

    -- Overlap detection
    signal overlap       : std_logic := '0';
    signal snoop_overlap : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Store Address Range from Strobe
    ---------------------------------------------------------------------------
    -- store_addr is dword-aligned base address
    -- store_strb indicates which bytes within the dword are written
    -- We need to find the actual address range of the store
    --
    -- For simplicity, we use a conservative approach:
    -- - store_start = lowest byte address where strb bit is set
    -- - store_end = highest byte address where strb bit is set + 1
    process(all)
        variable base : unsigned(31 downto 0);
        variable lo_off : unsigned(1 downto 0);  -- Offset of lowest set bit
        variable hi_off : unsigned(2 downto 0);  -- Offset after highest set bit
    begin
        base := unsigned(store_addr);

        -- Find lowest set bit in strobe
        if store_strb(0) = '1' then
            lo_off := "00";
        elsif store_strb(1) = '1' then
            lo_off := "01";
        elsif store_strb(2) = '1' then
            lo_off := "10";
        else
            lo_off := "11";
        end if;

        -- Find highest set bit in strobe + 1
        if store_strb(3) = '1' then
            hi_off := "100";  -- 4
        elsif store_strb(2) = '1' then
            hi_off := "011";  -- 3
        elsif store_strb(1) = '1' then
            hi_off := "010";  -- 2
        else
            hi_off := "001";  -- 1
        end if;

        store_start <= base + resize(lo_off, 32);
        store_end   <= base + resize(hi_off, 32);
    end process;

    ---------------------------------------------------------------------------
    -- Overlap Detection (combinational)
    ---------------------------------------------------------------------------
    -- Two ranges [A_base, A_end) and [B_base, B_end) overlap iff:
    --   NOT (A_end <= B_base OR B_end <= A_base)
    -- i.e., they overlap when A_base < B_end AND B_base < A_end
    --
    -- Store range: [store_start, store_end)
    -- Pipeline range: [pipeline_base, pipeline_end)
    --
    -- Overlap = store_start < pipeline_end AND pipeline_base < store_end
    process(all)
    begin
        if store_valid = '1' and pipeline_valid = '1' then
            if store_start < unsigned(pipeline_end) and
               unsigned(pipeline_base) < store_end then
                overlap <= '1';
            else
                overlap <= '0';
            end if;
        else
            overlap <= '0';
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Cross-Core Snoop Overlap (conservative: dword range)
    ---------------------------------------------------------------------------
    process(all)
    begin
        if snoop_store_valid = '1' and pipeline_valid = '1' then
            if unsigned(snoop_store_addr) < unsigned(pipeline_end) and
               unsigned(pipeline_base) < unsigned(snoop_store_addr) + 4 then
                snoop_overlap <= '1';
            else
                snoop_overlap <= '0';
            end if;
        else
            snoop_overlap <= '0';
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Output
    ---------------------------------------------------------------------------
    smc_flush <= overlap or snoop_overlap;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);

    -- SMC flush only when (local store or snoop store) and pipeline both valid
    -- psl assert always (smc_flush = '1') -> ((store_valid = '1' or snoop_store_valid = '1') and pipeline_valid = '1');

    -- No SMC flush when pipeline empty
    -- psl assert always (pipeline_valid = '0') -> (smc_flush = '0');

    -- No SMC flush when no store and no snoop
    -- psl assert always (store_valid = '0' and snoop_store_valid = '0') -> (smc_flush = '0');

end architecture rtl;
