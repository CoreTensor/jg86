-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Segment Register File Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_segfile is
end entity tb_segfile;

architecture sim of tb_segfile is

    signal clk         : std_logic := '0';
    signal rst         : std_logic := '1';
    signal cpu_mode    : std_logic := '0';  -- Real mode

    -- Read port 1
    signal rd_addr1    : seg_addr_t := SEG_DS;
    signal rd_sel1     : std_logic_vector(15 downto 0);
    signal rd_base1    : std_logic_vector(31 downto 0);
    signal rd_limit1   : std_logic_vector(19 downto 0);

    -- Read port 2
    signal rd_addr2    : seg_addr_t := SEG_DS;
    signal rd_sel2     : std_logic_vector(15 downto 0);
    signal rd_base2    : std_logic_vector(31 downto 0);

    -- Write port
    signal wr_en       : std_logic := '0';
    signal wr_addr     : seg_addr_t := SEG_DS;
    signal wr_sel      : std_logic_vector(15 downto 0) := x"0000";

    -- Descriptor write port
    signal wr_desc_en  : std_logic := '0';
    signal wr_desc     : seg_desc_t := SEG_DESC_RESET;

    -- CS.D and SS.B outputs
    signal cs_db       : std_logic;
    signal ss_db       : std_logic;

    constant CLK_PERIOD : time := 10 ns;

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.segfile
        port map (
            clk        => clk,
            rst        => rst,
            cpu_mode   => cpu_mode,
            rd_addr1   => rd_addr1,
            rd_sel1    => rd_sel1,
            rd_base1   => rd_base1,
            rd_limit1  => rd_limit1,
            rd_addr2   => rd_addr2,
            rd_sel2    => rd_sel2,
            rd_base2   => rd_base2,
            wr_en      => wr_en,
            wr_addr    => wr_addr,
            wr_sel     => wr_sel,
            wr_desc_en => wr_desc_en,
            wr_desc    => wr_desc,
            cs_db      => cs_db,
            ss_db      => ss_db
        );

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        -- Wait for reset
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test 1: Initial state after reset
        -- DS/ES/FS/GS/SS = selector 0, base 0
        -- CS = selector 0xF000, base 0xFFFF0000 (Intel reset vector)
        -----------------------------------------------------------------
        report "Test 1: Initial state after reset";
        rd_addr1 <= SEG_DS;
        rd_addr2 <= SEG_CS;
        wait for 1 ns;
        check(rd_sel1 = x"0000", "DS selector should be 0 after reset");
        check(rd_base1 = x"00000000", "DS base should be 0 after reset");
        check(rd_sel2 = x"F000", "CS selector should be 0xF000 after reset");
        check(rd_base2 = x"FFFF0000", "CS base should be 0xFFFF0000 after reset");

        -----------------------------------------------------------------
        -- Test 2: Real mode base calculation (selector << 4)
        -- selector 0x1234 -> base 0x00012340
        -----------------------------------------------------------------
        report "Test 2: Real mode base = selector << 4";
        wr_addr <= SEG_DS;
        wr_sel <= x"1234";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        rd_addr1 <= SEG_DS;
        wait for 1 ns;
        check(rd_sel1 = x"1234", "DS selector should be 0x1234");
        check(rd_base1 = x"00012340", "DS base should be 0x00012340 (selector << 4)");

        -----------------------------------------------------------------
        -- Test 3: All 6 segment registers
        -----------------------------------------------------------------
        report "Test 3: Write to all 6 segments";

        -- Write unique values to each segment
        wr_addr <= SEG_ES; wr_sel <= x"A000"; wr_en <= '1';
        wait for CLK_PERIOD;
        wr_addr <= SEG_CS; wr_sel <= x"B000";
        wait for CLK_PERIOD;
        wr_addr <= SEG_SS; wr_sel <= x"C000";
        wait for CLK_PERIOD;
        wr_addr <= SEG_DS; wr_sel <= x"D000";
        wait for CLK_PERIOD;
        wr_addr <= SEG_FS; wr_sel <= x"E000";
        wait for CLK_PERIOD;
        wr_addr <= SEG_GS; wr_sel <= x"F000";
        wait for CLK_PERIOD;
        wr_en <= '0';

        -- Verify all segments
        rd_addr1 <= SEG_ES; wait for 1 ns;
        check(rd_sel1 = x"A000", "ES selector mismatch");
        check(rd_base1 = x"000A0000", "ES base mismatch");

        rd_addr1 <= SEG_CS; wait for 1 ns;
        check(rd_sel1 = x"B000", "CS selector mismatch");
        check(rd_base1 = x"000B0000", "CS base mismatch");

        rd_addr1 <= SEG_SS; wait for 1 ns;
        check(rd_sel1 = x"C000", "SS selector mismatch");
        check(rd_base1 = x"000C0000", "SS base mismatch");

        rd_addr1 <= SEG_DS; wait for 1 ns;
        check(rd_sel1 = x"D000", "DS selector mismatch");
        check(rd_base1 = x"000D0000", "DS base mismatch");

        rd_addr1 <= SEG_FS; wait for 1 ns;
        check(rd_sel1 = x"E000", "FS selector mismatch");
        check(rd_base1 = x"000E0000", "FS base mismatch");

        rd_addr1 <= SEG_GS; wait for 1 ns;
        check(rd_sel1 = x"F000", "GS selector mismatch");
        check(rd_base1 = x"000F0000", "GS base mismatch");

        -----------------------------------------------------------------
        -- Test 4: Simultaneous read from both ports
        -----------------------------------------------------------------
        report "Test 4: Simultaneous read from both ports";
        rd_addr1 <= SEG_CS;
        rd_addr2 <= SEG_SS;
        wait for 1 ns;
        check(rd_sel1 = x"B000", "Port 1: CS selector mismatch");
        check(rd_base1 = x"000B0000", "Port 1: CS base mismatch");
        check(rd_sel2 = x"C000", "Port 2: SS selector mismatch");
        check(rd_base2 = x"000C0000", "Port 2: SS base mismatch");

        -----------------------------------------------------------------
        -- Test 5: SEG_NONE returns zero
        -----------------------------------------------------------------
        report "Test 5: SEG_NONE returns zero";
        rd_addr1 <= SEG_NONE;
        wait for 1 ns;
        check(rd_sel1 = x"0000", "SEG_NONE selector should be 0");
        check(rd_base1 = x"00000000", "SEG_NONE base should be 0");

        -----------------------------------------------------------------
        -- Test 6: Write disabled should not modify register
        -----------------------------------------------------------------
        report "Test 6: Write disabled";
        rd_addr1 <= SEG_DS;
        wait for 1 ns;
        check(rd_sel1 = x"D000", "DS selector before disabled write");

        wr_addr <= SEG_DS;
        wr_sel <= x"1111";
        wr_en <= '0';  -- Write disabled
        wait for CLK_PERIOD;

        rd_addr1 <= SEG_DS;
        wait for 1 ns;
        check(rd_sel1 = x"D000", "DS should not change with wr_en=0");

        -----------------------------------------------------------------
        -- Test 7: High selector value (segment wraps 1MB boundary)
        -- selector 0xFFFF -> base 0x000FFFF0
        -----------------------------------------------------------------
        report "Test 7: High selector value";
        wr_addr <= SEG_DS;
        wr_sel <= x"FFFF";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';

        rd_addr1 <= SEG_DS;
        wait for 1 ns;
        check(rd_sel1 = x"FFFF", "DS selector should be 0xFFFF");
        check(rd_base1 = x"000FFFF0", "DS base should be 0x000FFFF0");

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
