-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Micro-Operation Bypass Network
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.uop_pkg.all;

entity uop_bypass is
    port (
        rf_src1     : in  std_logic_vector(31 downto 0);
        rf_src2     : in  std_logic_vector(31 downto 0);

        ex_valid    : in  std_logic;
        ex_dst      : in  std_logic_vector(4 downto 0);
        ex_data     : in  std_logic_vector(31 downto 0);

        mem_valid   : in  std_logic;
        mem_dst     : in  std_logic_vector(4 downto 0);
        mem_data    : in  std_logic_vector(31 downto 0);

        wb_valid    : in  std_logic;
        wb_dst      : in  std_logic_vector(4 downto 0);
        wb_data     : in  std_logic_vector(31 downto 0);

        fwd_sel_src1: in  std_logic_vector(1 downto 0);
        fwd_sel_src2: in  std_logic_vector(1 downto 0);

        op_a        : out std_logic_vector(31 downto 0);
        op_b        : out std_logic_vector(31 downto 0)
    );
end entity uop_bypass;

architecture rtl of uop_bypass is

    function select_data(sel : std_logic_vector(1 downto 0);
                         rf_val : std_logic_vector(31 downto 0);
                         ex_val : std_logic_vector(31 downto 0);
                         mem_val: std_logic_vector(31 downto 0);
                         wb_val : std_logic_vector(31 downto 0))
                         return std_logic_vector is
    begin
        case sel is
            when FWD_SEL_EX  => return ex_val;
            when FWD_SEL_MEM => return mem_val;
            when FWD_SEL_WB  => return wb_val;
            when others      => return rf_val;
        end case;
    end function;

begin

    op_a <= select_data(fwd_sel_src1, rf_src1, ex_data, mem_data, wb_data);
    op_b <= select_data(fwd_sel_src2, rf_src2, ex_data, mem_data, wb_data);

end architecture rtl;
