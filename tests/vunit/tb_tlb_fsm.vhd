-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 TLB FSM Testbench
-- VHDL-2008
--
-- Tests the tlb_fsm entity in isolation for both IS_INSTRUCTION=false (D-TLB)
-- and IS_INSTRUCTION=true (I-TLB) configurations.
--
-- The testbench directly stubs the TLB lookup and arbiter interfaces,
-- without instantiating actual TLB, arbiter, or page walker components.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.paging_pkg.all;

entity tb_tlb_fsm is
end entity tb_tlb_fsm;

architecture sim of tb_tlb_fsm is

    constant CLK_PERIOD : time := 10 ns;

    ---------------------------------------------------------------------------
    -- D-TLB FSM signals (IS_INSTRUCTION=false)
    ---------------------------------------------------------------------------
    signal clk          : std_logic := '0';
    signal rst          : std_logic := '1';

    signal d_req        : std_logic := '0';
    signal d_linear     : word_t := (others => '0');
    signal d_is_write   : std_logic := '0';
    signal d_is_user    : std_logic := '0';
    signal d_done       : std_logic;
    signal d_fault      : std_logic;
    signal d_ready      : std_logic;
    signal d_phys       : phys_addr_t;
    signal d_error      : pf_error_t;

    signal d_lookup_linear : word_t;
    signal d_tlb_hit    : std_logic := '0';
    signal d_tlb_phys   : phys_addr_t := (others => '0');
    signal d_tlb_pte    : pte_t := PTE_NOT_PRESENT;

    signal d_miss_req   : std_logic;
    signal d_miss_linear: word_t;
    signal d_miss_write : std_logic;
    signal d_miss_user  : std_logic;
    signal d_miss_ack   : std_logic := '0';

    signal d_fill_en    : std_logic := '0';
    signal d_fill_phys  : phys_addr_t := (others => '0');

    signal d_arb_fault  : std_logic := '0';
    signal d_arb_fault_error : pf_error_t := PF_ERROR_ZERO;

    signal d_paging_en  : std_logic := '0';
    signal d_wp_en      : std_logic := '0';
    signal d_nxe_en     : std_logic := '0';

    ---------------------------------------------------------------------------
    -- I-TLB FSM signals (IS_INSTRUCTION=true)
    ---------------------------------------------------------------------------
    signal i_req        : std_logic := '0';
    signal i_linear     : word_t := (others => '0');
    signal i_is_user    : std_logic := '0';
    signal i_done       : std_logic;
    signal i_fault      : std_logic;
    signal i_ready      : std_logic;
    signal i_phys       : phys_addr_t;
    signal i_error      : pf_error_t;

    signal i_lookup_linear : word_t;
    signal i_tlb_hit    : std_logic := '0';
    signal i_tlb_phys   : phys_addr_t := (others => '0');
    signal i_tlb_pte    : pte_t := PTE_NOT_PRESENT;

    signal i_miss_req   : std_logic;
    signal i_miss_linear: word_t;
    signal i_miss_write : std_logic;
    signal i_miss_user  : std_logic;
    signal i_miss_ack   : std_logic := '0';

    signal i_fill_en    : std_logic := '0';
    signal i_fill_phys  : phys_addr_t := (others => '0');

    signal i_arb_fault  : std_logic := '0';
    signal i_arb_fault_error : pf_error_t := PF_ERROR_ZERO;

    signal i_paging_en  : std_logic := '0';
    signal i_wp_en      : std_logic := '0';
    signal i_nxe_en     : std_logic := '0';

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure wait_d_done is
    begin
        while d_done = '0' loop
            wait for CLK_PERIOD;
        end loop;
    end procedure;

    procedure wait_i_done is
    begin
        while i_done = '0' loop
            wait for CLK_PERIOD;
        end loop;
    end procedure;

