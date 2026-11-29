-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 FPU Iterative Division Unit Testbench
-- VHDL-2008
-- Tests fpu_div entity against known expected values.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_fpu_div is
end entity tb_fpu_div;

architecture sim of tb_fpu_div is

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

    -- Run one division test: assert start, wait for done, check result
    procedure run_div(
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

    dut : entity work.fpu_div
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
        -- Test 1: 1.0 / 1.0 = 1.0
        -----------------------------------------------------------------
        report "Test 1: 1.0 / 1.0 = 1.0";
        run_div(clk, start, a_in, b_in, done, make_one(16383), make_one(16383));
        exp_val := make_one(16383);
        check_vec(result, exp_val, "1.0 / 1.0");
        check(flags.ie = '0', "1/1 no IE");
        check(flags.ze = '0', "1/1 no ZE");
        wait until rising_edge(clk);  -- Let DONE_ST->IDLE transition

        -----------------------------------------------------------------
        -- Test 2: 4.0 / 2.0 = 2.0
        -----------------------------------------------------------------
        report "Test 2: 4.0 / 2.0 = 2.0";
        run_div(clk, start, a_in, b_in, done, make_one(16385), make_two);
        exp_val := make_two;
        check_vec(result, exp_val, "4.0 / 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 3: 2.0 / 4.0 = 0.5
        -----------------------------------------------------------------
        report "Test 3: 2.0 / 4.0 = 0.5";
        run_div(clk, start, a_in, b_in, done, make_two, make_one(16385));
        exp_val := make_one(16382);  -- 0.5
        check_vec(result, exp_val, "2.0 / 4.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 4: Sign: (+) / (-) = (-)
        -----------------------------------------------------------------
        report "Test 4: 4.0 / (-2.0) = -2.0";
        run_div(clk, start, a_in, b_in, done, make_one(16385, '0'), make_two('1'));
        exp_val := make_two('1');
        check_vec(result, exp_val, "4.0 / (-2.0)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 5: Sign: (-) / (-) = (+)
        -----------------------------------------------------------------
        report "Test 5: (-4.0) / (-2.0) = 2.0";
        run_div(clk, start, a_in, b_in, done, make_one(16385, '1'), make_two('1'));
        exp_val := make_two('0');
        check_vec(result, exp_val, "(-4.0) / (-2.0)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 6: 0 / 2.0 = 0
        -----------------------------------------------------------------
        report "Test 6: 0 / 2.0 = 0";
        run_div(clk, start, a_in, b_in, done, EXT80_POS_ZERO, make_two);
        check_vec(result, EXT80_POS_ZERO, "0 / 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 7: 2.0 / 0 = +Inf (ZE)
        -----------------------------------------------------------------
        report "Test 7: 2.0 / 0 = +Inf";
        run_div(clk, start, a_in, b_in, done, make_two, EXT80_POS_ZERO);
        check_vec(result, EXT80_POS_INF, "2.0 / 0");
        check(flags.ze = '1', "2.0/0 ZE");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 8: 0 / 0 = NaN (Invalid)
        -----------------------------------------------------------------
        report "Test 8: 0 / 0 = NaN";
        run_div(clk, start, a_in, b_in, done, EXT80_POS_ZERO, EXT80_POS_ZERO);
        check_vec(result, EXT80_INDEF_QNAN, "0 / 0");
        check(flags.ie = '1', "0/0 IE");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 9: +Inf / 2.0 = +Inf
        -----------------------------------------------------------------
        report "Test 9: +Inf / 2.0 = +Inf";
        run_div(clk, start, a_in, b_in, done, EXT80_POS_INF, make_two);
        check_vec(result, EXT80_POS_INF, "+Inf / 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 10: 2.0 / +Inf = +0
        -----------------------------------------------------------------
        report "Test 10: 2.0 / +Inf = +0";
        run_div(clk, start, a_in, b_in, done, make_two, EXT80_POS_INF);
        check_vec(result, EXT80_POS_ZERO, "2.0 / +Inf");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 11: +Inf / +Inf = NaN (Invalid)
        -----------------------------------------------------------------
        report "Test 11: +Inf / +Inf = NaN";
        run_div(clk, start, a_in, b_in, done, EXT80_POS_INF, EXT80_POS_INF);
        check_vec(result, EXT80_INDEF_QNAN, "+Inf / +Inf");
        check(flags.ie = '1', "Inf/Inf IE");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 12: NaN propagation
        -----------------------------------------------------------------
        report "Test 12: NaN / 2.0 = NaN";
        run_div(clk, start, a_in, b_in, done, EXT80_INDEF_QNAN, make_two);
        check_vec(result, EXT80_INDEF_QNAN, "NaN / 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 13: 3.0 / 2.0 = 1.5
        -----------------------------------------------------------------
        report "Test 13: 3.0 / 2.0 = 1.5";
        run_div(clk, start, a_in, b_in, done,
                make_ext80('0', 16384, x"C000000000000000"),  -- 3.0
                make_two);
        exp_val := make_ext80('0', 16383, x"C000000000000000");  -- 1.5
        check_vec(result, exp_val, "3.0 / 2.0");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 14: 2^100 / 2^50 = 2^50
        -----------------------------------------------------------------
        report "Test 14: 2^100 / 2^50 = 2^50";
        run_div(clk, start, a_in, b_in, done, make_one(16483), make_one(16433));
        exp_val := make_one(16433);
        check_vec(result, exp_val, "2^100 / 2^50");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 15: Denormal / denormal with 2+ leading zeros in quotient
        -- Mantissa ratio 1/4 → quotient bits 66:65 = '00', triggers
        -- normalization path that was broken by signal/variable mix.
        -----------------------------------------------------------------
        report "Test 15: denormal(bit60) / denormal(bit62) = 0.25";
        run_div(clk, start, a_in, b_in, done,
                make_ext80('0', 0, x"1000000000000000"),  -- denormal, bit 60
                make_ext80('0', 0, x"4000000000000000")); -- denormal, bit 62
        exp_val := make_ext80('0', 16381, x"8000000000000000");  -- 0.25
        check_vec(result, exp_val, "denorm/denorm 2-leading-zeros");
        check(flags.de = '1', "denorm/denorm DE flag");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        report "=== ALL FPU_DIV TESTS PASSED ===";
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
