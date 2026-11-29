-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 FPU Iterative Division Unit
-- VHDL-2008
-- Replaces combinational ext80_div with clocked iterative divider.
-- 66-iteration restoring division for 80-bit extended precision.
-- Latency: 69 cycles normal, 2 cycles special cases.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity fpu_div is
    port (
        clk    : in  std_logic;
        rst    : in  std_logic;
        start  : in  std_logic;

        a      : in  fpu_reg_t;         -- Dividend
        b      : in  fpu_reg_t;         -- Divisor
        rmode  : in  std_logic_vector(1 downto 0);

        result : out fpu_reg_t;
        flags  : out fpu_exception_t;
        done   : out std_logic;
        busy   : out std_logic
    );
end entity fpu_div;

architecture rtl of fpu_div is

    type state_t is (IDLE, SETUP, COMPUTING, DONE_ST);
    signal state : state_t := IDLE;

    -- Registered operands and intermediates
    signal result_sign_r : std_logic := '0';
    signal result_exp_r  : signed(16 downto 0) := (others => '0');
    signal divisor_r     : unsigned(63 downto 0) := (others => '0');
    signal quotient_r    : unsigned(66 downto 0) := (others => '0');
    signal remainder_r   : unsigned(64 downto 0) := (others => '0');
    signal count_r       : natural range 0 to 66 := 0;
    signal flags_r       : fpu_exception_t := FPU_EXC_NONE;
    signal result_r      : fpu_reg_t := (others => '0');
    signal rmode_r       : std_logic_vector(1 downto 0) := "00";

