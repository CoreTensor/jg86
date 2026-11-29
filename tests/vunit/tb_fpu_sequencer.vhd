-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- Testbench for FPU Microsequencer
-- Tests basic micro-programs

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pkg_types.all;
use work.fpu_ucode_pkg.all;

entity tb_fpu_sequencer is
end entity tb_fpu_sequencer;

architecture tb of tb_fpu_sequencer is

    constant CLK_PERIOD : time := 10 ns;
    
    signal clk     : std_logic := '0';
    signal rst     : std_logic := '1';
    signal start   : std_logic := '0';
    signal opcode  : std_logic_vector(7 downto 0) := (others => '0');
    signal input_a : fpu_reg_t := (others => '0');
    signal input_b : fpu_reg_t := (others => '0');
    signal done    : std_logic;
    signal output  : fpu_reg_t;
    signal output_b: fpu_reg_t;
    signal cc_c2   : std_logic;
    
    signal test_running : boolean := true;

    -- Addsub interface (not used by current tests but ports must be connected)
    signal addsub_start  : std_logic;
    signal addsub_op     : fpu_alu_op_t;
    signal addsub_a      : fpu_reg_t;
    signal addsub_b      : fpu_reg_t;
    signal addsub_rmode  : std_logic_vector(1 downto 0);
    signal addsub_done   : std_logic := '0';
    signal addsub_result : fpu_alu_result_t := FPU_ALU_RESULT_ZERO;

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD/2 when test_running else '0';

    -- DUT
    dut: entity work.fpu_sequencer
        port map (
            clk      => clk,
            rst      => rst,
            start    => start,
            opcode   => opcode,
            input_a  => input_a,
            input_b  => input_b,
            done     => done,
            output   => output,
            output_b => output_b,
            addsub_start  => addsub_start,
            addsub_op     => addsub_op,
            addsub_a      => addsub_a,
            addsub_b      => addsub_b,
            addsub_rmode  => addsub_rmode,
            addsub_done   => addsub_done,
            addsub_result => addsub_result,
            cc_c2    => cc_c2
        );
    
    -- Test process
    process
        variable result : unsigned(79 downto 0);
    begin
        -- Reset
        rst <= '1';
        wait for 50 ns;
        wait until rising_edge(clk);
        rst <= '0';
        wait for 20 ns;
        
        report "=== Test 1: Passthrough (opcode 0x00) ===";
        input_a <= x"1234567890ABCDEF0123";
        input_b <= x"0000000000000000FFFF";
        opcode <= x"00";  -- Entry point 0
        start <= '1';
        wait until rising_edge(clk);
        start <= '0';
        
        -- Wait for done
        wait until done = '1' for 1 us;
        assert done = '1' report "Test 1: Timeout waiting for done" severity error;
        assert output = x"1234567890ABCDEF0123" 
            report "Test 1: Expected output = input_a, got " & to_hstring(output) 
            severity error;
        report "Test 1: PASS";
        wait for 100 ns;
        
        report "=== Test 2: Add (opcode 0x08) ===";
        input_a <= x"00000000000000000010";  -- 16 in lowest bytes
        input_b <= x"00000000000000000020";  -- 32 in lowest bytes
        opcode <= x"08";  -- Entry point 8 (second program)
        start <= '1';
        wait until rising_edge(clk);
        start <= '0';
        
        wait until done = '1' for 1 us;
        assert done = '1' report "Test 2: Timeout waiting for done" severity error;
        result := unsigned(output);
        assert result(15 downto 0) = x"0030" 
            report "Test 2: Expected 0x30, got " & to_hstring(output(15 downto 0))
            severity error;
        report "Test 2: PASS";
        wait for 100 ns;
        
        report "=== Test 3: Loop sum 1..10 (opcode 0x10) ===";
        input_a <= (others => '0');
        input_b <= (others => '0');
        opcode <= x"10";  -- Entry point 16 (third program)
        start <= '1';
        wait until rising_edge(clk);
        start <= '0';
        
        wait until done = '1' for 5 us;
        assert done = '1' report "Test 3: Timeout waiting for done" severity error;
        result := unsigned(output);
        -- Sum of 1..10 = 55 = 0x37
        assert result(7 downto 0) = x"37" 
            report "Test 3: Expected sum=55 (0x37), got " & to_hstring(output(7 downto 0))
            severity error;
        report "Test 3: PASS";
        wait for 100 ns;
        
        report "=== All tests PASSED ===";
        test_running <= false;
        wait;
    end process;

end architecture tb;
