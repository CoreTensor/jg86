-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Control Registers Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_control_regs is
end entity tb_control_regs;

architecture sim of tb_control_regs is

    constant CLK_PERIOD : time := 10 ns;

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';
    signal rd_addr  : cr_addr_t := CR_0;
    signal rd_data  : word_t;
    signal wr_en    : std_logic := '0';
    signal wr_addr  : cr_addr_t := CR_0;
    signal wr_data  : word_t := (others => '0');

    signal cr0_out  : word_t;
    signal cr2_out  : word_t;
    signal cr3_out  : word_t;
    signal cr4_out  : word_t;

    signal pe_out   : std_logic;
    signal pg_out   : std_logic;
    signal wp_out   : std_logic;
    signal pse_out  : std_logic;
    signal pge_out  : std_logic;
    signal em_out   : std_logic;
    signal ts_out   : std_logic;
    signal mp_out   : std_logic;
    signal ne_out   : std_logic;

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
    dut : entity work.control_regs
        port map (
            clk      => clk,
            rst      => rst,
            rd_addr  => rd_addr,
            rd_data  => rd_data,
            wr_en    => wr_en,
            wr_addr  => wr_addr,
            wr_data  => wr_data,
            cr0_out  => cr0_out,
            cr2_out  => cr2_out,
            cr3_out  => cr3_out,
            cr4_out  => cr4_out,
            pe_out   => pe_out,
            pg_out   => pg_out,
            wp_out   => wp_out,
            pse_out  => pse_out,
            pge_out  => pge_out,
            em_out   => em_out,
            ts_out   => ts_out,
            mp_out   => mp_out,
            ne_out   => ne_out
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

        check_reg(cr0_out, x"60000010", "CR0 reset (CD=1, NW=1, ET=1)");
        check_reg(cr2_out, x"00000000", "CR2 reset");
        check_reg(cr3_out, x"00000000", "CR3 reset");
        check_reg(cr4_out, x"00000000", "CR4 reset");

        check(pe_out = '0', "PE reset");
        check(pg_out = '0', "PG reset");
        check(wp_out = '0', "WP reset");
        check(pse_out = '0', "PSE reset");
        check(pge_out = '0', "PGE reset");

        -----------------------------------------------------------------
        -- Test 2: Read via rd_addr port
        -----------------------------------------------------------------
        report "Test 2: Read port";

        rd_addr <= CR_0;
        wait for 1 ns;
        check_reg(rd_data, x"60000010", "Read CR0");

        rd_addr <= CR_2;
        wait for 1 ns;
        check_reg(rd_data, x"00000000", "Read CR2");

        rd_addr <= CR_3;
        wait for 1 ns;
        check_reg(rd_data, x"00000000", "Read CR3");

        rd_addr <= CR_4;
        wait for 1 ns;
        check_reg(rd_data, x"00000000", "Read CR4");

        -- Read reserved CR1 should return 0
        rd_addr <= "001";  -- CR1
        wait for 1 ns;
        check_reg(rd_data, x"00000000", "Read CR1 (reserved)");

        -----------------------------------------------------------------
        -- Test 3: Write CR0 - enable protected mode
        -----------------------------------------------------------------
        report "Test 3: Write CR0 (PE=1)";

        wr_addr <= CR_0;
        wr_data <= x"00000011";  -- PE=1, ET=1
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        check_reg(cr0_out, x"00000011", "CR0 after PE write");
        check(pe_out = '1', "PE after write");
        check(pg_out = '0', "PG still 0");

        -----------------------------------------------------------------
        -- Test 4: Write CR0 - reserved bits cleared
        -----------------------------------------------------------------
        report "Test 4: CR0 reserved bit enforcement";

        wr_addr <= CR_0;
        wr_data <= x"FFFFFFFF";  -- Try to set all bits
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        -- Should have: PE, MP, EM, TS, ET, NE, WP, AM, NW, CD, PG
        -- That's bits 0-5, 16, 18, 29-31 = 0xE005003F
        check_reg(cr0_out, x"E005003F", "CR0 reserved mask");
        check(pe_out = '1', "PE set");
        check(pg_out = '1', "PG set");
        check(wp_out = '1', "WP set");

        -----------------------------------------------------------------
        -- Test 5: Write CR2 (page fault address)
        -----------------------------------------------------------------
        report "Test 5: Write CR2";

        wr_addr <= CR_2;
        wr_data <= x"DEADBEEF";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        check_reg(cr2_out, x"DEADBEEF", "CR2 fully writable");

        rd_addr <= CR_2;
        wait for 1 ns;
        check_reg(rd_data, x"DEADBEEF", "CR2 read back");

        -----------------------------------------------------------------
        -- Test 6: Write CR3 - page directory base
        -----------------------------------------------------------------
        report "Test 6: Write CR3";

        wr_addr <= CR_3;
        wr_data <= x"12345FFF";  -- Try with low bits set
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        -- Bits 0-2 and 5-11 should be cleared
        check_reg(cr3_out, x"12345018", "CR3 page-aligned");

        -----------------------------------------------------------------
        -- Test 7: Write CR4 - enable PSE
        -----------------------------------------------------------------
        report "Test 7: Write CR4";

        wr_addr <= CR_4;
        wr_data <= x"00000010";  -- PSE=1
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        check_reg(cr4_out, x"00000010", "CR4 PSE set");
        check(pse_out = '1', "PSE output");

        -- Enable PGE too
        wr_data <= x"000000FF";  -- Try all bits in valid range
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        check_reg(cr4_out, x"000000FF", "CR4 all valid bits");
        check(pse_out = '1', "PSE still set");
        check(pge_out = '1', "PGE set");

        -----------------------------------------------------------------
        -- Test 8: CR4 reserved bits
        -----------------------------------------------------------------
        report "Test 8: CR4 reserved bits";

        wr_addr <= CR_4;
        wr_data <= x"FFFFFFFF";  -- Try to set all
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        check_reg(cr4_out, x"000000FF", "CR4 reserved cleared");

        -----------------------------------------------------------------
        -- Test 9: Write to reserved CR1 - should be ignored
        -----------------------------------------------------------------
        report "Test 9: Write to CR1 (ignored)";

        wr_addr <= "001";  -- CR1
        wr_data <= x"12345678";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        rd_addr <= "001";
        wait for 1 ns;
        check_reg(rd_data, x"00000000", "CR1 write ignored");

        -----------------------------------------------------------------
        -- Test 10: Reset clears all
        -----------------------------------------------------------------
        report "Test 10: Reset";

        rst <= '1';
        wait for CLK_PERIOD;
        rst <= '0';
        wait for 1 ns;

        check_reg(cr0_out, x"60000010", "CR0 reset again");
        check_reg(cr2_out, x"00000000", "CR2 reset again");
        check_reg(cr3_out, x"00000000", "CR3 reset again");
        check_reg(cr4_out, x"00000000", "CR4 reset again");

        check(pe_out = '0', "PE reset again");
        check(pg_out = '0', "PG reset again");
        check(pse_out = '0', "PSE reset again");

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
