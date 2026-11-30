-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Register File Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_regfile is
end entity tb_regfile;

architecture sim of tb_regfile is

    signal clk         : std_logic := '0';
    signal rst         : std_logic := '1';

    signal rd_addr_a   : reg_addr_t := REG_EAX;
    signal rd_data_a   : word_t;
    signal rd_addr_b   : reg_addr_t := REG_EAX;
    signal rd_data_b   : word_t;

    signal wr_en       : std_logic := '0';
    signal wr_addr     : reg_addr_t := REG_EAX;
    signal wr_data     : word_t := (others => '0');

    -- Write port 2 (for stack operations)
    signal wr2_en      : std_logic := '0';
    signal wr2_addr    : reg_addr_t := REG_EAX;
    signal wr2_data    : word_t := (others => '0');

    signal eip_out     : word_t;
    signal eip_in      : word_t := (others => '0');
    signal eip_we      : std_logic := '0';

    signal eflags_out  : word_t;
    signal eflags_in   : word_t := (others => '0');
    signal eflags_we   : std_logic := '0';

    signal bypass_en   : std_logic := '1';  -- Enable bypass for testbench

    -- Debug outputs
    signal dbg_eax     : word_t;
    signal dbg_ebx     : word_t;
    signal dbg_ecx     : word_t;
    signal dbg_edx     : word_t;
    signal dbg_esi     : word_t;
    signal dbg_edi     : word_t;
    signal dbg_ebp     : word_t;
    signal dbg_esp     : word_t;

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
    dut : entity work.regfile
        port map (
            clk        => clk,
            rst        => rst,
            rd_addr_a  => rd_addr_a,
            rd_data_a  => rd_data_a,
            rd_addr_b  => rd_addr_b,
            rd_data_b  => rd_data_b,
            wr_en      => wr_en,
            wr_addr    => wr_addr,
            wr_data    => wr_data,
            wr2_en     => wr2_en,
            wr2_addr   => wr2_addr,
            wr2_data   => wr2_data,
            bypass_en  => bypass_en,
            eip_out    => eip_out,
            eip_in     => eip_in,
            eip_we     => eip_we,
            eflags_out => eflags_out,
            eflags_in  => eflags_in,
            eflags_we  => eflags_we,
            dbg_eax    => dbg_eax,
            dbg_ebx    => dbg_ebx,
            dbg_ecx    => dbg_ecx,
            dbg_edx    => dbg_edx,
            dbg_esi    => dbg_esi,
            dbg_edi    => dbg_edi,
            dbg_ebp    => dbg_ebp,
            dbg_esp    => dbg_esp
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
        -----------------------------------------------------------------
        report "Test 1: Initial state after reset";
        rd_addr_a <= REG_EAX;
        rd_addr_b <= REG_EDI;
        wait for 1 ns;
        check(rd_data_a = x"00000000", "EAX should be 0 after reset");
        check(rd_data_b = x"00000000", "EDI should be 0 after reset");
        check(eip_out = x"00000000", "EIP should be 0 after reset");
        check(eflags_out = x"00000002", "EFLAGS bit 1 should be set");

        -----------------------------------------------------------------
        -- Test 2: Write to EAX, verify read
        -----------------------------------------------------------------
        report "Test 2: Write to EAX";
        wr_addr <= REG_EAX;
        wr_data <= x"DEADBEEF";
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for 1 ns;

        rd_addr_a <= REG_EAX;
        wait for 1 ns;
        check(rd_data_a = x"DEADBEEF", "EAX should be DEADBEEF");

        -----------------------------------------------------------------
        -- Test 3: Write to all GPRs
        -----------------------------------------------------------------
        report "Test 3: Write to all GPRs";
        for i in 0 to 7 loop
            wr_addr <= std_logic_vector(to_unsigned(i, 3));
            wr_data <= std_logic_vector(to_unsigned(i * 16#11111111#, 32));
            wr_en <= '1';
            wait for CLK_PERIOD;
        end loop;
        wr_en <= '0';

        -- Verify all GPRs
        for i in 0 to 7 loop
            rd_addr_a <= std_logic_vector(to_unsigned(i, 3));
            wait for 1 ns;
            check(
                rd_data_a = std_logic_vector(to_unsigned(i * 16#11111111#, 32)),
                "GPR" & integer'image(i) & " value mismatch"
            );
        end loop;

        -----------------------------------------------------------------
        -- Test 4: Simultaneous read from both ports
        -----------------------------------------------------------------
        report "Test 4: Simultaneous read from both ports";
        rd_addr_a <= REG_EAX;  -- Should be 0x00000000
        rd_addr_b <= REG_ECX;  -- Should be 0x11111111
        wait for 1 ns;
        check(rd_data_a = x"00000000", "Port A: EAX mismatch");
        check(rd_data_b = x"11111111", "Port B: ECX mismatch");

        -----------------------------------------------------------------
        -- Test 5: EIP write and read
        -----------------------------------------------------------------
        report "Test 5: EIP write and read";
        eip_in <= x"08048000";
        eip_we <= '1';
        wait for CLK_PERIOD;
        eip_we <= '0';
        wait for 1 ns;
        check(eip_out = x"08048000", "EIP write failed");

        -----------------------------------------------------------------
        -- Test 6: EFLAGS write (preserves bit 1)
        -----------------------------------------------------------------
        report "Test 6: EFLAGS write";
        eflags_in <= x"00000001";  -- CF=1, but bit 1 should stay set
        eflags_we <= '1';
        wait for CLK_PERIOD;
        eflags_we <= '0';
        wait for 1 ns;
        check(eflags_out = x"00000003", "EFLAGS should have bits 0 and 1 set");

        -----------------------------------------------------------------
        -- Test 7: Write disabled should not modify register
        -----------------------------------------------------------------
        report "Test 7: Write disabled";
        wr_addr <= REG_EAX;
        wr_data <= x"FFFFFFFF";
        wr_en <= '0';  -- Write disabled
        wait for CLK_PERIOD;
        rd_addr_a <= REG_EAX;
        wait for 1 ns;
        check(rd_data_a = x"00000000", "EAX should not change with wr_en=0");

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
