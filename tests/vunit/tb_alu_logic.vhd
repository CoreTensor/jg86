-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 ALU Logic/Bit/Division Sub-entity Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_alu_logic is
end entity tb_alu_logic;

architecture sim of tb_alu_logic is

    signal op             : alu_op_t := ALU_NOP;
    signal a              : word_t := (others => '0');
    signal b              : word_t := (others => '0');
    signal cf_in          : std_logic := '0';
    signal op_size        : std_logic_vector(1 downto 0) := "10";

    signal result         : word_t;
    signal result_hi      : word_t;
    signal cf_out         : std_logic;
    signal of_out         : std_logic;
    signal zf_override    : std_logic;
    signal zf_override_en : std_logic;

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition report "FAIL: " & msg severity failure;
    end procedure;

begin

    dut : entity work.alu_logic
        port map (
            op             => op,
            a              => a,
            b              => b,
            cf_in          => cf_in,
            op_size        => op_size,
            result         => result,
            result_hi      => result_hi,
            cf_out         => cf_out,
            of_out         => of_out,
            zf_override    => zf_override,
            zf_override_en => zf_override_en
        );

    stim_proc : process
    begin
        wait for 10 ns;

        -- AND
        report "Test: AND";
        op <= ALU_AND; a <= x"FF00FF00"; b <= x"0F0F0F0F"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"0F000F00", "AND");
        check(cf_out = '0', "AND clears CF");
        check(of_out = '0', "AND clears OF");

        -- OR
        report "Test: OR";
        op <= ALU_OR; a <= x"FF00FF00"; b <= x"0F0F0F0F"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"FF0FFF0F", "OR");
        check(cf_out = '0', "OR clears CF");

        -- XOR
        report "Test: XOR";
        op <= ALU_XOR; a <= x"FF00FF00"; b <= x"0F0F0F0F"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"F00FF00F", "XOR");

        op <= ALU_XOR; a <= x"DEADBEEF"; b <= x"DEADBEEF"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000000", "XOR self");

        -- NOT
        report "Test: NOT";
        op <= ALU_NOT; a <= x"FFFFFFFF"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"00000000", "NOT");
        check(cf_out = '1', "NOT preserves CF");

        -- TEST
        report "Test: TEST";
        op <= ALU_TEST; a <= x"00000000"; b <= x"FFFFFFFF"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"00000000", "TEST zero");
        check(cf_out = '0', "TEST clears CF");

        -- BSWAP
        report "Test: BSWAP";
        op <= ALU_BSWAP; a <= x"12345678"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"78563412", "BSWAP");

        -- CBW 16-bit (AL->AX)
        report "Test: CBW";
        op_size <= "01";
        op <= ALU_CBW; a <= x"00000080"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"FF80", "CBW negative");

        op <= ALU_CBW; a <= x"00000040"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"0040", "CBW positive");

        -- CWDE 32-bit (AX->EAX)
        op_size <= "10";
        op <= ALU_CBW; a <= x"00008000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"FFFF8000", "CWDE negative");

        op <= ALU_CBW; a <= x"00004000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00004000", "CWDE positive");

        -- CWD 16-bit
        report "Test: CWD";
        op_size <= "01";
        op <= ALU_CWD; a <= x"00008000"; b <= x"12340000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00008000", "CWD result unchanged");
        check(result_hi(15 downto 0) = x"FFFF", "CWD DX negative");

        -- CDQ 32-bit
        op_size <= "10";
        op <= ALU_CWD; a <= x"80000000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"80000000", "CDQ result unchanged");
        check(result_hi = x"FFFFFFFF", "CDQ EDX negative");

        op <= ALU_CWD; a <= x"7FFFFFFF"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result_hi = x"00000000", "CDQ EDX positive");

        -- BSF
        report "Test: BSF";
        op <= ALU_BSF; a <= x"00000010"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000004", "BSF bit 4");
        check(zf_override_en = '1', "BSF zf_override_en");
        check(zf_override = '0', "BSF zf_override (source != 0)");

        op <= ALU_BSF; a <= x"00000000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(zf_override = '1', "BSF source zero");

        -- BSR
        report "Test: BSR";
        op <= ALU_BSR; a <= x"80000000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"0000001F", "BSR bit 31");
        check(zf_override_en = '1', "BSR zf_override_en");
        check(zf_override = '0', "BSR zf_override (source != 0)");

        op <= ALU_BSR; a <= x"00000000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(zf_override = '1', "BSR source zero");

        -- BSF/BSR 8-bit
        report "Test: BSF/BSR 8-bit";
        op_size <= "00";
        op <= ALU_BSF; a <= x"00000080"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000007", "BSF8 bit 7");

        op <= ALU_BSR; a <= x"00000001"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000000", "BSR8 bit 0");

        -- BSF/BSR 16-bit
        op_size <= "01";
        op <= ALU_BSF; a <= x"00000100"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000008", "BSF16 bit 8");

        op <= ALU_BSR; a <= x"00008000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"0000000F", "BSR16 bit 15");

        -- DIV/IDIV pass-through (handled by registered jg86_div entity)
        report "Test: DIV/IDIV pass-through stub";
        op_size <= "10";
        op <= ALU_DIV; a <= x"00000064"; b <= x"0000000A"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000064", "DIV pass-through a");
        check(result_hi = x"00000000", "DIV pass-through hi zero");

        op <= ALU_IDIV; a <= x"FFFFFFF6"; b <= x"00000003"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"FFFFFFF6", "IDIV pass-through a");
        check(result_hi = x"00000000", "IDIV pass-through hi zero");

        -- MUL pass-through
        report "Test: MUL pass-through";
        op_size <= "10";
        op <= ALU_MUL; a <= x"12345678"; b <= x"00000002"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"12345678", "MUL pass-through");

        -- Non-logic ops should default
        report "Test: non-logic defaults";
        op <= ALU_ADD; a <= x"ABCDEF01"; b <= x"00000001"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"ABCDEF01", "non-logic pass-through a");
        check(cf_out = '1', "non-logic pass-through cf_in");

        report "=== ALL TESTS PASSED ===" severity note;
        wait for 10 ns;
        std.env.stop(0);
    end process;

end architecture sim;
