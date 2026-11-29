-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 FPU Pipelined Add/Sub/Cmp/FrndInt Unit
-- VHDL-2008
-- Replaces combinational ext80_add/sub/cmp/frndint with 3-stage FSM.
-- Matches fpu_mul/fpu_div/fpu_sqrt start/done/busy interface.
-- Latency: ADD/SUB/FRNDINT = 3 cycles, CMP = 1 cycle (early exit after stage 1).
-- SUB is implemented as ADD with negated B operand.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity fpu_addsub is
    port (
        clk    : in  std_logic;
        rst    : in  std_logic;
        start  : in  std_logic;
        op     : in  fpu_alu_op_t;           -- FPU_OP_ADD/SUB/CMP/TST/FRNDINT
        a      : in  fpu_reg_t;              -- First operand
        b      : in  fpu_reg_t;              -- Second operand
        rmode  : in  std_logic_vector(1 downto 0);
        result : out fpu_alu_result_t;
        done   : out std_logic;
        busy   : out std_logic
    );
end entity fpu_addsub;

architecture rtl of fpu_addsub is

    type state_t is (IDLE, STAGE2, STAGE3, DONE_ST);
    signal state : state_t := IDLE;

    -- Registered intermediates
    signal result_r   : fpu_alu_result_t;
    signal rmode_r    : std_logic_vector(1 downto 0) := "00";
    signal is_frndint : std_logic := '0';

    -- Stage 1 → Stage 2 registers (add/sub path)
    signal s1_sign_a    : std_logic := '0';
    signal s1_sign_b    : std_logic := '0';
    signal s1_eff_sub   : std_logic := '0';
    signal s1_exp       : signed(16 downto 0) := (others => '0');
    signal s1_mant_a    : unsigned(66 downto 0) := (others => '0');
    signal s1_mant_b    : unsigned(66 downto 0) := (others => '0');
    signal s1_larger_a  : std_logic := '0';
    signal s1_flags     : fpu_exception_t := FPU_EXC_NONE;

    -- Stage 1 → Stage 2 registers (frndint path)
    signal s1_fr_ua     : ext80_unpacked_t;
    signal s1_fr_exp_val : integer range -32768 to 32767 := 0;

    -- Stage 2 → Stage 3 registers
    signal s2_raw       : ext80_raw_result_t;
    signal s2_flags     : fpu_exception_t := FPU_EXC_NONE;

