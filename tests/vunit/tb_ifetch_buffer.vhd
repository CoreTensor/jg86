-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Instruction Fetch Buffer Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

use work.pkg_types.all;
use work.frontend_pkg.all;

entity tb_ifetch_buffer is
end entity tb_ifetch_buffer;

architecture sim of tb_ifetch_buffer is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- Fill interface
    signal fill_en         : std_logic := '0';
    signal fill_data       : icache_line_t := (others => '0');
    signal fill_offset     : icache_offset_t := (others => '0');
    signal fill_valid_bytes: unsigned(5 downto 0) := (others => '0');

    -- Consume interface
    signal consume_bytes   : unsigned(3 downto 0) := (others => '0');
    signal consume_en      : std_logic := '0';

    -- Output interface
    signal out_data        : std_logic_vector(119 downto 0);
    signal out_valid_bytes : unsigned(5 downto 0);

    -- Control interface
    signal flush           : std_logic := '0';
    signal empty           : std_logic;
    signal full            : std_logic;
    signal bytes_avail     : unsigned(5 downto 0);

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

    -- Create a test cache line with sequential byte values starting from base
    function make_test_line(base : natural) return icache_line_t is
        variable result : icache_line_t;
    begin
        for i in 0 to 31 loop
            result(i * 8 + 7 downto i * 8) := std_logic_vector(to_unsigned((base + i) mod 256, 8));
        end loop;
        return result;
    end function;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.ifetch_buffer
        port map (
            clk             => clk,
            rst             => rst,
            fill_en         => fill_en,
            fill_data       => fill_data,
            fill_offset     => fill_offset,
            fill_valid_bytes=> fill_valid_bytes,
            consume_bytes   => consume_bytes,
            consume_en      => consume_en,
            out_data        => out_data,
            out_valid_bytes => out_valid_bytes,
            flush           => flush,
            empty           => empty,
            full            => full,
            bytes_avail     => bytes_avail
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
        variable expected_byte : std_logic_vector(7 downto 0);
    begin
        -- Wait for reset
        wait_clk(2);
        rst <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 1: Empty buffer status
        -----------------------------------------------------------------
        report "Test 1: Empty buffer status";
        check(empty = '1', "Buffer should be empty after reset");
        check(full = '0', "Buffer should not be full");
        check(bytes_avail = 0, "No bytes available");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 2: Fill from offset 0
        -----------------------------------------------------------------
        report "Test 2: Fill from offset 0";
        fill_data <= make_test_line(16#A0#);  -- Bytes A0, A1, A2, ...
        fill_offset <= "00000";  -- Offset 0
        fill_valid_bytes <= to_unsigned(16, 6);  -- 16 bytes
        fill_en <= '1';
        wait_clk;
        fill_en <= '0';
        wait for 1 ns;

        check(empty = '0', "Buffer should not be empty after fill");
        check(bytes_avail = 16, "Should have 16 bytes available");
        -- Check first byte
        expected_byte := x"A0";
        check(out_data(7 downto 0) = expected_byte, "First byte should be A0");
        -- Check second byte
        expected_byte := x"A1";
        check(out_data(15 downto 8) = expected_byte, "Second byte should be A1");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 3: Consume bytes
        -----------------------------------------------------------------
        report "Test 3: Consume bytes";
        consume_bytes <= to_unsigned(3, 4);  -- Consume 3 bytes
        consume_en <= '1';
        wait_clk;
        consume_en <= '0';
        wait for 1 ns;

        check(bytes_avail = 13, "Should have 13 bytes after consuming 3");
        -- First byte should now be A3
        expected_byte := x"A3";
        check(out_data(7 downto 0) = expected_byte, "First byte should be A3 after consume");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 4: Fill with offset
        -----------------------------------------------------------------
        report "Test 4: Fill with offset";
        fill_data <= make_test_line(16#B0#);  -- Bytes B0, B1, B2, ...
        fill_offset <= "00100";  -- Offset 4 (start from byte B4)
        fill_valid_bytes <= to_unsigned(10, 6);  -- 10 bytes
        fill_en <= '1';
        wait_clk;
        fill_en <= '0';
        wait for 1 ns;

        check(bytes_avail = 23, "Should have 13 + 10 = 23 bytes");
        -- First byte still A3 (from previous)
        expected_byte := x"A3";
        check(out_data(7 downto 0) = expected_byte, "First byte still A3");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 5: Consume all and check wraparound data
        -----------------------------------------------------------------
        report "Test 5: Consume and check new data";
        consume_bytes <= to_unsigned(13, 4);  -- Consume remaining original 13
        consume_en <= '1';
        wait_clk;
        consume_en <= '0';
        wait for 1 ns;

        check(bytes_avail = 10, "Should have 10 bytes (from B4 fill)");
        -- First byte should now be B4
        expected_byte := x"B4";
        check(out_data(7 downto 0) = expected_byte, "First byte should be B4");
        expected_byte := x"B5";
        check(out_data(15 downto 8) = expected_byte, "Second byte should be B5");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 6: Flush
        -----------------------------------------------------------------
        report "Test 6: Flush";
        flush <= '1';
        wait_clk;
        flush <= '0';
        wait for 1 ns;

        check(empty = '1', "Buffer should be empty after flush");
        check(bytes_avail = 0, "No bytes after flush");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 7: Fill to full
        -----------------------------------------------------------------
        report "Test 7: Fill to full";
        fill_data <= make_test_line(16#C0#);
        fill_offset <= "00000";
        fill_valid_bytes <= to_unsigned(32, 6);
        fill_en <= '1';
        wait_clk;
        fill_en <= '0';
        wait for 1 ns;

        check(full = '1', "Buffer should be full");
        check(bytes_avail = 32, "Should have 32 bytes");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 8: Consume all at once
        -----------------------------------------------------------------
        report "Test 8: Consume large chunk";
        consume_bytes <= to_unsigned(15, 4);  -- Consume max (15 bytes)
        consume_en <= '1';
        wait_clk;
        consume_en <= '0';
        wait for 1 ns;

        check(bytes_avail = 17, "Should have 32 - 15 = 17 bytes");
        -- First byte should be CF (C0 + 15)
        expected_byte := x"CF";
        check(out_data(7 downto 0) = expected_byte, "First byte should be CF");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 9: Simultaneous fill and consume
        -----------------------------------------------------------------
        report "Test 9: Simultaneous fill and consume";
        -- Current: 17 bytes, consume 10, fill 8 -> 15 bytes
        fill_data <= make_test_line(16#D0#);
        fill_offset <= "00000";
        fill_valid_bytes <= to_unsigned(8, 6);
        fill_en <= '1';
        consume_bytes <= to_unsigned(10, 4);
        consume_en <= '1';
        wait_clk;
        fill_en <= '0';
        consume_en <= '0';
        wait for 1 ns;

        check(bytes_avail = 15, "Should have 17 - 10 + 8 = 15 bytes");
        wait_clk;

        -----------------------------------------------------------------
        -- Done
        -----------------------------------------------------------------
        report "=== ALL IFETCH_BUFFER TESTS PASSED ===";
        stop(0);
    end process;

end architecture sim;