begin

    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- D-TLB FSM DUT (IS_INSTRUCTION=false)
    ---------------------------------------------------------------------------
    d_dut : entity work.tlb_fsm
        generic map (
            IS_INSTRUCTION => false
        )
        port map (
            clk             => clk,
            rst             => rst,
            req             => d_req,
            linear          => d_linear,
            is_write        => d_is_write,
            is_user         => d_is_user,
            done            => d_done,
            fault           => d_fault,
            ready           => d_ready,
            phys            => d_phys,
            error           => d_error,
            lookup_linear   => d_lookup_linear,
            tlb_hit         => d_tlb_hit,
            tlb_phys        => d_tlb_phys,
            tlb_pte         => d_tlb_pte,
            arb_miss_req    => d_miss_req,
            arb_miss_linear => d_miss_linear,
            arb_miss_write  => d_miss_write,
            arb_miss_user   => d_miss_user,
            arb_miss_ack    => d_miss_ack,
            arb_fill_en     => d_fill_en,
            arb_fill_phys   => d_fill_phys,
            arb_fault       => d_arb_fault,
            arb_fault_error => d_arb_fault_error,
            paging_en       => d_paging_en,
            wp_en           => d_wp_en,
            nxe_en          => d_nxe_en
        );

    ---------------------------------------------------------------------------
    -- I-TLB FSM DUT (IS_INSTRUCTION=true)
    ---------------------------------------------------------------------------
    i_dut : entity work.tlb_fsm
        generic map (
            IS_INSTRUCTION => true
        )
        port map (
            clk             => clk,
            rst             => rst,
            req             => i_req,
            linear          => i_linear,
            is_write        => '0',
            is_user         => i_is_user,
            done            => i_done,
            fault           => i_fault,
            ready           => i_ready,
            phys            => i_phys,
            error           => i_error,
            lookup_linear   => i_lookup_linear,
            tlb_hit         => i_tlb_hit,
            tlb_phys        => i_tlb_phys,
            tlb_pte         => i_tlb_pte,
            arb_miss_req    => i_miss_req,
            arb_miss_linear => i_miss_linear,
            arb_miss_write  => i_miss_write,
            arb_miss_user   => i_miss_user,
            arb_miss_ack    => i_miss_ack,
            arb_fill_en     => i_fill_en,
            arb_fill_phys   => i_fill_phys,
            arb_fault       => i_arb_fault,
            arb_fault_error => i_arb_fault_error,
            paging_en       => i_paging_en,
            wp_en           => i_wp_en,
            nxe_en          => i_nxe_en
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- D-TLB FSM TESTS (IS_INSTRUCTION=false)
        -----------------------------------------------------------------

        -----------------------------------------------------------------
        -- Test D1: Paging disabled passthrough
        -----------------------------------------------------------------
        report "Test D1: D-TLB paging disabled passthrough";

        check(d_ready = '1', "D-TLB should be ready at idle");

        d_paging_en <= '0';
        d_linear <= x"ABCD1234";
        d_req <= '1';
        wait for CLK_PERIOD;
        d_req <= '0';

        wait_d_done;
        check(d_fault = '0', "D1: should not fault");
        check(d_phys = x"0ABCD1234", "D1: phys=linear (zero-extended)");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test D2: TLB hit - access allowed
        -----------------------------------------------------------------
        report "Test D2: D-TLB hit, access allowed";

        d_paging_en <= '1';
        d_tlb_hit <= '1';
        d_tlb_phys <= x"000056000";
        d_tlb_pte <= (p => '1', rw => '1', us => '1', pwt => '0',
                      pcd => '0', a => '1', d => '1', ps => '0',
                      g => '0', avl => "000", pfn => x"00056", nx => '0');
        d_linear <= x"00001ABC";
        d_is_write <= '0';
        d_is_user <= '0';
        d_req <= '1';
        wait for CLK_PERIOD;
        d_req <= '0';
        d_tlb_hit <= '0';

        wait_d_done;
        check(d_fault = '0', "D2: should not fault");
        check(d_phys = x"000056000", "D2: phys from TLB");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test D3: TLB hit - US fault (user accessing supervisor page)
        -----------------------------------------------------------------
        report "Test D3: D-TLB US fault";

        d_tlb_hit <= '1';
        d_tlb_phys <= x"000078000";
        d_tlb_pte <= (p => '1', rw => '1', us => '0', pwt => '0',
                      pcd => '0', a => '1', d => '1', ps => '0',
                      g => '0', avl => "000", pfn => x"00078", nx => '0');
        d_linear <= x"00002000";
        d_is_write <= '1';
        d_is_user <= '1';
        d_req <= '1';
        wait for CLK_PERIOD;
        d_req <= '0';
        d_tlb_hit <= '0';

        wait_d_done;
        check(d_fault = '1', "D3: should fault on US");
        check(d_error.p = '1', "D3: P=1 (present)");
        check(d_error.wr = '1', "D3: WR=is_write=1");
        check(d_error.us = '1', "D3: US=1");
        check(d_error.id = '0', "D3: ID=0 (data)");

        d_is_write <= '0';
        d_is_user <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test D4: TLB hit - RW fault (write to read-only, WP=1)
        -----------------------------------------------------------------
        report "Test D4: D-TLB RW fault with WP=1";

        d_wp_en <= '1';
        d_tlb_hit <= '1';
        d_tlb_phys <= x"00000A000";
        d_tlb_pte <= (p => '1', rw => '0', us => '1', pwt => '0',
                      pcd => '0', a => '1', d => '0', ps => '0',
                      g => '0', avl => "000", pfn => x"0000A", nx => '0');
        d_linear <= x"00003000";
        d_is_write <= '1';
        d_is_user <= '0';
        d_req <= '1';
        wait for CLK_PERIOD;
        d_req <= '0';
        d_tlb_hit <= '0';

        wait_d_done;
        check(d_fault = '1', "D4: should fault on RW");
        check(d_error.wr = '1', "D4: WR=1");
        check(d_error.id = '0', "D4: ID=0 (data)");

        d_is_write <= '0';
        d_wp_en <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test D5: TLB hit - supervisor bypass WP=0 (write to R/O allowed)
        -----------------------------------------------------------------
        report "Test D5: D-TLB supervisor WP=0 bypass";

        d_wp_en <= '0';
        d_tlb_hit <= '1';
        d_tlb_phys <= x"00000B000";
        d_tlb_pte <= (p => '1', rw => '0', us => '1', pwt => '0',
                      pcd => '0', a => '1', d => '1', ps => '0',
                      g => '0', avl => "000", pfn => x"0000B", nx => '0');
        d_linear <= x"00004000";
        d_is_write <= '1';
        d_is_user <= '0';
        d_req <= '1';
        wait for CLK_PERIOD;
        d_req <= '0';
        d_tlb_hit <= '0';

        wait_d_done;
        check(d_fault = '0', "D5: supervisor WP=0 should succeed");
        check(d_phys = x"00000B000", "D5: phys from TLB");

        d_is_write <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test D6: TLB hit - dirty bit not set triggers re-walk
        -----------------------------------------------------------------
        report "Test D6: D-TLB dirty bit re-walk";

        d_tlb_hit <= '1';
        d_tlb_phys <= x"00000C000";
        d_tlb_pte <= (p => '1', rw => '1', us => '1', pwt => '0',
                      pcd => '0', a => '1', d => '0', ps => '0',
                      g => '0', avl => "000", pfn => x"0000C", nx => '0');
        d_linear <= x"00005000";
        d_is_write <= '1';
        d_is_user <= '0';
        d_req <= '1';
        wait for CLK_PERIOD;
        d_req <= '0';
        d_tlb_hit <= '0';

        -- FSM enters WALK_REQ; wait for miss_req
        while d_miss_req = '0' loop
            wait for CLK_PERIOD;
        end loop;
        check(d_miss_linear = x"00005000", "D6: miss_linear correct");
        check(d_miss_write = '1', "D6: miss_write=1");

        -- Ack the walk request
        d_miss_ack <= '1';
        wait for CLK_PERIOD;
        d_miss_ack <= '0';

        -- Provide fill result
        wait for CLK_PERIOD;
        d_fill_en <= '1';
        d_fill_phys <= x"00000D000";
        wait for CLK_PERIOD;
        d_fill_en <= '0';

        wait_d_done;
        check(d_fault = '0', "D6: re-walk should succeed");
        check(d_phys = x"00000D000", "D6: phys from fill");

        d_is_write <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test D7: TLB miss -> walk -> fill
        -----------------------------------------------------------------
        report "Test D7: D-TLB miss, walk, fill";

        d_tlb_hit <= '0';
        d_linear <= x"00006000";
        d_is_write <= '0';
        d_is_user <= '1';
        d_req <= '1';
        wait for CLK_PERIOD;
        d_req <= '0';

        -- Wait for miss_req
        while d_miss_req = '0' loop
            wait for CLK_PERIOD;
        end loop;
        check(d_miss_linear = x"00006000", "D7: miss_linear");
        check(d_miss_user = '1', "D7: miss_user=1");

        d_miss_ack <= '1';
        wait for CLK_PERIOD;
        d_miss_ack <= '0';

        wait for CLK_PERIOD;
        d_fill_en <= '1';
        d_fill_phys <= x"00000E000";
        wait for CLK_PERIOD;
        d_fill_en <= '0';

        wait_d_done;
        check(d_fault = '0', "D7: walk should succeed");
        check(d_phys = x"00000E000", "D7: phys from fill");

        d_is_user <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test D8: TLB miss -> walk -> fault
        -----------------------------------------------------------------
        report "Test D8: D-TLB miss, walk, fault";

        d_tlb_hit <= '0';
        d_linear <= x"00007000";
        d_is_write <= '1';
        d_req <= '1';
        wait for CLK_PERIOD;
        d_req <= '0';

        while d_miss_req = '0' loop
            wait for CLK_PERIOD;
        end loop;

        d_miss_ack <= '1';
        wait for CLK_PERIOD;
        d_miss_ack <= '0';

        wait for CLK_PERIOD;
        d_arb_fault <= '1';
        d_arb_fault_error <= (p => '0', wr => '1', us => '0', rsvd => '0', id => '0');
        wait for CLK_PERIOD;
        d_arb_fault <= '0';

        wait_d_done;
        check(d_fault = '1', "D8: walk fault");
        check(d_error.p = '0', "D8: P=0 (not present)");
        check(d_error.wr = '1', "D8: WR=1");
        check(d_error.id = '0', "D8: ID=0 (data, no override)");

        d_is_write <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test D9: lookup_linear mux (idle vs non-idle)
        -----------------------------------------------------------------
        report "Test D9: D-TLB lookup_linear mux";

        -- In IDLE, lookup_linear should reflect input linear
        d_linear <= x"DEADBEEF";
        wait for CLK_PERIOD;
        check(d_lookup_linear = x"DEADBEEF", "D9: idle -> input linear");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- I-TLB FSM TESTS (IS_INSTRUCTION=true)
        -----------------------------------------------------------------

        -----------------------------------------------------------------
        -- Test I1: Paging disabled passthrough
        -----------------------------------------------------------------
        report "Test I1: I-TLB paging disabled passthrough";

        check(i_ready = '1', "I-TLB should be ready at idle");

        i_paging_en <= '0';
        i_linear <= x"12345678";
        i_req <= '1';
        wait for CLK_PERIOD;
        i_req <= '0';

        wait_i_done;
        check(i_fault = '0', "I1: should not fault");
        check(i_phys = x"012345678", "I1: phys=linear");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test I2: TLB hit - access allowed
        -----------------------------------------------------------------
        report "Test I2: I-TLB hit, access allowed";

        i_paging_en <= '1';
        i_tlb_hit <= '1';
        i_tlb_phys <= x"000099000";
        i_tlb_pte <= (p => '1', rw => '1', us => '1', pwt => '0',
                      pcd => '0', a => '1', d => '0', ps => '0',
                      g => '0', avl => "000", pfn => x"00099", nx => '0');
        i_linear <= x"00008000";
        i_is_user <= '0';
        i_req <= '1';
        wait for CLK_PERIOD;
        i_req <= '0';
        i_tlb_hit <= '0';

        wait_i_done;
        check(i_fault = '0', "I2: should not fault");
        check(i_phys = x"000099000", "I2: phys from TLB");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test I3: TLB hit - US fault (user fetching supervisor page)
        -----------------------------------------------------------------
        report "Test I3: I-TLB US fault";

        i_tlb_hit <= '1';
        i_tlb_phys <= x"000088000";
        i_tlb_pte <= (p => '1', rw => '1', us => '0', pwt => '0',
                      pcd => '0', a => '1', d => '0', ps => '0',
                      g => '0', avl => "000", pfn => x"00088", nx => '0');
        i_linear <= x"00009000";
        i_is_user <= '1';
        i_req <= '1';
        wait for CLK_PERIOD;
        i_req <= '0';
        i_tlb_hit <= '0';

        wait_i_done;
        check(i_fault = '1', "I3: should fault on US");
        check(i_error.p = '1', "I3: P=1");
        check(i_error.wr = '0', "I3: WR=0 (instruction fetch)");
        check(i_error.us = '1', "I3: US=1");
        check(i_error.id = '1', "I3: ID=1 (instruction)");

        i_is_user <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test I4: TLB hit - NX fault
        -----------------------------------------------------------------
        report "Test I4: I-TLB NX fault";

        i_nxe_en <= '1';
        i_tlb_hit <= '1';
        i_tlb_phys <= x"000077000";
        i_tlb_pte <= (p => '1', rw => '1', us => '1', pwt => '0',
                      pcd => '0', a => '1', d => '0', ps => '0',
                      g => '0', avl => "000", pfn => x"00077", nx => '1');
        i_linear <= x"0000A000";
        i_is_user <= '0';
        i_req <= '1';
        wait for CLK_PERIOD;
        i_req <= '0';
        i_tlb_hit <= '0';

        wait_i_done;
        check(i_fault = '1', "I4: should fault on NX");
        check(i_error.p = '1', "I4: P=1");
        check(i_error.wr = '0', "I4: WR=0");
        check(i_error.us = '0', "I4: US=is_user=0");
        check(i_error.id = '1', "I4: ID=1 (instruction)");

        i_nxe_en <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test I5: NX bit ignored when NXE disabled
        -----------------------------------------------------------------
        report "Test I5: I-TLB NX ignored when NXE=0";

        i_nxe_en <= '0';
        i_tlb_hit <= '1';
        i_tlb_phys <= x"000066000";
        i_tlb_pte <= (p => '1', rw => '1', us => '1', pwt => '0',
                      pcd => '0', a => '1', d => '0', ps => '0',
                      g => '0', avl => "000", pfn => x"00066", nx => '1');
        i_linear <= x"0000B000";
        i_is_user <= '0';
        i_req <= '1';
        wait for CLK_PERIOD;
        i_req <= '0';
        i_tlb_hit <= '0';

        wait_i_done;
        check(i_fault = '0', "I5: NX ignored when NXE=0");
        check(i_phys = x"000066000", "I5: phys from TLB");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test I6: TLB miss -> walk -> fill
        -----------------------------------------------------------------
        report "Test I6: I-TLB miss, walk, fill";

        i_tlb_hit <= '0';
        i_linear <= x"0000C000";
        i_is_user <= '1';
        i_req <= '1';
        wait for CLK_PERIOD;
        i_req <= '0';

        while i_miss_req = '0' loop
            wait for CLK_PERIOD;
        end loop;
        check(i_miss_linear = x"0000C000", "I6: miss_linear");
        check(i_miss_user = '1', "I6: miss_user=1");

        i_miss_ack <= '1';
        wait for CLK_PERIOD;
        i_miss_ack <= '0';

        wait for CLK_PERIOD;
        i_fill_en <= '1';
        i_fill_phys <= x"000055000";
        wait for CLK_PERIOD;
        i_fill_en <= '0';

        wait_i_done;
        check(i_fault = '0', "I6: walk should succeed");
        check(i_phys = x"000055000", "I6: phys from fill");

        i_is_user <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test I7: TLB miss -> walk -> fault (id override)
        -----------------------------------------------------------------
        report "Test I7: I-TLB miss, walk, fault with id override";

        i_tlb_hit <= '0';
        i_linear <= x"0000D000";
        i_req <= '1';
        wait for CLK_PERIOD;
        i_req <= '0';

        while i_miss_req = '0' loop
            wait for CLK_PERIOD;
        end loop;

        i_miss_ack <= '1';
        wait for CLK_PERIOD;
        i_miss_ack <= '0';

        -- Provide fault with id=0 from walker; FSM should override to id=1
        wait for CLK_PERIOD;
        i_arb_fault <= '1';
        i_arb_fault_error <= (p => '0', wr => '0', us => '0', rsvd => '1', id => '0');
        wait for CLK_PERIOD;
        i_arb_fault <= '0';

        wait_i_done;
        check(i_fault = '1', "I7: walk fault");
        check(i_error.p = '0', "I7: P=0");
        check(i_error.rsvd = '1', "I7: RSVD=1 preserved");
        check(i_error.id = '1', "I7: ID overridden to 1 (instruction)");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test I8: I-TLB does not check RW or dirty bits
        -----------------------------------------------------------------
        report "Test I8: I-TLB ignores RW/dirty (read-only page is OK)";

        i_tlb_hit <= '1';
        i_tlb_phys <= x"000044000";
        -- Read-only, not dirty - should be fine for instruction fetch
        i_tlb_pte <= (p => '1', rw => '0', us => '1', pwt => '0',
                      pcd => '0', a => '1', d => '0', ps => '0',
                      g => '0', avl => "000", pfn => x"00044", nx => '0');
        i_linear <= x"0000E000";
        i_is_user <= '1';
        i_req <= '1';
        wait for CLK_PERIOD;
        i_req <= '0';
        i_tlb_hit <= '0';

        wait_i_done;
        check(i_fault = '0', "I8: read-only OK for I-TLB");
        check(i_phys = x"000044000", "I8: phys from TLB");

        i_is_user <= '0';
        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        report "=== ALL TLB FSM TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 5;
        std.env.stop(0);
    end process;

end architecture sim;
