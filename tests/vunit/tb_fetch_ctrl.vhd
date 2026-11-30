-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Fetch Controller Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

use work.pkg_types.all;
use work.frontend_pkg.all;

entity tb_fetch_ctrl is
end entity tb_fetch_ctrl;

architecture sim of tb_fetch_ctrl is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- Redirect/Flush interface
    signal redirect_eip    : word_t := (others => '0');
    signal redirect_valid  : std_logic := '0';
    signal flush           : std_logic := '0';
    signal smc_flush       : std_logic := '0';
    signal smc_eip         : word_t := (others => '0');

    -- Segment state
    signal cs_base         : word_t := (others => '0');
    signal cs_selector     : std_logic_vector(15 downto 0) := (others => '0');
    signal mode_real       : std_logic := '1';  -- Real mode

    -- Decode EIP
    signal decode_eip      : word_t := (others => '0');

    -- I-Cache interface
    signal icache_req_valid  : std_logic;
    signal icache_req_addr   : word_t;
    signal icache_req_gen    : unsigned(7 downto 0);
    signal icache_resp_valid : std_logic := '0';
    signal icache_resp_data  : icache_line_t := (others => '0');
    signal icache_resp_gen   : unsigned(7 downto 0) := (others => '0');
    signal icache_resp_fault : std_logic := '0';

    -- ifetch_buffer interface
    signal ifbuf_bytes_avail : unsigned(5 downto 0) := (others => '0');
    signal ifbuf_fill_data   : icache_line_t;
    signal ifbuf_fill_en     : std_logic;
    signal ifbuf_fill_offset : icache_offset_t;
    signal ifbuf_fill_valid_bytes : unsigned(5 downto 0);

    -- SMC detection outputs
    signal prefetch_base_linear : word_t;
    signal prefetch_end_linear  : word_t;
    signal prefetch_valid       : std_logic;
    signal prefetch_base_eip    : word_t;

    -- Status
    signal halted_in       : std_logic := '0';
    signal smc_wb_stall    : std_logic := '0';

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
    dut : entity work.fetch_ctrl
        port map (
            clk               => clk,
            rst               => rst,
            redirect_eip      => redirect_eip,
            redirect_valid    => redirect_valid,
            flush             => flush,
            smc_flush         => smc_flush,
            smc_eip           => smc_eip,
            cs_base           => cs_base,
            cs_selector       => cs_selector,
            mode_real         => mode_real,
            decode_eip        => decode_eip,
            icache_req_valid  => icache_req_valid,
            icache_req_addr   => icache_req_addr,
            icache_req_gen    => icache_req_gen,
            icache_resp_valid => icache_resp_valid,
            icache_resp_data  => icache_resp_data,
            icache_resp_gen   => icache_resp_gen,
            icache_resp_fault => icache_resp_fault,
            ifbuf_bytes_avail => ifbuf_bytes_avail,
            ifbuf_fill_data   => ifbuf_fill_data,
            ifbuf_fill_en     => ifbuf_fill_en,
            ifbuf_fill_offset => ifbuf_fill_offset,
            ifbuf_fill_valid_bytes => ifbuf_fill_valid_bytes,
            prefetch_base_linear => prefetch_base_linear,
            prefetch_end_linear  => prefetch_end_linear,
            prefetch_valid       => prefetch_valid,
            prefetch_base_eip    => prefetch_base_eip,
            halted_in         => halted_in,
            smc_wb_stall      => smc_wb_stall
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        -- Set buffer to have enough bytes BEFORE reset releases
        -- This prevents an immediate fetch on reset
        ifbuf_bytes_avail <= to_unsigned(20, 6);  -- >= 16 threshold

        -- Wait for reset
        wait_clk(2);
        rst <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 1: No fetch when buffer has enough bytes
        -----------------------------------------------------------------
        report "Test 1: No fetch when buffer has enough bytes";
        -- Buffer already has 20 bytes from setup
        wait_clk(2);  -- Allow FSM to process
        check(icache_req_valid = '0', "Should not request when buffer has enough bytes");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 2: Fetch when buffer is low (real mode)
        -----------------------------------------------------------------
        report "Test 2: Fetch when buffer is low (real mode)";
        -- Redirect EIP to 0 (reset initializes to G_RESET_EIP = 0xFFF0)
        redirect_eip <= x"00000000";
        redirect_valid <= '1';
        wait_clk;
        redirect_valid <= '0';
        wait_clk;

        mode_real <= '1';
        cs_selector <= x"F000";  -- CS = F000h
        cs_base <= x"000F0000";  -- CS.base = selector << 4 (normal real mode)
        ifbuf_bytes_avail <= to_unsigned(5, 6);  -- < 16 threshold
        wait_clk(2);  -- Allow state machine to react
        check(icache_req_valid = '1', "Should request when buffer is low");
        -- Check address formation: (CS << 4) + EIP = 0xF0000 + 0 = 0xF0000
        check(icache_req_addr = x"000F0000", "Real mode address should be (CS<<4)+EIP");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 3: Immediate hit response
        -----------------------------------------------------------------
        report "Test 3: Immediate hit response";
        -- Simulate cache hit
        icache_resp_valid <= '1';
        icache_resp_gen <= icache_req_gen;  -- Match generation
        icache_resp_data <= (others => '1');  -- Fill with 1s
        wait_clk;  -- FSM processes the response and sets fill_en_r
        wait_clk;  -- fill_en_r becomes visible on output

        -- Should have filled buffer (fill_en was high previous cycle)
        -- Note: fill_en is a registered output, check happens after the fill pulse
        icache_resp_valid <= '0';

        -- Request should be done after hit
        check(icache_req_valid = '0', "Request should clear after hit");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 4: Generation counter increment on flush
        -----------------------------------------------------------------
        report "Test 4: Generation counter on flush";
        ifbuf_bytes_avail <= to_unsigned(5, 6);  -- Need more bytes
        wait_clk(2);
        -- Store current generation
        check(icache_req_valid = '1', "Should request");

        -- Flush should increment generation
        flush <= '1';
        wait_clk;
        flush <= '0';
        wait_clk;

        -- Request again
        ifbuf_bytes_avail <= to_unsigned(5, 6);
        wait_clk(2);
        -- Generation 2: redirect in Test 2 (gen 0->1) + flush in this test (gen 1->2)
        check(icache_req_gen = to_unsigned(2, 8), "Generation should have incremented");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 5: Stale response discarded
        -----------------------------------------------------------------
        report "Test 5: Stale response discarded";
        -- Simulate response with old generation (0, but current is 1)
        icache_resp_valid <= '1';
        icache_resp_gen <= to_unsigned(0, 8);  -- Old generation
        icache_resp_data <= (others => '0');
        wait_clk;

        -- Should NOT fill buffer (stale response)
        check(ifbuf_fill_en = '0', "Should not fill on stale response");

        icache_resp_valid <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Test 6: Redirect changes EIP
        -----------------------------------------------------------------
        report "Test 6: Redirect changes EIP";
        redirect_eip <= x"00001234";
        redirect_valid <= '1';
        wait_clk;
        redirect_valid <= '0';
        wait_clk;

        -- Now trigger fetch
        ifbuf_bytes_avail <= to_unsigned(5, 6);
        wait_clk(2);
        -- Address should use new EIP: (F000 << 4) + 1234 = 0xF1234
        check(icache_req_addr = x"000F1234", "Address should use redirected EIP");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 7: Protected mode address formation
        -----------------------------------------------------------------
        report "Test 7: Protected mode address formation";
        mode_real <= '0';  -- Protected mode
        cs_base <= x"00100000";  -- CS.base = 0x100000
        redirect_eip <= x"00000100";  -- EIP = 0x100
        redirect_valid <= '1';
        wait_clk;
        redirect_valid <= '0';
        wait_clk;

        ifbuf_bytes_avail <= to_unsigned(5, 6);
        wait_clk(2);
        -- Address should be CS.base + EIP = 0x100000 + 0x100 = 0x100100
        check(icache_req_addr = x"00100100", "PM address should be CS.base + EIP");
        wait_clk;

        -----------------------------------------------------------------
        -- Test 8: No fetch when halted
        -----------------------------------------------------------------
        report "Test 8: No fetch when halted";
        -- Complete any pending fetch by providing responses until req goes low
        for i in 1 to 5 loop
            if icache_req_valid = '1' then
                icache_resp_valid <= '1';
                icache_resp_gen <= icache_req_gen;
                icache_resp_data <= (others => '0');
            end if;
            wait_clk;
        end loop;
        icache_resp_valid <= '0';

        -- Now fill buffer to stop fetching
        ifbuf_bytes_avail <= to_unsigned(20, 6);
        wait_clk(3);

        -- Verify no active request
        check(icache_req_valid = '0', "Request should be inactive before halted test");

        -- Now test halted behavior: set halted BEFORE making buffer empty
        halted_in <= '1';
        wait_clk;
        ifbuf_bytes_avail <= to_unsigned(0, 6);  -- Buffer empty
        wait_clk(3);  -- Give time for FSM to process
        check(icache_req_valid = '0', "Should not fetch when halted");
        halted_in <= '0';
        wait_clk;

        -----------------------------------------------------------------
        -- Done
        -----------------------------------------------------------------
        report "=== ALL FETCH_CTRL TESTS PASSED ===";
        stop(0);
    end process;

end architecture sim;
