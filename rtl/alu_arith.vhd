-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 ALU Arithmetic Sub-entity
-- VHDL-2008
-- Ops: NOP, ADD, ADC, SUB, SBB, CMP, NEG, INC, DEC

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity alu_arith is
    port (
        op      : in  alu_op_t;
        a       : in  word_t;
        b       : in  word_t;
        cf_in   : in  std_logic;
        op_size : in  std_logic_vector(1 downto 0);

        result  : out word_t;
        cf_out  : out std_logic;
        of_out  : out std_logic;
        af_out  : out std_logic
    );
end entity alu_arith;

architecture rtl of alu_arith is
begin

    process(all)
        variable a_ext_v   : unsigned(32 downto 0);
        variable b_ext_v   : unsigned(32 downto 0);
        variable sum_v     : unsigned(32 downto 0);
        variable diff_v    : unsigned(32 downto 0);
        variable res_v     : word_t;
        variable cf_v      : std_logic;
        variable of_v      : std_logic;

        variable a_half_v    : unsigned(4 downto 0);
        variable b_half_v    : unsigned(4 downto 0);
        variable half_sum_v  : unsigned(4 downto 0);
        variable half_diff_v : unsigned(4 downto 0);

        variable msb_idx   : natural range 0 to 31;
        variable carry_idx : natural range 0 to 32;
        variable af_v      : std_logic;
    begin
        -- Defaults
        res_v := (others => '0');
        cf_v := '0';
        of_v := '0';
        af_v := '0';
        half_sum_v := (others => '0');
        half_diff_v := (others => '0');

        -- Determine MSB and carry positions based on operand size
        case op_size is
            when "00" =>
                msb_idx := 7;
                carry_idx := 8;
            when "01" =>
                msb_idx := 15;
                carry_idx := 16;
            when others =>
                msb_idx := 31;
                carry_idx := 32;
        end case;

        -- Mask operands based on size before extending for arithmetic
        case op_size is
            when "00" =>
                a_ext_v := unsigned('0' & x"000000" & a(7 downto 0));
                b_ext_v := unsigned('0' & x"000000" & b(7 downto 0));
            when "01" =>
                a_ext_v := unsigned('0' & x"0000" & a(15 downto 0));
                b_ext_v := unsigned('0' & x"0000" & b(15 downto 0));
            when others =>
                a_ext_v := unsigned('0' & a);
                b_ext_v := unsigned('0' & b);
        end case;

        a_half_v := unsigned('0' & a(3 downto 0));
        b_half_v := unsigned('0' & b(3 downto 0));

        case op is
            when ALU_NOP =>
                res_v := a;
                cf_v := cf_in;

            when ALU_ADD =>
                sum_v := a_ext_v + b_ext_v;
                half_sum_v := a_half_v + b_half_v;
                res_v := std_logic_vector(sum_v(31 downto 0));
                cf_v := sum_v(carry_idx);
                of_v := (a(msb_idx) xnor b(msb_idx)) and (a(msb_idx) xor res_v(msb_idx));

            when ALU_ADC =>
                sum_v := a_ext_v + b_ext_v + unsigned'("" & cf_in);
                half_sum_v := a_half_v + b_half_v + unsigned'("" & cf_in);
                res_v := std_logic_vector(sum_v(31 downto 0));
                cf_v := sum_v(carry_idx);
                of_v := (a(msb_idx) xnor b(msb_idx)) and (a(msb_idx) xor res_v(msb_idx));

            when ALU_SUB | ALU_CMP =>
                diff_v := a_ext_v - b_ext_v;
                half_diff_v := a_half_v - b_half_v;
                res_v := std_logic_vector(diff_v(31 downto 0));
                cf_v := diff_v(carry_idx);
                of_v := (a(msb_idx) xor b(msb_idx)) and (a(msb_idx) xor res_v(msb_idx));

            when ALU_SBB =>
                diff_v := a_ext_v - b_ext_v - unsigned'("" & cf_in);
                half_diff_v := a_half_v - b_half_v - unsigned'("" & cf_in);
                res_v := std_logic_vector(diff_v(31 downto 0));
                cf_v := diff_v(carry_idx);
                of_v := (a(msb_idx) xor b(msb_idx)) and (a(msb_idx) xor res_v(msb_idx));

            when ALU_NEG =>
                diff_v := to_unsigned(0, 33) - a_ext_v;
                half_diff_v := to_unsigned(0, 5) - a_half_v;
                res_v := std_logic_vector(diff_v(31 downto 0));
                case op_size is
                    when "00" =>
                        cf_v := '0' when a(7 downto 0) = x"00" else '1';
                        of_v := '1' when a(7 downto 0) = x"80" else '0';
                    when "01" =>
                        cf_v := '0' when a(15 downto 0) = x"0000" else '1';
                        of_v := '1' when a(15 downto 0) = x"8000" else '0';
                    when others =>
                        cf_v := '0' when a = x"00000000" else '1';
                        of_v := '1' when a = x"80000000" else '0';
                end case;

            when ALU_INC =>
                sum_v := a_ext_v + 1;
                half_sum_v := a_half_v + 1;
                res_v := std_logic_vector(sum_v(31 downto 0));
                cf_v := cf_in;  -- INC doesn't affect CF
                case op_size is
                    when "00" =>
                        of_v := '1' when a(7 downto 0) = x"7F" else '0';
                    when "01" =>
                        of_v := '1' when a(15 downto 0) = x"7FFF" else '0';
                    when others =>
                        of_v := '1' when a = x"7FFFFFFF" else '0';
                end case;

            when ALU_DEC =>
                diff_v := a_ext_v - 1;
                half_diff_v := a_half_v - 1;
                res_v := std_logic_vector(diff_v(31 downto 0));
                cf_v := cf_in;  -- DEC doesn't affect CF
                case op_size is
                    when "00" =>
                        of_v := '1' when a(7 downto 0) = x"80" else '0';
                    when "01" =>
                        of_v := '1' when a(15 downto 0) = x"8000" else '0';
                    when others =>
                        of_v := '1' when a = x"80000000" else '0';
                end case;

            when others =>
                res_v := a;
                cf_v := cf_in;
        end case;

        -- AF: carry/borrow from bit 3 to bit 4
        case op is
            when ALU_ADD | ALU_ADC | ALU_INC =>
                af_v := half_sum_v(4);
            when ALU_SUB | ALU_SBB | ALU_CMP | ALU_DEC | ALU_NEG =>
                af_v := half_diff_v(4);
            when others =>
                af_v := '0';
        end case;

        result <= res_v;
        cf_out <= cf_v;
        of_out <= of_v;
        af_out <= af_v;
    end process;

end architecture rtl;
