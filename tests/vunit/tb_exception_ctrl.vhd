-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Exception Controller Test Bench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_exception_ctrl is
end entity tb_exception_ctrl;

architecture sim of tb_exception_ctrl is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Exception inputs
    signal db_error      : std_logic := '0';
    signal of_error      : std_logic := '0';
    signal br_error      : std_logic := '0';
    signal ud_error      : std_logic := '0';
    signal nm_error      : std_logic := '0';
    signal df_error      : std_logic := '0';
    signal mf_error      : std_logic := '0';
    signal ts_error      : std_logic := '0';
    signal ts_error_code : word_t := (others => '0');
    signal np_error      : std_logic := '0';
    signal np_error_code : word_t := (others => '0');
    signal ss_error      : std_logic := '0';
    signal ss_error_code : word_t := (others => '0');
    signal gp_error      : std_logic := '0';
    signal gp_error_code : word_t := (others => '0');
    signal pf_error      : std_logic := '0';
    signal pf_error_code : word_t := (others => '0');
    signal pf_fault_addr : word_t := (others => '0');

    -- Control
    signal exc_clear : std_logic := '0';
    signal iret_done : std_logic := '0';

    -- Outputs
    signal exc_info     : exception_info_t;
    signal exc_pending  : std_logic;
    signal exc_handling : std_logic;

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
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT
    ---------------------------------------------------------------------------
    dut : entity work.exception_ctrl
        port map (
            clk           => clk,
            rst           => rst,
            db_error      => db_error,
            of_error      => of_error,
            br_error      => br_error,
            ud_error      => ud_error,
            nm_error      => nm_error,
            df_error      => df_error,
            mf_error      => mf_error,
            ts_error      => ts_error,
            ts_error_code => ts_error_code,
            np_error      => np_error,
            np_error_code => np_error_code,
            ss_error      => ss_error,
            ss_error_code => ss_error_code,
            gp_error      => gp_error,
            gp_error_code => gp_error_code,
            pf_error      => pf_error,
            pf_error_code => pf_error_code,
            pf_fault_addr => pf_fault_addr,
            exc_clear     => exc_clear,
            iret_done     => iret_done,
            exc_info      => exc_info,
            exc_pending   => exc_pending,
            exc_handling  => exc_handling
        );

    ---------------------------------------------------------------------------
    -- Test Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test: Reset clears exception
        -----------------------------------------------------------------
        report "Test: Reset clears exception";
        rst <= '1';
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;
        check(exc_pending = '0', "No exception pending after reset");
        check(exc_info.valid = '0', "exc_info.valid should be 0");

        -----------------------------------------------------------------
        -- Test: BOUND Range Exceeded (#BR)
        -----------------------------------------------------------------
        report "Test: BOUND Range Exceeded (#BR)";
        br_error <= '1';
        wait for CLK_PERIOD;
        br_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#BR should be pending");
        check(exc_info.valid = '1', "exc_info.valid should be 1");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_BR, 8)),
              "#BR vector should be 5");
        check(exc_info.has_error = '0', "#BR has no error code");

        -- Clear and simulate IRET
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;
        check(exc_pending = '0', "No exception pending after clear");

        -----------------------------------------------------------------
        -- Test: Invalid Opcode (#UD)
        -----------------------------------------------------------------
        report "Test: Invalid Opcode (#UD)";
        ud_error <= '1';
        wait for CLK_PERIOD;
        ud_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#UD should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_UD, 8)),
              "#UD vector should be 6");
        check(exc_info.has_error = '0', "#UD has no error code");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: General Protection (#GP) with error code
        -----------------------------------------------------------------
        report "Test: General Protection (#GP)";
        gp_error <= '1';
        gp_error_code <= x"00000010";  -- Selector
        wait for CLK_PERIOD;
        gp_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#GP should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_GP, 8)),
              "#GP vector should be 13");
        check(exc_info.has_error = '1', "#GP has error code");
        check(exc_info.error_code = x"00000010", "#GP error code should match");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Page Fault (#PF) with error code and fault address
        -----------------------------------------------------------------
        report "Test: Page Fault (#PF)";
        pf_error <= '1';
        pf_error_code <= x"00000007";  -- U/S, W/R, P bits
        pf_fault_addr <= x"DEADBEEF";
        wait for CLK_PERIOD;
        pf_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#PF should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_PF, 8)),
              "#PF vector should be 14");
        check(exc_info.has_error = '1', "#PF has error code");
        check(exc_info.error_code = x"00000007", "#PF error code should match");
        check(exc_info.fault_addr = x"DEADBEEF", "#PF fault addr should match");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Priority - #PF > #GP
        -----------------------------------------------------------------
        report "Test: Priority - #PF over #GP";
        gp_error <= '1';
        gp_error_code <= x"00000008";
        pf_error <= '1';
        pf_error_code <= x"00000002";
        pf_fault_addr <= x"12345678";
        wait for CLK_PERIOD;
        gp_error <= '0';
        pf_error <= '0';
        wait for CLK_PERIOD;

        -- #PF should win (higher priority)
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_PF, 8)),
              "#PF should win over #GP");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Priority - #DF is highest
        -----------------------------------------------------------------
        report "Test: Priority - #DF is highest";
        gp_error <= '1';
        pf_error <= '1';
        df_error <= '1';
        wait for CLK_PERIOD;
        gp_error <= '0';
        pf_error <= '0';
        df_error <= '0';
        wait for CLK_PERIOD;

        -- #DF should win
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_DF, 8)),
              "#DF should have highest priority");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Latch holds until cleared
        -----------------------------------------------------------------
        report "Test: Latch holds until cleared";
        -- First exception
        br_error <= '1';
        wait for CLK_PERIOD;
        br_error <= '0';
        wait for CLK_PERIOD;

        -- Second exception while first still latched
        gp_error <= '1';
        gp_error_code <= x"00000020";
        wait for CLK_PERIOD;
        gp_error <= '0';
        wait for CLK_PERIOD;

        -- Should still show #BR (first one latched)
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_BR, 8)),
              "First exception should remain latched");

        -- Clear first
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '0', "Should be clear after explicit clear");

        -----------------------------------------------------------------
        -- Test: Stack Segment Fault (#SS)
        -----------------------------------------------------------------
        report "Test: Stack Segment Fault (#SS)";
        ss_error <= '1';
        ss_error_code <= x"00000018";
        wait for CLK_PERIOD;
        ss_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#SS should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_SS, 8)),
              "#SS vector should be 12");
        check(exc_info.has_error = '1', "#SS has error code");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Segment Not Present (#NP)
        -----------------------------------------------------------------
        report "Test: Segment Not Present (#NP)";
        np_error <= '1';
        np_error_code <= x"00000028";
        wait for CLK_PERIOD;
        np_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#NP should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_NP, 8)),
              "#NP vector should be 11");
        check(exc_info.has_error = '1', "#NP has error code");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Invalid TSS (#TS)
        -----------------------------------------------------------------
        report "Test: Invalid TSS (#TS)";
        ts_error <= '1';
        ts_error_code <= x"00000038";
        wait for CLK_PERIOD;
        ts_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#TS should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_TS, 8)),
              "#TS vector should be 10");
        check(exc_info.has_error = '1', "#TS has error code");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Device Not Available (#NM)
        -----------------------------------------------------------------
        report "Test: Device Not Available (#NM)";
        nm_error <= '1';
        wait for CLK_PERIOD;
        nm_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#NM should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_NM, 8)),
              "#NM vector should be 7");
        check(exc_info.has_error = '0', "#NM has no error code");

        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';  -- Simulate IRET completing
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Nested Exception -> Double Fault (#DF)
        -----------------------------------------------------------------
        report "Test: Nested Exception -> Double Fault";
        -- First, trigger a #GP exception
        gp_error <= '1';
        gp_error_code <= x"00000100";
        wait for CLK_PERIOD;
        gp_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#GP should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_GP, 8)),
              "#GP vector should be 13");

        -- Clear the exception (executor starts handling)
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        wait for CLK_PERIOD;

        -- Now we're "handling" the exception (handling_exc_r = '1')
        -- Trigger another exception while handling
        pf_error <= '1';
        pf_error_code <= x"00000003";
        pf_fault_addr <= x"BAADF00D";
        wait for CLK_PERIOD;
        pf_error <= '0';
        wait for CLK_PERIOD;

        -- Should get #DF (double fault), not the #PF
        check(exc_pending = '1', "#DF should be pending (nested exception)");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_DF, 8)),
              "Should be #DF (vector 8) due to nested exception");
        check(exc_info.has_error = '1', "#DF has error code (always 0)");
        check(exc_info.error_code = x"00000000", "#DF error code should be 0");

        -- Clear #DF and complete with IRET
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '0', "No exception pending after IRET");

        -----------------------------------------------------------------
        -- Test: Benign exception during contributory handling (no #DF)
        -----------------------------------------------------------------
        report "Test: Benign during contributory -> no #DF";
        -- Trigger #GP (contributory)
        gp_error <= '1';
        gp_error_code <= x"00000200";
        wait for CLK_PERIOD;
        gp_error <= '0';
        wait for CLK_PERIOD;

        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_GP, 8)),
              "#GP should be pending");

        -- Clear (start handling)
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        wait for CLK_PERIOD;

        -- Trigger #DB (benign) during #GP handling
        db_error <= '1';
        wait for CLK_PERIOD;
        db_error <= '0';
        wait for CLK_PERIOD;

        -- Should get #DB served normally, NOT #DF
        check(exc_pending = '1', "#DB should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_DB, 8)),
              "Benign #DB during #GP should NOT promote to #DF");

        -- Clean up
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Benign exception during #PF handling (no #DF)
        -----------------------------------------------------------------
        report "Test: Benign during #PF -> no #DF";
        -- Trigger #PF
        pf_error <= '1';
        pf_error_code <= x"00000005";
        pf_fault_addr <= x"CAFE0000";
        wait for CLK_PERIOD;
        pf_error <= '0';
        wait for CLK_PERIOD;

        -- Clear (start handling)
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        wait for CLK_PERIOD;

        -- Trigger #MF (benign) during #PF handling
        mf_error <= '1';
        wait for CLK_PERIOD;
        mf_error <= '0';
        wait for CLK_PERIOD;

        -- Should get #MF served normally
        check(exc_pending = '1', "#MF should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_MF, 8)),
              "Benign #MF during #PF should NOT promote to #DF");

        -- Clean up
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Contributory during benign handling (no #DF)
        -----------------------------------------------------------------
        report "Test: Contributory during benign -> no #DF";
        -- Trigger #UD (benign)
        ud_error <= '1';
        wait for CLK_PERIOD;
        ud_error <= '0';
        wait for CLK_PERIOD;

        -- Clear (start handling)
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        wait for CLK_PERIOD;

        -- Trigger #GP (contributory) during benign handling
        gp_error <= '1';
        gp_error_code <= x"00000300";
        wait for CLK_PERIOD;
        gp_error <= '0';
        wait for CLK_PERIOD;

        -- Should get #GP served normally, NOT #DF
        check(exc_pending = '1', "#GP should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_GP, 8)),
              "Contributory #GP during benign #UD should NOT promote to #DF");

        -- Clean up
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test: Normal handling state cleared by IRET
        -----------------------------------------------------------------
        report "Test: IRET clears handling state";
        -- Trigger exception
        ud_error <= '1';
        wait for CLK_PERIOD;
        ud_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#UD should be pending");

        -- Clear (start handling)
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        wait for CLK_PERIOD;

        -- Complete with IRET
        iret_done <= '1';
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -- Now trigger another exception - should NOT be #DF
        br_error <= '1';
        wait for CLK_PERIOD;
        br_error <= '0';
        wait for CLK_PERIOD;

        check(exc_pending = '1', "#BR should be pending");
        check(exc_info.vector = std_logic_vector(to_unsigned(EXC_BR, 8)),
              "Should be #BR (not #DF) after IRET cleared handling state");

        -- Clean up
        exc_clear <= '1';
        wait for CLK_PERIOD;
        exc_clear <= '0';
        iret_done <= '1';
        wait for CLK_PERIOD;
        iret_done <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL EXCEPTION_CTRL TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
