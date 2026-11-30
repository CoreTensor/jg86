-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Paging Package Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.paging_pkg.all;

entity tb_paging is
end entity tb_paging;

architecture sim of tb_paging is

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_vec(
        actual   : std_logic_vector;
        expected : std_logic_vector;
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) &
            " got " & to_hstring(actual));
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Test Process
    ---------------------------------------------------------------------------
    test_proc : process
        variable pte      : pte_t;
        variable raw      : word_t;
        variable linear   : word_t;
        variable phys     : word_t;
        variable err      : pf_error_t;
        variable pd_idx   : std_logic_vector(9 downto 0);
        variable pt_idx   : std_logic_vector(9 downto 0);
        variable offset4k : std_logic_vector(11 downto 0);
        variable offset4m : std_logic_vector(21 downto 0);
    begin

        -----------------------------------------------------------------
        -- Test 1: Parse PTE with all bits set
        -----------------------------------------------------------------
        report "Test 1: Parse PTE (all bits set)";

        raw := x"FFFFFFFF";
        pte := parse_pte(raw);

        check(pte.p = '1', "PTE.P");
        check(pte.rw = '1', "PTE.RW");
        check(pte.us = '1', "PTE.US");
        check(pte.pwt = '1', "PTE.PWT");
        check(pte.pcd = '1', "PTE.PCD");
        check(pte.a = '1', "PTE.A");
        check(pte.d = '1', "PTE.D");
        check(pte.ps = '1', "PTE.PS");
        check(pte.g = '1', "PTE.G");
        check(pte.avl = "111", "PTE.AVL");
        check(pte.pfn = x"FFFFF", "PTE.PFN");

        -----------------------------------------------------------------
        -- Test 2: Parse PTE (not present)
        -----------------------------------------------------------------
        report "Test 2: Parse PTE (not present)";

        raw := x"00000000";
        pte := parse_pte(raw);

        check(pte.p = '0', "PTE.P not present");
        check(pte.pfn = x"00000", "PTE.PFN zero");

        -----------------------------------------------------------------
        -- Test 3: Parse typical kernel PTE
        -----------------------------------------------------------------
        report "Test 3: Parse typical kernel PTE";

        -- Present, R/W, Supervisor, Accessed, Dirty, PFN=0x12345
        raw := x"12345063";  -- 0001_0010_0011_0100_0101_0000_0110_0011
        pte := parse_pte(raw);

        check(pte.p = '1', "Kernel PTE.P");
        check(pte.rw = '1', "Kernel PTE.RW");
        check(pte.us = '0', "Kernel PTE.US (supervisor)");
        check(pte.a = '1', "Kernel PTE.A");
        check(pte.d = '1', "Kernel PTE.D");
        check(pte.pfn = x"12345", "Kernel PTE.PFN");

        -----------------------------------------------------------------
        -- Test 4: Convert PTE back to raw
        -----------------------------------------------------------------
        report "Test 4: PTE to raw conversion";

        pte.p := '1';
        pte.rw := '1';
        pte.us := '0';
        pte.pwt := '0';
        pte.pcd := '0';
        pte.a := '1';
        pte.d := '1';
        pte.ps := '0';
        pte.g := '0';
        pte.avl := "000";
        pte.pfn := x"ABCDE";

        raw := pte_to_raw(pte);
        check_vec(raw, x"ABCDE063", "PTE to raw");

        -----------------------------------------------------------------
        -- Test 5: Linear address decomposition (4KB pages)
        -----------------------------------------------------------------
        report "Test 5: Linear address decomposition (4KB)";

        -- Linear address: 0x12345678
        -- PD index: 0x048 (bits 31:22 = 0100_1000_1)
        -- PT index: 0x145 (bits 21:12 = 01_0100_0101)
        -- Offset:   0x678 (bits 11:0)
        linear := x"12345678";

        pd_idx := get_pd_index(linear);
        check_vec(pd_idx, "0001001000", "PD index");  -- 0x048

        pt_idx := get_pt_index(linear);
        check_vec(pt_idx, "1101000101", "PT index");  -- 0x345

        offset4k := get_page_offset_4k(linear);
        check_vec(offset4k, x"678", "4KB page offset");

        -----------------------------------------------------------------
        -- Test 6: Linear address decomposition (4MB pages)
        -----------------------------------------------------------------
        report "Test 6: Linear address decomposition (4MB)";

        linear := x"DEADBEEF";

        pd_idx := get_pd_index(linear);
        check_vec(pd_idx, "1101111010", "4MB PD index");  -- 0x37A

        offset4m := get_page_offset_4m(linear);
        check_vec(offset4m, "1011011011111011101111", "4MB page offset");  -- 0x2DBEEF

        -----------------------------------------------------------------
        -- Test 7: Physical address calculation (4KB pages)
        -----------------------------------------------------------------
        report "Test 7: Physical address (4KB)";

        -- PTE with PFN = 0x12345
        pte.pfn := x"12345";
        -- Linear address with offset 0xABC
        linear := x"00000ABC";

        phys := calc_phys_4k(pte, linear);
        check_vec(phys, x"12345ABC", "4KB physical address");

        -----------------------------------------------------------------
        -- Test 8: Physical address calculation (4MB pages)
        -----------------------------------------------------------------
        report "Test 8: Physical address (4MB)";

        -- PDE with PFN = 0xFFC00 (4MB aligned: bits 31:22 = 0x3FF)
        pte.pfn := x"FFC00";  -- Top 10 bits: 0x3FF (1111111111)
        -- Linear address with 22-bit offset
        linear := x"003FFFFF";  -- Offset = 0x3FFFFF

        phys := calc_phys_4m(pte, linear);
        -- Result should be 0xFFFFF_FFF (top 10 bits from PFN, bottom 22 from linear)
        check_vec(phys, x"FFFFFFFF", "4MB physical address");

        -- Another test: 4MB page at 0x40000000
        pte.pfn := x"40000";  -- Top 10 bits: 0x100
        linear := x"00123456";  -- Offset within 4MB page

        phys := calc_phys_4m(pte, linear);
        check_vec(phys, x"40123456", "4MB physical address (2)");

        -----------------------------------------------------------------
        -- Test 9: Page fault error code
        -----------------------------------------------------------------
        report "Test 9: Page fault error code";

        err.p := '0';
        err.wr := '1';
        err.us := '1';
        err.rsvd := '0';
        err.id := '0';

        raw := pf_error_to_word(err);
        check_vec(raw, x"00000006", "PF error code (write, user, not present)");

        err.p := '1';
        err.wr := '0';
        err.us := '0';
        err.rsvd := '1';
        err.id := '0';

        raw := pf_error_to_word(err);
        check_vec(raw, x"00000009", "PF error code (read, supervisor, rsvd violation)");

        -----------------------------------------------------------------
        -- Test 10: Identity mapping verification
        -----------------------------------------------------------------
        report "Test 10: Identity mapping";

        -- For identity mapping, PFN should equal top 20 bits of linear address
        linear := x"ABCDE000";
        pte.pfn := x"ABCDE";

        phys := calc_phys_4k(pte, linear);
        check_vec(phys, linear, "Identity mapping preserves address");

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL TESTS PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;
