-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 D-Cache Controller Testbench
-- VHDL-2008
--
-- Tests dcache_ctrl with emphasis on store-to-load forwarding.
-- Regression test for: uncached reads must also check write buffer.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

use work.pkg_types.all;
use work.cache_pkg.all;

entity tb_dcache_ctrl is
end entity tb_dcache_ctrl;

architecture sim of tb_dcache_ctrl is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- Executor interface
    signal exec_req        : dcache_req_t := DCACHE_REQ_IDLE;
    signal exec_resp       : dcache_resp_t;
    signal exec_ready      : std_logic;
    signal exec_uncached   : std_logic := '0';
    signal exec_lock       : std_logic := '0';

    -- D-Cache interface (mocked)
    signal dc_lookup_cmd   : dc_lookup_cmd_t;
    signal dc_lookup_resp  : dc_lookup_resp_t := (hit => '0', way => '0', data => (others => '0'));
    signal dc_refill_cmd   : dc_refill_cmd_t;
    signal dc_refill_ready : std_logic := '1';
    signal dc_lru_update   : std_logic;
    signal dc_lru_way      : std_logic;
    signal dc_victim_way   : std_logic := '0';
    signal dc_inv_req      : std_logic;
    signal dc_inv_addr     : word_t;
    signal dc_store_cmd    : dc_store_cmd_t;
    signal dc_store_hit    : std_logic := '0';

    -- Write buffer interface (mocked)
    signal wb_wr_cmd       : wb_wr_cmd_t;
    signal wb_wr_ready     : std_logic := '1';
    signal wb_fwd_addr     : word_t;
    signal wb_fwd_resp     : wb_fwd_resp_t := (hit => '0', data => (others => '0'), strb => "0000");
    signal wb_drain_complete : std_logic := '1';  -- Default: WB empty

    -- Memory interface (mocked)
    signal mem_rd_cmd      : mem_rd_cmd_t;
    signal mem_rd_resp     : mem_rd_resp_t := (ack => '0', data => (others => '0'), valid => '0', last => '0');

    -- Uncached memory interface (mocked)
    signal uc_wr_cmd       : uc_wr_cmd_t;
    signal uc_wr_resp      : uc_wr_resp_t := (ack => '0', done => '0');
    signal uc_rd_cmd       : uc_rd_cmd_t;
    signal uc_rd_resp      : uc_rd_resp_t := (ack => '0', data => (others => '0'), valid => '0');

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
    dut : entity work.dcache_ctrl
        port map (
            clk               => clk,
            rst               => rst,
            exec_req          => exec_req,
            exec_resp         => exec_resp,
            exec_ready        => exec_ready,
            exec_uncached     => exec_uncached,
            exec_lock         => exec_lock,
            -- Snoop interface (tie off for single-core test)
            snoop_req         => '0',
            snoop_addr        => (others => '0'),
            snoop_inv         => '0',
            snoop_ack         => open,
            dc_lookup_cmd     => dc_lookup_cmd,
            dc_lookup_resp    => dc_lookup_resp,
            dc_refill_cmd     => dc_refill_cmd,
            dc_refill_ready   => dc_refill_ready,
            dc_lru_update     => dc_lru_update,
            dc_lru_way        => dc_lru_way,
            dc_victim_way     => dc_victim_way,
            dc_inv_req        => dc_inv_req,
            dc_inv_addr       => dc_inv_addr,
            dc_store_cmd      => dc_store_cmd,
            dc_store_hit      => dc_store_hit,
            wb_wr_cmd         => wb_wr_cmd,
            wb_wr_ready       => wb_wr_ready,
            wb_fwd_addr       => wb_fwd_addr,
            wb_fwd_resp       => wb_fwd_resp,
            wb_drain_complete => wb_drain_complete,
            mem_rd_cmd        => mem_rd_cmd,
            mem_rd_resp       => mem_rd_resp,
            uc_wr_cmd         => uc_wr_cmd,
            uc_wr_resp        => uc_wr_resp,
            uc_rd_cmd         => uc_rd_cmd,
            uc_rd_resp        => uc_rd_resp
        );

    ---------------------------------------------------------------------------
    -- Write Buffer Forwarding Mock
    -- Simulates a pending store in the write buffer
    -- Match on word-aligned address (bits 31:2)
    ---------------------------------------------------------------------------
    wb_fwd_proc : process(wb_fwd_addr)
    begin
        -- Default: no hit
        wb_fwd_resp.hit <= '0';
        wb_fwd_resp.data <= (others => '0');
        wb_fwd_resp.strb <= "0000";

        -- Address 0x1000: pending store of 0xDEADBEEF (full word)
        -- Word address = 0x1000 >> 2 = 0x400
        if wb_fwd_addr(31 downto 2) = "00" & x"0000400" then
            wb_fwd_resp.hit <= '1';
            wb_fwd_resp.data <= x"DEADBEEF";
            wb_fwd_resp.strb <= "1111";
        end if;

        -- Address 0x2000: pending store of partial bytes (0xXXXX1234)
        -- Word address = 0x2000 >> 2 = 0x800
        if wb_fwd_addr(31 downto 2) = "00" & x"0000800" then
            wb_fwd_resp.hit <= '1';
            wb_fwd_resp.data <= x"00001234";
            wb_fwd_resp.strb <= "0011";  -- Only low 2 bytes valid
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        -- Wait for reset
        wait_clk(2);
        rst <= '0';
        wait_clk;

        -- Verify ready
        check(exec_ready = '1', "Controller should be ready after reset");

        -----------------------------------------------------------------
        -- Test 1: Uncached read with write buffer forwarding (full word)
        -- This is the regression case: uncached reads must check WB
        -----------------------------------------------------------------
        report "Test 1: Uncached read with WB forwarding (full word)";

        -- Issue uncached read to address 0x1000 (WB has pending store)
        exec_uncached <= '1';
        exec_req.valid <= '1';
        exec_req.addr <= x"00001000";
        exec_req.is_write <= '0';
        exec_req.wdata <= (others => '0');
        exec_req.wstrb <= "0000";
        wait_clk;
        exec_req.valid <= '0';

        -- Wait for uncached read request
        wait until uc_rd_cmd.req = '1' for 100 ns;
        check(uc_rd_cmd.req = '1', "Should issue uncached read request");

        -- Wait another cycle to ensure we're in ST_UC_READ_WAIT
        wait_clk;

        -- Acknowledge and provide memory data simultaneously
        -- Memory returns 0 (store hasn't drained yet)
        uc_rd_resp.ack <= '1';
        uc_rd_resp.data <= x"00000000";
        uc_rd_resp.valid <= '1';
        wait_clk;  -- Let the state machine see the signals

        -- Response should be ready now
        check(exec_resp.ready = '1', "Response should be ready");
        check(exec_resp.rdata = x"DEADBEEF", "Should forward WB data (0xDEADBEEF)");

        uc_rd_resp.ack <= '0';
        uc_rd_resp.valid <= '0';
        exec_uncached <= '0';

        -- Wait for controller to return to idle
        wait until exec_ready = '1' for 100 ns;
        check(exec_ready = '1', "Controller should return to idle after test 1");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 2: Uncached read with partial WB forwarding (byte merge)
        -----------------------------------------------------------------
        report "Test 2: Uncached read with partial WB forwarding";

        -- Issue uncached read to address 0x2000 (WB has partial store)
        exec_uncached <= '1';
        exec_req.valid <= '1';
        exec_req.addr <= x"00002000";
        exec_req.is_write <= '0';

        wait_clk;
        exec_req.valid <= '0';

        -- Wait for uncached read request
        wait until uc_rd_cmd.req = '1' for 100 ns;
        check(uc_rd_cmd.req = '1', "Should issue uncached read request");

        -- Wait another cycle to ensure we're in ST_UC_READ_WAIT
        wait_clk;

        -- Memory returns full word with different high bytes
        uc_rd_resp.ack <= '1';
        uc_rd_resp.data <= x"ABCD0000";
        uc_rd_resp.valid <= '1';
        wait_clk;  -- Let the state machine see the signals

        -- Response should be ready now
        check(exec_resp.ready = '1', "Response should be ready");
        check(exec_resp.rdata = x"ABCD1234",
              "Should merge WB (0xXXXX1234) with memory (0xABCD0000)");

        uc_rd_resp.ack <= '0';
        uc_rd_resp.valid <= '0';
        wait_clk;

        exec_uncached <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 3: Uncached read with no WB hit (direct memory)
        -----------------------------------------------------------------
        report "Test 3: Uncached read with no WB hit";

        -- Issue uncached read to address with no pending store
        exec_uncached <= '1';
        exec_req.valid <= '1';
        exec_req.addr <= x"00003000";
        exec_req.is_write <= '0';
        wait_clk;
        exec_req.valid <= '0';

        wait until uc_rd_cmd.req = '1' for 100 ns;
        check(uc_rd_cmd.req = '1', "Should issue uncached read request");

        -- Wait another cycle to ensure we're in ST_UC_READ_WAIT
        wait_clk;

        -- Memory returns data directly
        uc_rd_resp.ack <= '1';
        uc_rd_resp.data <= x"CAFEBABE";
        uc_rd_resp.valid <= '1';
        wait_clk;  -- Let the state machine see the signals

        -- Response should be ready now
        check(exec_resp.ready = '1', "Response should be ready");
        check(exec_resp.rdata = x"CAFEBABE",
              "Should return memory data directly (no WB hit)");

        uc_rd_resp.ack <= '0';
        uc_rd_resp.valid <= '0';
        wait_clk;

        exec_uncached <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 4: Cached read with WB full word hit (bypass cache miss)
        -----------------------------------------------------------------
        report "Test 4: Cached read with WB full word hit";

        -- Issue cached read to address 0x1000 (WB has full word)
        exec_uncached <= '0';
        exec_req.valid <= '1';
        exec_req.addr <= x"00001000";
        exec_req.is_write <= '0';
        wait_clk;
        exec_req.valid <= '0';

        -- Wait for response (goes through ST_LOOKUP, ST_FORWARD_CHECK, ST_HIT)
        -- Since WB has full word (strb=1111), should return HIT without refill
        wait until exec_resp.ready = '1' for 200 ns;
        check(exec_resp.ready = '1', "Should return from WB hit");
        check(exec_resp.rdata = x"DEADBEEF",
              "Should forward full word from WB");

        wait_clk;

        -----------------------------------------------------------------
        -- All Tests Passed
        -----------------------------------------------------------------
        report "=== ALL DCACHE_CTRL STORE-TO-LOAD FORWARDING TESTS PASSED ===" severity note;
        finish;
    end process;

end architecture sim;