begin

    busy   <= '1' when state = STAGE2 or state = STAGE3 else '0';
    done   <= '1' when state = DONE_ST else '0';
    result <= result_r;

    process(clk)
        variable ua, ub      : ext80_unpacked_t;
        variable ca, cb      : ext80_class_t;
        variable exp_diff    : signed(16 downto 0);
        variable shift_amt   : natural;
        variable mant_a_v    : unsigned(66 downto 0);
        variable mant_b_v    : unsigned(66 downto 0);
        variable mant_sum    : unsigned(67 downto 0);
        variable sticky      : std_logic;
        variable shifted_out : unsigned(66 downto 0);
        variable raw         : ext80_raw_result_t;
        variable rounded     : ext80_result_t;
        variable res_v       : fpu_alu_result_t;
        variable b_eff       : fpu_reg_t;
        variable is_cmp      : boolean;
        variable is_sub      : boolean;

        -- FRNDINT variables
        variable fr_exp_val  : integer;
        variable fr_frac_bits : integer;
        variable fr_int_part  : unsigned(63 downto 0);
        variable fr_frac_part : unsigned(63 downto 0);
        variable fr_mant_mask : unsigned(63 downto 0);
        variable fr_halfway   : unsigned(63 downto 0);
        variable fr_round_up  : boolean;
        variable fr_ua        : ext80_unpacked_t;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= IDLE;
                result_r <= (value => (others => '0'), flags => FPU_EXC_NONE,
                             c3 => '0', c2 => '0', c1 => '0', c0 => '0',
                             unordered => '0');
                is_frndint <= '0';
                rmode_r <= "00";
                s1_flags <= FPU_EXC_NONE;
                s2_flags <= FPU_EXC_NONE;
            else
                case state is

                ---------------------------------------------------------------
                -- STAGE 1: Unpack, classify, align, special cases
                --   CMP: early exit to DONE_ST
                --   ADD/SUB: align mantissas → STAGE2
                --   FRNDINT: extract exp/class → STAGE2
                ---------------------------------------------------------------
                when IDLE =>
                    if start = '1' then
                        rmode_r <= rmode;

                        -- Default result
                        res_v.value := a;
                        res_v.flags := FPU_EXC_NONE;
                        res_v.c3 := '0';
                        res_v.c2 := '0';
                        res_v.c1 := '0';
                        res_v.c0 := '0';
                        res_v.unordered := '0';

                        is_cmp := (op = FPU_OP_CMP or op = FPU_OP_TST);
                        is_sub := (op = FPU_OP_SUB);

                        -- For SUB, negate B
                        if is_sub then
                            b_eff := ext80_negate(b);
                        else
                            b_eff := b;
                        end if;

                        -- FRNDINT path
                        if op = FPU_OP_FRNDINT then
                            is_frndint <= '1';
                            ua := ext80_unpack(a);
                            ca := ext80_classify(ua);

                            -- Special cases: early exit
                            case ca is
                                when EXT80_ZERO | EXT80_INFINITY |
                                     EXT80_QNAN | EXT80_SNAN |
                                     EXT80_UNSUPPORTED =>
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                when others =>
                                    fr_exp_val := safe_to_nat(ua.exp) - 16383;
                                    if fr_exp_val >= 63 then
                                        -- Already integer
                                        result_r <= res_v;
                                        state <= DONE_ST;
                                    else
                                        -- Register for stage 2
                                        s1_fr_ua <= ua;
                                        s1_fr_exp_val <= fr_exp_val;
                                        s1_flags <= FPU_EXC_NONE;
                                        if ca = EXT80_DENORMAL then
                                            s1_flags.de <= '1';
                                        end if;
                                        state <= STAGE2;
                                    end if;
                            end case;

                        else
                            -- ADD/SUB/CMP path
                            is_frndint <= '0';
                            ua := ext80_unpack(a);
                            ub := ext80_unpack(b_eff);
                            ca := ext80_classify(ua);
                            cb := ext80_classify(ub);
                            ua.class := ca;
                            ub.class := cb;

                            -- -----------------------------------------------
                            -- CMP special cases (1-cycle exit)
                            -- -----------------------------------------------
                            if is_cmp then
                                -- NaN → unordered
                                if ca = EXT80_SNAN or ca = EXT80_QNAN or
                                   cb = EXT80_SNAN or cb = EXT80_QNAN then
                                    res_v.c3 := '1'; res_v.c2 := '1'; res_v.c0 := '1';
                                    res_v.unordered := '1';
                                    if ca = EXT80_SNAN or cb = EXT80_SNAN then
                                        res_v.flags.ie := '1';
                                    end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                elsif ca = EXT80_UNSUPPORTED or cb = EXT80_UNSUPPORTED then
                                    res_v.c3 := '1'; res_v.c2 := '1'; res_v.c0 := '1';
                                    res_v.unordered := '1';
                                    res_v.flags.ie := '1';
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                else
                                    -- Denormal flags
                                    if ca = EXT80_DENORMAL then res_v.flags.de := '1'; end if;
                                    if cb = EXT80_DENORMAL then res_v.flags.de := '1'; end if;

                                    -- Both zero
                                    if ca = EXT80_ZERO and cb = EXT80_ZERO then
                                        res_v.c3 := '1';
                                        result_r <= res_v;
                                        state <= DONE_ST;

                                    -- Infinity cases
                                    elsif ca = EXT80_INFINITY and cb = EXT80_INFINITY then
                                        if ua.sign = ub.sign then
                                            res_v.c3 := '1';  -- equal
                                        elsif ua.sign = '1' then
                                            res_v.c0 := '1';  -- -Inf < +Inf
                                        end if;
                                        result_r <= res_v;
                                        state <= DONE_ST;

                                    elsif ca = EXT80_INFINITY then
                                        if ua.sign = '1' then res_v.c0 := '1'; end if;
                                        result_r <= res_v;
                                        state <= DONE_ST;

                                    elsif cb = EXT80_INFINITY then
                                        if ub.sign = '0' then res_v.c0 := '1'; end if;
                                        result_r <= res_v;
                                        state <= DONE_ST;

                                    -- Zero vs non-zero
                                    elsif ca = EXT80_ZERO then
                                        if ub.sign = '0' then res_v.c0 := '1'; end if;
                                        result_r <= res_v;
                                        state <= DONE_ST;

                                    elsif cb = EXT80_ZERO then
                                        if ua.sign = '1' then res_v.c0 := '1'; end if;
                                        result_r <= res_v;
                                        state <= DONE_ST;

                                    -- Different signs
                                    elsif ua.sign = '1' and ub.sign = '0' then
                                        res_v.c0 := '1';  -- neg < pos
                                        result_r <= res_v;
                                        state <= DONE_ST;

                                    elsif ua.sign = '0' and ub.sign = '1' then
                                        result_r <= res_v;  -- pos > neg, c0=0
                                        state <= DONE_ST;

                                    else
                                        -- Same sign: magnitude compare
                                        if ua.exp = ub.exp and ua.mant = ub.mant then
                                            res_v.c3 := '1';  -- equal
                                        else
                                            -- a_gt_b by magnitude
                                            if ua.exp > ub.exp then
                                                -- a larger magnitude
                                                if ua.sign = '1' then
                                                    res_v.c0 := '1';  -- neg, larger mag = smaller
                                                end if;
                                            elsif ua.exp < ub.exp then
                                                if ua.sign = '0' then
                                                    res_v.c0 := '1';  -- pos, smaller mag = less
                                                end if;
                                            else
                                                -- Same exp, compare mant
                                                if ua.mant > ub.mant then
                                                    if ua.sign = '1' then res_v.c0 := '1'; end if;
                                                else
                                                    if ua.sign = '0' then res_v.c0 := '1'; end if;
                                                end if;
                                            end if;
                                        end if;
                                        result_r <= res_v;
                                        state <= DONE_ST;
                                    end if;
                                end if;
                                -- CMP always exits in stage 1 (all branches go to DONE_ST)

                            else
                                -- -----------------------------------------------
                                -- ADD/SUB: special cases then alignment
                                -- -----------------------------------------------
                                -- NaN propagation
                                if ca = EXT80_SNAN or ca = EXT80_QNAN then
                                    res_v.value := EXT80_INDEF_QNAN;
                                    if ca = EXT80_SNAN then res_v.flags.ie := '1'; end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                elsif cb = EXT80_SNAN or cb = EXT80_QNAN then
                                    res_v.value := EXT80_INDEF_QNAN;
                                    if cb = EXT80_SNAN then res_v.flags.ie := '1'; end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                elsif ca = EXT80_UNSUPPORTED or cb = EXT80_UNSUPPORTED then
                                    res_v.value := EXT80_INDEF_QNAN;
                                    res_v.flags.ie := '1';
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                -- Infinity handling
                                elsif ca = EXT80_INFINITY and cb = EXT80_INFINITY then
                                    if ua.sign = ub.sign then
                                        if ua.sign = '0' then
                                            res_v.value := EXT80_POS_INF;
                                        else
                                            res_v.value := EXT80_NEG_INF;
                                        end if;
                                    else
                                        res_v.value := EXT80_INDEF_QNAN;
                                        res_v.flags.ie := '1';
                                    end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                elsif ca = EXT80_INFINITY then
                                    if ua.sign = '0' then
                                        res_v.value := EXT80_POS_INF;
                                    else
                                        res_v.value := EXT80_NEG_INF;
                                    end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                elsif cb = EXT80_INFINITY then
                                    if ub.sign = '0' then
                                        res_v.value := EXT80_POS_INF;
                                    else
                                        res_v.value := EXT80_NEG_INF;
                                    end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                -- Zero handling
                                elsif ca = EXT80_ZERO and cb = EXT80_ZERO then
                                    if ua.sign = '1' and ub.sign = '1' then
                                        res_v.value := EXT80_NEG_ZERO;
                                    elsif ua.sign = '0' and ub.sign = '0' then
                                        res_v.value := EXT80_POS_ZERO;
                                    elsif rmode = FPU_RND_DOWN then
                                        res_v.value := EXT80_NEG_ZERO;
                                    else
                                        res_v.value := EXT80_POS_ZERO;
                                    end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                elsif ca = EXT80_ZERO then
                                    res_v.value := b_eff;
                                    if cb = EXT80_DENORMAL then res_v.flags.de := '1'; end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                elsif cb = EXT80_ZERO then
                                    res_v.value := a;
                                    if ca = EXT80_DENORMAL then res_v.flags.de := '1'; end if;
                                    result_r <= res_v;
                                    state <= DONE_ST;

                                else
                                    -- Normal case: align mantissas for stage 2
                                    s1_flags <= FPU_EXC_NONE;
                                    if ca = EXT80_DENORMAL then s1_flags.de <= '1'; end if;
                                    if cb = EXT80_DENORMAL then s1_flags.de <= '1'; end if;

                                    s1_sign_a <= ua.sign;
                                    s1_sign_b <= ub.sign;
                                    s1_eff_sub <= '1' when ua.sign /= ub.sign else '0';

                                    -- Extend mantissas to 67 bits: [66:3]=mant, [2:0]=GRS
                                    mant_a_v := (others => '0');
                                    mant_a_v(66 downto 3) := ua.mant;
                                    mant_b_v := (others => '0');
                                    mant_b_v(66 downto 3) := ub.mant;

                                    -- Exponent difference and alignment
                                    exp_diff := signed("00" & ua.exp) - signed("00" & ub.exp);

                                    if exp_diff >= 0 then
                                        s1_larger_a <= '1';
                                        s1_exp <= signed("00" & ua.exp);
                                        if exp_diff > 66 then
                                            shift_amt := 67;
                                        else
                                            shift_amt := to_integer(exp_diff);
                                        end if;
                                        sticky := '0';
                                        if shift_amt > 0 then
                                            shifted_out := shift_left(mant_b_v, 67 - shift_amt);
                                            if shifted_out /= 0 then sticky := '1'; end if;
                                            mant_b_v := shift_right(mant_b_v, shift_amt);
                                            mant_b_v(0) := mant_b_v(0) or sticky;
                                        end if;
                                    else
                                        s1_larger_a <= '0';
                                        s1_exp <= signed("00" & ub.exp);
                                        if -exp_diff > 66 then
                                            shift_amt := 67;
                                        else
                                            shift_amt := to_integer(-exp_diff);
                                        end if;
                                        sticky := '0';
                                        if shift_amt > 0 then
                                            shifted_out := shift_left(mant_a_v, 67 - shift_amt);
                                            if shifted_out /= 0 then sticky := '1'; end if;
                                            mant_a_v := shift_right(mant_a_v, shift_amt);
                                            mant_a_v(0) := mant_a_v(0) or sticky;
                                        end if;
                                    end if;

                                    s1_mant_a <= mant_a_v;
                                    s1_mant_b <= mant_b_v;
                                    state <= STAGE2;
                                end if;
                            end if;
                        end if;
                    end if;

                ---------------------------------------------------------------
                -- STAGE 2: Significand add/subtract (or FRNDINT frac extract)
                ---------------------------------------------------------------
                when STAGE2 =>
                    if is_frndint = '1' then
                        -- FRNDINT stage 2: extract integer/fractional parts
                        fr_ua := s1_fr_ua;
                        fr_exp_val := s1_fr_exp_val;

                        res_v.value := ext80_pack(fr_ua);
                        res_v.flags := s1_flags;
                        res_v.c3 := '0'; res_v.c2 := '0';
                        res_v.c1 := '0'; res_v.c0 := '0';
                        res_v.unordered := '0';

                        if fr_exp_val < 0 then
                            fr_frac_bits := 64;
                            fr_int_part := (others => '0');
                            fr_frac_part := fr_ua.mant;
                        else
                            fr_frac_bits := 63 - fr_exp_val;
                            fr_mant_mask := shift_left(to_unsigned(1, 64), fr_frac_bits) - 1;
                            fr_int_part := fr_ua.mant and not fr_mant_mask;
                            fr_frac_part := fr_ua.mant and fr_mant_mask;
                        end if;

                        -- Determine rounding
                        fr_round_up := false;
                        if fr_frac_part /= 0 then
                            res_v.flags.pe := '1';
                            if fr_frac_bits > 0 then
                                fr_halfway := shift_left(to_unsigned(1, 64), fr_frac_bits - 1);
                            else
                                fr_halfway := (others => '0');
                            end if;
                            case rmode_r is
                                when "00" =>  -- RNE
                                    if fr_frac_part > fr_halfway then
                                        fr_round_up := true;
                                    elsif fr_frac_part = fr_halfway then
                                        if fr_frac_bits < 64 then
                                            fr_round_up := (fr_int_part(fr_frac_bits) = '1');
                                        end if;
                                    end if;
                                when "01" =>  -- Toward zero
                                    fr_round_up := false;
                                when "10" =>  -- Toward +inf
                                    fr_round_up := (fr_ua.sign = '0');
                                when "11" =>  -- Toward -inf
                                    fr_round_up := (fr_ua.sign = '1');
                                when others =>
                                    fr_round_up := false;
                            end case;
                        end if;

                        -- Apply rounding
                        if fr_round_up then
                            if fr_frac_bits < 64 then
                                fr_int_part := fr_int_part + shift_left(to_unsigned(1, 64), fr_frac_bits);
                                -- Detect mantissa overflow (e.g., 1.5 → 2.0)
                                if fr_int_part = 0 then
                                    fr_int_part := x"8000000000000000";
                                    fr_ua.exp := fr_ua.exp + 1;
                                end if;
                            else
                                -- Value < 1, rounding up gives 1.0
                                fr_ua.mant := x"8000000000000000";
                                fr_ua.exp := to_unsigned(16383, 15);
                                res_v.value := ext80_pack(fr_ua);
                                result_r <= res_v;
                                state <= DONE_ST;
                                -- Skip stage 3
                            end if;
                        end if;

                        -- Only continue to stage 3 if we didn't early-exit
                        if not (fr_round_up and fr_frac_bits >= 64) then
                            if fr_int_part = 0 then
                                if fr_ua.sign = '1' then
                                    res_v.value := EXT80_NEG_ZERO;
                                else
                                    res_v.value := EXT80_POS_ZERO;
                                end if;
                                result_r <= res_v;
                                state <= DONE_ST;
                            else
                                fr_ua.mant := fr_int_part;
                                res_v.value := ext80_pack(fr_ua);
                                result_r <= res_v;
                                state <= DONE_ST;
                            end if;
                        end if;

                    else
                        -- ADD/SUB stage 2: significand addition/subtraction
                        raw.exp := s1_exp;
                        raw.class := EXT80_NORMAL;

                        if s1_eff_sub = '0' then
                            -- Same signs: add
                            mant_sum := ('0' & s1_mant_a) + ('0' & s1_mant_b);
                            raw.sign := s1_sign_a;
                            if mant_sum(67) = '1' then
                                raw.mant := mant_sum(67 downto 1);
                                raw.mant(0) := raw.mant(0) or mant_sum(0);
                                raw.exp := raw.exp + 1;
                            else
                                raw.mant := mant_sum(66 downto 0);
                            end if;
                        else
                            -- Different signs: subtract
                            if s1_mant_a > s1_mant_b then
                                mant_sum := ('0' & s1_mant_a) - ('0' & s1_mant_b);
                                if s1_larger_a = '1' then
                                    raw.sign := s1_sign_a;
                                else
                                    raw.sign := not s1_sign_a;
                                end if;
                            elsif s1_mant_b > s1_mant_a then
                                mant_sum := ('0' & s1_mant_b) - ('0' & s1_mant_a);
                                raw.sign := s1_sign_b;
                            else
                                -- Equal magnitude: result is zero
                                res_v.flags := s1_flags;
                                res_v.c3 := '0'; res_v.c2 := '0';
                                res_v.c1 := '0'; res_v.c0 := '0';
                                res_v.unordered := '0';
                                if rmode_r = FPU_RND_DOWN then
                                    res_v.value := EXT80_NEG_ZERO;
                                else
                                    res_v.value := EXT80_POS_ZERO;
                                end if;
                                result_r <= res_v;
                                state <= DONE_ST;
                            end if;

                            if not (s1_mant_a = s1_mant_b) then
                                raw.mant := mant_sum(66 downto 0);
                            end if;
                        end if;

                        -- Proceed to stage 3 unless we took the zero early exit
                        if not (s1_eff_sub = '1' and s1_mant_a = s1_mant_b) then
                            s2_raw <= raw;
                            s2_flags <= s1_flags;
                            state <= STAGE3;
                        end if;
                    end if;

                ---------------------------------------------------------------
                -- STAGE 3: Normalize + round + pack (ADD/SUB only)
                ---------------------------------------------------------------
                when STAGE3 =>
                    raw := ext80_normalize(s2_raw);
                    rounded := ext80_round(raw, rmode_r);

                    res_v.value := rounded.value;
                    res_v.flags := s2_flags;
                    -- Merge flags from round
                    res_v.flags.ie := res_v.flags.ie or rounded.flags.ie;
                    res_v.flags.de := res_v.flags.de or rounded.flags.de;
                    res_v.flags.oe := res_v.flags.oe or rounded.flags.oe;
                    res_v.flags.ue := res_v.flags.ue or rounded.flags.ue;
                    res_v.flags.pe := res_v.flags.pe or rounded.flags.pe;
                    res_v.c3 := '0'; res_v.c2 := '0';
                    res_v.c1 := '0'; res_v.c0 := '0';
                    res_v.unordered := '0';
                    result_r <= res_v;
                    state <= DONE_ST;

                ---------------------------------------------------------------
                -- DONE: Hold result for one cycle
                ---------------------------------------------------------------
                when DONE_ST =>
                    state <= IDLE;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
