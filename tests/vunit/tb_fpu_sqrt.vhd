-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 FPU Iterative Square Root Unit Testbench
-- VHDL-2008
-- Tests fpu_sqrt entity against known expected values.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_fpu_sqrt is
end entity tb_fpu_sqrt;

architecture sim of tb_fpu_sqrt is

    constant CLK_PERIOD : time := 10 ns;

    signal clk    : std_logic := '0';
    signal rst    : std_logic := '1';
    signal start  : std_logic := '0';
    signal a_in   : fpu_reg_t := (others => '0');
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

    -- Run one sqrt test
    procedure run_sqrt(
        signal clk_s   : in  std_logic;
        signal start_s : out std_logic;
        signal a_s     : out fpu_reg_t;
        signal done_s  : in  std_logic;
        a_val          : fpu_reg_t
    ) is
    begin
        a_s <= a_val;
        start_s <= '1';
        wait until rising_edge(clk_s);
        start_s <= '0';
        while done_s /= '1' loop
            wait until rising_edge(clk_s);
        end loop;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.fpu_sqrt
        port map (
            clk    => clk,
            rst    => rst,
            start  => start,
            a      => a_in,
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
        -- Test 1: sqrt(1.0) = 1.0
        -----------------------------------------------------------------
        report "Test 1: sqrt(1.0) = 1.0";
        run_sqrt(clk, start, a_in, done, make_one(16383));
        exp_val := make_one(16383);
        check_vec(result, exp_val, "sqrt(1.0)");
        check(flags.ie = '0', "sqrt(1) no IE");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 2: sqrt(4.0) = 2.0
        -----------------------------------------------------------------
        report "Test 2: sqrt(4.0) = 2.0";
        -- 4.0 = exp=16385, mant=1.0
        run_sqrt(clk, start, a_in, done, make_one(16385));
        exp_val := make_one(16384);  -- 2.0
        check_vec(result, exp_val, "sqrt(4.0)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 3: sqrt(0.25) = 0.5
        -----------------------------------------------------------------
        report "Test 3: sqrt(0.25) = 0.5";
        -- 0.25 = exp=16381, mant=1.0
        run_sqrt(clk, start, a_in, done, make_one(16381));
        exp_val := make_one(16382);  -- 0.5
        check_vec(result, exp_val, "sqrt(0.25)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 4: sqrt(+0) = +0
        -----------------------------------------------------------------
        report "Test 4: sqrt(+0) = +0";
        run_sqrt(clk, start, a_in, done, EXT80_POS_ZERO);
        check_vec(result, EXT80_POS_ZERO, "sqrt(+0)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 5: sqrt(-0) = -0
        -----------------------------------------------------------------
        report "Test 5: sqrt(-0) = -0";
        run_sqrt(clk, start, a_in, done, EXT80_NEG_ZERO);
        check_vec(result, EXT80_NEG_ZERO, "sqrt(-0)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 6: sqrt(+Inf) = +Inf
        -----------------------------------------------------------------
        report "Test 6: sqrt(+Inf) = +Inf";
        run_sqrt(clk, start, a_in, done, EXT80_POS_INF);
        check_vec(result, EXT80_POS_INF, "sqrt(+Inf)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 7: sqrt(-1.0) = NaN (Invalid)
        -----------------------------------------------------------------
        report "Test 7: sqrt(-1.0) = NaN";
        run_sqrt(clk, start, a_in, done, make_one(16383, '1'));
        check_vec(result, EXT80_INDEF_QNAN, "sqrt(-1)");
        check(flags.ie = '1', "sqrt(-1) IE");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 8: sqrt(NaN) = NaN
        -----------------------------------------------------------------
        report "Test 8: sqrt(NaN) = NaN";
        run_sqrt(clk, start, a_in, done, EXT80_INDEF_QNAN);
        -- QNaN propagation: result should be QNaN with bit 62 set
        check(result(78 downto 64) = "111111111111111", "sqrt(NaN) exp");
        check(result(62) = '1', "sqrt(NaN) QNaN bit");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 9: sqrt(-Inf) = NaN (Invalid)
        -----------------------------------------------------------------
        report "Test 9: sqrt(-Inf) = NaN";
        run_sqrt(clk, start, a_in, done, EXT80_NEG_INF);
        check_vec(result, EXT80_INDEF_QNAN, "sqrt(-Inf)");
        check(flags.ie = '1', "sqrt(-Inf) IE");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- Test 10: sqrt(16.0) = 4.0
        -----------------------------------------------------------------
        report "Test 10: sqrt(16.0) = 4.0";
        -- 16.0 = exp=16387, mant=1.0
        run_sqrt(clk, start, a_in, done, make_one(16387));
        exp_val := make_one(16385);  -- 4.0
        check_vec(result, exp_val, "sqrt(16.0)");
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        report "=== ALL FPU_SQRT TESTS PASSED ===";
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
