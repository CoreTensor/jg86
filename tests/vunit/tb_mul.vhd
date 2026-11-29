-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- G6 jg86 Registered Integer Multiply Unit Testbench
-- VHDL-2008
-- Tests jg86_mul entity for unsigned (MUL) and signed (IMUL) multiply.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_mul is
end entity tb_mul;

architecture sim of tb_mul is

    constant CLK_PERIOD : time := 10 ns;

    signal clk       : std_logic := '0';
    signal rst       : std_logic := '1';
    signal start     : std_logic := '0';
    signal is_signed : std_logic := '0';
    signal op_size   : std_logic_vector(1 downto 0) := "10";
    signal a_in      : word_t := (others => '0');
    signal b_in      : word_t := (others => '0');
    signal result_lo : word_t;
    signal result_hi : word_t;
    signal done      : std_logic;
    signal busy      : std_logic;

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition report "FAIL: " & msg severity failure;
    end procedure;

    procedure check_word(actual, expected : word_t; msg : string) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) & " got " & to_hstring(actual));
    end procedure;

    -- Run one multiply test
    procedure run_mul(
        signal clk_s    : in  std_logic;
        signal start_s  : out std_logic;
        signal is_s_s   : out std_logic;
        signal sz_s     : out std_logic_vector(1 downto 0);
        signal a_s      : out word_t;
        signal b_s      : out word_t;
        signal done_s   : in  std_logic;
        a_val, b_val    : word_t;
        signed_v        : std_logic;
        size_v          : std_logic_vector(1 downto 0)
    ) is
    begin
        a_s <= a_val;
        b_s <= b_val;
        is_s_s <= signed_v;
        sz_s <= size_v;
        start_s <= '1';
        wait until rising_edge(clk_s);
        start_s <= '0';
        while done_s /= '1' loop
            wait until rising_edge(clk_s);
        end loop;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.jg86_mul
        port map (
            clk       => clk,
            rst       => rst,
            start     => start,
            is_signed => is_signed,
            op_size   => op_size,
            a         => a_in,
            b         => b_in,
            result_lo => result_lo,
            result_hi => result_hi,
            done      => done,
            busy      => busy
        );

    test_proc : process
    begin
        -- Reset
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Unsigned 32-bit tests
        -----------------------------------------------------------------
        report "Test 1: unsigned 0 * 0 = 0";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"00000000", x"00000000", '0', "10");
        check_word(result_lo, x"00000000", "0*0 lo");
        check_word(result_hi, x"00000000", "0*0 hi");
        wait until rising_edge(clk);

        report "Test 2: unsigned 1 * 1 = 1";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"00000001", x"00000001", '0', "10");
        check_word(result_lo, x"00000001", "1*1 lo");
        check_word(result_hi, x"00000000", "1*1 hi");
        wait until rising_edge(clk);

        report "Test 3: unsigned 7 * 5 = 35";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"00000007", x"00000005", '0', "10");
        check_word(result_lo, x"00000023", "7*5 lo");
        check_word(result_hi, x"00000000", "7*5 hi");
        wait until rising_edge(clk);

        report "Test 4: unsigned 0xFFFFFFFF * 2 = 0x1_FFFFFFFE";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"FFFFFFFF", x"00000002", '0', "10");
        check_word(result_lo, x"FFFFFFFE", "max*2 lo");
        check_word(result_hi, x"00000001", "max*2 hi");
        wait until rising_edge(clk);

        report "Test 5: unsigned 0xFFFFFFFF * 0xFFFFFFFF";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"FFFFFFFF", x"FFFFFFFF", '0', "10");
        check_word(result_lo, x"00000001", "max*max lo");
        check_word(result_hi, x"FFFFFFFE", "max*max hi");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Signed 32-bit tests
        -----------------------------------------------------------------
        report "Test 6: signed 3 * 4 = 12";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"00000003", x"00000004", '1', "10");
        check_word(result_lo, x"0000000C", "3*4 lo");
        check_word(result_hi, x"00000000", "3*4 hi");
        wait until rising_edge(clk);

        report "Test 7: signed (-1) * (-1) = 1";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"FFFFFFFF", x"FFFFFFFF", '1', "10");
        check_word(result_lo, x"00000001", "-1*-1 lo");
        check_word(result_hi, x"00000000", "-1*-1 hi");
        wait until rising_edge(clk);

        report "Test 8: signed (-2) * 3 = -6";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"FFFFFFFE", x"00000003", '1', "10");
        check_word(result_lo, x"FFFFFFFA", "-2*3 lo");
        check_word(result_hi, x"FFFFFFFF", "-2*3 hi");
        wait until rising_edge(clk);

        report "Test 9: signed 0x7FFFFFFF * 2 = 0x0_FFFFFFFE";
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"7FFFFFFF", x"00000002", '1', "10");
        check_word(result_lo, x"FFFFFFFE", "max_pos*2 lo");
        check_word(result_hi, x"00000000", "max_pos*2 hi");
        wait until rising_edge(clk);

        report "Test 10: signed INT_MIN * (-1) = INT_MIN (wraps in 64-bit)";
        -- 0x80000000 * 0xFFFFFFFF (as signed) = 0x00000000_80000000
        run_mul(clk, start, is_signed, op_size, a_in, b_in, done,
                x"80000000", x"FFFFFFFF", '1', "10");
        check_word(result_lo, x"80000000", "INT_MIN*-1 lo");
        check_word(result_hi, x"00000000", "INT_MIN*-1 hi");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        report "=== ALL MUL TESTS PASSED ===";
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
