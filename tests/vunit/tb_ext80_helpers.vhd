-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 ext80 Helper Functions Testbench
-- VHDL-2008
-- Tests: ext80_unpack, ext80_classify, ext80_pack, ext80_negate, ext80_abs

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_ext80_helpers is
end entity tb_ext80_helpers;

architecture sim of tb_ext80_helpers is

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

begin

    ---------------------------------------------------------------------------
    -- Test Process
    ---------------------------------------------------------------------------
    test_proc : process
        variable packed   : fpu_reg_t;
        variable unpacked : ext80_unpacked_t;
        variable class    : ext80_class_t;
        variable result   : fpu_reg_t;
    begin

        -----------------------------------------------------------------
        -- Test 1: Unpack/Pack round-trip for positive zero
        -----------------------------------------------------------------
        report "Test 1: Unpack/Pack positive zero";

        packed := EXT80_POS_ZERO;
        unpacked := ext80_unpack(packed);

        check(unpacked.sign = '0', "POS_ZERO sign");
        check(unpacked.exp = EXT80_EXP_ZERO, "POS_ZERO exp");
        check(unpacked.mant = EXT80_MANT_ZERO, "POS_ZERO mant");

        result := ext80_pack(unpacked);
        check_vec(result, packed, "POS_ZERO round-trip");

        -----------------------------------------------------------------
        -- Test 2: Classify positive zero
        -----------------------------------------------------------------
        report "Test 2: Classify positive zero";

        class := ext80_classify(unpacked);
        check(class = EXT80_ZERO, "POS_ZERO class");

        -----------------------------------------------------------------
        -- Test 3: Unpack/Classify negative zero
        -----------------------------------------------------------------
        report "Test 3: Negative zero";

        packed := EXT80_NEG_ZERO;
        unpacked := ext80_unpack(packed);

        check(unpacked.sign = '1', "NEG_ZERO sign");
        check(unpacked.exp = EXT80_EXP_ZERO, "NEG_ZERO exp");
        check(unpacked.mant = EXT80_MANT_ZERO, "NEG_ZERO mant");

        class := ext80_classify(unpacked);
        check(class = EXT80_ZERO, "NEG_ZERO class");

        -----------------------------------------------------------------
        -- Test 4: Positive infinity
        -----------------------------------------------------------------
        report "Test 4: Positive infinity";

        packed := EXT80_POS_INF;
        unpacked := ext80_unpack(packed);

        check(unpacked.sign = '0', "POS_INF sign");
        check(unpacked.exp = EXT80_EXP_INF, "POS_INF exp");

        class := ext80_classify(unpacked);
        check(class = EXT80_INFINITY, "POS_INF class");

        result := ext80_pack(unpacked);
        check_vec(result, packed, "POS_INF round-trip");

        -----------------------------------------------------------------
        -- Test 5: Negative infinity
        -----------------------------------------------------------------
        report "Test 5: Negative infinity";

        packed := EXT80_NEG_INF;
        unpacked := ext80_unpack(packed);

        check(unpacked.sign = '1', "NEG_INF sign");
        check(unpacked.exp = EXT80_EXP_INF, "NEG_INF exp");

        class := ext80_classify(unpacked);
        check(class = EXT80_INFINITY, "NEG_INF class");

        -----------------------------------------------------------------
        -- Test 6: Quiet NaN (indefinite)
        -----------------------------------------------------------------
        report "Test 6: Quiet NaN (indefinite)";

        packed := EXT80_INDEF_QNAN;
        unpacked := ext80_unpack(packed);

        check(unpacked.sign = '1', "QNAN sign");
        check(unpacked.exp = EXT80_EXP_INF, "QNAN exp");

        class := ext80_classify(unpacked);
        check(class = EXT80_QNAN, "QNAN class");

        -----------------------------------------------------------------
        -- Test 7: Signaling NaN
        -----------------------------------------------------------------
        report "Test 7: Signaling NaN";

        -- SNaN: exp=all 1s, int bit=1, bit 62=0, fraction non-zero
        packed := x"7FFF" & x"8100000000000000";  -- bit 62=0, bit 56=1
        unpacked := ext80_unpack(packed);

        class := ext80_classify(unpacked);
        check(class = EXT80_SNAN, "SNAN class");

        -----------------------------------------------------------------
        -- Test 8: Normal positive number (1.0)
        -----------------------------------------------------------------
        report "Test 8: Normal positive 1.0";

        -- 1.0 = sign=0, exp=16383 (bias), mant=1.0 (int bit only)
        packed := x"3FFF" & x"8000000000000000";
        unpacked := ext80_unpack(packed);

        check(unpacked.sign = '0', "1.0 sign");
        check(to_integer(unpacked.exp) = EXT80_BIAS, "1.0 exp = bias");
        check(unpacked.mant(EXT80_INT_BIT) = '1', "1.0 int bit");

        class := ext80_classify(unpacked);
        check(class = EXT80_NORMAL, "1.0 class");

        result := ext80_pack(unpacked);
        check_vec(result, packed, "1.0 round-trip");

        -----------------------------------------------------------------
        -- Test 9: Normal negative number (-2.0)
        -----------------------------------------------------------------
        report "Test 9: Normal negative -2.0";

        -- -2.0 = sign=1, exp=16384 (bias+1), mant=1.0
        packed := x"C000" & x"8000000000000000";
        unpacked := ext80_unpack(packed);

        check(unpacked.sign = '1', "-2.0 sign");
        check(to_integer(unpacked.exp) = EXT80_BIAS + 1, "-2.0 exp = bias+1");

        class := ext80_classify(unpacked);
        check(class = EXT80_NORMAL, "-2.0 class");

        -----------------------------------------------------------------
        -- Test 10: Denormal number
        -----------------------------------------------------------------
        report "Test 10: Denormal number";

        -- Denormal: exp=0, int bit=0, fraction non-zero
        packed := x"0000" & x"0000000000000001";
        unpacked := ext80_unpack(packed);

        check(unpacked.exp = EXT80_EXP_ZERO, "Denormal exp");
        check(unpacked.mant(EXT80_INT_BIT) = '0', "Denormal int bit");

        class := ext80_classify(unpacked);
        check(class = EXT80_DENORMAL, "Denormal class");

        -----------------------------------------------------------------
        -- Test 11: ext80_negate
        -----------------------------------------------------------------
        report "Test 11: ext80_negate";

        -- Negate +1.0 to get -1.0
        packed := x"3FFF" & x"8000000000000000";  -- +1.0
        result := ext80_negate(packed);

        check(result(79) = '1', "Negate +1.0 sign");
        check(result(78 downto 0) = packed(78 downto 0), "Negate preserves rest");

        -- Negate again to get +1.0
        result := ext80_negate(result);
        check_vec(result, packed, "Double negate");

        -- Negate zero
        packed := EXT80_POS_ZERO;
        result := ext80_negate(packed);
        check_vec(result, EXT80_NEG_ZERO, "Negate +0 -> -0");

        result := ext80_negate(EXT80_NEG_ZERO);
        check_vec(result, EXT80_POS_ZERO, "Negate -0 -> +0");

        -----------------------------------------------------------------
        -- Test 12: ext80_abs
        -----------------------------------------------------------------
        report "Test 12: ext80_abs";

        -- Abs of +1.0 = +1.0
        packed := x"3FFF" & x"8000000000000000";  -- +1.0
        result := ext80_abs(packed);
        check_vec(result, packed, "Abs +1.0");

        -- Abs of -1.0 = +1.0
        packed := x"BFFF" & x"8000000000000000";  -- -1.0
        result := ext80_abs(packed);
        check(result(79) = '0', "Abs -1.0 sign");
        check_vec(result, x"3FFF" & x"8000000000000000", "Abs -1.0 value");

        -- Abs of -0 = +0
        result := ext80_abs(EXT80_NEG_ZERO);
        check_vec(result, EXT80_POS_ZERO, "Abs -0 -> +0");

        -- Abs of -inf = +inf
        result := ext80_abs(EXT80_NEG_INF);
        check_vec(result, EXT80_POS_INF, "Abs -inf -> +inf");

        -----------------------------------------------------------------
        -- Test 13: Unsupported format (pseudo-denormal)
        -----------------------------------------------------------------
        report "Test 13: Unsupported format (pseudo-denormal)";

        -- Pseudo-denormal: exp=0, int bit=1 (invalid encoding)
        packed := x"0000" & x"8000000000000001";
        unpacked := ext80_unpack(packed);

        class := ext80_classify(unpacked);
        check(class = EXT80_UNSUPPORTED, "Pseudo-denormal class");

        -----------------------------------------------------------------
        -- Test 14: Unsupported format (unnormal)
        -----------------------------------------------------------------
        report "Test 14: Unsupported format (unnormal)";

        -- Unnormal: exp non-zero, int bit=0 (invalid encoding)
        packed := x"4000" & x"0000000000000001";
        unpacked := ext80_unpack(packed);

        class := ext80_classify(unpacked);
        check(class = EXT80_UNSUPPORTED, "Unnormal class");

        -----------------------------------------------------------------
        -- Test 15: Verify constants
        -----------------------------------------------------------------
        report "Test 15: Verify constants";

        check(EXT80_BIAS = 16383, "EXT80_BIAS");
        check(EXT80_EXP_MAX = 32767, "EXT80_EXP_MAX");
        check(EXT80_INT_BIT = 63, "EXT80_INT_BIT");

        -----------------------------------------------------------------
        report "=== ALL EXT80 HELPER TESTS PASSED ===";
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
