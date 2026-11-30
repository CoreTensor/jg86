-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 FPU ALU Testbench
-- VHDL-2008
-- Tests: fpu_alu entity with all operations

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_fpu_alu is
end entity tb_fpu_alu;

architecture sim of tb_fpu_alu is

    -- DUT signals
    signal op     : fpu_alu_op_t;
    signal a      : fpu_reg_t;
    signal b      : fpu_reg_t;
    signal rmode  : std_logic_vector(1 downto 0);
    signal result : fpu_alu_result_t;

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_vec(
        actual   : std_logic_vector;
        expected : std_logic_vector;
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) &
            " got " & to_hstring(actual));
    end procedure;

    -- Helper: create ext80 value from components
    function make_ext80(
        sign : std_logic;
        exp  : natural;
        mant : std_logic_vector(63 downto 0)
    ) return fpu_reg_t is
        variable r : fpu_reg_t;
    begin
        r(79) := sign;
        r(78 downto 64) := std_logic_vector(to_unsigned(exp, 15));
        r(63 downto 0) := mant;
        return r;
    end function;

    -- Helper: create normalized ext80 from value (1.0 * 2^(exp-bias))
    function make_one(exp : natural; sign : std_logic := '0') return fpu_reg_t is
    begin
        return make_ext80(sign, exp, x"8000000000000000");
    end function;

begin

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.fpu_alu
        port map (
            op     => op,
            a      => a,
            b      => b,
            rmode  => rmode,
            result => result
        );

    ---------------------------------------------------------------------------
    -- Test Process
    ---------------------------------------------------------------------------
    test_proc : process
        variable pos_one : fpu_reg_t;
        variable neg_one : fpu_reg_t;
        variable pos_two : fpu_reg_t;
    begin
        -- Initialize common values
        pos_one := make_one(16383, '0');  -- +1.0
        neg_one := make_one(16383, '1');  -- -1.0
        pos_two := make_one(16384, '0');  -- +2.0
        rmode <= FPU_RND_NEAREST;

        -----------------------------------------------------------------
        -- Test 1: NOP passes A through
        -----------------------------------------------------------------
        report "Test 1: FPU_OP_NOP passes A through";
        op <= FPU_OP_NOP;
        a <= pos_one;
        b <= (others => '0');
        wait for 1 ns;
        check_vec(result.value, pos_one, "NOP result");
        check(result.flags = FPU_EXC_NONE, "NOP no exceptions");

        -----------------------------------------------------------------
        -- Test 2: NEG (FCHS) changes sign
        -----------------------------------------------------------------
        report "Test 2: FPU_OP_NEG (FCHS) changes sign";
        op <= FPU_OP_NEG;
        a <= pos_one;
        b <= (others => '0');
        wait for 1 ns;
        check_vec(result.value, neg_one, "NEG +1.0 = -1.0");

        op <= FPU_OP_NEG;
        a <= neg_one;
        wait for 1 ns;
        check_vec(result.value, pos_one, "NEG -1.0 = +1.0");

        -----------------------------------------------------------------
        -- Test 3: ABS (FABS) clears sign
        -----------------------------------------------------------------
        report "Test 3: FPU_OP_ABS (FABS) clears sign";
        op <= FPU_OP_ABS;
        a <= neg_one;
        wait for 1 ns;
        check_vec(result.value, pos_one, "ABS -1.0 = +1.0");

        op <= FPU_OP_ABS;
        a <= pos_one;
        wait for 1 ns;
        check_vec(result.value, pos_one, "ABS +1.0 = +1.0");

        -- Tests 4-7 (CMP/ADD/SUB/FRNDINT) moved to tb_fpu_addsub.vhd
        -- (these ops are now pass-throughs in fpu_alu, handled by fpu_addsub entity)

        -- Test 4: Verify ADD is pass-through (returns a unchanged)
        report "Test 4: FPU_OP_ADD pass-through";
        op <= FPU_OP_ADD;
        a <= pos_one;
        b <= pos_two;
        wait for 1 ns;
        check_vec(result.value, pos_one, "ADD pass-through returns a");

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL FPU ALU TESTS PASSED ===" severity note;
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
