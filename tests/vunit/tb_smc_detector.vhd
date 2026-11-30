-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 SMC Detector Testbench
-- VHDL-2008
--
-- Tests SMC (Self-Modifying Code) detection logic for i686 compliance.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

use work.pkg_types.all;

entity tb_smc_detector is
end entity tb_smc_detector;

architecture sim of tb_smc_detector is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- Pipeline range
    signal pipeline_base   : word_t := (others => '0');
    signal pipeline_end    : word_t := (others => '0');
    signal pipeline_valid  : std_logic := '0';

    -- Store snoop
    signal store_addr      : word_t := (others => '0');
    signal store_strb      : std_logic_vector(3 downto 0) := "0000";
    signal store_valid     : std_logic := '0';

    -- Output
    signal smc_flush       : std_logic;

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure wait_clk(n : natural := 1) is
    begin
        for i in 1 to n loop
            wait until rising_edge(clk);
        end loop;
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.smc_detector
        port map (
            clk             => clk,
            rst             => rst,
            pipeline_base   => pipeline_base,
            pipeline_end    => pipeline_end,
            pipeline_valid  => pipeline_valid,
            store_addr      => store_addr,
            store_strb      => store_strb,
            store_valid     => store_valid,
            smc_flush       => smc_flush
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        -- Wait for reset
        wait_clk(2);
        rst <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 1: No SMC flush when pipeline empty
        -----------------------------------------------------------------
        report "Test 1: No SMC flush when pipeline empty";
        pipeline_valid <= '0';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";
        store_addr    <= x"00001008";
        store_strb    <= "1111";  -- 4 bytes
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '0', "No flush when pipeline empty");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 2: No SMC flush when no store
        -----------------------------------------------------------------
        report "Test 2: No SMC flush when no store";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";
        store_addr    <= x"00001008";
        store_strb    <= "1111";  -- 4 bytes
        store_valid   <= '0';
        wait for 1 ns;
        check(smc_flush = '0', "No flush when no store");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 3: SMC flush on exact overlap
        -----------------------------------------------------------------
        report "Test 3: SMC flush on exact overlap";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";  -- Range: [0x1000, 0x1010)
        store_addr    <= x"00001000";  -- Store at start of range
        store_strb    <= "1111";       -- 4 bytes: [0x1000, 0x1004)
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '1', "Flush on store at pipeline base");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 4: SMC flush on overlap in middle
        -----------------------------------------------------------------
        report "Test 4: SMC flush on overlap in middle";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";  -- Range: [0x1000, 0x1010)
        store_addr    <= x"00001008";  -- Store in middle
        store_strb    <= "0011";       -- 2 bytes at offset 0: [0x1008, 0x100A)
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '1', "Flush on store in middle of pipeline range");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 5: SMC flush on partial overlap at end
        -----------------------------------------------------------------
        report "Test 5: SMC flush on partial overlap at end";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";  -- Range: [0x1000, 0x1010)
        store_addr    <= x"0000100E";  -- Store near end
        store_strb    <= "1111";       -- 4 bytes: [0x100E, 0x1012) - partial overlap
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '1', "Flush on partial overlap at end");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 6: No SMC flush when store is before pipeline range
        -----------------------------------------------------------------
        report "Test 6: No SMC flush when store before pipeline";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";  -- Range: [0x1000, 0x1010)
        store_addr    <= x"00000FF0";  -- Store before range
        store_strb    <= "1111";       -- 4 bytes: [0x0FF0, 0x0FF4) - no overlap
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '0', "No flush when store before pipeline range");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 7: No SMC flush when store is after pipeline range
        -----------------------------------------------------------------
        report "Test 7: No SMC flush when store after pipeline";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";  -- Range: [0x1000, 0x1010)
        store_addr    <= x"00001020";  -- Store after range
        store_strb    <= "1111";       -- 4 bytes: [0x1020, 0x1024) - no overlap
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '0', "No flush when store after pipeline range");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 8: No SMC flush when store ends exactly at pipeline base
        -----------------------------------------------------------------
        report "Test 8: No flush when store ends at pipeline base (adjacent)";
        pipeline_valid <= '1';
        pipeline_base <= x"00001004";
        pipeline_end  <= x"00001010";  -- Range: [0x1004, 0x1010)
        store_addr    <= x"00001000";  -- Store ending at 0x1004
        store_strb    <= "1111";       -- 4 bytes: [0x1000, 0x1004) - adjacent, no overlap
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '0', "No flush when store adjacent (ends at base)");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 9: No SMC flush when store starts at pipeline end
        -----------------------------------------------------------------
        report "Test 9: No flush when store starts at pipeline end (adjacent)";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";  -- Range: [0x1000, 0x1010)
        store_addr    <= x"00001010";  -- Store starting at end
        store_strb    <= "1111";       -- 4 bytes: [0x1010, 0x1014) - adjacent, no overlap
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '0', "No flush when store adjacent (starts at end)");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 10: Single byte store in pipeline range
        -----------------------------------------------------------------
        report "Test 10: Single byte store in pipeline range";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001010";  -- Range: [0x1000, 0x1010)
        store_addr    <= x"0000100F";  -- Last byte of range
        store_strb    <= "0001";       -- 1 byte at offset 0: [0x100F, 0x1010)
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '1', "Flush on single byte store at last byte");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 11: Large pipeline range with small store
        -----------------------------------------------------------------
        report "Test 11: Large pipeline range with small store";
        pipeline_valid <= '1';
        pipeline_base <= x"00000100";
        pipeline_end  <= x"00000200";  -- 256-byte range
        store_addr    <= x"00000180";  -- Middle of range
        store_strb    <= "0011";       -- 2 bytes at offset 0
        store_valid   <= '1';
        wait for 1 ns;
        check(smc_flush = '1', "Flush on small store in large range");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 12: Empty pipeline range (base == end)
        -----------------------------------------------------------------
        report "Test 12: Empty pipeline range";
        pipeline_valid <= '1';
        pipeline_base <= x"00001000";
        pipeline_end  <= x"00001000";  -- Empty range
        store_addr    <= x"00001000";
        store_strb    <= "1111";
        store_valid   <= '1';
        wait for 1 ns;
        -- Empty range means no overlap possible
        check(smc_flush = '0', "No flush on empty pipeline range");
        store_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- All Tests Passed
        -----------------------------------------------------------------
        report "=== ALL SMC DETECTOR TESTS PASSED ===" severity note;
        finish;
    end process;

end architecture sim;