begin

    busy <= '1' when state = SETUP or state = COMPUTING else '0';
    done <= '1' when state = DONE_ST else '0';
    result <= result_r;
    flags <= flags_r;

    process(clk)
        variable ua, ub      : ext80_unpacked_t;
        variable ca, cb      : ext80_class_t;
        variable raw         : ext80_raw_result_t;
        variable rounded     : ext80_result_t;
        variable sticky      : std_logic;
        variable q_tmp       : unsigned(66 downto 0);
        variable exp_v       : signed(16 downto 0);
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

                            -- Unpack and classify
                            ua := ext80_unpack(a);
                            ub := ext80_unpack(b);
                            ca := ext80_classify(ua);
                            cb := ext80_classify(ub);

                            result_sign_r <= ua.sign xor ub.sign;
                            flags_r <= FPU_EXC_NONE;

                            -- Special cases (resolve in SETUP -> DONE_ST)
                            -- NaN propagation
                            if ca = EXT80_SNAN or ca = EXT80_QNAN then
                                result_r <= EXT80_INDEF_QNAN;
                                if ca = EXT80_SNAN then
                                    flags_r.ie <= '1';
                                end if;
                                state <= DONE_ST;
                            elsif cb = EXT80_SNAN or cb = EXT80_QNAN then
                                result_r <= EXT80_INDEF_QNAN;
                                if cb = EXT80_SNAN then
                                    flags_r.ie <= '1';
                                end if;
                                state <= DONE_ST;
                            elsif ca = EXT80_UNSUPPORTED or cb = EXT80_UNSUPPORTED then
                                result_r <= EXT80_INDEF_QNAN;
                                flags_r.ie <= '1';
                                state <= DONE_ST;
                            elsif ca = EXT80_INFINITY and cb = EXT80_INFINITY then
                                result_r <= EXT80_INDEF_QNAN;
                                flags_r.ie <= '1';
                                state <= DONE_ST;
                            elsif ca = EXT80_ZERO and cb = EXT80_ZERO then
                                result_r <= EXT80_INDEF_QNAN;
                                flags_r.ie <= '1';
                                state <= DONE_ST;
                            elsif cb = EXT80_ZERO then
                                flags_r.ze <= '1';
                                if (ua.sign xor ub.sign) = '0' then
                                    result_r <= EXT80_POS_INF;
                                else
                                    result_r <= EXT80_NEG_INF;
                                end if;
                                state <= DONE_ST;
                            elsif ca = EXT80_INFINITY then
                                if (ua.sign xor ub.sign) = '0' then
                                    result_r <= EXT80_POS_INF;
                                else
                                    result_r <= EXT80_NEG_INF;
                                end if;
                                state <= DONE_ST;
                            elsif cb = EXT80_INFINITY then
                                if (ua.sign xor ub.sign) = '0' then
                                    result_r <= EXT80_POS_ZERO;
                                else
                                    result_r <= EXT80_NEG_ZERO;
                                end if;
                                state <= DONE_ST;
                            elsif ca = EXT80_ZERO then
                                if (ua.sign xor ub.sign) = '0' then
                                    result_r <= EXT80_POS_ZERO;
                                else
                                    result_r <= EXT80_NEG_ZERO;
                                end if;
                                state <= DONE_ST;
                            else
                                -- Normal case: proceed to iterative division
                                if ca = EXT80_DENORMAL then
                                    flags_r.de <= '1';
                                end if;
                                if cb = EXT80_DENORMAL then
                                    flags_r.de <= '1';
                                end if;

                                -- Compute result exponent
                                result_exp_r <= signed("00" & ua.exp) - signed("00" & ub.exp)
                                                + to_signed(EXT80_BIAS, 17);

                                divisor_r <= ub.mant;
                                quotient_r <= (others => '0');
                                remainder_r <= '0' & ua.mant;

                                state <= SETUP;
                            end if;
                        end if;

                    when SETUP =>
                        -- First bit: check if dividend >= divisor
                        if remainder_r >= ('0' & divisor_r) then
                            remainder_r <= remainder_r - ('0' & divisor_r);
                            quotient_r(66) <= '1';
                        end if;
                        count_r <= 65;
                        state <= COMPUTING;

                    when COMPUTING =>
                        -- One bit per cycle: restoring division
                        -- Shift remainder left
                        remainder_r <= shift_left(remainder_r, 1);

                        -- Trial subtract (using pre-shift value shifted left)
                        if shift_left(remainder_r, 1) >= ('0' & divisor_r) then
                            remainder_r <= shift_left(remainder_r, 1) - ('0' & divisor_r);
                            quotient_r(count_r) <= '1';
                        end if;

                        if count_r = 0 then
                            state <= DONE_ST;

                            -- Compute final result combinationally
                            -- Read current quotient/remainder state
                            q_tmp := quotient_r;
                            -- Apply the last bit we just computed
                            if shift_left(remainder_r, 1) >= ('0' & divisor_r) then
                                q_tmp(0) := '1';
                            end if;

                            -- Sticky bit
                            sticky := '0';
                            if shift_left(remainder_r, 1) >= ('0' & divisor_r) then
                                if (shift_left(remainder_r, 1) - ('0' & divisor_r)) /= 0 then
                                    sticky := '1';
                                end if;
                            else
                                if shift_left(remainder_r, 1) /= 0 then
                                    sticky := '1';
                                end if;
                            end if;

                            -- Normalize if quotient < 1.0
                            exp_v := result_exp_r;
                            if q_tmp(66) = '0' then
                                q_tmp := shift_left(q_tmp, 1);
                                q_tmp(0) := sticky;
                                sticky := '0';
                                exp_v := exp_v - 1;
                            end if;

                            q_tmp(0) := q_tmp(0) or sticky;

                            -- Build raw result and round
                            raw.sign := result_sign_r;
                            raw.exp := exp_v;
                            raw.mant := q_tmp;
                            raw.class := EXT80_NORMAL;
                            raw := ext80_normalize(raw);
                            rounded := ext80_round(raw, rmode_r);
                            result_r <= rounded.value;
                            flags_r.pe <= flags_r.pe or rounded.flags.pe;
                            flags_r.ue <= flags_r.ue or rounded.flags.ue;
                            flags_r.oe <= flags_r.oe or rounded.flags.oe;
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
