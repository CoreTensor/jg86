-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 FPU Iterative Square Root Unit
-- VHDL-2008
-- Replaces combinational ext80_sqrt with clocked iterative unit.
-- 67-iteration digit-by-digit (restoring) algorithm for 80-bit extended precision.
-- Latency: 70 cycles normal, 2 cycles special cases.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity fpu_sqrt is
    port (
        clk    : in  std_logic;
        rst    : in  std_logic;
        start  : in  std_logic;

        a      : in  fpu_reg_t;         -- Radicand
        rmode  : in  std_logic_vector(1 downto 0);

        result : out fpu_reg_t;
        flags  : out fpu_exception_t;
        done   : out std_logic;
        busy   : out std_logic
    );
end entity fpu_sqrt;

architecture rtl of fpu_sqrt is

    type state_t is (IDLE, COMPUTING, DONE_ST);
    signal state : state_t := IDLE;

    -- Registered intermediates
    signal res_exp_r    : signed(16 downto 0) := (others => '0');
    signal remainder_r  : unsigned(129 downto 0) := (others => '0');
    signal root_r       : unsigned(66 downto 0) := (others => '0');
    signal mant_in_r    : unsigned(133 downto 0) := (others => '0');
    signal count_r      : natural range 0 to 66 := 0;
    signal flags_r      : fpu_exception_t := FPU_EXC_NONE;
    signal result_r     : fpu_reg_t := (others => '0');
    signal rmode_r      : std_logic_vector(1 downto 0) := "00";

begin

    busy <= '1' when state = COMPUTING else '0';
    done <= '1' when state = DONE_ST else '0';
    result <= result_r;
    flags <= flags_r;

    process(clk)
        variable ua         : ext80_unpacked_t;
        variable ca         : ext80_class_t;
        variable raw        : ext80_raw_result_t;
        variable rounded    : ext80_result_t;
        variable trial      : unsigned(130 downto 0);
        variable rem_new    : unsigned(129 downto 0);
        variable mant_new   : unsigned(133 downto 0);
        variable root_new   : unsigned(66 downto 0);
        variable exp_tmp    : signed(16 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= IDLE;
                result_r <= (others => '0');
                flags_r <= FPU_EXC_NONE;
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            rmode_r <= rmode;
                            flags_r <= FPU_EXC_NONE;

                            -- Unpack and classify
                            ua := ext80_unpack(a);
                            ca := ext80_classify(ua);

                            -- Special cases
                            case ca is
                                when EXT80_ZERO =>
                                    result_r <= a;  -- Preserve sign of zero
                                    state <= DONE_ST;

                                when EXT80_INFINITY =>
                                    if ua.sign = '1' then
                                        result_r <= EXT80_INDEF_QNAN;
                                        flags_r.ie <= '1';
                                    else
                                        result_r <= EXT80_POS_INF;
                                    end if;
                                    state <= DONE_ST;

                                when EXT80_SNAN =>
                                    result_r <= EXT80_INDEF_QNAN;
                                    flags_r.ie <= '1';
                                    state <= DONE_ST;

                                when EXT80_QNAN =>
                                    result_r <= a;
                                    result_r(62) <= '1';  -- Ensure QNaN bit
                                    state <= DONE_ST;

                                when EXT80_UNSUPPORTED =>
                                    result_r <= EXT80_INDEF_QNAN;
                                    flags_r.ie <= '1';
                                    state <= DONE_ST;

                                when others =>
                                    -- Normal or denormal
                                    if ca = EXT80_DENORMAL then
                                        flags_r.de <= '1';
                                    end if;

                                    -- Check for negative
                                    if ua.sign = '1' then
                                        result_r <= EXT80_INDEF_QNAN;
                                        flags_r.ie <= '1';
                                        state <= DONE_ST;
                                    else
                                        -- Compute result exponent
                                        exp_tmp := signed("00" & ua.exp) - EXT80_BIAS;

                                        -- Prepare mantissa (134-bit)
                                        mant_in_r <= shift_left(resize(ua.mant, 134), 69);
                                        if exp_tmp(0) = '1' then
                                            -- Odd exponent: scale mantissa by 2
                                            mant_in_r <= shift_left(shift_left(resize(ua.mant, 134), 69), 1);
                                        end if;

                                        -- Result exponent (integer divide by 2, round toward -Inf)
                                        res_exp_r <= shift_right(exp_tmp, 1) + EXT80_BIAS;

                                        remainder_r <= (others => '0');
                                        root_r <= (others => '0');
                                        count_r <= 66;
                                        state <= COMPUTING;
                                    end if;
                            end case;
                        end if;

                    when COMPUTING =>
                        -- Shift in next 2 bits of mantissa
                        rem_new := remainder_r(127 downto 0) & mant_in_r(133 downto 132);
                        mant_new := mant_in_r(131 downto 0) & "00";

                        -- Trial subtraction: remainder - ((root << 1) + 1)
                        trial := resize(rem_new, 131) - (shift_left(resize(root_r, 131), 1) + 1);

                        if trial(130) = '0' then
                            -- Trial succeeded
                            remainder_r <= trial(129 downto 0);
                            root_r <= root_r(65 downto 0) & '1';
                        else
                            -- Trial failed
                            remainder_r <= rem_new;
                            root_r <= root_r(65 downto 0) & '0';
                        end if;

                        mant_in_r <= mant_new;

                        if count_r = 0 then
                            -- Final iteration done, compute result
                            root_new := root_r(65 downto 0) & '0';  -- Placeholder
                            if trial(130) = '0' then
                                root_new := root_r(65 downto 0) & '1';
                            end if;

                            raw.sign := '0';
                            raw.exp := res_exp_r;
                            raw.mant := root_new;
                            raw.class := EXT80_NORMAL;

                            -- Set sticky from remainder
                            if trial(130) = '0' then
                                if trial(129 downto 0) /= 0 then
                                    raw.mant(0) := '1';
                                end if;
                            else
                                if rem_new /= 0 then
                                    raw.mant(0) := '1';
                                end if;
                            end if;

                            raw := ext80_normalize(raw);
                            rounded := ext80_round(raw, rmode_r);
                            result_r <= rounded.value;
                            flags_r.pe <= flags_r.pe or rounded.flags.pe;
                            flags_r.ue <= flags_r.ue or rounded.flags.ue;
                            flags_r.oe <= flags_r.oe or rounded.flags.oe;

                            state <= DONE_ST;
                        else
                            count_r <= count_r - 1;
                        end if;

                    when DONE_ST =>
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
