-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 ALU Logic/Bit/Division Sub-entity
-- VHDL-2008
-- Ops: AND, OR, XOR, NOT, TEST, BSF, BSR, BSWAP, CBW, CWD, MUL, IMUL, DIV, IDIV

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity alu_logic is
    port (
        op              : in  alu_op_t;
        a               : in  word_t;
        b               : in  word_t;
        cf_in           : in  std_logic;
        op_size         : in  std_logic_vector(1 downto 0);

        result          : out word_t;
        result_hi       : out word_t;
        cf_out          : out std_logic;
        of_out          : out std_logic;
        zf_override     : out std_logic;
        zf_override_en  : out std_logic
    );
end entity alu_logic;

architecture rtl of alu_logic is
begin

    process(all)
        variable res_v     : word_t;
        variable res_hi_v  : word_t;
        variable cf_v      : std_logic;
        variable of_v      : std_logic;
        variable zf_ovr_en_v : std_logic;
        variable zf_ovr_v    : std_logic;
    begin
        -- Defaults
        res_v := (others => '0');
        res_hi_v := (others => '0');
        cf_v := '0';
        of_v := '0';
        zf_ovr_en_v := '0';
        zf_ovr_v := '0';

        case op is
            when ALU_AND | ALU_TEST =>
                res_v := a and b;
                cf_v := '0';
                of_v := '0';

            when ALU_OR =>
                res_v := a or b;
                cf_v := '0';
                of_v := '0';

            when ALU_XOR =>
                res_v := a xor b;
                cf_v := '0';
                of_v := '0';

            when ALU_NOT =>
                res_v := not a;
                cf_v := cf_in;

            when ALU_MUL | ALU_IMUL =>
                -- Handled by registered jg86_mul entity
                res_v := a;
                res_hi_v := (others => '0');

            when ALU_DIV | ALU_IDIV =>
                -- Handled by registered jg86_div entity
                res_v := a;
                res_hi_v := (others => '0');

            when ALU_BSF =>
                res_v := (others => '0');
                cf_v := '0';
                of_v := '0';
                zf_ovr_en_v := '1';
                case op_size is
                    when "00" =>
                        if a(7 downto 0) = x"00" then
                            zf_ovr_v := '1';
                        else
                            zf_ovr_v := '0';
                            for i in 0 to 7 loop
                                if a(i) = '1' then
                                    res_v := std_logic_vector(to_unsigned(i, 32));
                                    exit;
                                end if;
                            end loop;
                        end if;
                    when "01" =>
                        if a(15 downto 0) = x"0000" then
                            zf_ovr_v := '1';
                        else
                            zf_ovr_v := '0';
                            for i in 0 to 15 loop
                                if a(i) = '1' then
                                    res_v := std_logic_vector(to_unsigned(i, 32));
                                    exit;
                                end if;
                            end loop;
                        end if;
                    when others =>
                        if a = x"00000000" then
                            zf_ovr_v := '1';
                        else
                            zf_ovr_v := '0';
                            for i in 0 to 31 loop
                                if a(i) = '1' then
                                    res_v := std_logic_vector(to_unsigned(i, 32));
                                    exit;
                                end if;
                            end loop;
                        end if;
                end case;

            when ALU_BSR =>
                res_v := (others => '0');
                cf_v := '0';
                of_v := '0';
                zf_ovr_en_v := '1';
                case op_size is
                    when "00" =>
                        if a(7 downto 0) = x"00" then
                            zf_ovr_v := '1';
                        else
                            zf_ovr_v := '0';
                            for i in 7 downto 0 loop
                                if a(i) = '1' then
                                    res_v := std_logic_vector(to_unsigned(i, 32));
                                    exit;
                                end if;
                            end loop;
                        end if;
                    when "01" =>
                        if a(15 downto 0) = x"0000" then
                            zf_ovr_v := '1';
                        else
                            zf_ovr_v := '0';
                            for i in 15 downto 0 loop
                                if a(i) = '1' then
                                    res_v := std_logic_vector(to_unsigned(i, 32));
                                    exit;
                                end if;
                            end loop;
                        end if;
                    when others =>
                        if a = x"00000000" then
                            zf_ovr_v := '1';
                        else
                            zf_ovr_v := '0';
                            for i in 31 downto 0 loop
                                if a(i) = '1' then
                                    res_v := std_logic_vector(to_unsigned(i, 32));
                                    exit;
                                end if;
                            end loop;
                        end if;
                end case;

            when ALU_BSWAP =>
                res_v := a(7 downto 0) & a(15 downto 8) &
                         a(23 downto 16) & a(31 downto 24);
                cf_v := cf_in;

            when ALU_CBW =>
                case op_size is
                    when "01" =>
                        if a(7) = '1' then
                            res_v := a(31 downto 16) & x"FF" & a(7 downto 0);
                        else
                            res_v := a(31 downto 16) & x"00" & a(7 downto 0);
                        end if;
                    when others =>
                        if a(15) = '1' then
                            res_v := x"FFFF" & a(15 downto 0);
                        else
                            res_v := x"0000" & a(15 downto 0);
                        end if;
                end case;
                cf_v := cf_in;

            when ALU_CWD =>
                res_v := a;
                case op_size is
                    when "01" =>
                        if a(15) = '1' then
                            res_hi_v := b(31 downto 16) & x"FFFF";
                        else
                            res_hi_v := b(31 downto 16) & x"0000";
                        end if;
                    when others =>
                        if a(31) = '1' then
                            res_hi_v := x"FFFFFFFF";
                        else
                            res_hi_v := x"00000000";
                        end if;
                end case;
                cf_v := cf_in;

            when others =>
                res_v := a;
                cf_v := cf_in;
        end case;

        result <= res_v;
        result_hi <= res_hi_v;
        cf_out <= cf_v;
        of_out <= of_v;
        zf_override <= zf_ovr_v;
        zf_override_en <= zf_ovr_en_v;
    end process;

end architecture rtl;
