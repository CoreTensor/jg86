-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- VHDL-2008
-- Tests: uop_rom string ops + INS/OUTS entries

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.uop_rom_pkg.all;

entity tb_uop_rom is
end entity tb_uop_rom;

architecture sim of tb_uop_rom is

    constant CLK_PERIOD : time := 10 ns;

    signal clk     : std_logic := '0';
    signal rd_addr : std_logic_vector(9 downto 0) := (others => '0');
    signal rd_data : rom_entry_t;
    signal test_done : boolean := false;

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_vec(
        actual   : std_logic_vector;
        expected : std_logic_vector;
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) &
            " got " & to_hstring(actual));
    end procedure;

    procedure check_template(
        entry   : rom_entry_t;
        idx     : natural;
        opcode  : std_logic_vector(5 downto 0);
        dst     : std_logic_vector(3 downto 0);
        src1    : std_logic_vector(3 downto 0);
        src2    : std_logic_vector(3 downto 0);
        flags   : std_logic_vector(1 downto 0);
        msg     : string
    ) is
        variable tmpl : template_t;
    begin
        tmpl := get_template_n(entry, idx);
        check_vec(get_tmpl_opcode(tmpl), opcode, msg & " opcode");
        check_vec(get_tmpl_dst(tmpl), dst, msg & " dst");
        check_vec(get_tmpl_src1(tmpl), src1, msg & " src1");
        check_vec(get_tmpl_src2(tmpl), src2, msg & " src2");
        check_vec(get_tmpl_flags(tmpl), flags, msg & " flags");
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    dut : entity work.uop_rom
        port map (
            clk     => clk,
            rd_addr => rd_addr,
            rd_data => rd_data
        );

    process
        variable entry_a : rom_entry_t;
        variable entry_b : rom_entry_t;
    begin
        wait for CLK_PERIOD;

        report "Test 1: INSB/INSD entries";
        rd_addr <= std_logic_vector(to_unsigned(16#6C#, 10));
        wait until rising_edge(clk);  -- Address registered
        wait until rising_edge(clk);  -- Data available (1-cycle latency)
        entry_a := rd_data;
        check_vec(get_rom_count(entry_a), "011", "INS count");
        check_template(entry_a, 0, TMPL_OP_IN, OP_T0, OP_EDX, OP_EAX, "00", "INS tmpl0");
        check_template(entry_a, 1, TMPL_OP_ST, OP_EAX, OP_EDI, OP_T0, "00", "INS tmpl1");
        check_template(entry_a, 2, TMPL_OP_ADJ, OP_EDI, OP_EDI, OP_EAX, "10", "INS tmpl2");

        rd_addr <= std_logic_vector(to_unsigned(16#6D#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_b := rd_data;
        check(entry_b = entry_a, "INSD should mirror INSB entry");

        report "Test 2: OUTSB/OUTSD entries";
        rd_addr <= std_logic_vector(to_unsigned(16#6E#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_a := rd_data;
        check_vec(get_rom_count(entry_a), "011", "OUTS count");
        check_template(entry_a, 0, TMPL_OP_LD, OP_T0, OP_ESI, OP_EAX, "00", "OUTS tmpl0");
        check_template(entry_a, 1, TMPL_OP_OUT, OP_EAX, OP_EDX, OP_T0, "00", "OUTS tmpl1");
        check_template(entry_a, 2, TMPL_OP_ADJ, OP_ESI, OP_ESI, OP_EAX, "10", "OUTS tmpl2");

        rd_addr <= std_logic_vector(to_unsigned(16#6F#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_b := rd_data;
        check(entry_b = entry_a, "OUTSD should mirror OUTSB entry");

        report "Test 3: MOVS entries";
        rd_addr <= std_logic_vector(to_unsigned(16#A4#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_a := rd_data;
        check_vec(get_rom_count(entry_a), "100", "MOVS count");
        check_template(entry_a, 0, TMPL_OP_LD, OP_T0, OP_ESI, OP_EAX, "00", "MOVS tmpl0");
        check_template(entry_a, 1, TMPL_OP_ST, OP_EAX, OP_EDI, OP_T0, "00", "MOVS tmpl1");
        check_template(entry_a, 2, TMPL_OP_ADJ, OP_ESI, OP_ESI, OP_EAX, "00", "MOVS tmpl2");
        check_template(entry_a, 3, TMPL_OP_ADJ, OP_EDI, OP_EDI, OP_EAX, "10", "MOVS tmpl3");

        rd_addr <= std_logic_vector(to_unsigned(16#A5#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_b := rd_data;
        check(entry_b = entry_a, "MOVSD should mirror MOVSB entry");

        report "Test 4: CMPS entries";
        rd_addr <= std_logic_vector(to_unsigned(16#A6#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_a := rd_data;
        check_vec(get_rom_count(entry_a), "101", "CMPS count");
        check_template(entry_a, 0, TMPL_OP_LD, OP_T0, OP_ESI, OP_EAX, "00", "CMPS tmpl0");
        check_template(entry_a, 1, TMPL_OP_LD, OP_T1, OP_EDI, OP_EAX, "00", "CMPS tmpl1");
        check_template(entry_a, 2, TMPL_OP_CMP, OP_EAX, OP_T0, OP_T1, "01", "CMPS tmpl2");
        check_template(entry_a, 3, TMPL_OP_ADJ, OP_ESI, OP_ESI, OP_EAX, "00", "CMPS tmpl3");
        check_template(entry_a, 4, TMPL_OP_ADJ, OP_EDI, OP_EDI, OP_EAX, "10", "CMPS tmpl4");

        rd_addr <= std_logic_vector(to_unsigned(16#A7#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_b := rd_data;
        check(entry_b = entry_a, "CMPSD should mirror CMPSB entry");

        report "Test 5: STOS/LODS/SCAS entries";
        rd_addr <= std_logic_vector(to_unsigned(16#AA#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_a := rd_data;
        check_vec(get_rom_count(entry_a), "010", "STOS count");
        check_template(entry_a, 0, TMPL_OP_ST, OP_EAX, OP_EDI, OP_EAX, "00", "STOS tmpl0");
        check_template(entry_a, 1, TMPL_OP_ADJ, OP_EDI, OP_EDI, OP_EAX, "10", "STOS tmpl1");

        rd_addr <= std_logic_vector(to_unsigned(16#AB#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_b := rd_data;
        check(entry_b = entry_a, "STOSD should mirror STOSB entry");

        rd_addr <= std_logic_vector(to_unsigned(16#AC#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_a := rd_data;
        check_vec(get_rom_count(entry_a), "010", "LODS count");
        check_template(entry_a, 0, TMPL_OP_LD, OP_EAX, OP_ESI, OP_EAX, "00", "LODS tmpl0");
        check_template(entry_a, 1, TMPL_OP_ADJ, OP_ESI, OP_ESI, OP_EAX, "10", "LODS tmpl1");

        rd_addr <= std_logic_vector(to_unsigned(16#AD#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_b := rd_data;
        check(entry_b = entry_a, "LODSD should mirror LODSB entry");

        rd_addr <= std_logic_vector(to_unsigned(16#AE#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_a := rd_data;
        check_vec(get_rom_count(entry_a), "011", "SCAS count");
        check_template(entry_a, 0, TMPL_OP_LD, OP_T0, OP_EDI, OP_EAX, "00", "SCAS tmpl0");
        check_template(entry_a, 1, TMPL_OP_CMP, OP_EAX, OP_EAX, OP_T0, "01", "SCAS tmpl1");
        check_template(entry_a, 2, TMPL_OP_ADJ, OP_EDI, OP_EDI, OP_EAX, "10", "SCAS tmpl2");

        rd_addr <= std_logic_vector(to_unsigned(16#AF#, 10));
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        entry_b := rd_data;
        check(entry_b = entry_a, "SCASD should mirror SCASB entry");

        report "=== ALL UOP_ROM TESTS PASSED ===";
        test_done <= true;
        wait;
    end process;

end architecture sim;
