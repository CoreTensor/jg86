-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Integration Test Infrastructure
-- VHDL-2008
-- Shared types, constants, and procedures for integration tests

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

package pkg_integration_tb is

    constant CLK_PERIOD : time := 10 ns;
    constant MEM_SIZE   : natural := 8192;  -- 8KB

    type mem_array_t is array (0 to MEM_SIZE/4-1) of word_t;

    -- Check procedures
    procedure check(
        condition : boolean;
        msg       : string
    );

    procedure check_reg16(
        actual   : std_logic_vector(31 downto 0);
        expected : std_logic_vector(15 downto 0);
        msg      : string
    );

    procedure check_reg32(
        actual   : std_logic_vector(31 downto 0);
        expected : std_logic_vector(31 downto 0);
        msg      : string
    );

    procedure check_mem(
        actual   : word_t;
        expected : word_t;
        addr     : string;
        msg      : string
    );

end package pkg_integration_tb;

package body pkg_integration_tb is

    procedure check(
        condition : boolean;
        msg       : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_reg16(
        actual   : std_logic_vector(31 downto 0);
        expected : std_logic_vector(15 downto 0);
        msg      : string
    ) is
    begin
        check(actual(15 downto 0) = expected,
            msg & ": expected 0x" & to_hstring(expected) &
            " got 0x" & to_hstring(actual(15 downto 0)));
    end procedure;

    procedure check_reg32(
        actual   : std_logic_vector(31 downto 0);
        expected : std_logic_vector(31 downto 0);
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected 0x" & to_hstring(expected) &
            " got 0x" & to_hstring(actual));
    end procedure;

    procedure check_mem(
        actual   : word_t;
        expected : word_t;
        addr     : string;
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & " at " & addr & ": expected 0x" & to_hstring(expected) &
            " got 0x" & to_hstring(actual));
    end procedure;

end package body pkg_integration_tb;
