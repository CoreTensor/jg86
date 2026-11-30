-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 FPU Pipelined Multiply Unit Testbench
-- VHDL-2008
-- Tests fpu_mul entity against known expected values.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_fpu_mul is
end entity tb_fpu_mul;

architecture sim of tb_fpu_mul is

    constant CLK_PERIOD : time := 10 ns;

    signal clk    : std_logic := '0';
    signal rst    : std_logic := '1';
    signal start  : std_logic := '0';
    signal a_in   : fpu_reg_t := (others => '0');
    signal b_in   : fpu_reg_t := (others => '0');
    signal rmode  : std_logic_vector(1 downto 0) := "00";
    signal result : fpu_reg_t;
    signal flags  : fpu_exception_t;
    signal done   : std_logic;
    signal busy   : std_logic;

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition report "FAIL: " & msg severity failure;
    end procedure;

    procedure check_vec(actual, expected : std_logic_vector; msg : string) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) & " got " & to_hstring(actual));
    end procedure;

    function make_ext80(sign : std_logic; exp : natural;
                        mant : std_logic_vector(63 downto 0)) return fpu_reg_t is
        variable r : fpu_reg_t;
    begin
        r(79) := sign;
        r(78 downto 64) := std_logic_vector(to_unsigned(exp, 15));
        r(63 downto 0) := mant;
        return r;
    end function;

    function make_one(exp : natural; sign : std_logic := '0') return fpu_reg_t is
    begin
        return make_ext80(sign, exp, x"8000000000000000");
    end function;

    function make_two(sign : std_logic := '0') return fpu_reg_t is
    begin
        return make_one(16384, sign);
    end function;

    -- Run one multiply test: assert start, wait for done, check result
    procedure run_mul(
        signal clk_s   : in  std_logic;
        signal start_s : out std_logic;
        signal a_s     : out fpu_reg_t;
        signal b_s     : out fpu_reg_t;
        signal done_s  : in  std_logic;
        a_val, b_val   : fpu_reg_t
    ) is
    begin
        a_s <= a_val;
        b_s <= b_val;
        start_s <= '1';
        wait until rising_edge(clk_s);
        start_s <= '0';
        -- Wait for done
        while done_s /= '1' loop
            wait until rising_edge(clk_s);
        end loop;
        -- done_s is high this cycle; result is valid
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.fpu_mul
        port map (
            clk    => clk,
            rst    => rst,
            start  => start,
            a      => a_in,
            b      => b_in,
            rmode  => rmode,
            result => result,
            flags  => flags,
            done   => done,
            busy   => busy
        );

    test_proc : process
        variable exp_val : fpu_reg_t;
    begin
        -- Reset
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 1: 1.0 * 1.0 = 1.0
        -----------------------------------------------------------------
        report "Test 1: 1.0 * 1.0 = 1.0";
        run_mul(clk, start, a_in, b_in, done, make_one(16383), make_one(16383));
        exp_val := make_one(16383);
        check_vec(result, exp_val, "1.0 * 1.0");
        check(flags.ie = '0', "1*1 no IE");
        wait until rising_edge(clk);  -- Let DONE_ST->IDLE transition

        -----------------------------------------------------------------
        -- Test 2: 2.0 * 2.0 = 4.0
        -----------------------------------------------------------------
        report "Test 2: 2.0 * 2.0 = 4.0";
        run_mul(clk, start, a_in, b_in, done, make_two, make_two);
        exp_val := make_one(16385);  -- 4.0
        check_vec(result, exp_val, "2.0 * 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 3: 1.5 * 2.0 = 3.0
        -----------------------------------------------------------------
        report "Test 3: 1.5 * 2.0 = 3.0";
        run_mul(clk, start, a_in, b_in, done,
                make_ext80('0', 16383, x"C000000000000000"),  -- 1.5
                make_two);
        exp_val := make_ext80('0', 16384, x"C000000000000000");  -- 3.0
        check_vec(result, exp_val, "1.5 * 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 4: Sign: (+) * (-) = (-)
        -----------------------------------------------------------------
        report "Test 4: 2.0 * (-2.0) = -4.0";
        run_mul(clk, start, a_in, b_in, done, make_two('0'), make_two('1'));
        exp_val := make_one(16385, '1');  -- -4.0
        check_vec(result, exp_val, "2.0 * (-2.0)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 5: Sign: (-) * (-) = (+)
        -----------------------------------------------------------------
        report "Test 5: (-2.0) * (-2.0) = 4.0";
        run_mul(clk, start, a_in, b_in, done, make_two('1'), make_two('1'));
        exp_val := make_one(16385, '0');  -- 4.0
        check_vec(result, exp_val, "(-2.0) * (-2.0)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 6: 0 * 2.0 = +0
        -----------------------------------------------------------------
        report "Test 6: 0 * 2.0 = +0";
        run_mul(clk, start, a_in, b_in, done, EXT80_POS_ZERO, make_two);
        check_vec(result, EXT80_POS_ZERO, "0 * 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 7: 2.0 * 0 = +0
        -----------------------------------------------------------------
        report "Test 7: 2.0 * 0 = +0";
        run_mul(clk, start, a_in, b_in, done, make_two, EXT80_POS_ZERO);
        check_vec(result, EXT80_POS_ZERO, "2.0 * 0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 8: +Inf * 2.0 = +Inf
        -----------------------------------------------------------------
        report "Test 8: +Inf * 2.0 = +Inf";
        run_mul(clk, start, a_in, b_in, done, EXT80_POS_INF, make_two);
        check_vec(result, EXT80_POS_INF, "+Inf * 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 9: +Inf * 0 = NaN (Invalid)
        -----------------------------------------------------------------
        report "Test 9: +Inf * 0 = NaN";
        run_mul(clk, start, a_in, b_in, done, EXT80_POS_INF, EXT80_POS_ZERO);
        check_vec(result, EXT80_INDEF_QNAN, "+Inf * 0");
        check(flags.ie = '1', "Inf*0 IE");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 10: NaN propagation
        -----------------------------------------------------------------
        report "Test 10: NaN * 2.0 = NaN";
        run_mul(clk, start, a_in, b_in, done, EXT80_INDEF_QNAN, make_two);
        check_vec(result, EXT80_INDEF_QNAN, "NaN * 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 11: 0 * 0 = +0
        -----------------------------------------------------------------
        report "Test 11: 0 * 0 = +0";
        run_mul(clk, start, a_in, b_in, done, EXT80_POS_ZERO, EXT80_POS_ZERO);
        check_vec(result, EXT80_POS_ZERO, "0 * 0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 12: (-2.0) * (+1.0) = -2.0
        -----------------------------------------------------------------
        report "Test 12: (-2.0) * 1.0 = -2.0";
        run_mul(clk, start, a_in, b_in, done, make_two('1'), make_one(16383));
        exp_val := make_two('1');  -- -2.0
        check_vec(result, exp_val, "(-2.0) * 1.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 12b: 1.5 * 1.5 = 2.25 (mantissa overflow: prod bit 127 set)
        -----------------------------------------------------------------
        report "Test 12b: 1.5 * 1.5 = 2.25 (mantissa overflow path)";
        run_mul(clk, start, a_in, b_in, done,
                make_ext80('0', 16383, x"C000000000000000"),
                make_ext80('0', 16383, x"C000000000000000"));
        exp_val := make_ext80('0', 16384, x"9000000000000000");
        check_vec(result, exp_val, "1.5 * 1.5 = 2.25");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 13: 2^50 * 2^50 = 2^100
        -----------------------------------------------------------------
        report "Test 13: 2^50 * 2^50 = 2^100";
        run_mul(clk, start, a_in, b_in, done, make_one(16433), make_one(16433));
        exp_val := make_one(16483);
        check_vec(result, exp_val, "2^50 * 2^50");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        report "=== ALL FPU_MUL TESTS PASSED ===";
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
