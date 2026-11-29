-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 ALU Arithmetic Sub-entity Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_alu_arith is
end entity tb_alu_arith;

architecture sim of tb_alu_arith is

    signal op      : alu_op_t := ALU_NOP;
    signal a       : word_t := (others => '0');
    signal b       : word_t := (others => '0');
    signal cf_in   : std_logic := '0';
    signal op_size : std_logic_vector(1 downto 0) := "10";

    signal result  : word_t;
    signal cf_out  : std_logic;
    signal of_out  : std_logic;
    signal af_out  : std_logic;

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition report "FAIL: " & msg severity failure;
    end procedure;

begin

    dut : entity work.alu_arith
        port map (
            op      => op,
            a       => a,
            b       => b,
            cf_in   => cf_in,
            op_size => op_size,
            result  => result,
            cf_out  => cf_out,
            of_out  => of_out,
            af_out  => af_out
        );

    stim_proc : process
    begin
        wait for 10 ns;

        -- NOP: pass-through
        report "Test: NOP";
        op <= ALU_NOP; a <= x"DEADBEEF"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"DEADBEEF", "NOP pass-through");
        check(cf_out = '1', "NOP preserves CF");

        -- ADD 32-bit
        report "Test: ADD 32-bit";
        op <= ALU_ADD; a <= x"00000001"; b <= x"00000002"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000003", "ADD 1+2");
        check(cf_out = '0', "ADD 1+2 CF");
        check(of_out = '0', "ADD 1+2 OF");

        -- ADD with carry out
        op <= ALU_ADD; a <= x"FFFFFFFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000000", "ADD FFFFFFFF+1");
        check(cf_out = '1', "ADD overflow CF");

        -- ADD with signed overflow
        op <= ALU_ADD; a <= x"7FFFFFFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"80000000", "ADD signed overflow");
        check(of_out = '1', "ADD signed overflow OF");

        -- ADC
        report "Test: ADC";
        op <= ALU_ADC; a <= x"00000001"; b <= x"00000001"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"00000003", "ADC 1+1+1");

        -- SUB
        report "Test: SUB";
        op <= ALU_SUB; a <= x"00000005"; b <= x"00000003"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000002", "SUB 5-3");
        check(cf_out = '0', "SUB 5-3 CF");

        -- SUB with borrow
        op <= ALU_SUB; a <= x"00000001"; b <= x"00000002"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"FFFFFFFF", "SUB 1-2");
        check(cf_out = '1', "SUB 1-2 borrow");

        -- SUB signed overflow
        op <= ALU_SUB; a <= x"80000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"7FFFFFFF", "SUB signed underflow");
        check(of_out = '1', "SUB signed underflow OF");

        -- SBB
        report "Test: SBB";
        op <= ALU_SBB; a <= x"00000005"; b <= x"00000002"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"00000002", "SBB 5-2-1");

        -- CMP
        report "Test: CMP";
        op <= ALU_CMP; a <= x"00000005"; b <= x"00000005"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000000", "CMP equal result");
        check(cf_out = '0', "CMP equal CF");

        op <= ALU_CMP; a <= x"00000003"; b <= x"00000005"; cf_in <= '0';
        wait for 1 ns;
        check(cf_out = '1', "CMP less CF (borrow)");

        -- NEG
        report "Test: NEG";
        op <= ALU_NEG; a <= x"00000001"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"FFFFFFFF", "NEG 1");
        check(cf_out = '1', "NEG 1 CF");

        op <= ALU_NEG; a <= x"00000000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"00000000", "NEG 0");
        check(cf_out = '0', "NEG 0 CF");

        op <= ALU_NEG; a <= x"80000000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(of_out = '1', "NEG 0x80000000 OF");

        -- INC
        report "Test: INC";
        op <= ALU_INC; a <= x"00000000"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"00000001", "INC 0");
        check(cf_out = '1', "INC preserves CF");

        op <= ALU_INC; a <= x"7FFFFFFF"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result = x"80000000", "INC max positive");
        check(of_out = '1', "INC overflow OF");

        -- DEC
        report "Test: DEC";
        op <= ALU_DEC; a <= x"00000001"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"00000000", "DEC 1");
        check(cf_out = '1', "DEC preserves CF");

        op <= ALU_DEC; a <= x"80000000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(of_out = '1', "DEC 0x80000000 OF");

        -- AF tests
        report "Test: AF";
        op <= ALU_ADD; a <= x"0000000F"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '1', "ADD AF: 0x0F+0x01");

        op <= ALU_ADD; a <= x"00000001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '0', "ADD AF: 0x01+0x01");

        op <= ALU_SUB; a <= x"00000010"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '1', "SUB AF: 0x10-0x01");

        -- 8-bit tests
        report "Test: 8-bit arith";
        op_size <= "00";

        op <= ALU_ADD; a <= x"0000007F"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"80", "ADD8 0x7F+1 result");
        check(of_out = '1', "ADD8 0x7F+1 OF");
        check(cf_out = '0', "ADD8 0x7F+1 CF");

        op <= ALU_ADD; a <= x"000000FF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(cf_out = '1', "ADD8 0xFF+1 CF");

        op <= ALU_NEG; a <= x"00000080"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(of_out = '1', "NEG8 0x80 OF");

        op <= ALU_INC; a <= x"0000007F"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(of_out = '1', "INC8 0x7F OF");
        check(cf_out = '1', "INC8 preserves CF");

        -- 16-bit tests
        report "Test: 16-bit arith";
        op_size <= "01";

        op <= ALU_ADD; a <= x"00007FFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"8000", "ADD16 0x7FFF+1 result");
        check(of_out = '1', "ADD16 0x7FFF+1 OF");

        op <= ALU_NEG; a <= x"00008000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(of_out = '1', "NEG16 0x8000 OF");

        -- Non-arith ops should default
        report "Test: non-arith defaults";
        op_size <= "10";
        op <= ALU_SHL; a <= x"12345678"; b <= x"00000004"; cf_in <= '1';
        wait for 1 ns;
        check(result = x"12345678", "non-arith pass-through a");
        check(cf_out = '1', "non-arith pass-through cf_in");

        report "=== ALL TESTS PASSED ===" severity note;
        wait for 10 ns;
        std.env.stop(0);
    end process;

end architecture sim;
