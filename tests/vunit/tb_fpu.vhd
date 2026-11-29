-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 FPU Testbench
-- VHDL-2008
-- Tests FPU register file, stack operations, and control/status words

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_fpu is
end entity tb_fpu;

architecture sim of tb_fpu is

    -- Clock and reset
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Command/Response interface
    signal cmd  : fpu_cmd_t := FPU_CMD_RESET;
    signal resp : fpu_resp_t;

    -- Test helpers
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

    procedure check_cw(
        expected : fpu_cw_t;
        msg : string
    ) is
    begin
        check(resp.cw = expected,
            msg & ": CW expected " & to_hstring(expected) &
            " got " & to_hstring(resp.cw));
    end procedure;

    procedure check_sw(
        expected : fpu_sw_t;
        msg : string
    ) is
    begin
        check(resp.sw = expected,
            msg & ": SW expected " & to_hstring(expected) &
            " got " & to_hstring(resp.sw));
    end procedure;

    procedure check_tw(
        expected : fpu_tw_t;
        msg : string
    ) is
    begin
        check(resp.tw = expected,
            msg & ": TW expected " & to_hstring(expected) &
            " got " & to_hstring(resp.tw));
    end procedure;

    procedure check_top(
        expected : std_logic_vector(2 downto 0);
        msg : string
    ) is
    begin
        check(resp.top = expected,
            msg & ": TOP expected " & to_string(expected) &
            " got " & to_string(resp.top));
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.fpu
        port map (
            clk  => clk,
            rst  => rst,
            cmd  => cmd,
            resp => resp
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
        variable test_reg : fpu_reg_t;
    begin
        -- Initial reset
        rst <= '1';
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test 1: Reset State
        -----------------------------------------------------------------
        report "Test 1: Reset State";
        check_cw(FPU_CW_RESET, "Reset CW");
        check_sw(FPU_SW_RESET, "Reset SW");
        check_tw(FPU_TW_RESET, "Reset TW");
        check_top("000", "Reset TOP");

        -----------------------------------------------------------------
        -- Test 2: FNINIT Operation
        -----------------------------------------------------------------
        report "Test 2: FNINIT Operation";
        -- First modify some state
        cmd <= FPU_CMD_RESET;
        cmd.cw_wr_en <= '1';
        cmd.cw_wr_data <= x"1234";
        cmd.sw_wr_en <= '1';
        cmd.sw_wr_data <= x"6E78";  -- bits 13:11 = "101" to match TOP
        cmd.tw_wr_en <= '1';
        cmd.tw_wr_data <= x"9ABC";
        cmd.top_wr_en <= '1';
        cmd.top_wr_data <= "101";
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        -- Verify state was modified
        check(resp.cw = x"1234", "CW modified");
        check(resp.sw = x"6E78", "SW modified");  -- SW with live TOP="101" in bits 13:11
        check(resp.tw = x"9ABC", "TW modified");
        check(resp.top = "101", "TOP modified");

        -- Execute FNINIT
        cmd <= FPU_CMD_RESET;
        cmd.init <= '1';
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        -- Verify FNINIT reset state
        check_cw(FPU_CW_RESET, "FNINIT CW");
        check_sw(FPU_SW_RESET, "FNINIT SW");
        check_tw(FPU_TW_RESET, "FNINIT TW");
        check_top("000", "FNINIT TOP");

        -----------------------------------------------------------------
        -- Test 3: Direct Register Write/Read (for FNSAVE/FRSTOR)
        -----------------------------------------------------------------
        report "Test 3: Direct Register Write/Read";
        -- Write to register 3
        test_reg := x"12345678_9ABCDEF0_1234";
        cmd <= FPU_CMD_RESET;
        cmd.reg_wr_en <= '1';
        cmd.reg_wr_idx <= "011";
        cmd.reg_wr_data <= test_reg;
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        -- Read back register 3
        cmd.reg_rd_idx <= "011";
        wait for 1 ns;  -- Async read
        check(resp.reg_rd_data = test_reg, "Direct reg write/read");

        -- Write to register 7
        test_reg := x"FEDCBA98_76543210_ABCD";
        cmd.reg_wr_en <= '1';
        cmd.reg_wr_idx <= "111";
        cmd.reg_wr_data <= test_reg;
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        cmd.reg_rd_idx <= "111";
        wait for 1 ns;
        check(resp.reg_rd_data = test_reg, "Direct reg 7 write/read");

        -----------------------------------------------------------------
        -- Test 4: ST(0) and ST(1) Outputs
        -----------------------------------------------------------------
        report "Test 4: ST(0) and ST(1) Outputs";
        -- Reset state
        cmd <= FPU_CMD_RESET;
        cmd.init <= '1';
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        -- Write known values to registers 0-2
        cmd.reg_wr_en <= '1';
        cmd.reg_wr_idx <= "000";
        cmd.reg_wr_data <= x"00000000_00000000_0000";
        wait for CLK_PERIOD;
        cmd.reg_wr_idx <= "001";
        cmd.reg_wr_data <= x"11111111_11111111_1111";
        wait for CLK_PERIOD;
        cmd.reg_wr_idx <= "010";
        cmd.reg_wr_data <= x"22222222_22222222_2222";
        wait for CLK_PERIOD;
        cmd.reg_wr_en <= '0';
        wait for CLK_PERIOD;

        -- With TOP=0, ST(0)=reg[0], ST(1)=reg[1]
        wait for 1 ns;
        check(resp.st0_data = x"00000000_00000000_0000", "ST(0) = reg[0]");
        check(resp.st1_data = x"11111111_11111111_1111", "ST(1) = reg[1]");

        -- Change TOP to 7, now ST(0)=reg[7], ST(1)=reg[0]
        cmd <= FPU_CMD_RESET;
        cmd.top_wr_en <= '1';
        cmd.top_wr_data <= "111";
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        wait for 1 ns;
        -- ST(1) = reg[(7+1) mod 8] = reg[0]
        check(resp.st1_data = x"00000000_00000000_0000", "ST(1) with TOP=7 = reg[0]");

        -----------------------------------------------------------------
        -- Test 5: Control Word Write
        -----------------------------------------------------------------
        report "Test 5: Control Word Write";
        cmd <= FPU_CMD_RESET;
        cmd.cw_wr_en <= '1';
        cmd.cw_wr_data <= x"027F";  -- Different precision control
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;
        check(resp.cw = x"027F", "CW write");

        -----------------------------------------------------------------
        -- Test 6: Status Word Write
        -----------------------------------------------------------------
        report "Test 6: Status Word Write";
        cmd <= FPU_CMD_RESET;
        cmd.sw_wr_en <= '1';
        cmd.sw_wr_data <= x"3801";  -- TOP=7, IE flag set
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;
        check(resp.sw = x"3801", "SW write");

        -----------------------------------------------------------------
        -- Test 7: FPU Error Detection
        -----------------------------------------------------------------
        report "Test 7: FPU Error Detection";
        -- Reset
        cmd <= FPU_CMD_RESET;
        cmd.init <= '1';
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        -- No error initially (all exceptions masked)
        check(resp.error = '0', "No error after reset");

        -- Set IE exception flag
        cmd.sw_wr_en <= '1';
        cmd.sw_wr_data <= x"0001";  -- IE flag
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        -- Still no error (IM mask is set in default CW)
        check(resp.error = '0', "No error with IE masked");

        -- Unmask IE
        cmd.cw_wr_en <= '1';
        cmd.cw_wr_data <= x"037E";  -- IM cleared
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        -- Now should have error
        check(resp.error = '1', "Error with IE unmasked");

        -----------------------------------------------------------------
        -- Test 8: FPU Accessed Signal
        -----------------------------------------------------------------
        report "Test 8: FPU Accessed Signal";
        -- Reset to clear accessed
        cmd <= FPU_CMD_RESET;
        cmd.init <= '1';
        wait for CLK_PERIOD;
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;

        -- Check accessed flag behavior
        check(resp.accessed = '0', "Not accessed after idle");

        -- Write to register should set accessed
        cmd.reg_wr_en <= '1';
        cmd.reg_wr_idx <= "000";
        cmd.reg_wr_data <= x"00000000_00000000_0000";
        wait for CLK_PERIOD;
        check(resp.accessed = '1', "Accessed when writing");
        cmd <= FPU_CMD_RESET;
        wait for CLK_PERIOD;
        check(resp.accessed = '0', "Not accessed after clear");

        -----------------------------------------------------------------
        -- All Tests Passed
        -----------------------------------------------------------------
        report "=== ALL FPU TESTS PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;
