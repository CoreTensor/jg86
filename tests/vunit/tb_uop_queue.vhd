-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Micro-Operation Queue Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.word_t;
use work.uop_pkg.all;

entity tb_uop_queue is
end entity tb_uop_queue;

architecture sim of tb_uop_queue is

    constant CLK_PERIOD : time := 10 ns;

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';
    signal flush    : std_logic := '0';

    -- Write interface
    signal wr_data  : uop_t := (others => '0');
    signal wr_pc    : word_t := (others => '0');
    signal wr_len   : unsigned(3 downto 0) := (others => '0');
    signal wr_addr  : word_t := (others => '0');
    signal wr_en    : std_logic := '0';
    signal full     : std_logic;

    -- Read interface
    signal rd_data  : uop_t;
    signal rd_pc    : word_t;
    signal rd_len   : unsigned(3 downto 0);
    signal rd_addr  : word_t;
    signal rd_en    : std_logic := '0';
    signal empty    : std_logic;
    signal valid    : std_logic;

    signal count    : std_logic_vector(4 downto 0);

    signal test_done : boolean := false;

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- DUT instantiation
    dut : entity work.uop_queue
        generic map (
            DEPTH => 16
        )
        port map (
            clk     => clk,
            rst     => rst,
            flush   => flush,
            wr_data => wr_data,
            wr_pc   => wr_pc,
            wr_len  => wr_len,
            wr_addr => wr_addr,
            wr_en   => wr_en,
            full    => full,
            rd_data => rd_data,
            rd_pc   => rd_pc,
            rd_len  => rd_len,
            rd_addr => rd_addr,
            rd_en   => rd_en,
            empty   => empty,
            valid   => valid,
            count   => count
        );

    -- Test process
    process
        variable test_uop : uop_t;
        variable test_pc  : word_t;
    begin
        -- Wait for clock edge after reset
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        report "Test 1: Initial state - empty queue";
        assert empty = '1' report "Queue should be empty" severity error;
        assert full = '0' report "Queue should not be full" severity error;
        assert count = "00000" report "Count should be 0" severity error;
        assert valid = '0' report "Valid should be 0" severity error;

        report "Test 2: Single write";
        test_uop := make_uop(UOP_ADD, UOP_REG_EAX, UOP_REG_EBX, UOP_REG_ECX, UOP_FLAGS_ALL,
                             x"00000000", x"00", "00001");
        test_pc := x"00001000";
        wr_data <= test_uop;
        wr_pc <= test_pc;
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for CLK_PERIOD;

        assert empty = '0' report "Queue should not be empty after write" severity error;
        assert count = "00001" report "Count should be 1" severity error;
        assert valid = '1' report "Valid should be 1" severity error;

        report "Test 3: Read back single entry";
        assert rd_data = test_uop report "Read data mismatch" severity error;
        assert rd_pc = test_pc report "Read PC mismatch" severity error;

        rd_en <= '1';
        wait for CLK_PERIOD;
        rd_en <= '0';
        wait for CLK_PERIOD;

        assert empty = '1' report "Queue should be empty after read" severity error;
        assert count = "00000" report "Count should be 0" severity error;

        report "Test 4: Fill queue to capacity";
        for i in 0 to 15 loop
            test_uop := make_uop(UOP_MOV, 
                                 std_logic_vector(to_unsigned(i mod 8, 5)),
                                 REG_ZERO, REG_IMM, UOP_FLAGS_NONE,
                                 std_logic_vector(to_unsigned(i, 32)),
                                 x"00", "00001");
            test_pc := std_logic_vector(to_unsigned(16#1000# + i * 4, 32));
            wr_data <= test_uop;
            wr_pc <= test_pc;
            wr_en <= '1';
            wait for CLK_PERIOD;
        end loop;
        wr_en <= '0';
        wait for CLK_PERIOD;

        assert full = '1' report "Queue should be full" severity error;
        assert count = "10000" report "Count should be 16" severity error;

        report "Test 5: Write when full - should be ignored";
        test_uop := make_uop(UOP_NOP, REG_ZERO, REG_ZERO, REG_ZERO, UOP_FLAGS_NONE,
                             x"00FFFFFF", x"00", "00000");
        wr_data <= test_uop;
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for CLK_PERIOD;

        -- First entry should still be the original
        assert get_imm(rd_data) = x"00000000" report "First entry should be unchanged" severity error;

        report "Test 6: Read all entries";
        for i in 0 to 15 loop
            rd_en <= '1';
            wait for CLK_PERIOD;
        end loop;
        rd_en <= '0';
        wait for CLK_PERIOD;

        assert empty = '1' report "Queue should be empty after reading all" severity error;
        assert count = "00000" report "Count should be 0" severity error;

        report "Test 7: Simultaneous read/write";
        -- Write one entry
        wr_data <= make_uop(UOP_ADD, UOP_REG_EAX, UOP_REG_EAX, REG_IMM, UOP_FLAGS_ALL,
                            x"00000001", x"00", "00001");
        wr_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        wait for CLK_PERIOD;

        -- Simultaneous read and write
        wr_data <= make_uop(UOP_SUB, UOP_REG_EBX, UOP_REG_EBX, REG_IMM, UOP_FLAGS_ALL,
                            x"00000002", x"00", "00001");
        wr_en <= '1';
        rd_en <= '1';
        wait for CLK_PERIOD;
        wr_en <= '0';
        rd_en <= '0';
        wait for CLK_PERIOD;

        -- Count should remain 1
        assert count = "00001" report "Count should be 1 after simultaneous read/write" severity error;
        -- New entry should be readable
        assert get_imm(rd_data) = x"00000002" report "Should read new entry" severity error;

        report "Test 8: Flush";
        -- Add a few more entries
        for i in 0 to 3 loop
            wr_data <= make_uop(UOP_NOP, REG_ZERO, REG_ZERO, REG_ZERO, UOP_FLAGS_NONE,
                                std_logic_vector(to_unsigned(i + 100, 32)),
                                x"00", "00000");
            wr_en <= '1';
            wait for CLK_PERIOD;
        end loop;
        wr_en <= '0';
        wait for CLK_PERIOD;

        -- Now flush
        flush <= '1';
        wait for CLK_PERIOD;
        flush <= '0';
        wait for CLK_PERIOD;

        assert empty = '1' report "Queue should be empty after flush" severity error;
        assert count = "00000" report "Count should be 0 after flush" severity error;

        report "=== ALL UOP_QUEUE TESTS PASSED ===";

        test_done <= true;
        wait;
    end process;

end architecture sim;
