-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 TLB Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.paging_pkg.all;

entity tb_tlb is
end entity tb_tlb;

architecture sim of tb_tlb is

    constant CLK_PERIOD : time := 10 ns;

    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    -- Lookup interface
    signal lookup_linear : word_t := (others => '0');
    signal lookup_hit    : std_logic;
    signal lookup_phys   : phys_addr_t;
    signal lookup_pte    : pte_t;

    -- Fill interface
    signal fill_en       : std_logic := '0';
    signal fill_linear   : word_t := (others => '0');
    signal fill_phys     : phys_addr_t := (others => '0');
    signal fill_pte      : pte_t := PTE_NOT_PRESENT;
    signal fill_is_large : std_logic := '0';
    signal fill_is_pae   : std_logic := '0';

    -- Invalidate interface
    signal invlpg_en       : std_logic := '0';
    signal invlpg_linear   : word_t := (others => '0');

    -- Flush interface
    signal flush_all       : std_logic := '0';
    signal flush_non_global: std_logic := '0';

    procedure check(condition : boolean; msg : string) is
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
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.tlb
        generic map (
            NUM_ENTRIES => 16
        )
        port map (
            clk             => clk,
            rst             => rst,
            lookup_linear   => lookup_linear,
            lookup_hit      => lookup_hit,
            lookup_phys     => lookup_phys,
            lookup_pte      => lookup_pte,
            fill_en         => fill_en,
            fill_linear     => fill_linear,
            fill_phys       => fill_phys,
            fill_pte        => fill_pte,
            fill_is_large   => fill_is_large,
            fill_is_pae     => fill_is_pae,
            invlpg_en       => invlpg_en,
            invlpg_linear   => invlpg_linear,
            flush_all       => flush_all,
            flush_non_global=> flush_non_global
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
        variable pte_rw : pte_t;
    begin
        -- Initialize PTE for testing
        pte_rw := PTE_NOT_PRESENT;
        pte_rw.p := '1';
        pte_rw.rw := '1';
        pte_rw.us := '0';

        -- Wait for reset
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test 1: Miss on empty TLB
        -----------------------------------------------------------------
        report "Test 1: Miss on empty TLB";
        lookup_linear <= x"12345000";
        wait for 1 ns;
        check(lookup_hit = '0', "Empty TLB should miss");

        -----------------------------------------------------------------
        -- Test 2: Fill and hit 4KB page
        -----------------------------------------------------------------
        report "Test 2: Fill and hit 4KB page";
        -- Fill entry: linear 0x12345000 -> physical 0xABCDE000
        fill_en <= '1';
        fill_linear <= x"12345000";
        fill_phys <= word_to_phys(x"ABCDE000");
        fill_pte <= pte_rw;
        fill_is_large <= '0';
        wait for CLK_PERIOD;
        fill_en <= '0';
        wait for 1 ns;

        -- Lookup same address
        lookup_linear <= x"12345678";  -- Same page, different offset
        wait for 1 ns;
        check(lookup_hit = '1', "Should hit after fill");
        check(phys_to_word(lookup_phys) = x"ABCDE678", "Physical address mismatch");
        check(lookup_pte.p = '1', "PTE present bit");
        check(lookup_pte.rw = '1', "PTE read/write bit");

        -----------------------------------------------------------------
        -- Test 3: Miss on different page
        -----------------------------------------------------------------
        report "Test 3: Miss on different page";
        lookup_linear <= x"12346000";  -- Different page
        wait for 1 ns;
        check(lookup_hit = '0', "Different page should miss");

        -----------------------------------------------------------------
        -- Test 4: Fill and hit 4MB page
        -----------------------------------------------------------------
        report "Test 4: Fill and hit 4MB page";
        -- Fill entry: linear 0x80000000 -> physical 0x40000000 (4MB page)
        fill_en <= '1';
        fill_linear <= x"80000000";
        fill_phys <= word_to_phys(x"40000000");
        pte_rw.ps := '1';  -- Page size bit (4MB)
        fill_pte <= pte_rw;
        fill_is_large <= '1';
        wait for CLK_PERIOD;
        fill_en <= '0';
        pte_rw.ps := '0';  -- Reset for future tests
        wait for 1 ns;

        -- Lookup address within 4MB page (offset 0x123456)
        lookup_linear <= x"80123456";
        wait for 1 ns;
        check(lookup_hit = '1', "4MB page should hit");
        check(phys_to_word(lookup_phys) = x"40123456", "4MB physical address mismatch");

        -- Lookup at different offset within same 4MB page
        lookup_linear <= x"803FFFFF";
        wait for 1 ns;
        check(lookup_hit = '1', "4MB page offset should hit");
        check(phys_to_word(lookup_phys) = x"403FFFFF", "4MB offset physical mismatch");

        -----------------------------------------------------------------
        -- Test 5: INVLPG invalidates entry
        -----------------------------------------------------------------
        report "Test 5: INVLPG invalidates entry";
        -- First verify the 4KB entry is still valid
        lookup_linear <= x"12345000";
        wait for 1 ns;
        check(lookup_hit = '1', "Entry should exist before INVLPG");

        -- Invalidate it
        invlpg_en <= '1';
        invlpg_linear <= x"12345000";
        wait for CLK_PERIOD;
        invlpg_en <= '0';
        wait for 1 ns;

        -- Should now miss
        lookup_linear <= x"12345000";
        wait for 1 ns;
        check(lookup_hit = '0', "Entry should miss after INVLPG");

        -- 4MB entry should still be valid
        lookup_linear <= x"80000000";
        wait for 1 ns;
        check(lookup_hit = '1', "4MB entry should survive unrelated INVLPG");

        -----------------------------------------------------------------
        -- Test 6: Flush all
        -----------------------------------------------------------------
        report "Test 6: Flush all";
        -- Add back the 4KB entry
        fill_en <= '1';
        fill_linear <= x"12345000";
        fill_phys <= word_to_phys(x"ABCDE000");
        fill_pte <= pte_rw;
        fill_is_large <= '0';
        wait for CLK_PERIOD;
        fill_en <= '0';
        wait for 1 ns;

        -- Flush all entries
        flush_all <= '1';
        wait for CLK_PERIOD;
        flush_all <= '0';
        wait for 1 ns;

        -- Both entries should miss
        lookup_linear <= x"12345000";
        wait for 1 ns;
        check(lookup_hit = '0', "4KB entry should miss after flush_all");

        lookup_linear <= x"80000000";
        wait for 1 ns;
        check(lookup_hit = '0', "4MB entry should miss after flush_all");

        -----------------------------------------------------------------
        -- Test 7: Flush non-global (PGE behavior)
        -----------------------------------------------------------------
        report "Test 7: Flush non-global (PGE behavior)";
        -- Fill a non-global entry
        fill_en <= '1';
        fill_linear <= x"00001000";
        fill_phys <= word_to_phys(x"10001000");
        fill_pte <= pte_rw;  -- g=0 (non-global)
        fill_is_large <= '0';
        wait for CLK_PERIOD;
        fill_en <= '0';
        wait for 1 ns;

        -- Fill a global entry
        pte_rw.g := '1';
        fill_en <= '1';
        fill_linear <= x"00002000";
        fill_phys <= word_to_phys(x"20002000");
        fill_pte <= pte_rw;
        fill_is_large <= '0';
        wait for CLK_PERIOD;
        fill_en <= '0';
        pte_rw.g := '0';
        wait for 1 ns;

        -- Verify both entries exist
        lookup_linear <= x"00001000";
        wait for 1 ns;
        check(lookup_hit = '1', "Non-global entry should exist");

        lookup_linear <= x"00002000";
        wait for 1 ns;
        check(lookup_hit = '1', "Global entry should exist");

        -- Flush non-global entries only
        flush_non_global <= '1';
        wait for CLK_PERIOD;
        flush_non_global <= '0';
        wait for 1 ns;

        -- Non-global should miss, global should hit
        lookup_linear <= x"00001000";
        wait for 1 ns;
        check(lookup_hit = '0', "Non-global entry should miss after flush_non_global");

        lookup_linear <= x"00002000";
        wait for 1 ns;
        check(lookup_hit = '1', "Global entry should survive flush_non_global");

        -----------------------------------------------------------------
        -- Test 8: Replacement (fill 17 entries, first should be evicted)
        -----------------------------------------------------------------
        report "Test 8: Replacement";
        -- First flush and reset
        flush_all <= '1';
        wait for CLK_PERIOD;
        flush_all <= '0';
        wait for 1 ns;

        -- Fill 16 entries (0x00000000, 0x00001000, ..., 0x0000F000)
        for i in 0 to 15 loop
            fill_en <= '1';
            fill_linear <= std_logic_vector(to_unsigned(i * 16#1000#, 32));
            fill_phys <= word_to_phys(std_logic_vector(to_unsigned(16#10000000# + i * 16#1000#, 32)));
            fill_pte <= pte_rw;
            fill_is_large <= '0';
            wait for CLK_PERIOD;
            fill_en <= '0';
            wait for 1 ns;
        end loop;

        -- Verify first entry exists
        lookup_linear <= x"00000000";
        wait for 1 ns;
        check(lookup_hit = '1', "First entry should exist before replacement");

        -- Fill 17th entry, should evict entry 0
        fill_en <= '1';
        fill_linear <= x"00010000";  -- New page
        fill_phys <= word_to_phys(x"20010000");
        fill_pte <= pte_rw;
        fill_is_large <= '0';
        wait for CLK_PERIOD;
        fill_en <= '0';
        wait for 1 ns;

        -- First entry should be evicted (round-robin starts at 0)
        lookup_linear <= x"00000000";
        wait for 1 ns;
        check(lookup_hit = '0', "First entry should miss after replacement");

        -- 17th entry should hit
        lookup_linear <= x"00010ABC";
        wait for 1 ns;
        check(lookup_hit = '1', "17th entry should hit");
        check(phys_to_word(lookup_phys) = x"20010ABC", "17th entry physical address");

        -----------------------------------------------------------------
        -- Test 9: Reset clears all entries
        -----------------------------------------------------------------
        report "Test 9: Reset clears all entries";
        rst <= '1';
        wait for CLK_PERIOD;
        rst <= '0';
        wait for 1 ns;

        lookup_linear <= x"00013000";
        wait for 1 ns;
        check(lookup_hit = '0', "All entries should be cleared after reset");

        lookup_linear <= x"00002000";
        wait for 1 ns;
        check(lookup_hit = '0', "Global entry should also be cleared on reset");

        -----------------------------------------------------------------
        -- Test 10: PAE 2MB page fill and lookup hit
        -----------------------------------------------------------------
        report "Test 10: PAE 2MB page fill and lookup hit";
        flush_all <= '1';
        wait for CLK_PERIOD;
        flush_all <= '0';
        wait for 1 ns;

        -- Fill PAE 2MB entry: linear 0x40200000 -> physical 0x200000000
        -- PAE PDI = linear[31:21] = 0x40200000[31:21] = "10_0000_0001_0" = 0x201
        -- 2MB offset = linear[20:0]
        fill_en <= '1';
        fill_linear <= x"40200000";
        -- Physical address 36-bit: 0x2_00200000 (above 4GB)
        fill_phys <= x"200200000";
        pte_rw.ps := '1';
        fill_pte <= pte_rw;
        fill_is_large <= '1';
        fill_is_pae <= '1';
        wait for CLK_PERIOD;
        fill_en <= '0';
        fill_is_pae <= '0';
        fill_is_large <= '0';
        pte_rw.ps := '0';
        wait for 1 ns;

        -- Lookup at offset within 2MB page
        lookup_linear <= x"40200ABC";
        wait for 1 ns;
        check(lookup_hit = '1', "PAE 2MB page should hit");
        check(lookup_phys = x"200200ABC", "PAE 2MB physical address mismatch");

        -- Lookup at different offset within same 2MB page (offset 0x1FFFFF)
        lookup_linear <= x"403FFFFF";
        wait for 1 ns;
        check(lookup_hit = '1', "PAE 2MB page max offset should hit");
        check(lookup_phys = x"2003FFFFF", "PAE 2MB max offset physical mismatch");

        -- Lookup at adjacent 2MB page (should miss)
        lookup_linear <= x"40400000";
        wait for 1 ns;
        check(lookup_hit = '0', "Adjacent PAE 2MB page should miss");

        -----------------------------------------------------------------
        -- Test 11: PAE 2MB INVLPG invalidation
        -----------------------------------------------------------------
        report "Test 11: PAE 2MB INVLPG invalidation";
        -- Entry from test 10 should still be valid
        lookup_linear <= x"40200000";
        wait for 1 ns;
        check(lookup_hit = '1', "PAE 2MB entry should exist before INVLPG");

        -- Invalidate it using an address within the 2MB page
        invlpg_en <= '1';
        invlpg_linear <= x"40201000";
        wait for CLK_PERIOD;
        invlpg_en <= '0';
        wait for 1 ns;

        -- Should now miss
        lookup_linear <= x"40200000";
        wait for 1 ns;
        check(lookup_hit = '0', "PAE 2MB entry should miss after INVLPG");

        -----------------------------------------------------------------
        -- Test 12: PAE 2MB and non-PAE 4MB coexistence
        -----------------------------------------------------------------
        report "Test 12: PAE 2MB and non-PAE 4MB coexistence";
        flush_all <= '1';
        wait for CLK_PERIOD;
        flush_all <= '0';
        wait for 1 ns;

        -- Fill non-PAE 4MB entry: linear 0x80000000 -> physical 0x40000000
        fill_en <= '1';
        fill_linear <= x"80000000";
        fill_phys <= word_to_phys(x"40000000");
        pte_rw.ps := '1';
        fill_pte <= pte_rw;
        fill_is_large <= '1';
        fill_is_pae <= '0';
        wait for CLK_PERIOD;
        fill_en <= '0';
        fill_is_large <= '0';
        pte_rw.ps := '0';
        wait for 1 ns;

        -- Fill PAE 2MB entry: linear 0xC0000000 -> physical 0x300000000
        fill_en <= '1';
        fill_linear <= x"C0000000";
        fill_phys <= x"300000000";
        pte_rw.ps := '1';
        fill_pte <= pte_rw;
        fill_is_large <= '1';
        fill_is_pae <= '1';
        wait for CLK_PERIOD;
        fill_en <= '0';
        fill_is_large <= '0';
        fill_is_pae <= '0';
        pte_rw.ps := '0';
        wait for 1 ns;

        -- Both should hit independently
        lookup_linear <= x"80123456";
        wait for 1 ns;
        check(lookup_hit = '1', "Non-PAE 4MB should hit alongside PAE 2MB");
        check(phys_to_word(lookup_phys) = x"40123456", "Non-PAE 4MB phys mismatch");

        lookup_linear <= x"C0100000";
        wait for 1 ns;
        check(lookup_hit = '1', "PAE 2MB should hit alongside non-PAE 4MB");
        check(lookup_phys = x"300100000", "PAE 2MB phys mismatch in coexistence");

        -- INVLPG on 4MB should not affect PAE 2MB
        invlpg_en <= '1';
        invlpg_linear <= x"80000000";
        wait for CLK_PERIOD;
        invlpg_en <= '0';
        wait for 1 ns;

        lookup_linear <= x"80000000";
        wait for 1 ns;
        check(lookup_hit = '0', "Non-PAE 4MB should miss after INVLPG");

        lookup_linear <= x"C0000000";
        wait for 1 ns;
        check(lookup_hit = '1', "PAE 2MB should survive unrelated INVLPG");

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL TLB TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 5;
        std.env.stop(0);
    end process;

end architecture sim;
