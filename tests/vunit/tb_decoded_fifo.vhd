-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Decoded FIFO Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

use work.pkg_types.all;
use work.decode_pkg.all;
use work.frontend_pkg.all;

entity tb_decoded_fifo is
end entity tb_decoded_fifo;

architecture sim of tb_decoded_fifo is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- Write interface
    signal wr_en           : std_logic := '0';
    signal wr_data         : decoded_instr_t := DECODED_INSTR_RESET;
    signal full            : std_logic;

    -- Read interface
    signal rd_en           : std_logic := '0';
    signal rd_data         : decoded_instr_t;
    signal empty           : std_logic;

    -- Control interface
    signal flush           : std_logic := '0';
    signal count           : unsigned(2 downto 0);

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure wait_clk(n : natural := 1) is
    begin
        for i in 1 to n loop
            wait until rising_edge(clk);
        end loop;
    end procedure;

    -- Create test instruction with unique EIP
    function make_test_instr(eip_val : natural) return decoded_instr_t is
        variable result : decoded_instr_t := DECODED_INSTR_RESET;
    begin
        result.eip := std_logic_vector(to_unsigned(eip_val, 32));
        result.instr_id := std_logic_vector(to_unsigned(eip_val mod 256, 8));
        result.instr_len := to_unsigned((eip_val mod 15) + 1, 4);
        return result;
    end function;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.decoded_fifo
        generic map (
            DEPTH => 2
        )
        port map (
            clk             => clk,
            rst             => rst,
            wr_en           => wr_en,
            wr_data         => wr_data,
            full            => full,
            rd_en           => rd_en,
            rd_data         => rd_data,
            empty           => empty,
            flush           => flush,
            count           => count
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
        variable instr1 : decoded_instr_t;
        variable instr2 : decoded_instr_t;
        variable instr3 : decoded_instr_t;
    begin
        -- Create test instructions
        instr1 := make_test_instr(16#1000#);
        instr2 := make_test_instr(16#2000#);
        instr3 := make_test_instr(16#3000#);

        -- Wait for reset
        wait_clk(2);
        rst <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 1: Empty FIFO status
        -----------------------------------------------------------------
        report "Test 1: Empty FIFO status";
        check(empty = '1', "FIFO should be empty after reset");
        check(full = '0', "FIFO should not be full");
        check(count = 0, "Count should be 0");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 2: Write one entry
        -----------------------------------------------------------------
        report "Test 2: Write one entry";
        wr_data <= instr1;
        wr_en <= '1';
        wait_clk;
        wr_en <= '0';
        wait for 1 ns;

        check(empty = '0', "FIFO should not be empty");
        check(full = '0', "FIFO should not be full");
        check(count = 1, "Count should be 1");
        check(rd_data.eip = x"00001000", "Read data EIP mismatch");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 3: Write second entry (fill to capacity)
        -----------------------------------------------------------------
        report "Test 3: Write second entry";
        wr_data <= instr2;
        wr_en <= '1';
        wait_clk;
        wr_en <= '0';
        wait for 1 ns;

        check(empty = '0', "FIFO should not be empty");
        check(full = '1', "FIFO should be full (depth=2)");
        check(count = 2, "Count should be 2");
        -- First entry should still be at head
        check(rd_data.eip = x"00001000", "First entry still at head");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 4: Read first entry
        -----------------------------------------------------------------
        report "Test 4: Read first entry";
        rd_en <= '1';
        wait_clk;
        rd_en <= '0';
        wait for 1 ns;

        check(empty = '0', "FIFO should not be empty");
        check(full = '0', "FIFO should not be full");
        check(count = 1, "Count should be 1");
        -- Second entry should now be at head
        check(rd_data.eip = x"00002000", "Second entry at head");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 5: Read second entry (drain to empty)
        -----------------------------------------------------------------
        report "Test 5: Read second entry";
        rd_en <= '1';
        wait_clk;
        rd_en <= '0';
        wait for 1 ns;

        check(empty = '1', "FIFO should be empty");
        check(full = '0', "FIFO should not be full");
        check(count = 0, "Count should be 0");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 6: Flow-through (write and read same cycle when empty)
        -----------------------------------------------------------------
        report "Test 6: Flow-through";
        wr_data <= instr3;
        wr_en <= '1';
        rd_en <= '1';  -- Try to read same cycle
        wait for 1 ns;

        -- Flow-through: rd_data should show wr_data directly
        check(rd_data.eip = x"00003000", "Flow-through: rd_data = wr_data");
        wait_clk;
        wr_en <= '0';
        rd_en <= '0';
        wait for 1 ns;

        -- FIFO should still be empty after flow-through
        check(empty = '1', "FIFO empty after flow-through write/read");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 7: Flush
        -----------------------------------------------------------------
        report "Test 7: Flush";
        -- Fill FIFO first
        wr_data <= instr1;
        wr_en <= '1';
        wait_clk;
        wr_data <= instr2;
        wait_clk;
        wr_en <= '0';
        wait for 1 ns;

        check(count = 2, "FIFO should have 2 entries before flush");

        -- Flush
        flush <= '1';
        wait_clk;
        flush <= '0';
        wait for 1 ns;

        check(empty = '1', "FIFO should be empty after flush");
        check(count = 0, "Count should be 0 after flush");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 8: Simultaneous write and read (not empty)
        -----------------------------------------------------------------
        report "Test 8: Simultaneous write and read (not empty)";
        -- Write first entry
        wr_data <= instr1;
        wr_en <= '1';
        wait_clk;
        wr_en <= '0';
        wait_clk;

        -- Now write and read simultaneously
        wr_data <= instr2;
        wr_en <= '1';
        rd_en <= '1';
        wait_clk;
        wr_en <= '0';
        rd_en <= '0';
        wait for 1 ns;

        -- Count should stay same (one in, one out)
        check(count = 1, "Count should stay 1 after simultaneous wr/rd");
        -- New entry should now be at head
        check(rd_data.eip = x"00002000", "New entry at head");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 9: Pointer wraparound
        -----------------------------------------------------------------
        report "Test 9: Pointer wraparound";
        -- Continue writing and reading to exercise pointer wraparound
        for i in 0 to 5 loop
            wr_data <= make_test_instr(16#A000# + i * 16#100#);
            wr_en <= '1';
            wait_clk;
            wr_en <= '0';

            rd_en <= '1';
            wait_clk;
            rd_en <= '0';
        end loop;

        wait for 1 ns;  -- Allow signals to settle
        check(count = 1, "Count stable after wraparound test");
        wait_clk;

        -----------------------------------------------------------------
        -- Done
        -----------------------------------------------------------------
        report "=== ALL DECODED_FIFO TESTS PASSED ===";
        stop(0);
    end process;

end architecture sim;
