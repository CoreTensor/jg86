-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 ALU Shift/Rotate Sub-entity
-- VHDL-2008
-- Ops: SHL, SHR, SAR, ROL, ROR, RCL, RCR, SHLD, SHRD

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity alu_shift is
    port (
        op          : in  alu_op_t;
        a           : in  word_t;
        b           : in  word_t;
        dividend_hi : in  word_t;
        cf_in       : in  std_logic;
        op_size     : in  std_logic_vector(1 downto 0);

        result      : out word_t;
        cf_out      : out std_logic;
        of_out      : out std_logic
    );
end entity alu_shift;

architecture rtl of alu_shift is
begin

    process(all)
        variable shift_amt : natural range 0 to 31;
        variable temp64    : unsigned(63 downto 0);
        variable a_s       : signed(31 downto 0);
        variable result_s  : signed(31 downto 0);

        variable res_v     : word_t;
        variable cf_v      : std_logic;
        variable of_v      : std_logic;

        variable msb_idx   : natural range 0 to 31;
        variable carry_idx : natural range 0 to 32;
    begin
        -- Defaults
        res_v := (others => '0');
        cf_v := '0';
        of_v := '0';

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

        shift_amt := safe_to_nat(unsigned(b(4 downto 0)));
        a_s := signed(a);

        case op is
            when ALU_SHL =>
                if shift_amt = 0 then
                    res_v := a;
                    cf_v := cf_in;
                else
                    temp64 := shift_left(unsigned(x"00000000" & a), shift_amt);
                    res_v := std_logic_vector(temp64(31 downto 0));
                    cf_v := temp64(carry_idx);
                    if shift_amt = 1 then
                        of_v := res_v(msb_idx) xor cf_v;
                    end if;
                end if;

            when ALU_SHR =>
                if shift_amt = 0 then
                    res_v := a;
                    cf_v := cf_in;
                else
                    case op_size is
                        when "00" =>
                            temp64 := unsigned(x"000000" & a(7 downto 0) & x"00000000");
                            temp64 := shift_right(temp64, shift_amt);
                            res_v(7 downto 0) := std_logic_vector(temp64(39 downto 32));
                            res_v(31 downto 8) := a(31 downto 8);
                        when "01" =>
                            temp64 := unsigned(x"0000" & a(15 downto 0) & x"00000000");
                            temp64 := shift_right(temp64, shift_amt);
                            res_v(15 downto 0) := std_logic_vector(temp64(47 downto 32));
                            res_v(31 downto 16) := a(31 downto 16);
                        when others =>
                            temp64 := unsigned(a & x"00000000");
                            temp64 := shift_right(temp64, shift_amt);
                            res_v := std_logic_vector(temp64(63 downto 32));
                    end case;
                    cf_v := temp64(31);
                    if shift_amt = 1 then
                        of_v := a(msb_idx);
                    end if;
                end if;

            when ALU_SAR =>
                if shift_amt = 0 then
                    res_v := a;
                    cf_v := cf_in;
                else
                    case op_size is
                        when "00" =>
                            if a(7) = '1' then
                                result_s := shift_right(signed(x"FFFFFF" & a(7 downto 0)), shift_amt);
                            else
                                result_s := shift_right(signed(x"000000" & a(7 downto 0)), shift_amt);
                            end if;
                            res_v := x"000000" & std_logic_vector(result_s(7 downto 0));
                        when "01" =>
                            if a(15) = '1' then
                                result_s := shift_right(signed(x"FFFF" & a(15 downto 0)), shift_amt);
                            else
                                result_s := shift_right(signed(x"0000" & a(15 downto 0)), shift_amt);
                            end if;
                            res_v := x"0000" & std_logic_vector(result_s(15 downto 0));
                        when others =>
                            result_s := shift_right(a_s, shift_amt);
                            res_v := std_logic_vector(result_s);
                    end case;
                    case op_size is
                        when "00" =>
                            if shift_amt <= 8 then
                                cf_v := a(shift_amt - 1);
                            else
                                cf_v := a(7);
                            end if;
                        when "01" =>
                            if shift_amt <= 16 then
                                cf_v := a(shift_amt - 1);
                            else
                                cf_v := a(15);
                            end if;
                        when others =>
                            cf_v := a(shift_amt - 1);
                    end case;
                    if shift_amt = 1 then
                        of_v := '0';
                    end if;
                end if;

            when ALU_ROL =>
                if shift_amt = 0 then
                    res_v := a;
                    cf_v := cf_in;
                else
                    case op_size is
                        when "00" =>
                            res_v(7 downto 0) := std_logic_vector(rotate_left(unsigned(a(7 downto 0)), shift_amt mod 8));
                            res_v(31 downto 8) := a(31 downto 8);
                            cf_v := res_v(0);
                            if shift_amt = 1 then
                                of_v := res_v(7) xor res_v(0);
                            end if;
                        when "01" =>
                            res_v(15 downto 0) := std_logic_vector(rotate_left(unsigned(a(15 downto 0)), shift_amt mod 16));
                            res_v(31 downto 16) := a(31 downto 16);
                            cf_v := res_v(0);
                            if shift_amt = 1 then
                                of_v := res_v(15) xor res_v(0);
                            end if;
                        when others =>
                            res_v := std_logic_vector(rotate_left(unsigned(a), shift_amt));
                            cf_v := res_v(0);
                            if shift_amt = 1 then
                                of_v := res_v(31) xor res_v(0);
                            end if;
                    end case;
                end if;

            when ALU_ROR =>
                if shift_amt = 0 then
                    res_v := a;
                    cf_v := cf_in;
                else
                    case op_size is
                        when "00" =>
                            res_v(7 downto 0) := std_logic_vector(rotate_right(unsigned(a(7 downto 0)), shift_amt mod 8));
                            res_v(31 downto 8) := a(31 downto 8);
                            cf_v := res_v(7);
                            if shift_amt = 1 then
                                of_v := res_v(7) xor res_v(6);
                            end if;
                        when "01" =>
                            res_v(15 downto 0) := std_logic_vector(rotate_right(unsigned(a(15 downto 0)), shift_amt mod 16));
                            res_v(31 downto 16) := a(31 downto 16);
                            cf_v := res_v(15);
                            if shift_amt = 1 then
                                of_v := res_v(15) xor res_v(14);
                            end if;
                        when others =>
                            res_v := std_logic_vector(rotate_right(unsigned(a), shift_amt));
                            cf_v := res_v(31);
                            if shift_amt = 1 then
                                of_v := res_v(31) xor res_v(30);
                            end if;
                    end case;
                end if;

            when ALU_RCL =>
                if shift_amt = 0 then
                    res_v := a;
                    cf_v := cf_in;
                else
                    case op_size is
                        when "00" =>
                            temp64(8 downto 0) := unsigned(cf_in & a(7 downto 0));
                            temp64(8 downto 0) := rotate_left(temp64(8 downto 0), shift_amt mod 9);
                            res_v(7 downto 0) := std_logic_vector(temp64(7 downto 0));
                            res_v(31 downto 8) := a(31 downto 8);
                            cf_v := temp64(8);
                            if shift_amt = 1 then
                                of_v := res_v(7) xor cf_v;
                            end if;
                        when "01" =>
                            temp64(16 downto 0) := unsigned(cf_in & a(15 downto 0));
                            temp64(16 downto 0) := rotate_left(temp64(16 downto 0), shift_amt mod 17);
                            res_v(15 downto 0) := std_logic_vector(temp64(15 downto 0));
                            res_v(31 downto 16) := a(31 downto 16);
                            cf_v := temp64(16);
                            if shift_amt = 1 then
                                of_v := res_v(15) xor cf_v;
                            end if;
                        when others =>
                            temp64(32 downto 0) := unsigned(cf_in & a);
                            temp64(32 downto 0) := rotate_left(temp64(32 downto 0), shift_amt mod 33);
                            res_v := std_logic_vector(temp64(31 downto 0));
                            cf_v := temp64(32);
                            if shift_amt = 1 then
                                of_v := res_v(31) xor cf_v;
                            end if;
                    end case;
                end if;

            when ALU_RCR =>
                if shift_amt = 0 then
                    res_v := a;
                    cf_v := cf_in;
                else
                    case op_size is
                        when "00" =>
                            temp64(8 downto 0) := unsigned(cf_in & a(7 downto 0));
                            temp64(8 downto 0) := rotate_right(temp64(8 downto 0), shift_amt mod 9);
                            res_v(7 downto 0) := std_logic_vector(temp64(7 downto 0));
                            res_v(31 downto 8) := a(31 downto 8);
                            cf_v := temp64(8);
                            if shift_amt = 1 then
                                of_v := res_v(7) xor res_v(6);
                            end if;
                        when "01" =>
                            temp64(16 downto 0) := unsigned(cf_in & a(15 downto 0));
                            temp64(16 downto 0) := rotate_right(temp64(16 downto 0), shift_amt mod 17);
                            res_v(15 downto 0) := std_logic_vector(temp64(15 downto 0));
                            res_v(31 downto 16) := a(31 downto 16);
                            cf_v := temp64(16);
                            if shift_amt = 1 then
                                of_v := res_v(15) xor res_v(14);
                            end if;
                        when others =>
                            temp64(32 downto 0) := unsigned(cf_in & a);
                            temp64(32 downto 0) := rotate_right(temp64(32 downto 0), shift_amt mod 33);
                            res_v := std_logic_vector(temp64(31 downto 0));
                            cf_v := temp64(32);
                            if shift_amt = 1 then
                                of_v := res_v(31) xor res_v(30);
                            end if;
                    end case;
                end if;

            when ALU_SHLD =>
                case op_size is
                    when "00" =>
                        if (shift_amt mod 8) = 0 then
                            res_v := a;
                            cf_v := cf_in;
                        else
                            temp64(15 downto 0) := unsigned(a(7 downto 0) & dividend_hi(7 downto 0));
                            temp64(15 downto 0) := shift_left(temp64(15 downto 0), shift_amt mod 8);
                            res_v(7 downto 0) := std_logic_vector(temp64(15 downto 8));
                            res_v(31 downto 8) := a(31 downto 8);
                            cf_v := a(8 - (shift_amt mod 8));
                            if shift_amt = 1 then
                                of_v := res_v(7) xor a(7);
                            end if;
                        end if;
                    when "01" =>
                        if (shift_amt mod 16) = 0 then
                            res_v := a;
                            cf_v := cf_in;
                        else
                            temp64(31 downto 0) := unsigned(a(15 downto 0) & dividend_hi(15 downto 0));
                            temp64(31 downto 0) := shift_left(temp64(31 downto 0), shift_amt mod 16);
                            res_v(15 downto 0) := std_logic_vector(temp64(31 downto 16));
                            res_v(31 downto 16) := a(31 downto 16);
                            cf_v := a(16 - (shift_amt mod 16));
                            if shift_amt = 1 then
                                of_v := res_v(15) xor a(15);
                            end if;
                        end if;
                    when others =>
                        if shift_amt = 0 then
                            res_v := a;
                            cf_v := cf_in;
                        else
                            temp64 := unsigned(a & dividend_hi);
                            temp64 := shift_left(temp64, shift_amt);
                            res_v := std_logic_vector(temp64(63 downto 32));
                            cf_v := a(32 - shift_amt);
                            if shift_amt = 1 then
                                of_v := res_v(31) xor a(31);
                            end if;
                        end if;
                end case;

            when ALU_SHRD =>
                case op_size is
                    when "00" =>
                        if (shift_amt mod 8) = 0 then
                            res_v := a;
                            cf_v := cf_in;
                        else
                            temp64(15 downto 0) := unsigned(dividend_hi(7 downto 0) & a(7 downto 0));
                            temp64(15 downto 0) := shift_right(temp64(15 downto 0), shift_amt mod 8);
                            res_v(7 downto 0) := std_logic_vector(temp64(7 downto 0));
                            res_v(31 downto 8) := a(31 downto 8);
                            cf_v := a((shift_amt mod 8) - 1);
                            if shift_amt = 1 then
                                of_v := res_v(7) xor a(7);
                            end if;
                        end if;
                    when "01" =>
                        if (shift_amt mod 16) = 0 then
                            res_v := a;
                            cf_v := cf_in;
                        else
                            temp64(31 downto 0) := unsigned(dividend_hi(15 downto 0) & a(15 downto 0));
                            temp64(31 downto 0) := shift_right(temp64(31 downto 0), shift_amt mod 16);
                            res_v(15 downto 0) := std_logic_vector(temp64(15 downto 0));
                            res_v(31 downto 16) := a(31 downto 16);
                            cf_v := a((shift_amt mod 16) - 1);
                            if shift_amt = 1 then
                                of_v := res_v(15) xor a(15);
                            end if;
                        end if;
                    when others =>
                        if shift_amt = 0 then
                            res_v := a;
                            cf_v := cf_in;
                        else
                            temp64 := unsigned(dividend_hi & a);
                            temp64 := shift_right(temp64, shift_amt);
                            res_v := std_logic_vector(temp64(31 downto 0));
                            cf_v := a(shift_amt - 1);
                            if shift_amt = 1 then
                                of_v := res_v(31) xor a(31);
                            end if;
                        end if;
                end case;

            when others =>
                res_v := a;
                cf_v := cf_in;
        end case;

        result <= res_v;
        cf_out <= cf_v;
        of_out <= of_v;
    end process;

end architecture rtl;
