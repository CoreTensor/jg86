-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 ALU Shift/Rotate Sub-entity Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_alu_shift is
end entity tb_alu_shift;

architecture sim of tb_alu_shift is

    signal op          : alu_op_t := ALU_NOP;
    signal a           : word_t := (others => '0');
    signal b           : word_t := (others => '0');
    signal dividend_hi : word_t := (others => '0');
    signal cf_in       : std_logic := '0';
    signal op_size     : std_logic_vector(1 downto 0) := "10";

    signal result      : word_t;
    signal cf_out      : std_logic;
    signal of_out      : std_logic;

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition report "FAIL: " & msg severity failure;
    end procedure;

begin

    dut : entity work.alu_shift
        port map (
            op          => op,
            a           => a,
            b           => b,
            dividend_hi => dividend_hi,
            cf_in       => cf_in,
            op_size     => op_size,
            result      => result,
            cf_out      => cf_out,
            of_out      => of_out
        );

    stim_proc : process
    begin
        wait for 10 ns;

        -- SHL 32-bit
        report "Test: SHL 32-bit";
        op <= ALU_SHL; a <= x"00000001"; b <= x"00000004"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000010", "SHL 1 << 4");

        op <= ALU_SHL; a <= x"80000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000000", "SHL MSB out");
        check(cf_out = '1', "SHL CF");

        -- SHL shift 0 (no change)
        op <= ALU_SHL; a <= x"DEADBEEF"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"DEADBEEF", "SHL shift 0");
        check(cf_out = '1', "SHL shift 0 CF");

        -- SHR 32-bit
        report "Test: SHR 32-bit";
        op <= ALU_SHR; a <= x"00000010"; b <= x"00000004"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000001", "SHR 16 >> 4");

        op <= ALU_SHR; a <= x"80000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"40000000", "SHR logical");
        check(of_out = '1', "SHR OF on 1-bit shift of negative");

        -- SAR 32-bit
        report "Test: SAR 32-bit";
        op <= ALU_SAR; a <= x"80000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"C0000000", "SAR arithmetic");

        op <= ALU_SAR; a <= x"7FFFFFFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"3FFFFFFF", "SAR positive");

        -- ROL 32-bit
        report "Test: ROL 32-bit";
        op <= ALU_ROL; a <= x"80000001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000003", "ROL");
        check(cf_out = '1', "ROL CF = bit 0");

        -- ROR 32-bit
        report "Test: ROR 32-bit";
        op <= ALU_ROR; a <= x"80000001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"C0000000", "ROR");
        check(cf_out = '1', "ROR CF = bit 31");

        -- RCL 32-bit
        report "Test: RCL 32-bit";
        op <= ALU_RCL; a <= x"80000000"; b <= x"00000001"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"00000001", "RCL");
        check(cf_out = '1', "RCL CF");

        -- RCR 32-bit
        report "Test: RCR 32-bit";
        op <= ALU_RCR; a <= x"00000001"; b <= x"00000001"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"80000000", "RCR");
        check(cf_out = '1', "RCR CF");

        -- SHLD 32-bit
        report "Test: SHLD 32-bit";
        op <= ALU_SHLD; a <= x"12345678"; b <= x"00000004"; dividend_hi <= x"9ABCDEF0"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"23456789", "SHLD 32-bit shift 4");
        check(cf_out = '1', "SHLD 32-bit CF");

        -- SHLD shift 0 (no change)
        op <= ALU_SHLD; a <= x"DEADBEEF"; b <= x"00000000"; dividend_hi <= x"12345678"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"DEADBEEF", "SHLD shift 0");
        check(cf_out = '1', "SHLD shift 0 CF");

        -- SHRD 32-bit
        report "Test: SHRD 32-bit";
        op <= ALU_SHRD; a <= x"12345678"; b <= x"00000004"; dividend_hi <= x"9ABCDEF0"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"01234567", "SHRD 32-bit shift 4");
        check(cf_out = '1', "SHRD 32-bit CF");

        -- SHRD shift 1
        op <= ALU_SHRD; a <= x"00000000"; b <= x"00000001"; dividend_hi <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"80000000", "SHRD shift 1");
        check(cf_out = '0', "SHRD shift 1 CF");
        check(of_out = '1', "SHRD shift 1 OF");

        -- 8-bit tests
        report "Test: 8-bit shifts";
        op_size <= "00";

        op <= ALU_SHL; a <= x"00000081"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"02", "SHL8 0x81<<1 result");
        check(cf_out = '1', "SHL8 0x81<<1 CF");

        op <= ALU_SHR; a <= x"00000081"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"40", "SHR8 0x81>>1 result");
        check(cf_out = '1', "SHR8 0x81>>1 CF");

        op <= ALU_SAR; a <= x"00000080"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"C0", "SAR8 0x80>>1 result");

        op <= ALU_ROL; a <= x"00000081"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"03", "ROL8 0x81 rol 1");

        op <= ALU_ROR; a <= x"00000081"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"C0", "ROR8 0x81 ror 1");

        -- 16-bit tests
        report "Test: 16-bit shifts";
        op_size <= "01";

        op <= ALU_SHL; a <= x"00008001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"0002", "SHL16 0x8001<<1 result");
        check(cf_out = '1', "SHL16 CF");

        op <= ALU_SAR; a <= x"00008000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"C000", "SAR16 0x8000>>1 result");

        -- SHLD 16-bit
        op <= ALU_SHLD; a <= x"00001234"; b <= x"00000004"; dividend_hi <= x"00005678"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"2345", "SHLD 16-bit shift 4");

        -- SHRD 16-bit
        op <= ALU_SHRD; a <= x"00001234"; b <= x"00000004"; dividend_hi <= x"00005678"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"8123", "SHRD 16-bit shift 4");

        -- SHLD 8-bit
        report "Test: SHLD/SHRD 8-bit";
        op_size <= "00";
        op <= ALU_SHLD; a <= x"00000012"; b <= x"00000004"; dividend_hi <= x"00000034"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"23", "SHLD 8-bit shift 4");

        -- SHRD 8-bit
        op <= ALU_SHRD; a <= x"00000012"; b <= x"00000004"; dividend_hi <= x"00000034"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"41", "SHRD 8-bit shift 4");

        -- Non-shift ops should default
        report "Test: non-shift defaults";
        op_size <= "10";
        op <= ALU_ADD; a <= x"12345678"; b <= x"00000001"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"12345678", "non-shift pass-through a");
        check(cf_out = '1', "non-shift pass-through cf_in");

        -- Reset
        dividend_hi <= x"00000000";

        report "=== ALL TESTS PASSED ===" severity note;
        wait for 10 ns;
        std.env.stop(0);
    end process;

end architecture sim;
