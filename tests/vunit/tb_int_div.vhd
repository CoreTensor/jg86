-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- G6 jg86 Sequential Integer Divide Unit Testbench
-- VHDL-2008
-- Tests jg86_div entity for unsigned (DIV) and signed (IDIV) division.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_int_div is
end entity tb_int_div;

architecture sim of tb_int_div is

    constant CLK_PERIOD : time := 10 ns;

    signal clk         : std_logic := '0';
    signal rst         : std_logic := '1';
    signal start       : std_logic := '0';
    signal is_signed   : std_logic := '0';
    signal op_size     : std_logic_vector(1 downto 0) := "10";
    signal a_in        : word_t := (others => '0');
    signal b_in        : word_t := (others => '0');
    signal dvd_hi_in   : word_t := (others => '0');
    signal result_lo   : word_t;
    signal result_hi   : word_t;
    signal div_error   : std_logic;
    signal done        : std_logic;
    signal busy        : std_logic;

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition report "FAIL: " & msg severity failure;
    end procedure;

    procedure check_word(actual, expected : word_t; msg : string) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) & " got " & to_hstring(actual));
    end procedure;

    -- Run one divide test
    procedure run_div(
        signal clk_s      : in  std_logic;
        signal start_s    : out std_logic;
        signal is_s_s     : out std_logic;
        signal sz_s       : out std_logic_vector(1 downto 0);
        signal a_s        : out word_t;
        signal b_s        : out word_t;
        signal dhi_s      : out word_t;
        signal done_s     : in  std_logic;
        a_val, b_val      : word_t;
        dhi_val           : word_t;
        signed_v          : std_logic;
        size_v            : std_logic_vector(1 downto 0)
    ) is
    begin
        a_s <= a_val;
        b_s <= b_val;
        dhi_s <= dhi_val;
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

    dut : entity work.jg86_div
        port map (
            clk         => clk,
            rst         => rst,
            start       => start,
            is_signed   => is_signed,
            op_size     => op_size,
            a           => a_in,
            b           => b_in,
            dividend_hi => dvd_hi_in,
            result_lo   => result_lo,
            result_hi   => result_hi,
            div_error   => div_error,
            done        => done,
            busy        => busy
        );

    test_proc : process
    begin
        -- Reset
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Unsigned 32-bit DIV tests
        -----------------------------------------------------------------
        report "Test 1: 32-bit DIV 10 / 3 = 3 rem 1";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000000A", x"00000003", x"00000000", '0', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00000003", "10/3 quot");
        check_word(result_hi, x"00000001", "10/3 rem");
        wait until rising_edge(clk);

        report "Test 2: 32-bit DIV 0 / 5 = 0 rem 0";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000000", x"00000005", x"00000000", '0', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00000000", "0/5 quot");
        check_word(result_hi, x"00000000", "0/5 rem");
        wait until rising_edge(clk);

        report "Test 3: 32-bit DIV 7 / 1 = 7 rem 0";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000007", x"00000001", x"00000000", '0', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00000007", "7/1 quot");
        check_word(result_hi, x"00000000", "7/1 rem");
        wait until rising_edge(clk);

        report "Test 4: 32-bit DIV 0xFFFFFFFF / 2 = 0x7FFFFFFF rem 1";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"FFFFFFFF", x"00000002", x"00000000", '0', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"7FFFFFFF", "max/2 quot");
        check_word(result_hi, x"00000001", "max/2 rem");
        wait until rising_edge(clk);

        report "Test 5: 32-bit DIV with EDX:EAX = 0x00000001:00000000 / 3";
        -- 0x100000000 / 3 = 0x55555555 rem 1
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000000", x"00000003", x"00000001", '0', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"55555555", "4G/3 quot");
        check_word(result_hi, x"00000001", "4G/3 rem");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Divide-by-zero tests
        -----------------------------------------------------------------
        report "Test 6: 32-bit DIV by zero";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000000A", x"00000000", x"00000000", '0', "10");
        check(div_error = '1', "div-by-zero error");
        wait until rising_edge(clk);

        report "Test 7: 8-bit DIV by zero";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000000A", x"00000000", x"00000000", '0', "00");
        check(div_error = '1', "8-bit div-by-zero error");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Overflow tests
        -----------------------------------------------------------------
        report "Test 8: 32-bit DIV overflow (EDX >= divisor)";
        -- EDX=5, EAX=0, divisor=3 -> quotient > 32 bits
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000000", x"00000003", x"00000005", '0', "10");
        check(div_error = '1', "overflow error");
        wait until rising_edge(clk);

        report "Test 9: 8-bit DIV overflow (AX=0x0100 / 1 = 256, doesn't fit in 8 bits)";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000100", x"00000001", x"00000000", '0', "00");
        check(div_error = '1', "8-bit overflow error");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Unsigned 8-bit DIV tests
        -----------------------------------------------------------------
        report "Test 10: 8-bit DIV AX=0x000A / 3 = quot=3, rem=1 (AX = 0x0103)";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000000A", x"00000003", x"00000000", '0', "00");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00000103", "8-bit 10/3 packed");
        check_word(result_hi, x"00000000", "8-bit result_hi zero");
        wait until rising_edge(clk);

        report "Test 11: 8-bit DIV AX=0x00FF / 2 = quot=127, rem=1 (AX = 0x017F)";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"000000FF", x"00000002", x"00000000", '0', "00");
        check(div_error = '0', "no error");
        check_word(result_lo, x"0000017F", "8-bit 255/2 packed");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Unsigned 16-bit DIV tests
        -----------------------------------------------------------------
        report "Test 12: 16-bit DIV DX:AX=0x0000:000A / 3 = quot=3, rem=1";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000000A", x"00000003", x"00000000", '0', "01");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00000003", "16-bit 10/3 quot");
        check_word(result_hi, x"00000001", "16-bit 10/3 rem");
        wait until rising_edge(clk);

        report "Test 13: 16-bit DIV DX:AX=0x0001:0000 / 3 = quot=0x5555, rem=1";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000000", x"00000003", x"00000001", '0', "01");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00005555", "16-bit 64K/3 quot");
        check_word(result_hi, x"00000001", "16-bit 64K/3 rem");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Signed 32-bit IDIV tests
        -----------------------------------------------------------------
        report "Test 14: 32-bit IDIV 10 / 3 = 3 rem 1";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000000A", x"00000003", x"00000000", '1', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00000003", "IDIV 10/3 quot");
        check_word(result_hi, x"00000001", "IDIV 10/3 rem");
        wait until rising_edge(clk);

        report "Test 15: 32-bit IDIV (-10) / 3 = -3 rem -1";
        -- EDX:EAX = -10 = 0xFFFFFFFF:FFFFFFF6
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"FFFFFFF6", x"00000003", x"FFFFFFFF", '1', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"FFFFFFFD", "IDIV -10/3 quot (-3)");
        check_word(result_hi, x"FFFFFFFF", "IDIV -10/3 rem (-1)");
        wait until rising_edge(clk);

        report "Test 16: 32-bit IDIV 10 / (-3) = -3 rem 1";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000000A", x"FFFFFFFD", x"00000000", '1', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"FFFFFFFD", "IDIV 10/-3 quot (-3)");
        check_word(result_hi, x"00000001", "IDIV 10/-3 rem (1)");
        wait until rising_edge(clk);

        report "Test 17: 32-bit IDIV (-10) / (-3) = 3 rem -1";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"FFFFFFF6", x"FFFFFFFD", x"FFFFFFFF", '1', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00000003", "IDIV -10/-3 quot (3)");
        check_word(result_hi, x"FFFFFFFF", "IDIV -10/-3 rem (-1)");
        wait until rising_edge(clk);

        report "Test 18: 32-bit IDIV INT_MIN / (-1) = overflow";
        -- EDX:EAX = -2147483648 = 0xFFFFFFFF:80000000, divisor = -1
        -- quotient = +2147483648 > INT_MAX = overflow
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"80000000", x"FFFFFFFF", x"FFFFFFFF", '1', "10");
        check(div_error = '1', "IDIV INT_MIN/-1 overflow");
        wait until rising_edge(clk);

        report "Test 19: 32-bit IDIV (-2147483648) / 1 = -2147483648 (fits)";
        -- EDX:EAX = 0xFFFFFFFF:80000000, divisor = 1
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"80000000", x"00000001", x"FFFFFFFF", '1', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"80000000", "IDIV -2G/1 quot");
        check_word(result_hi, x"00000000", "IDIV -2G/1 rem");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Signed 8-bit IDIV tests
        -----------------------------------------------------------------
        report "Test 20: 8-bit IDIV AX=(-10) / 3 = -3 rem -1";
        -- AX = 0xFFF6 = -10 (signed 16-bit), divisor = 3
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000FFF6", x"00000003", x"00000000", '1', "00");
        check(div_error = '0', "no error");
        -- AL = -3 = 0xFD, AH = -1 = 0xFF -> AX = 0xFFFD
        check_word(result_lo, x"0000FFFD", "8-bit IDIV -10/3 packed");
        wait until rising_edge(clk);

        report "Test 21: 8-bit IDIV AX=127 / 1 = 127 rem 0";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000007F", x"00000001", x"00000000", '1', "00");
        check(div_error = '0', "no error");
        check_word(result_lo, x"0000007F", "8-bit IDIV 127/1 packed");
        wait until rising_edge(clk);

        report "Test 22: 8-bit IDIV AX=128 / 1 = overflow (128 > 127)";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000080", x"00000001", x"00000000", '1', "00");
        check(div_error = '1', "8-bit IDIV overflow");
        wait until rising_edge(clk);

        report "Test 23: 8-bit IDIV AX=(-128) / 1 = -128 rem 0 (fits)";
        -- AX = 0xFF80 = -128 (signed 16-bit)
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000FF80", x"00000001", x"00000000", '1', "00");
        check(div_error = '0', "no error");
        -- AL = -128 = 0x80, AH = 0 -> AX = 0x0080
        check_word(result_lo, x"00000080", "8-bit IDIV -128/1 packed");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Signed 16-bit IDIV tests
        -----------------------------------------------------------------
        report "Test 24: 16-bit IDIV DX:AX=(-1000) / 7 = -142 rem -6";
        -- DX:AX = -1000 = 0xFFFFFC18
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000FC18", x"00000007", x"0000FFFF", '1', "01");
        check(div_error = '0', "no error");
        -- quot = -142 = 0xFF72, rem = -6 = 0xFFFA
        check_word(result_lo, x"0000FF72", "16-bit IDIV -1000/7 quot");
        check_word(result_hi, x"0000FFFA", "16-bit IDIV -1000/7 rem");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Back-to-back test (verifies state cleanup)
        -----------------------------------------------------------------
        report "Test 25: back-to-back divisions";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000064", x"0000000A", x"00000000", '0', "10");
        check(div_error = '0', "b2b-1 no error");
        check_word(result_lo, x"0000000A", "100/10 quot");
        -- Don't wait extra cycle -- immediately start next
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000015", x"00000005", x"00000000", '0', "10");
        check(div_error = '0', "b2b-2 no error");
        check_word(result_lo, x"00000004", "21/5 quot (b2b)");
        check_word(result_hi, x"00000001", "21/5 rem (b2b)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- IDIV by zero
        -----------------------------------------------------------------
        report "Test 26: 32-bit IDIV by zero";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"0000000A", x"00000000", x"00000000", '1', "10");
        check(div_error = '1', "IDIV div-by-zero error");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Edge case: 1 / 1 = 1 rem 0
        -----------------------------------------------------------------
        report "Test 27: 32-bit DIV 1 / 1 = 1 rem 0";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000001", x"00000001", x"00000000", '0', "10");
        check(div_error = '0', "no error");
        check_word(result_lo, x"00000001", "1/1 quot");
        check_word(result_hi, x"00000000", "1/1 rem");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- 16-bit overflow: DX:AX too large for 16-bit quotient
        -----------------------------------------------------------------
        report "Test 28: 16-bit DIV overflow (DX=1, AX=0, divisor=1 -> quot=0x10000)";
        run_div(clk, start, is_signed, op_size, a_in, b_in, dvd_hi_in, done,
                x"00000000", x"00000001", x"00000001", '0', "01");
        check(div_error = '1', "16-bit overflow");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        report "=== ALL INT_DIV TESTS PASSED ===";
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
