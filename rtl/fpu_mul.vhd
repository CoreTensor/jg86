-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 FPU Pipelined Multiply Unit
-- VHDL-2008
-- Replaces combinational ext80_mul with clocked pipelined multiplier.
-- 64x64->128-bit multiply from registered operands enables DSP inference.
-- Latency: 3 cycles normal, 2 cycles special cases.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity fpu_mul is
    port (
        clk    : in  std_logic;
        rst    : in  std_logic;
        start  : in  std_logic;

        a      : in  fpu_reg_t;         -- Multiplicand
        b      : in  fpu_reg_t;         -- Multiplier
        rmode  : in  std_logic_vector(1 downto 0);

        result : out fpu_reg_t;
        flags  : out fpu_exception_t;
        done   : out std_logic;
        busy   : out std_logic
    );
end entity fpu_mul;

architecture rtl of fpu_mul is

    type state_t is (IDLE, COMPUTING, DONE_ST);
    signal state : state_t := IDLE;

    -- Registered operands and intermediates
    signal result_sign_r : std_logic := '0';
    signal result_exp_r  : signed(16 downto 0) := (others => '0');
    signal mant_a_r      : unsigned(63 downto 0) := (others => '0');
    signal mant_b_r      : unsigned(63 downto 0) := (others => '0');
    signal flags_r       : fpu_exception_t := FPU_EXC_NONE;
    signal result_r      : fpu_reg_t := (others => '0');
    signal rmode_r       : std_logic_vector(1 downto 0) := "00";

begin

    busy <= '1' when state = COMPUTING else '0';
    done <= '1' when state = DONE_ST else '0';
    result <= result_r;
    flags <= flags_r;

    process(clk)
        variable ua, ub      : ext80_unpacked_t;
        variable ca, cb      : ext80_class_t;
        variable raw         : ext80_raw_result_t;
        variable rounded     : ext80_result_t;
        variable prod_128    : unsigned(127 downto 0);
        variable mant_67     : unsigned(66 downto 0);
        variable sticky      : std_logic;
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

                            -- Special cases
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
                            -- Infinity * Zero = Invalid
                            elsif (ca = EXT80_INFINITY and cb = EXT80_ZERO) or
                                  (ca = EXT80_ZERO and cb = EXT80_INFINITY) then
                                result_r <= EXT80_INDEF_QNAN;
                                flags_r.ie <= '1';
                                state <= DONE_ST;
                            -- Infinity * anything = Infinity
                            elsif ca = EXT80_INFINITY or cb = EXT80_INFINITY then
                                if (ua.sign xor ub.sign) = '0' then
                                    result_r <= EXT80_POS_INF;
                                else
                                    result_r <= EXT80_NEG_INF;
                                end if;
                                state <= DONE_ST;
                            -- Zero * anything = Zero
                            elsif ca = EXT80_ZERO or cb = EXT80_ZERO then
                                if (ua.sign xor ub.sign) = '0' then
                                    result_r <= EXT80_POS_ZERO;
                                else
                                    result_r <= EXT80_NEG_ZERO;
                                end if;
                                state <= DONE_ST;
                            else
                                -- Normal case: register operands, proceed to multiply
                                if ca = EXT80_DENORMAL then
                                    flags_r.de <= '1';
                                end if;
                                if cb = EXT80_DENORMAL then
                                    flags_r.de <= '1';
                                end if;

                                -- Compute result exponent
                                result_exp_r <= signed("00" & ua.exp) + signed("00" & ub.exp)
                                                - to_signed(EXT80_BIAS, 17);

                                -- Register mantissas for DSP-inferred multiply
                                mant_a_r <= ua.mant;
                                mant_b_r <= ub.mant;

                                state <= COMPUTING;
                            end if;
                        end if;

                    when COMPUTING =>
                        -- Multiply registered operands (64x64 -> 128)
                        -- Registered inputs enable DSP inference on ECP5
                        prod_128 := mant_a_r * mant_b_r;

                        if prod_128(127) = '1' then
                            -- Product >= 2.0, exponent adjusted in raw.exp below
                            mant_67 := prod_128(127 downto 61);
                            sticky := '0';
                            if prod_128(60 downto 0) /= 0 then
                                sticky := '1';
                            end if;
                            mant_67(0) := mant_67(0) or sticky;
                        else
                            -- Product in [1.0, 2.0)
                            mant_67 := prod_128(126 downto 60);
                            sticky := '0';
                            if prod_128(59 downto 0) /= 0 then
                                sticky := '1';
                            end if;
                            mant_67(0) := mant_67(0) or sticky;
                        end if;

                        -- Build raw result and round
                        raw.sign := result_sign_r;
                        raw.exp := result_exp_r;
                        if prod_128(127) = '1' then
                            raw.exp := result_exp_r + 1;
                        end if;
                        raw.mant := mant_67;
                        raw.class := EXT80_NORMAL;
                        raw := ext80_normalize(raw);
                        rounded := ext80_round(raw, rmode_r);
                        result_r <= rounded.value;
                        flags_r.pe <= flags_r.pe or rounded.flags.pe;
                        flags_r.ue <= flags_r.ue or rounded.flags.ue;
                        flags_r.oe <= flags_r.oe or rounded.flags.oe;

                        state <= DONE_ST;

                    when DONE_ST =>
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
