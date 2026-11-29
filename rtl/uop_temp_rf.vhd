-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Micro-Operation Temporary Register File
-- VHDL-2008
-- 8 temporary registers (t0-t7), 2 read ports, 2 write ports

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity uop_temp_rf is
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;

        rd_addr_a : in  std_logic_vector(2 downto 0);
        rd_data_a : out word_t;

        rd_addr_b : in  std_logic_vector(2 downto 0);
        rd_data_b : out word_t;

        wr_en     : in  std_logic;
        wr_addr   : in  std_logic_vector(2 downto 0);
        wr_data   : in  word_t;

        wr2_en    : in  std_logic;
        wr2_addr  : in  std_logic_vector(2 downto 0);
        wr2_data  : in  word_t
    );
end entity uop_temp_rf;

architecture rtl of uop_temp_rf is

    type temp_array_t is array (0 to 7) of word_t;
    signal temps : temp_array_t := (others => (others => '0'));

begin

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                temps <= (others => (others => '0'));
            else
                if wr_en = '1' and wr2_en = '1' then
                    if wr_addr = wr2_addr then
                        temps(safe_to_nat(wr2_addr)) <= wr2_data;
                    else
                        temps(safe_to_nat(wr_addr)) <= wr_data;
                        temps(safe_to_nat(wr2_addr)) <= wr2_data;
                    end if;
                elsif wr2_en = '1' then
                    temps(safe_to_nat(wr2_addr)) <= wr2_data;
                elsif wr_en = '1' then
                    temps(safe_to_nat(wr_addr)) <= wr_data;
                end if;
            end if;
        end if;
    end process;

    rd_data_a <= temps(safe_to_nat(rd_addr_a));
    rd_data_b <= temps(safe_to_nat(rd_addr_b));

end architecture rtl;
