-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- G6 jg86 Sequential Integer Divide Unit
-- VHDL-2008
-- Replaces combinational ALU_DIV/ALU_IDIV with iterative restoring division
-- for gate reduction on ECP5. Uses 32-cycle division loop.
-- Latency: 34 cycles (typical), 2 cycles (div-by-zero/overflow early exit).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity jg86_div is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        start       : in  std_logic;

        is_signed   : in  std_logic;          -- '1' for IDIV, '0' for DIV
        op_size     : in  std_logic_vector(1 downto 0);  -- 00=8, 01=16, 10=32
        a           : in  word_t;             -- Operand A (low dividend: AX/AX/EAX)
        b           : in  word_t;             -- Operand B (divisor)
        dividend_hi : in  word_t;             -- Upper dividend (EDX for 16/32-bit)

        result_lo   : out word_t;             -- Quotient (packed for 8-bit: AH=rem, AL=quot)
        result_hi   : out word_t;             -- Remainder (for 16/32-bit)
        div_error   : out std_logic;          -- Division error (#DE)
        done        : out std_logic;
        busy        : out std_logic
    );
end entity jg86_div;

architecture rtl of jg86_div is

    type state_t is (IDLE, COMPUTING, FINALIZE, S_DONE, S_ERROR);
    signal state : state_t := IDLE;

    -- Division working registers
    signal rem_r       : unsigned(32 downto 0) := (others => '0');  -- 33-bit partial remainder
    signal quo_r       : unsigned(31 downto 0) := (others => '0');  -- quotient accumulator
    signal dvd_lo_r    : unsigned(31 downto 0) := (others => '0');  -- working dividend (shifts left)
    signal dvsr_r      : unsigned(31 downto 0) := (others => '0');  -- latched divisor
    signal counter_r   : unsigned(4 downto 0)  := (others => '0'); -- bit counter (31 downto 0)

    -- Sign tracking for IDIV
    signal quo_neg_r   : std_logic := '0';  -- quotient should be negated
    signal rem_neg_r   : std_logic := '0';  -- remainder should be negated
    signal op_size_r   : std_logic_vector(1 downto 0) := "00";
    signal is_signed_r : std_logic := '0';

