-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Debug Registers Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_debug_regs is
end entity tb_debug_regs;

architecture sim of tb_debug_regs is

    constant CLK_PERIOD : time := 10 ns;

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';
    signal rd_addr  : dr_addr_t := DR_0;
    signal rd_data  : word_t;
    signal wr_en    : std_logic := '0';
    signal wr_addr  : dr_addr_t := DR_0;
    signal wr_data  : word_t := (others => '0');

    signal dr0_out  : word_t;
    signal dr1_out  : word_t;
    signal dr2_out  : word_t;
    signal dr3_out  : word_t;
    signal dr6_out  : word_t;
    signal dr7_out  : word_t;

    signal bp0_en   : std_logic;
    signal bp1_en   : std_logic;
    signal bp2_en   : std_logic;
    signal bp3_en   : std_logic;

    signal bp0_rw   : std_logic_vector(1 downto 0);
    signal bp1_rw   : std_logic_vector(1 downto 0);
    signal bp2_rw   : std_logic_vector(1 downto 0);
    signal bp3_rw   : std_logic_vector(1 downto 0);
    signal bp0_len  : std_logic_vector(1 downto 0);
    signal bp1_len  : std_logic_vector(1 downto 0);
    signal bp2_len  : std_logic_vector(1 downto 0);
    signal bp3_len  : std_logic_vector(1 downto 0);

    signal dr6_set_en   : std_logic := '0';
    signal dr6_set_mask : std_logic_vector(3 downto 0) := "0000";
    signal dr6_set_bs   : std_logic := '0';

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_reg(
        actual   : std_logic_vector(31 downto 0);
        expected : std_logic_vector(31 downto 0);
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) &
            " got " & to_hstring(actual));
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.debug_regs
        port map (
            clk              => clk,
            rst              => rst,
            rd_addr          => rd_addr,
            rd_data          => rd_data,
            wr_en            => wr_en,
            wr_addr          => wr_addr,
            wr_data          => wr_data,
            dr0_out          => dr0_out,
            dr1_out          => dr1_out,
            dr2_out          => dr2_out,
            dr3_out          => dr3_out,
            dr6_out          => dr6_out,
            dr7_out          => dr7_out,
            bp0_en           => bp0_en,
            bp1_en           => bp1_en,
            bp2_en           => bp2_en,
            bp3_en           => bp3_en,
            bp0_rw           => bp0_rw,
            bp1_rw           => bp1_rw,
            bp2_rw           => bp2_rw,
            bp3_rw           => bp3_rw,
            bp0_len          => bp0_len,
            bp1_len          => bp1_len,
            bp2_len          => bp2_len,
            bp3_len          => bp3_len,
            dr6_set_en       => dr6_set_en,
            dr6_set_mask     => dr6_set_mask,
            dr6_set_bs       => dr6_set_bs,
            check_eip        => (others => '0'),
            check_eip_valid  => '0',
            check_addr       => (others => '0'),
            check_addr_rw    => '0',
            check_addr_valid => '0',
            bp_instr_match   => open,
            bp_data_match    => open,
            bp_match_mask    => open
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        -- Hold reset for 2 cycles
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test 1: Verify reset values
        -----------------------------------------------------------------
        report "Test 1: Reset values";

        check_reg(dr0_out, x"00000000", "DR0 reset");
        check_reg(dr1_out, x"00000000", "DR1 reset");
        check_reg(dr2_out, x"00000000", "DR2 reset");
        check_reg(dr3_out, x"00000000", "DR3 reset");
        check_reg(dr6_out, DR6_RESET,   "DR6 reset (FFFF0FF0)");
        check_reg(dr7_out, DR7_RESET,   "DR7 reset (00000400)");

        -----------------------------------------------------------------
        -- Test 2: DR0-DR3 write/read
        -----------------------------------------------------------------
        report "Test 2: DR0-DR3 write/read";

        wr_addr <= DR_0;
        wr_data <= x"DEADBEEF";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;
        check_reg(dr0_out, x"DEADBEEF", "DR0 write via direct out");
        rd_addr <= DR_0;
        wait for 1 ns;
        check_reg(rd_data, x"DEADBEEF", "DR0 write via rd_data");

        wr_addr <= DR_1;
        wr_data <= x"CAFEBABE";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;
        check_reg(dr1_out, x"CAFEBABE", "DR1 write");

        wr_addr <= DR_2;
        wr_data <= x"12345678";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;
        check_reg(dr2_out, x"12345678", "DR2 write");

        wr_addr <= DR_3;
        wr_data <= x"87654321";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;
        check_reg(dr3_out, x"87654321", "DR3 write");

        -----------------------------------------------------------------
        -- Test 3: DR6 write preserves writable bits
        -----------------------------------------------------------------
        report "Test 3: DR6 write preserves writable bits";

        -- Write 0x0000E00F: B0-B3=1, BD=1, BS=1, BT=1
        wr_addr <= DR_6;
        wr_data <= x"0000E00F";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        -- Expected: bits 31:16=1, bits 15:13 from wr_data (BT=1,BS=1,BD=1),
        -- bit 12=0, bits 11:4=1, bits 3:0 from wr_data (B3-B0=1111)
        -- = FFFF_E_FF_F = FFFF_EFFF
        check_reg(dr6_out, x"FFFFEFFF", "DR6 writable bits preserved");

        -- Verify individual writable bits
        check(dr6_out(DR6_B0) = '1', "DR6.B0 set");
        check(dr6_out(DR6_B1) = '1', "DR6.B1 set");
        check(dr6_out(DR6_B2) = '1', "DR6.B2 set");
        check(dr6_out(DR6_B3) = '1', "DR6.B3 set");
        check(dr6_out(DR6_BD) = '1', "DR6.BD set");
        check(dr6_out(DR6_BS) = '1', "DR6.BS set");
        check(dr6_out(DR6_BT) = '1', "DR6.BT set");

        -----------------------------------------------------------------
        -- Test 4: DR6 write clears status bits
        -----------------------------------------------------------------
        report "Test 4: DR6 write clears status bits";

        -- Write DR6_RESET value — all writable bits should be 0
        wr_addr <= DR_6;
        wr_data <= x"FFFF0FF0";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        check_reg(dr6_out, DR6_RESET, "DR6 clears writable bits");
        check(dr6_out(DR6_B0) = '0', "DR6.B0 cleared");
        check(dr6_out(DR6_B1) = '0', "DR6.B1 cleared");
        check(dr6_out(DR6_B2) = '0', "DR6.B2 cleared");
        check(dr6_out(DR6_B3) = '0', "DR6.B3 cleared");
        check(dr6_out(DR6_BD) = '0', "DR6.BD cleared");
        check(dr6_out(DR6_BS) = '0', "DR6.BS cleared");
        check(dr6_out(DR6_BT) = '0', "DR6.BT cleared");

        -----------------------------------------------------------------
        -- Test 5: DR6 reserved bits forced
        -----------------------------------------------------------------
        report "Test 5: DR6 reserved bits forced";

        -- Write all zeros — reserved bits must still be forced
        wr_addr <= DR_6;
        wr_data <= x"00000000";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        -- bits 31:16 = all 1, bit 15:13 = 0 (from wr_data), bit 12 = 0 (forced),
        -- bits 11:4 = all 1, bits 3:0 = 0 (from wr_data)
        -- = FFFF_0_FF_0 = FFFF0FF0
        check_reg(dr6_out, x"FFFF0FF0", "DR6 reserved bits forced from zero");
        check(dr6_out(12) = '0', "DR6 bit 12 forced to 0");

        -- Verify reserved ranges
        check(dr6_out(31 downto 16) = x"FFFF", "DR6 bits 31:16 forced to 1");
        check(dr6_out(11 downto 4) = x"FF", "DR6 bits 11:4 forced to 1");

        -----------------------------------------------------------------
        -- Test 6: DR6 hardware set (B0-B3 via dr6_set_en)
        -----------------------------------------------------------------
        report "Test 6: DR6 hardware set";

        -- First clear DR6 writable bits
        wr_addr <= DR_6;
        wr_data <= x"FFFF0FF0";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for CLK_PERIOD;

        -- Set B0 and B2 via hardware mask
        dr6_set_en <= '1';
        dr6_set_mask <= "0101";  -- B0=1, B2=1
        wait for CLK_PERIOD;
        dr6_set_en <= '0';
        dr6_set_mask <= "0000";
        wait for 1 ns;

        check(dr6_out(DR6_B0) = '1', "DR6.B0 hw set");
        check(dr6_out(DR6_B1) = '0', "DR6.B1 untouched");
        check(dr6_out(DR6_B2) = '1', "DR6.B2 hw set");
        check(dr6_out(DR6_B3) = '0', "DR6.B3 untouched");

        -----------------------------------------------------------------
        -- Test 7: DR6.BS hardware set
        -----------------------------------------------------------------
        report "Test 7: DR6.BS hardware set";

        dr6_set_bs <= '1';
        wait for CLK_PERIOD;
        dr6_set_bs <= '0';
        wait for 1 ns;

        check(dr6_out(DR6_BS) = '1', "DR6.BS hw set");

        -----------------------------------------------------------------
        -- Test 8: DR7 write with bit 10 forced
        -----------------------------------------------------------------
        report "Test 8: DR7 write with bit 10 forced";

        wr_addr <= DR_7;
        wr_data <= x"00000000";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        check(dr7_out(10) = '1', "DR7 bit 10 forced to 1");
        check_reg(dr7_out, x"00000400", "DR7 write zero + bit 10");

        -----------------------------------------------------------------
        -- Test 9: Read aliases — DR4 reads DR6, DR5 reads DR7
        -----------------------------------------------------------------
        report "Test 9: Read aliases";

        rd_addr <= "100";  -- DR4
        wait for 1 ns;
        check_reg(rd_data, dr6_out, "DR4 reads DR6");

        rd_addr <= "101";  -- DR5
        wait for 1 ns;
        check_reg(rd_data, dr7_out, "DR5 reads DR7");

        -----------------------------------------------------------------
        -- Test 10: Breakpoint enable decode
        -----------------------------------------------------------------
        report "Test 10: Breakpoint enable decode";

        -- Write DR7 with L0=1
        wr_addr <= DR_7;
        wr_data <= x"00000001";  -- L0=1
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        check(bp0_en = '1', "bp0_en from L0");
        check(bp1_en = '0', "bp1_en off");
        check(bp2_en = '0', "bp2_en off");
        check(bp3_en = '0', "bp3_en off");

        -----------------------------------------------------------------
        -- Test 11: Reset clears all
        -----------------------------------------------------------------
        report "Test 11: Reset clears all";

        rst <= '1';
        wait for CLK_PERIOD;
        rst <= '0';
        wait for 1 ns;

        check_reg(dr0_out, x"00000000", "DR0 reset again");
        check_reg(dr1_out, x"00000000", "DR1 reset again");
        check_reg(dr2_out, x"00000000", "DR2 reset again");
        check_reg(dr3_out, x"00000000", "DR3 reset again");
        check_reg(dr6_out, DR6_RESET,   "DR6 reset again");
        check_reg(dr7_out, DR7_RESET,   "DR7 reset again");

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
