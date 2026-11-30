-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 ALU Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_alu is
end entity tb_alu;

architecture sim of tb_alu is

    signal op         : alu_op_t := ALU_NOP;
    signal a          : word_t := (others => '0');
    signal b          : word_t := (others => '0');
    signal dividend_hi: word_t := (others => '0');  -- High 32 bits of dividend for DIV/IDIV
    signal cf_in      : std_logic := '0';
    signal op_size    : std_logic_vector(1 downto 0) := "10";  -- 32-bit default

    signal result     : word_t;
    signal result_hi  : word_t;
    signal cf_out     : std_logic;
    signal zf_out     : std_logic;
    signal sf_out     : std_logic;
    signal of_out     : std_logic;
    signal pf_out     : std_logic;
    signal af_out     : std_logic;

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_result(
        expected : std_logic_vector(31 downto 0);
        msg : string
    ) is
    begin
        check(result = expected,
            msg & ": expected " & to_hstring(expected) &
            " got " & to_hstring(result));
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.alu
        port map (
            op          => op,
            a           => a,
            b           => b,
            dividend_hi => dividend_hi,
            cf_in       => cf_in,
            op_size     => op_size,
            result      => result,
            result_hi   => result_hi,
            cf_out      => cf_out,
            zf_out      => zf_out,
            sf_out      => sf_out,
            of_out      => of_out,
            pf_out      => pf_out,
            af_out      => af_out
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        wait for 10 ns;

        -----------------------------------------------------------------
        -- Test ADD
        -----------------------------------------------------------------
        report "Test: ADD";
        op <= ALU_ADD; a <= x"00000001"; b <= x"00000002"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000003", "ADD 1+2");
        check(cf_out = '0', "ADD 1+2 CF");
        check(zf_out = '0', "ADD 1+2 ZF");
        check(of_out = '0', "ADD 1+2 OF");

        -- ADD with carry out
        op <= ALU_ADD; a <= x"FFFFFFFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000000", "ADD FFFFFFFF+1");
        check(cf_out = '1', "ADD overflow CF");
        check(zf_out = '1', "ADD overflow ZF");

        -- ADD with signed overflow
        op <= ALU_ADD; a <= x"7FFFFFFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"80000000", "ADD signed overflow");
        check(of_out = '1', "ADD signed overflow OF");
        check(sf_out = '1', "ADD signed overflow SF");

        -----------------------------------------------------------------
        -- Test ADC
        -----------------------------------------------------------------
        report "Test: ADC";
        op <= ALU_ADC; a <= x"00000001"; b <= x"00000001"; cf_in <= '1';
        wait for 1 ns;
        check_result(x"00000003", "ADC 1+1+1");

        -----------------------------------------------------------------
        -- Test SUB
        -----------------------------------------------------------------
        report "Test: SUB";
        op <= ALU_SUB; a <= x"00000005"; b <= x"00000003"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000002", "SUB 5-3");
        check(cf_out = '0', "SUB 5-3 CF");

        -- SUB with borrow
        op <= ALU_SUB; a <= x"00000001"; b <= x"00000002"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"FFFFFFFF", "SUB 1-2");
        check(cf_out = '1', "SUB 1-2 borrow");
        check(sf_out = '1', "SUB 1-2 SF");

        -- SUB signed overflow
        op <= ALU_SUB; a <= x"80000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"7FFFFFFF", "SUB signed underflow");
        check(of_out = '1', "SUB signed underflow OF");

        -----------------------------------------------------------------
        -- Test SBB
        -----------------------------------------------------------------
        report "Test: SBB";
        op <= ALU_SBB; a <= x"00000005"; b <= x"00000002"; cf_in <= '1';
        wait for 1 ns;
        check_result(x"00000002", "SBB 5-2-1");

        -----------------------------------------------------------------
        -- Test AND
        -----------------------------------------------------------------
        report "Test: AND";
        op <= ALU_AND; a <= x"FF00FF00"; b <= x"0F0F0F0F"; cf_in <= '1';
        wait for 1 ns;
        check_result(x"0F000F00", "AND");
        check(cf_out = '0', "AND clears CF");
        check(of_out = '0', "AND clears OF");

        -----------------------------------------------------------------
        -- Test OR
        -----------------------------------------------------------------
        report "Test: OR";
        op <= ALU_OR; a <= x"FF00FF00"; b <= x"0F0F0F0F"; cf_in <= '1';
        wait for 1 ns;
        check_result(x"FF0FFF0F", "OR");

        -----------------------------------------------------------------
        -- Test XOR
        -----------------------------------------------------------------
        report "Test: XOR";
        op <= ALU_XOR; a <= x"FF00FF00"; b <= x"0F0F0F0F"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"F00FF00F", "XOR");

        -- XOR self = 0
        op <= ALU_XOR; a <= x"DEADBEEF"; b <= x"DEADBEEF"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000000", "XOR self");
        check(zf_out = '1', "XOR self ZF");

        -----------------------------------------------------------------
        -- Test NOT
        -----------------------------------------------------------------
        report "Test: NOT";
        op <= ALU_NOT; a <= x"FFFFFFFF"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000000", "NOT");

        -----------------------------------------------------------------
        -- Test NEG
        -----------------------------------------------------------------
        report "Test: NEG";
        op <= ALU_NEG; a <= x"00000001"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"FFFFFFFF", "NEG 1");
        check(cf_out = '1', "NEG 1 CF");

        op <= ALU_NEG; a <= x"00000000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000000", "NEG 0");
        check(cf_out = '0', "NEG 0 CF");

        -----------------------------------------------------------------
        -- Test INC
        -----------------------------------------------------------------
        report "Test: INC";
        op <= ALU_INC; a <= x"00000000"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check_result(x"00000001", "INC 0");
        check(cf_out = '1', "INC preserves CF");

        -- INC signed overflow
        op <= ALU_INC; a <= x"7FFFFFFF"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"80000000", "INC max positive");
        check(of_out = '1', "INC overflow OF");

        -----------------------------------------------------------------
        -- Test DEC
        -----------------------------------------------------------------
        report "Test: DEC";
        op <= ALU_DEC; a <= x"00000001"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check_result(x"00000000", "DEC 1");
        check(zf_out = '1', "DEC 1 ZF");
        check(cf_out = '1', "DEC preserves CF");

        -----------------------------------------------------------------
        -- Test SHL
        -----------------------------------------------------------------
        report "Test: SHL";
        op <= ALU_SHL; a <= x"00000001"; b <= x"00000004"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000010", "SHL 1 << 4");

        op <= ALU_SHL; a <= x"80000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000000", "SHL MSB out");
        check(cf_out = '1', "SHL CF");

        -----------------------------------------------------------------
        -- Test SHR
        -----------------------------------------------------------------
        report "Test: SHR";
        op <= ALU_SHR; a <= x"00000010"; b <= x"00000004"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000001", "SHR 16 >> 4");

        op <= ALU_SHR; a <= x"80000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"40000000", "SHR logical");
        check(of_out = '1', "SHR OF on 1-bit shift of negative");

        -----------------------------------------------------------------
        -- Test SAR
        -----------------------------------------------------------------
        report "Test: SAR";
        op <= ALU_SAR; a <= x"80000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"C0000000", "SAR arithmetic");
        check(sf_out = '1', "SAR preserves sign");

        op <= ALU_SAR; a <= x"7FFFFFFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"3FFFFFFF", "SAR positive");

        -----------------------------------------------------------------
        -- Test ROL
        -----------------------------------------------------------------
        report "Test: ROL";
        op <= ALU_ROL; a <= x"80000001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000003", "ROL");
        check(cf_out = '1', "ROL CF = bit 0");

        -----------------------------------------------------------------
        -- Test ROR
        -----------------------------------------------------------------
        report "Test: ROR";
        op <= ALU_ROR; a <= x"80000001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"C0000000", "ROR");
        check(cf_out = '1', "ROR CF = bit 31");

        -----------------------------------------------------------------
        -- Test CMP (like SUB but no writeback check needed)
        -----------------------------------------------------------------
        report "Test: CMP";
        op <= ALU_CMP; a <= x"00000005"; b <= x"00000005"; cf_in <= '0';
        wait for 1 ns;
        check(zf_out = '1', "CMP equal ZF");
        check(cf_out = '0', "CMP equal CF");

        op <= ALU_CMP; a <= x"00000003"; b <= x"00000005"; cf_in <= '0';
        wait for 1 ns;
        check(zf_out = '0', "CMP less ZF");
        check(cf_out = '1', "CMP less CF (borrow)");

        -----------------------------------------------------------------
        -- Test TEST (like AND but no writeback check needed)
        -----------------------------------------------------------------
        report "Test: TEST";
        op <= ALU_TEST; a <= x"00000000"; b <= x"FFFFFFFF"; cf_in <= '1';
        wait for 1 ns;
        check(zf_out = '1', "TEST zero ZF");
        check(cf_out = '0', "TEST clears CF");

        -----------------------------------------------------------------
        -- Test Parity Flag
        -----------------------------------------------------------------
        report "Test: Parity flag";
        op <= ALU_ADD; a <= x"00000000"; b <= x"00000003"; cf_in <= '0';  -- Result 3 = 0b11, 2 bits = even
        wait for 1 ns;
        check(pf_out = '1', "PF even parity (2 bits)");

        op <= ALU_ADD; a <= x"00000000"; b <= x"00000007"; cf_in <= '0';  -- Result 7 = 0b111, 3 bits = odd
        wait for 1 ns;
        check(pf_out = '0', "PF odd parity (3 bits)");

        -----------------------------------------------------------------
        -- 8-BIT OPERAND SIZE TESTS
        -----------------------------------------------------------------
        report "=== 8-BIT TESTS ===" severity note;
        op_size <= "00";  -- 8-bit mode

        -- ADD 8-bit: 0x7F + 1 = 0x80 (signed overflow)
        report "Test: ADD 8-bit";
        op <= ALU_ADD; a <= x"0000007F"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"80", "ADD8 0x7F+1 result");
        check(of_out = '1', "ADD8 0x7F+1 OF");
        check(sf_out = '1', "ADD8 0x7F+1 SF");
        check(zf_out = '0', "ADD8 0x7F+1 ZF");
        check(cf_out = '0', "ADD8 0x7F+1 CF");

        -- ADD 8-bit: 0xFF + 1 = 0x00 (unsigned overflow)
        op <= ALU_ADD; a <= x"000000FF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "ADD8 0xFF+1 result");
        check(cf_out = '1', "ADD8 0xFF+1 CF");
        check(zf_out = '1', "ADD8 0xFF+1 ZF");

        -- ADD 8-bit: 0x80 + 0x80 = 0x00 (both overflows)
        op <= ALU_ADD; a <= x"00000080"; b <= x"00000080"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "ADD8 0x80+0x80 result");
        check(cf_out = '1', "ADD8 0x80+0x80 CF");
        check(of_out = '1', "ADD8 0x80+0x80 OF");

        -- ADC 8-bit with carry in
        report "Test: ADC 8-bit";
        op <= ALU_ADC; a <= x"000000FE"; b <= x"00000001"; cf_in <= '1';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "ADC8 0xFE+1+1 result");
        check(cf_out = '1', "ADC8 0xFE+1+1 CF");

        -- SUB 8-bit: 0x00 - 1 = 0xFF (borrow)
        report "Test: SUB 8-bit";
        op <= ALU_SUB; a <= x"00000000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"FF", "SUB8 0-1 result");
        check(cf_out = '1', "SUB8 0-1 CF");
        check(sf_out = '1', "SUB8 0-1 SF");

        -- SUB 8-bit: 0x80 - 1 = 0x7F (signed overflow)
        op <= ALU_SUB; a <= x"00000080"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"7F", "SUB8 0x80-1 result");
        check(of_out = '1', "SUB8 0x80-1 OF");
        check(sf_out = '0', "SUB8 0x80-1 SF");

        -- SBB 8-bit with borrow
        report "Test: SBB 8-bit";
        op <= ALU_SBB; a <= x"00000002"; b <= x"00000001"; cf_in <= '1';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "SBB8 2-1-1 result");
        check(zf_out = '1', "SBB8 2-1-1 ZF");

        -- INC 8-bit: 0x7F + 1 = 0x80 (signed overflow)
        report "Test: INC 8-bit";
        op <= ALU_INC; a <= x"0000007F"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result(7 downto 0) = x"80", "INC8 0x7F result");
        check(of_out = '1', "INC8 0x7F OF");
        check(cf_out = '1', "INC8 preserves CF");

        -- INC 8-bit: 0xFF + 1 = 0x00 (wrap, no CF change)
        op <= ALU_INC; a <= x"000000FF"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "INC8 0xFF result");
        check(zf_out = '1', "INC8 0xFF ZF");
        check(cf_out = '0', "INC8 0xFF CF unchanged");

        -- DEC 8-bit: 0x80 - 1 = 0x7F (signed overflow)
        report "Test: DEC 8-bit";
        op <= ALU_DEC; a <= x"00000080"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"7F", "DEC8 0x80 result");
        check(of_out = '1', "DEC8 0x80 OF");

        -- DEC 8-bit: 0x01 - 1 = 0x00
        op <= ALU_DEC; a <= x"00000001"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "DEC8 0x01 result");
        check(zf_out = '1', "DEC8 0x01 ZF");
        check(cf_out = '1', "DEC8 preserves CF");

        -- NEG 8-bit: -1 = 0xFF
        report "Test: NEG 8-bit";
        op <= ALU_NEG; a <= x"00000001"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"FF", "NEG8 1 result");
        check(cf_out = '1', "NEG8 1 CF");

        -- NEG 8-bit: -0x80 = 0x80 (overflow)
        op <= ALU_NEG; a <= x"00000080"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"80", "NEG8 0x80 result");
        check(of_out = '1', "NEG8 0x80 OF");

        -- NEG 8-bit: -0 = 0 (CF=0)
        op <= ALU_NEG; a <= x"00000000"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "NEG8 0 result");
        check(cf_out = '0', "NEG8 0 CF");

        -- AND 8-bit
        report "Test: AND 8-bit";
        op <= ALU_AND; a <= x"000000F0"; b <= x"0000000F"; cf_in <= '1';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "AND8 result");
        check(zf_out = '1', "AND8 ZF");
        check(cf_out = '0', "AND8 clears CF");

        -- OR 8-bit
        report "Test: OR 8-bit";
        op <= ALU_OR; a <= x"000000F0"; b <= x"0000000F"; cf_in <= '1';
        wait for 1 ns;
        check(result(7 downto 0) = x"FF", "OR8 result");
        check(sf_out = '1', "OR8 SF");

        -- XOR 8-bit
        report "Test: XOR 8-bit";
        op <= ALU_XOR; a <= x"000000FF"; b <= x"000000FF"; cf_in <= '1';
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "XOR8 result");
        check(zf_out = '1', "XOR8 ZF");

        -- SHL 8-bit: 0x81 << 1 = 0x02, CF=1
        report "Test: SHL 8-bit";
        op <= ALU_SHL; a <= x"00000081"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"02", "SHL8 0x81<<1 result");
        check(cf_out = '1', "SHL8 0x81<<1 CF");

        -- SHR 8-bit: 0x81 >> 1 = 0x40, CF=1
        report "Test: SHR 8-bit";
        op <= ALU_SHR; a <= x"00000081"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"40", "SHR8 0x81>>1 result");
        check(cf_out = '1', "SHR8 0x81>>1 CF");
        check(of_out = '1', "SHR8 OF (MSB was 1)");

        -- SHR 8-bit with non-zero upper bits: verifies isolation
        report "Test: SHR 8-bit upper-bit isolation";
        op <= ALU_SHR; a <= x"FFFF0180"; b <= x"00000001"; cf_in <= '0';
        op_size <= "00";
        wait for 1 ns;
        check(result(7 downto 0) = x"40", "SHR8 0x80>>1 with garbage upper bits");
        check(cf_out = '0', "SHR8 0x80>>1 CF=0 (bit 0 was 0)");

        -- SHR 16-bit with non-zero upper bits
        report "Test: SHR 16-bit upper-bit isolation";
        op <= ALU_SHR; a <= x"FFFF0180"; b <= x"00000001"; cf_in <= '0';
        op_size <= "01";
        wait for 1 ns;
        check(result(15 downto 0) = x"00C0", "SHR16 0x0180>>1 with garbage upper");
        check(cf_out = '0', "SHR16 CF=0");
        op_size <= "00";  -- restore default for subsequent tests

        -- SAR 8-bit: 0x80 >> 1 = 0xC0 (sign extend)
        report "Test: SAR 8-bit";
        op <= ALU_SAR; a <= x"00000080"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"C0", "SAR8 0x80>>1 result");
        check(sf_out = '1', "SAR8 preserves sign");

        -- SAR 8-bit CF with shift > 8: positive operand, garbage in bit 8
        report "Test: SAR 8-bit CF large shift";
        op <= ALU_SAR; a <= x"00000140"; b <= x"00000009"; cf_in <= '0';
        op_size <= "00";
        wait for 1 ns;
        check(result(7 downto 0) = x"00", "SAR8 0x40>>9 result all zeros");
        check(cf_out = '0', "SAR8 0x40>>9 CF=0 (sign bit is 0)");

        -- SAR 16-bit CF with shift > 16: positive operand, garbage in bit 16
        report "Test: SAR 16-bit CF large shift";
        op <= ALU_SAR; a <= x"00014000"; b <= x"00000011"; cf_in <= '0';
        op_size <= "01";
        wait for 1 ns;
        check(result(15 downto 0) = x"0000", "SAR16 0x4000>>17 result all zeros");
        check(cf_out = '0', "SAR16 0x4000>>17 CF=0 (sign bit is 0)");
        op_size <= "00";  -- restore default

        -- ROL 8-bit: 0x81 rol 1 = 0x03, CF=1
        report "Test: ROL 8-bit";
        op <= ALU_ROL; a <= x"00000081"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"03", "ROL8 0x81 rol 1 result");

        -- ROR 8-bit: 0x81 ror 1 = 0xC0, CF=1
        report "Test: ROR 8-bit";
        op <= ALU_ROR; a <= x"00000081"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"C0", "ROR8 0x81 ror 1 result");

        -- CMP 8-bit
        report "Test: CMP 8-bit";
        op <= ALU_CMP; a <= x"00000080"; b <= x"00000080"; cf_in <= '0';
        wait for 1 ns;
        check(zf_out = '1', "CMP8 equal ZF");

        -- TEST 8-bit
        report "Test: TEST 8-bit";
        op <= ALU_TEST; a <= x"000000F0"; b <= x"0000000F"; cf_in <= '1';
        wait for 1 ns;
        check(zf_out = '1', "TEST8 ZF");
        check(cf_out = '0', "TEST8 clears CF");

        -----------------------------------------------------------------
        -- 16-BIT OPERAND SIZE TESTS
        -----------------------------------------------------------------
        report "=== 16-BIT TESTS ===" severity note;
        op_size <= "01";  -- 16-bit mode

        -- ADD 16-bit: 0x7FFF + 1 = 0x8000 (signed overflow)
        report "Test: ADD 16-bit";
        op <= ALU_ADD; a <= x"00007FFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"8000", "ADD16 0x7FFF+1 result");
        check(of_out = '1', "ADD16 0x7FFF+1 OF");
        check(sf_out = '1', "ADD16 0x7FFF+1 SF");
        check(cf_out = '0', "ADD16 0x7FFF+1 CF");

        -- ADD 16-bit: 0xFFFF + 1 = 0x0000 (unsigned overflow)
        op <= ALU_ADD; a <= x"0000FFFF"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"0000", "ADD16 0xFFFF+1 result");
        check(cf_out = '1', "ADD16 0xFFFF+1 CF");
        check(zf_out = '1', "ADD16 0xFFFF+1 ZF");

        -- SUB 16-bit: 0x8000 - 1 = 0x7FFF (signed overflow)
        report "Test: SUB 16-bit";
        op <= ALU_SUB; a <= x"00008000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"7FFF", "SUB16 0x8000-1 result");
        check(of_out = '1', "SUB16 0x8000-1 OF");

        -- INC 16-bit: 0x7FFF + 1 = 0x8000 (signed overflow)
        report "Test: INC 16-bit";
        op <= ALU_INC; a <= x"00007FFF"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result(15 downto 0) = x"8000", "INC16 0x7FFF result");
        check(of_out = '1', "INC16 0x7FFF OF");
        check(cf_out = '1', "INC16 preserves CF");

        -- DEC 16-bit: 0x8000 - 1 = 0x7FFF (signed overflow)
        report "Test: DEC 16-bit";
        op <= ALU_DEC; a <= x"00008000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"7FFF", "DEC16 0x8000 result");
        check(of_out = '1', "DEC16 0x8000 OF");

        -- NEG 16-bit: -0x8000 = 0x8000 (overflow)
        report "Test: NEG 16-bit";
        op <= ALU_NEG; a <= x"00008000"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"8000", "NEG16 0x8000 result");
        check(of_out = '1', "NEG16 0x8000 OF");

        -- NEG 16-bit: -0 = 0 (CF=0)
        op <= ALU_NEG; a <= x"00000000"; b <= x"00000000"; cf_in <= '1';
        wait for 1 ns;
        check(result(15 downto 0) = x"0000", "NEG16 0 result");
        check(cf_out = '0', "NEG16 0 CF");

        -- SHL 16-bit: 0x8001 << 1 = 0x0002, CF=1
        report "Test: SHL 16-bit";
        op <= ALU_SHL; a <= x"00008001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"0002", "SHL16 0x8001<<1 result");
        check(cf_out = '1', "SHL16 0x8001<<1 CF");

        -- SHR 16-bit: 0x8001 >> 1 = 0x4000, CF=1
        report "Test: SHR 16-bit";
        op <= ALU_SHR; a <= x"00008001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"4000", "SHR16 0x8001>>1 result");
        check(cf_out = '1', "SHR16 0x8001>>1 CF");

        -- SAR 16-bit: 0x8000 >> 1 = 0xC000 (sign extend)
        report "Test: SAR 16-bit";
        op <= ALU_SAR; a <= x"00008000"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"C000", "SAR16 0x8000>>1 result");

        -----------------------------------------------------------------
        -- AUXILIARY FLAG (AF) TESTS
        -----------------------------------------------------------------
        report "=== AF FLAG TESTS ===" severity note;
        op_size <= "10";  -- 32-bit mode

        -- ADD with AF: 0x0F + 0x01 = 0x10 (carry from bit 3)
        op <= ALU_ADD; a <= x"0000000F"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '1', "ADD AF: 0x0F+0x01");

        -- ADD without AF: 0x01 + 0x01 = 0x02 (no carry from bit 3)
        op <= ALU_ADD; a <= x"00000001"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '0', "ADD AF: 0x01+0x01");

        -- SUB with AF: 0x10 - 0x01 = 0x0F (borrow from bit 4)
        op <= ALU_SUB; a <= x"00000010"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '1', "SUB AF: 0x10-0x01");

        -- SUB without AF: 0x0F - 0x01 = 0x0E (no borrow from bit 4)
        op <= ALU_SUB; a <= x"0000000F"; b <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '0', "SUB AF: 0x0F-0x01");

        -- INC with AF: 0x0F + 1 = 0x10
        op <= ALU_INC; a <= x"0000000F"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '1', "INC AF: 0x0F");

        -- DEC with AF: 0x10 - 1 = 0x0F
        op <= ALU_DEC; a <= x"00000010"; b <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check(af_out = '1', "DEC AF: 0x10");

        -----------------------------------------------------------------
        -- MUL/IMUL: now handled by registered jg86_mul entity (tested in tb_mul)

        -----------------------------------------------------------------
        -- DIV/IDIV TESTS
        -----------------------------------------------------------------
        report "=== DIV/IDIV STUB TESTS ===" severity note;

        -- DIV/IDIV are now handled by registered jg86_div entity.
        -- ALU stub passes through operand A, result_hi=0.
        report "Test: DIV stub pass-through";
        op_size <= "10";
        op <= ALU_DIV; a <= x"00000064"; b <= x"0000000A"; dividend_hi <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000064", "DIV stub pass-through a");
        check(result_hi = x"00000000", "DIV stub hi zero");

        report "Test: IDIV stub pass-through";
        op <= ALU_IDIV; a <= x"FFFFFFF6"; b <= x"00000003"; dividend_hi <= x"FFFFFFFF"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"FFFFFFF6", "IDIV stub pass-through a");
        check(result_hi = x"00000000", "IDIV stub hi zero");

        -- Reset dividend_hi for other tests
        dividend_hi <= x"00000000";

        -----------------------------------------------------------------
        -- SHLD/SHRD TESTS
        -----------------------------------------------------------------
        report "=== SHLD/SHRD TESTS ===" severity note;

        -- SHLD 32-bit: shift 0x12345678 left by 4, fill with bits from 0x9ABCDEF0
        -- Result should be 0x23456789 (upper nibble of dividend_hi comes in)
        report "Test: SHLD 32-bit";
        op_size <= "10";
        op <= ALU_SHLD; a <= x"12345678"; b <= x"00000004"; dividend_hi <= x"9ABCDEF0"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"23456789", "SHLD 32-bit shift 4");
        -- CF should be the last bit shifted out (bit 28 of a)
        check(cf_out = '1', "SHLD 32-bit CF");  -- a(32-4)=a(28)='1'

        -- SHLD 32-bit: shift by 1
        op <= ALU_SHLD; a <= x"80000000"; b <= x"00000001"; dividend_hi <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000000", "SHLD 32-bit shift 1");
        check(cf_out = '1', "SHLD 32-bit shift 1 CF");  -- bit 31 shifted out
        check(of_out = '1', "SHLD 32-bit shift 1 OF");  -- sign changed

        -- SHLD 32-bit: shift by 0 (no change)
        op <= ALU_SHLD; a <= x"DEADBEEF"; b <= x"00000000"; dividend_hi <= x"12345678"; cf_in <= '1';
        wait for 1 ns;
        check_result(x"DEADBEEF", "SHLD 32-bit shift 0");
        check(cf_out = '1', "SHLD 32-bit shift 0 CF unchanged");

        -- SHLD 16-bit: shift 0x1234 left by 4, fill with bits from 0x5678
        report "Test: SHLD 16-bit";
        op_size <= "01";
        op <= ALU_SHLD; a <= x"00001234"; b <= x"00000004"; dividend_hi <= x"00005678"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"2345", "SHLD 16-bit shift 4");

        -- SHLD 8-bit: shift 0x12 left by 4, fill with bits from 0x34
        report "Test: SHLD 8-bit";
        op_size <= "00";
        op <= ALU_SHLD; a <= x"00000012"; b <= x"00000004"; dividend_hi <= x"00000034"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"23", "SHLD 8-bit shift 4");

        -- SHRD 32-bit: shift 0x12345678 right by 4, fill with bits from 0x9ABCDEF0
        -- Result should be 0x01234567 | (0x0 << 28) = 0x01234567... wait no
        -- Actually: temp64 = [dividend_hi, a] = 0x9ABCDEF0_12345678
        -- Shift right 4: 0x09ABCDEF_01234567, take lower 32: 0x01234567
        report "Test: SHRD 32-bit";
        op_size <= "10";
        op <= ALU_SHRD; a <= x"12345678"; b <= x"00000004"; dividend_hi <= x"9ABCDEF0"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"01234567", "SHRD 32-bit shift 4");
        -- CF should be the last bit shifted out (bit 3 of a)
        check(cf_out = '1', "SHRD 32-bit CF");  -- a(4-1)=a(3)='1'

        -- SHRD 32-bit: shift by 1, source bit 0 enters dest bit 31
        -- a=0x00000000, dividend_hi=0x00000001 (bit 0 = 1)
        -- temp = 0x00000001_00000000 >> 1 = 0x00000000_80000000
        -- result = 0x80000000 (source LSB becomes dest MSB)
        op <= ALU_SHRD; a <= x"00000000"; b <= x"00000001"; dividend_hi <= x"00000001"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"80000000", "SHRD 32-bit shift 1");
        check(cf_out = '0', "SHRD 32-bit shift 1 CF");  -- bit 0 of a was 0
        check(of_out = '1', "SHRD 32-bit shift 1 OF");  -- sign changed (0 -> 1)

        -- SHRD 32-bit: with bit shifted out
        -- a=0x00000003, dividend_hi=0x00000000, shift=1
        -- temp = 0x00000000_00000003 >> 1 = 0x00000000_00000001
        -- result = 0x00000001, CF = a[0] = 1
        op <= ALU_SHRD; a <= x"00000003"; b <= x"00000001"; dividend_hi <= x"00000000"; cf_in <= '0';
        wait for 1 ns;
        check_result(x"00000001", "SHRD 32-bit CF test");
        check(cf_out = '1', "SHRD 32-bit CF test CF");  -- bit 0 of a was 1

        -- SHRD 32-bit: shift by 0 (no change)
        op <= ALU_SHRD; a <= x"DEADBEEF"; b <= x"00000000"; dividend_hi <= x"12345678"; cf_in <= '1';
        wait for 1 ns;
        check_result(x"DEADBEEF", "SHRD 32-bit shift 0");
        check(cf_out = '1', "SHRD 32-bit shift 0 CF unchanged");

        -- SHRD 16-bit: shift 0x1234 right by 4, fill with bits from 0x5678
        -- temp = [0x5678, 0x1234] = 0x56781234, shift right 4 = 0x05678123, lower 16 = 0x8123
        report "Test: SHRD 16-bit";
        op_size <= "01";
        op <= ALU_SHRD; a <= x"00001234"; b <= x"00000004"; dividend_hi <= x"00005678"; cf_in <= '0';
        wait for 1 ns;
        check(result(15 downto 0) = x"8123", "SHRD 16-bit shift 4");

        -- SHRD 8-bit: shift 0x12 right by 4, fill with bits from 0x34
        -- temp = [0x34, 0x12] = 0x3412, shift right 4 = 0x0341, lower 8 = 0x41
        report "Test: SHRD 8-bit";
        op_size <= "00";
        op <= ALU_SHRD; a <= x"00000012"; b <= x"00000004"; dividend_hi <= x"00000034"; cf_in <= '0';
        wait for 1 ns;
        check(result(7 downto 0) = x"41", "SHRD 8-bit shift 4");

        -- Reset dividend_hi
        dividend_hi <= x"00000000";

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL TESTS PASSED ===" severity note;
        wait for 10 ns;
        std.env.stop(0);
    end process;

end architecture sim;