begin

    done      <= '1' when state = S_DONE or state = S_ERROR else '0';
    div_error <= '1' when state = S_ERROR else '0';
    busy      <= '1' when state = COMPUTING or state = FINALIZE else
                 start when state = IDLE else '0';

    process(clk)
        variable dividend_full : unsigned(63 downto 0);
        variable divisor_v     : unsigned(31 downto 0);
        variable dvd_sign      : std_logic;
        variable dvsr_sign     : std_logic;
        variable trial         : unsigned(32 downto 0);
        variable final_quo     : unsigned(31 downto 0);
        variable final_rem     : unsigned(31 downto 0);
        variable div_err_v     : std_logic;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= IDLE;
                rem_r <= (others => '0');
                quo_r <= (others => '0');
                dvd_lo_r <= (others => '0');
                dvsr_r <= (others => '0');
                counter_r <= (others => '0');
                quo_neg_r <= '0';
                rem_neg_r <= '0';
                op_size_r <= "00";
                is_signed_r <= '0';
                result_lo <= (others => '0');
                result_hi <= (others => '0');
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            op_size_r <= op_size;
                            is_signed_r <= is_signed;
                            quo_neg_r <= '0';
                            rem_neg_r <= '0';
                            quo_r <= (others => '0');

                            -- Format operands based on op_size and signedness
                            if is_signed = '1' then
                                -- IDIV: compute absolute values, record signs
                                case op_size is
                                    when "00" =>  -- 8-bit: dividend = signed AX (16-bit)
                                        dvd_sign := a(15);
                                        dvsr_sign := b(7);
                                        if a(15) = '1' then
                                            dividend_full := resize(unsigned(-signed(a(15 downto 0))), 64);
                                        else
                                            dividend_full := resize(unsigned(a(15 downto 0)), 64);
                                        end if;
                                        if b(7) = '1' then
                                            divisor_v := resize(unsigned(-signed(b(7 downto 0))), 32);
                                        else
                                            divisor_v := resize(unsigned(b(7 downto 0)), 32);
                                        end if;
                                    when "01" =>  -- 16-bit: dividend = signed DX:AX (32-bit)
                                        dvd_sign := dividend_hi(15);
                                        dvsr_sign := b(15);
                                        if dividend_hi(15) = '1' then
                                            dividend_full := resize(unsigned(-signed(dividend_hi(15 downto 0) & a(15 downto 0))), 64);
                                        else
                                            dividend_full := resize(unsigned(dividend_hi(15 downto 0) & a(15 downto 0)), 64);
                                        end if;
                                        if b(15) = '1' then
                                            divisor_v := resize(unsigned(-signed(b(15 downto 0))), 32);
                                        else
                                            divisor_v := resize(unsigned(b(15 downto 0)), 32);
                                        end if;
                                    when others =>  -- 32-bit: dividend = signed EDX:EAX (64-bit)
                                        dvd_sign := dividend_hi(31);
                                        dvsr_sign := b(31);
                                        if dividend_hi(31) = '1' then
                                            dividend_full := unsigned(-signed(dividend_hi & a));
                                        else
                                            dividend_full := unsigned(dividend_hi & a);
                                        end if;
                                        if b(31) = '1' then
                                            divisor_v := unsigned(-signed(b));
                                        else
                                            divisor_v := unsigned(b);
                                        end if;
                                end case;
                                quo_neg_r <= dvd_sign xor dvsr_sign;
                                rem_neg_r <= dvd_sign;
                            else
                                -- DIV: unsigned, format by op_size
                                case op_size is
                                    when "00" =>
                                        dividend_full := resize(unsigned(a(15 downto 0)), 64);
                                        divisor_v := resize(unsigned(b(7 downto 0)), 32);
                                    when "01" =>
                                        dividend_full := resize(unsigned(dividend_hi(15 downto 0) & a(15 downto 0)), 64);
                                        divisor_v := resize(unsigned(b(15 downto 0)), 32);
                                    when others =>
                                        dividend_full := unsigned(dividend_hi & a);
                                        divisor_v := unsigned(b);
                                end case;
                            end if;

                            -- Check divide-by-zero
                            if divisor_v = 0 then
                                state <= S_ERROR;
                            -- Check overflow: if dividend_hi >= divisor, quotient > 32 bits
                            elsif dividend_full(63 downto 32) >= divisor_v then
                                state <= S_ERROR;
                            else
                                -- Initialize division registers
                                rem_r <= '0' & dividend_full(63 downto 32);
                                dvd_lo_r <= dividend_full(31 downto 0);
                                dvsr_r <= divisor_v;
                                counter_r <= to_unsigned(31, 5);
                                state <= COMPUTING;
                            end if;
                        end if;

                    when COMPUTING =>
                        -- Restoring division: one bit per cycle
                        -- Shift remainder left by 1, bring in MSB of working dividend
                        trial := rem_r(31 downto 0) & dvd_lo_r(31);
                        dvd_lo_r <= dvd_lo_r(30 downto 0) & '0';

                        if trial >= ('0' & dvsr_r) then
                            rem_r <= trial - ('0' & dvsr_r);
                            quo_r(to_integer(counter_r)) <= '1';
                        else
                            rem_r <= trial;
                            -- quo_r bit stays '0' (initialized to 0)
                        end if;

                        if counter_r = 0 then
                            state <= FINALIZE;
                        else
                            counter_r <= counter_r - 1;
                        end if;

                    when FINALIZE =>
                        -- Apply sign correction for IDIV and check overflow
                        div_err_v := '0';

                        if is_signed_r = '1' then
                            -- Signed overflow check (on unsigned quotient before negation)
                            case op_size_r is
                                when "00" =>  -- 8-bit: quotient in [-128, 127]
                                    if quo_neg_r = '1' then
                                        if quo_r > 128 then div_err_v := '1'; end if;
                                    else
                                        if quo_r > 127 then div_err_v := '1'; end if;
                                    end if;
                                when "01" =>  -- 16-bit: quotient in [-32768, 32767]
                                    if quo_neg_r = '1' then
                                        if quo_r > 32768 then div_err_v := '1'; end if;
                                    else
                                        if quo_r > 32767 then div_err_v := '1'; end if;
                                    end if;
                                when others =>  -- 32-bit: quotient in [-2^31, 2^31-1]
                                    if quo_neg_r = '1' then
                                        -- quo_r > 0x80000000
                                        if quo_r(31) = '1' and quo_r(30 downto 0) /= 0 then
                                            div_err_v := '1';
                                        end if;
                                    else
                                        -- quo_r > 0x7FFFFFFF
                                        if quo_r(31) = '1' then div_err_v := '1'; end if;
                                    end if;
                            end case;

                            -- Apply signs
                            if quo_neg_r = '1' then
                                final_quo := unsigned(-signed(quo_r));
                            else
                                final_quo := quo_r;
                            end if;
                            if rem_neg_r = '1' then
                                final_rem := unsigned(-signed(rem_r(31 downto 0)));
                            else
                                final_rem := rem_r(31 downto 0);
                            end if;
                        else
                            -- Unsigned overflow check for smaller op sizes
                            case op_size_r is
                                when "00" =>
                                    if quo_r(31 downto 8) /= 0 then div_err_v := '1'; end if;
                                when "01" =>
                                    if quo_r(31 downto 16) /= 0 then div_err_v := '1'; end if;
                                when others =>
                                    null;  -- 32-bit always fits (dividend_hi < divisor check)
                            end case;
                            final_quo := quo_r;
                            final_rem := rem_r(31 downto 0);
                        end if;

                        if div_err_v = '1' then
                            state <= S_ERROR;
                        else
                            -- Pack results based on op_size
                            case op_size_r is
                                when "00" =>  -- 8-bit: AL=quotient, AH=remainder
                                    result_lo <= x"0000" &
                                        std_logic_vector(final_rem(7 downto 0)) &
                                        std_logic_vector(final_quo(7 downto 0));
                                    result_hi <= (others => '0');
                                when "01" =>  -- 16-bit: AX=quotient, DX=remainder
                                    result_lo <= x"0000" &
                                        std_logic_vector(final_quo(15 downto 0));
                                    result_hi <= x"0000" &
                                        std_logic_vector(final_rem(15 downto 0));
                                when others =>  -- 32-bit: EAX=quotient, EDX=remainder
                                    result_lo <= std_logic_vector(final_quo);
                                    result_hi <= std_logic_vector(final_rem);
                            end case;
                            state <= S_DONE;
                        end if;

                    when S_DONE | S_ERROR =>
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
