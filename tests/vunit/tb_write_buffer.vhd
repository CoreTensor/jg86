-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Write Buffer Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

use work.pkg_types.all;
use work.cache_pkg.all;

entity tb_write_buffer is
end entity tb_write_buffer;

architecture sim of tb_write_buffer is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- Write request interface
    signal wr_cmd          : wb_wr_cmd_t := (req => '0', addr => (others => '0'),
                                              data => (others => '0'), strb => "0000");
    signal wr_resp         : wb_wr_resp_t;

    -- Forwarding interface
    signal fwd_addr        : word_t := (others => '0');
    signal fwd_resp        : wb_fwd_resp_t;

    -- Drain control
    signal drain_req       : std_logic := '0';
    signal drain_complete  : std_logic;

    -- Memory write interface
    signal mem_wr_cmd      : wb_mem_cmd_t;
    signal mem_wr_resp     : wb_mem_resp_t := (ack => '0', done => '0');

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

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.write_buffer
        port map (
            clk             => clk,
            rst             => rst,
            wr_cmd          => wr_cmd,
            wr_resp         => wr_resp,
            fwd_addr        => fwd_addr,
            fwd_resp        => fwd_resp,
            drain_req       => drain_req,
            drain_complete  => drain_complete,
            mem_wr_cmd      => mem_wr_cmd,
            mem_wr_resp     => mem_wr_resp
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        -- Wait for reset
        wait_clk(2);
        rst <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 1: Empty buffer reports ready and drain complete
        -----------------------------------------------------------------
        report "Test 1: Empty buffer state";
        check(wr_resp.ready = '1', "Empty buffer should be ready");
        check(drain_complete = '1', "Empty buffer should report drain complete");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 2: Write single entry
        -----------------------------------------------------------------
        report "Test 2: Write single entry";
        wr_cmd.req  <= '1';
        wr_cmd.addr <= x"00001000";
        wr_cmd.data <= x"DEADBEEF";
        wr_cmd.strb <= "1111";
        wait_clk;
        wr_cmd.req <= '0';
        wait_clk;

        -- Check not empty
        check(drain_complete = '0', "Buffer should not be empty after write");
        check(wr_resp.ready = '1', "Should still be ready (3 slots left)");

        -----------------------------------------------------------------
        -- Test 3: Store-to-load forwarding
        -----------------------------------------------------------------
        report "Test 3: Store-to-load forwarding";
        fwd_addr <= x"00001000";
        wait for 1 ns;
        check(fwd_resp.hit = '1', "Should forward from pending write");
        check(fwd_resp.data = x"DEADBEEF", "Forwarded data should match");
        check(fwd_resp.strb = "1111", "Forwarded strobe should match");

        -- Check non-matching address doesn't forward
        fwd_addr <= x"00002000";
        wait for 1 ns;
        check(fwd_resp.hit = '0', "Should not forward different address");

        -----------------------------------------------------------------
        -- Test 4: Fill buffer
        -----------------------------------------------------------------
        report "Test 4: Fill buffer with 3 more entries";
        -- Entry 2
        wr_cmd.req  <= '1';
        wr_cmd.addr <= x"00002000";
        wr_cmd.data <= x"11111111";
        wr_cmd.strb <= "1111";
        wait_clk;
        -- Entry 3
        wr_cmd.addr <= x"00003000";
        wr_cmd.data <= x"22222222";
        wait_clk;
        -- Entry 4
        wr_cmd.addr <= x"00004000";
        wr_cmd.data <= x"33333333";
        wait_clk;
        wr_cmd.req <= '0';
        wait_clk;

        -- Buffer should be full now
        check(wr_resp.ready = '0', "Buffer should be full (4 entries)");

        -----------------------------------------------------------------
        -- Test 5: Drain buffer
        -----------------------------------------------------------------
        report "Test 5: Drain buffer";
        drain_req <= '1';
        wait_clk;

        -- Debug: check if mem_wr_cmd.req goes high after one more cycle
        report "DEBUG: Checking mem_wr_cmd.req after drain_req...";
        wait_clk;
        report "DEBUG: mem_wr_cmd.req = " & std_logic'image(mem_wr_cmd.req);
        report "DEBUG: drain_complete = " & std_logic'image(drain_complete);

        -- Simulate memory accepting writes
        for i in 0 to 3 loop
            -- Wait for write request (with timeout)
            for j in 0 to 100 loop
                if mem_wr_cmd.req = '1' then
                    exit;
                end if;
                wait_clk;
                if j = 100 then
                    report "TIMEOUT waiting for mem_wr_cmd.req" severity failure;
                end if;
            end loop;

            -- Acknowledge and complete
            mem_wr_resp.ack <= '1';
            wait_clk;
            mem_wr_resp.ack <= '0';
            mem_wr_resp.done <= '1';
            wait_clk;
            mem_wr_resp.done <= '0';
            wait_clk;
        end loop;

        drain_req <= '0';
        wait_clk;

        -- Buffer should be empty
        check(drain_complete = '1', "Buffer should be empty after drain");
        check(wr_resp.ready = '1', "Buffer should be ready after drain");

        -----------------------------------------------------------------
        -- Test 6: Byte coalescing
        -- Tests two scenarios:
        -- 6a: Back-to-back writes before drain starts -> should coalesce
        -- 6b: Write while head is actively draining -> should NOT coalesce
        -----------------------------------------------------------------
        report "Test 6: Byte coalescing";
        -- First, complete any pending drain
        if mem_wr_cmd.req = '1' then
            mem_wr_resp.ack <= '1';
            wait_clk;
            mem_wr_resp.ack <= '0';
            mem_wr_resp.done <= '1';
            wait_clk;
            mem_wr_resp.done <= '0';
            wait_clk;
        end if;

        -----------------------------------------------------------------
        -- Test 6a: Back-to-back writes before drain starts
        -- State transition: WB_IDLE -> (first write) -> still WB_IDLE on
        -- next cycle until state machine sees non-empty. Second write
        -- arrives before state transitions, so coalescing is allowed.
        -----------------------------------------------------------------
        report "Test 6a: Coalescing when not yet draining";
        wr_cmd.req  <= '1';
        wr_cmd.addr <= x"00005000";
        wr_cmd.data <= x"000000AA";
        wr_cmd.strb <= "0001";
        wait_clk;
        -- First write accepted, state will transition to WB_WRITE NEXT cycle
        -- On THIS cycle, state is still WB_IDLE so coalescing is allowed
        wr_cmd.addr <= x"00005000";
        wr_cmd.data <= x"BB000000";
        wr_cmd.strb <= "1000";
        wait_clk;
        wr_cmd.req <= '0';
        wait_clk;

        -- Bytes should be coalesced into one entry
        fwd_addr <= x"00005000";
        wait for 1 ns;
        check(fwd_resp.hit = '1', "Should hit coalesced entry");
        check(fwd_resp.strb = "1001", "Should see coalesced strobe (both bytes)");
        check(fwd_resp.data(31 downto 24) = x"BB", "High byte should be BB");
        check(fwd_resp.data(7 downto 0) = x"AA", "Low byte should be AA");

        -- Drain the coalesced entry
        if mem_wr_cmd.req /= '1' then
            wait until mem_wr_cmd.req = '1';
        end if;
        check(mem_wr_cmd.strb = "1001", "Drained entry should have coalesced strobe");
        mem_wr_resp.ack <= '1';
        wait_clk;
        mem_wr_resp.ack <= '0';
        mem_wr_resp.done <= '1';
        wait_clk;
        mem_wr_resp.done <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 6b: Write while head is actively draining (in WB_WRITE)
        -- This tests the fix: don't coalesce with entry being drained.
        -----------------------------------------------------------------
        report "Test 6b: No coalescing when head is draining";
        -- First write
        wr_cmd.req  <= '1';
        wr_cmd.addr <= x"00006000";
        wr_cmd.data <= x"000000CC";
        wr_cmd.strb <= "0001";
        wait_clk;
        wr_cmd.req <= '0';
        -- Wait for state to transition to WB_WRITE (drain starts)
        wait_clk;
        wait_clk;
        -- Now state should be WB_WRITE and mem_wr_cmd.req should be high
        check(mem_wr_cmd.req = '1', "Should be draining head entry");

        -- While draining, write to same address - should NOT coalesce
        wr_cmd.req  <= '1';
        wr_cmd.addr <= x"00006000";
        wr_cmd.data <= x"DD000000";
        wr_cmd.strb <= "1000";
        wait_clk;
        wr_cmd.req <= '0';
        wait_clk;

        -- Two separate entries should exist
        fwd_addr <= x"00006000";
        wait for 1 ns;
        check(fwd_resp.hit = '1', "Should hit entry");
        check(fwd_resp.strb = "1001", "Should see merged strobe from both entries");
        check(fwd_resp.data(31 downto 24) = x"DD", "High byte should be DD");
        check(fwd_resp.data(7 downto 0) = x"CC", "Low byte should be CC");

        -- Complete draining first entry
        mem_wr_resp.ack <= '1';
        wait_clk;
        mem_wr_resp.ack <= '0';
        mem_wr_resp.done <= '1';
        wait_clk;
        mem_wr_resp.done <= '0';
        -- Now drain second entry
        if mem_wr_cmd.req /= '1' then
            wait until mem_wr_cmd.req = '1';
        end if;
        check(mem_wr_cmd.strb = "1000", "Second entry should have high byte strobe");
        mem_wr_resp.ack <= '1';
        wait_clk;
        mem_wr_resp.ack <= '0';
        mem_wr_resp.done <= '1';
        wait_clk;
        mem_wr_resp.done <= '0';
        wait_clk(2);

        -----------------------------------------------------------------
        -- All Tests Passed
        -----------------------------------------------------------------
        report "=== ALL WRITE BUFFER TESTS PASSED ===" severity note;
        finish;
    end process;

end architecture sim;
