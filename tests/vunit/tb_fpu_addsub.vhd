-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 FPU Add/Sub/Cmp/FrndInt Pipelined Unit Testbench
-- VHDL-2008
-- Tests fpu_addsub entity (3-stage FSM, replaces ext80_add/sub/cmp/frndint)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_fpu_addsub is
end entity tb_fpu_addsub;

architecture sim of tb_fpu_addsub is

    constant CLK_PERIOD : time := 10 ns;

    signal clk    : std_logic := '0';
    signal rst    : std_logic := '1';
    signal start  : std_logic := '0';
    signal op     : fpu_alu_op_t := FPU_OP_NOP;
    signal a      : fpu_reg_t := (others => '0');
    signal b      : fpu_reg_t := (others => '0');
    signal rmode  : std_logic_vector(1 downto 0) := "00";
    signal result : fpu_alu_result_t;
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

    -- Issue an operation and wait for done
    procedure do_op(
        signal clk_s   : in  std_logic;
        signal start_s : out std_logic;
        signal op_s    : out fpu_alu_op_t;
        signal a_s     : out fpu_reg_t;
        signal b_s     : out fpu_reg_t;
        signal rmode_s : out std_logic_vector(1 downto 0);
        signal done_s  : in  std_logic;
        the_op  : fpu_alu_op_t;
        the_a   : fpu_reg_t;
        the_b   : fpu_reg_t;
        the_rm  : std_logic_vector(1 downto 0)
    ) is
    begin
        op_s    <= the_op;
        a_s     <= the_a;
        b_s     <= the_b;
        rmode_s <= the_rm;
        start_s <= '1';
        wait until rising_edge(clk_s);
        start_s <= '0';
        -- Wait for done (max 10 cycles)
        for i in 0 to 9 loop
            wait until rising_edge(clk_s);
            if done_s = '1' then
                return;
            end if;
        end loop;
        check(false, "Timeout waiting for done");
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.fpu_addsub
        port map (
            clk    => clk,
            rst    => rst,
            start  => start,
            op     => op,
            a      => a,
            b      => b,
            rmode  => rmode,
            result => result,
            done   => done,
            busy   => busy
        );

    test_proc : process
        variable exp_val : fpu_reg_t;
    begin
        -- Reset
        rst <= '1';
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait until rising_edge(clk);

        -----------------------------------------------------------------
        -- ADD Tests
        -----------------------------------------------------------------
        report "Test 1: ADD 1.0 + 1.0 = 2.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, make_one(16383), make_one(16383), FPU_RND_NEAREST);
        check_vec(result.value, make_one(16384), "1.0+1.0");

        report "Test 2: ADD 1.0 + 0.5 = 1.5";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, make_one(16383), make_one(16382), FPU_RND_NEAREST);
        check_vec(result.value, make_ext80('0', 16383, x"C000000000000000"), "1.0+0.5");

        report "Test 3: ADD (-1.0) + (-1.0) = -2.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, make_one(16383, '1'), make_one(16383, '1'), FPU_RND_NEAREST);
        check_vec(result.value, make_one(16384, '1'), "-1+(-1)=-2");

        report "Test 4: ADD 1.0 + (-1.0) = +0.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, make_one(16383), make_one(16383, '1'), FPU_RND_NEAREST);
        check_vec(result.value, EXT80_POS_ZERO, "1+(-1)=+0");

        report "Test 5: ADD 0.5 + 0.5 = 1.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, make_one(16382), make_one(16382), FPU_RND_NEAREST);
        check_vec(result.value, make_one(16383), "0.5+0.5=1.0");

        report "Test 6: ADD 1.5 + 1.5 = 3.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD,
              make_ext80('0', 16383, x"C000000000000000"),
              make_ext80('0', 16383, x"C000000000000000"), FPU_RND_NEAREST);
        check_vec(result.value, make_ext80('0', 16384, x"C000000000000000"), "1.5+1.5=3.0");

        -- Zero handling
        report "Test 7: ADD +0 + +0 = +0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, EXT80_POS_ZERO, EXT80_POS_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, EXT80_POS_ZERO, "+0+0");

        report "Test 8: ADD -0 + -0 = -0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, EXT80_NEG_ZERO, EXT80_NEG_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, EXT80_NEG_ZERO, "-0+-0");

        report "Test 9: ADD +0 + -0 = +0 (RNE)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, EXT80_POS_ZERO, EXT80_NEG_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, EXT80_POS_ZERO, "+0+-0=+0(RNE)");

        report "Test 10: ADD +0 + -0 = -0 (RDN)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, EXT80_POS_ZERO, EXT80_NEG_ZERO, FPU_RND_DOWN);
        check_vec(result.value, EXT80_NEG_ZERO, "+0+-0=-0(RDN)");

        -- Infinity
        report "Test 11: ADD +Inf + 1.0 = +Inf";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, EXT80_POS_INF, make_one(16383), FPU_RND_NEAREST);
        check_vec(result.value, EXT80_POS_INF, "+Inf+1");

        report "Test 12: ADD +Inf + -Inf = NaN";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, EXT80_POS_INF, EXT80_NEG_INF, FPU_RND_NEAREST);
        check_vec(result.value, EXT80_INDEF_QNAN, "Inf-Inf=NaN");
        check(result.flags.ie = '1', "Inf-Inf sets IE");

        -- NaN
        report "Test 13: ADD NaN + 1.0 = NaN";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, EXT80_INDEF_QNAN, make_one(16383), FPU_RND_NEAREST);
        check_vec(result.value, EXT80_INDEF_QNAN, "NaN+1=NaN");

        -- Large exponent difference
        report "Test 14: ADD 2^100 + 1.0 = 2^100";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_ADD, make_one(16483), make_one(16383), FPU_RND_NEAREST);
        check_vec(result.value, make_one(16483), "2^100+1=2^100");

        -----------------------------------------------------------------
        -- SUB Tests
        -----------------------------------------------------------------
        report "Test 15: SUB 2.0 - 1.0 = 1.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_SUB, make_one(16384), make_one(16383), FPU_RND_NEAREST);
        check_vec(result.value, make_one(16383), "2-1=1");

        report "Test 16: SUB 1.0 - 1.0 = +0.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_SUB, make_one(16383), make_one(16383), FPU_RND_NEAREST);
        check_vec(result.value, EXT80_POS_ZERO, "1-1=+0");

        report "Test 17: SUB 1.0 - 1.0 = -0.0 (RDN)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_SUB, make_one(16383), make_one(16383), FPU_RND_DOWN);
        check_vec(result.value, EXT80_NEG_ZERO, "1-1=-0(RDN)");

        report "Test 18: SUB 1.0 - 2.0 = -1.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_SUB, make_one(16383), make_one(16384), FPU_RND_NEAREST);
        check_vec(result.value, make_one(16383, '1'), "1-2=-1");

        report "Test 19: SUB 1.5 - 1.0 = 0.5";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_SUB,
              make_ext80('0', 16383, x"C000000000000000"), make_one(16383), FPU_RND_NEAREST);
        check_vec(result.value, make_one(16382), "1.5-1=0.5");

        report "Test 20: SUB Inf - Inf = NaN";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_SUB, EXT80_POS_INF, EXT80_POS_INF, FPU_RND_NEAREST);
        check_vec(result.value, EXT80_INDEF_QNAN, "Inf-Inf=NaN");
        check(result.flags.ie = '1', "Inf-Inf IE");

        -----------------------------------------------------------------
        -- CMP Tests (1-cycle early exit)
        -----------------------------------------------------------------
        report "Test 21: CMP 1.0 = 1.0 (equal)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, make_one(16383), make_one(16383), FPU_RND_NEAREST);
        check(result.c3 = '1' and result.c2 = '0' and result.c0 = '0', "1=1");

        report "Test 22: CMP 2.0 > 1.0 (greater)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, make_one(16384), make_one(16383), FPU_RND_NEAREST);
        check(result.c3 = '0' and result.c2 = '0' and result.c0 = '0', "2>1");

        report "Test 23: CMP 1.0 < 2.0 (less)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, make_one(16383), make_one(16384), FPU_RND_NEAREST);
        check(result.c3 = '0' and result.c2 = '0' and result.c0 = '1', "1<2");

        report "Test 24: CMP -1.0 < 1.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, make_one(16383, '1'), make_one(16383), FPU_RND_NEAREST);
        check(result.c0 = '1', "-1<1");

        report "Test 25: CMP +0 = -0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, EXT80_POS_ZERO, EXT80_NEG_ZERO, FPU_RND_NEAREST);
        check(result.c3 = '1', "+0=-0");

        report "Test 26: CMP 0 < 1.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, EXT80_POS_ZERO, make_one(16383), FPU_RND_NEAREST);
        check(result.c0 = '1', "0<1");

        report "Test 27: CMP +Inf > 1.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, EXT80_POS_INF, make_one(16383), FPU_RND_NEAREST);
        check(result.c0 = '0' and result.c3 = '0', "+Inf>1");

        report "Test 28: CMP NaN = unordered";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, EXT80_INDEF_QNAN, make_one(16383), FPU_RND_NEAREST);
        check(result.c3 = '1' and result.c2 = '1' and result.c0 = '1' and
              result.unordered = '1', "NaN unordered");

        report "Test 29: CMP -2.0 < -1.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, make_one(16384, '1'), make_one(16383, '1'), FPU_RND_NEAREST);
        check(result.c0 = '1', "-2<-1");

        report "Test 30: CMP -1.0 > -2.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP, make_one(16383, '1'), make_one(16384, '1'), FPU_RND_NEAREST);
        check(result.c0 = '0' and result.c3 = '0', "-1>-2");

        report "Test 31: CMP 1.5 > 1.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_CMP,
              make_ext80('0', 16383, x"C000000000000000"), make_one(16383), FPU_RND_NEAREST);
        check(result.c0 = '0' and result.c3 = '0', "1.5>1");

        -----------------------------------------------------------------
        -- FRNDINT Tests
        -----------------------------------------------------------------
        -- 2.7 in ext80: exp=16384 (bias+1 => value 2.xxx), mant=1.ACD...
        -- Actually let's use simple values: 1.5 → 2.0 (RNE)
        report "Test 32: FRNDINT 1.5 = 2.0 (RNE)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_FRNDINT,
              make_ext80('0', 16383, x"C000000000000000"),
              EXT80_POS_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, make_one(16384), "frndint(1.5)=2(RNE)");

        report "Test 33: FRNDINT 2.5 = 2.0 (RNE, round to even)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_FRNDINT,
              make_ext80('0', 16384, x"A000000000000000"),
              EXT80_POS_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, make_one(16384), "frndint(2.5)=2(RNE)");

        report "Test 34: FRNDINT 1.5 = 1.0 (TRUNC)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_FRNDINT,
              make_ext80('0', 16383, x"C000000000000000"),
              EXT80_POS_ZERO, FPU_RND_TRUNC);
        check_vec(result.value, make_one(16383), "frndint(1.5)=1(TRUNC)");

        report "Test 35: FRNDINT -1.5 = -2.0 (RNE)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_FRNDINT,
              make_ext80('1', 16383, x"C000000000000000"),
              EXT80_POS_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, make_one(16384, '1'), "frndint(-1.5)=-2(RNE)");

        report "Test 36: FRNDINT 0.0 = 0.0";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_FRNDINT, EXT80_POS_ZERO, EXT80_POS_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, EXT80_POS_ZERO, "frndint(0)=0");

        report "Test 37: FRNDINT Inf = Inf";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_FRNDINT, EXT80_POS_INF, EXT80_POS_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, EXT80_POS_INF, "frndint(Inf)=Inf");

        report "Test 38: FRNDINT 3.0 = 3.0 (already integer)";
        do_op(clk, start, op, a, b, rmode,
              done, FPU_OP_FRNDINT,
              make_ext80('0', 16384, x"C000000000000000"),
              EXT80_POS_ZERO, FPU_RND_NEAREST);
        check_vec(result.value, make_ext80('0', 16384, x"C000000000000000"), "frndint(3)=3");

        -----------------------------------------------------------------
        report "=== ALL FPU_ADDSUB TESTS PASSED ===";
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
