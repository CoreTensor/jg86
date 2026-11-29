-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Descriptor Table Registers Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity tb_descriptor_regs is
end entity tb_descriptor_regs;

architecture sim of tb_descriptor_regs is

    constant CLK_PERIOD : time := 10 ns;

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';

    -- Record-based interfaces
    signal gdtr_wr : dtr_write_t := DTR_WRITE_RESET;
    signal gdtr_rd : dtr_read_t;
    signal idtr_wr : dtr_write_t := DTR_WRITE_RESET;
    signal idtr_rd : dtr_read_t;
    signal ldtr_wr : sys_seg_access_t := SYS_SEG_ACCESS_RESET;
    signal ldtr_rd : sys_seg_read_t;
    signal tr_wr   : sys_seg_access_t := SYS_SEG_ACCESS_RESET;
    signal tr_rd   : sys_seg_read_t;

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_reg16(
        actual   : std_logic_vector(15 downto 0);
        expected : std_logic_vector(15 downto 0);
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) &
            " got " & to_hstring(actual));
    end procedure;

    procedure check_reg32(
        actual   : std_logic_vector(31 downto 0);
        expected : std_logic_vector(31 downto 0);
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) &
            " got " & to_hstring(actual));
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.descriptor_regs
        port map (
            clk     => clk,
            rst     => rst,
            gdtr_wr => gdtr_wr,
            gdtr_rd => gdtr_rd,
            idtr_wr => idtr_wr,
            idtr_rd => idtr_rd,
            ldtr_wr => ldtr_wr,
            ldtr_rd => ldtr_rd,
            tr_wr   => tr_wr,
            tr_rd   => tr_rd
        );

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
        variable test_desc : seg_desc_t;
    begin
        -- Hold reset for 2 cycles
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test 1: Verify reset values
        -----------------------------------------------------------------
        report "Test 1: Reset values";

        -- GDTR reset: limit=0xFFFF, base=0
        check_reg16(gdtr_rd.limit, x"FFFF", "GDTR limit reset");
        check_reg32(gdtr_rd.base, x"00000000", "GDTR base reset");

        -- IDTR reset: limit=0x03FF, base=0 (real mode IVT)
        check_reg16(idtr_rd.limit, x"03FF", "IDTR limit reset");
        check_reg32(idtr_rd.base, x"00000000", "IDTR base reset");

        -- LDTR reset: selector=0
        check_reg16(ldtr_rd.sel, x"0000", "LDTR selector reset");

        -- TR reset: selector=0
        check_reg16(tr_rd.sel, x"0000", "TR selector reset");

        -----------------------------------------------------------------
        -- Test 2: Write GDTR (LGDT)
        -----------------------------------------------------------------
        report "Test 2: Write GDTR";

        gdtr_wr.limit <= x"0017";           -- 3 descriptors (24 bytes)
        gdtr_wr.base  <= x"00100000";       -- GDT at 1MB
        gdtr_wr.wr_en <= '1';
        wait for CLK_PERIOD;
        gdtr_wr.wr_en <= '0';
        wait for 1 ns;

        check_reg16(gdtr_rd.limit, x"0017", "GDTR limit after write");
        check_reg32(gdtr_rd.base, x"00100000", "GDTR base after write");

        -----------------------------------------------------------------
        -- Test 3: Write IDTR (LIDT)
        -----------------------------------------------------------------
        report "Test 3: Write IDTR";

        idtr_wr.limit <= x"07FF";           -- 256 entries (2048 bytes)
        idtr_wr.base  <= x"00200000";       -- IDT at 2MB
        idtr_wr.wr_en <= '1';
        wait for CLK_PERIOD;
        idtr_wr.wr_en <= '0';
        wait for 1 ns;

        check_reg16(idtr_rd.limit, x"07FF", "IDTR limit after write");
        check_reg32(idtr_rd.base, x"00200000", "IDTR base after write");

        -----------------------------------------------------------------
        -- Test 4: Write LDTR selector (LLDT)
        -----------------------------------------------------------------
        report "Test 4: Write LDTR selector";

        ldtr_wr.sel_in <= x"0018";          -- Selector 3, TI=0, RPL=0
        ldtr_wr.wr_sel <= '1';
        wait for CLK_PERIOD;
        ldtr_wr.wr_sel <= '0';
        wait for 1 ns;

        check_reg16(ldtr_rd.sel, x"0018", "LDTR selector after write");

        -----------------------------------------------------------------
        -- Test 5: Write LDTR descriptor cache
        -----------------------------------------------------------------
        report "Test 5: Write LDTR descriptor";

        test_desc.selector  := x"0018";
        test_desc.base      := x"00300000";
        test_desc.seg_limit := x"00FFF";
        test_desc.rights    := x"82";     -- Present, LDT type

        ldtr_wr.desc_out <= test_desc;
        ldtr_wr.wr_desc  <= '1';
        wait for CLK_PERIOD;
        ldtr_wr.wr_desc  <= '0';
        wait for 1 ns;

        check_reg32(ldtr_rd.base, x"00300000", "LDTR base after desc write");

        -----------------------------------------------------------------
        -- Test 6: Write TR selector (LTR)
        -----------------------------------------------------------------
        report "Test 6: Write TR selector";

        tr_wr.sel_in <= x"0028";            -- Selector 5, TI=0, RPL=0
        tr_wr.wr_sel <= '1';
        wait for CLK_PERIOD;
        tr_wr.wr_sel <= '0';
        wait for 1 ns;

        check_reg16(tr_rd.sel, x"0028", "TR selector after write");

        -----------------------------------------------------------------
        -- Test 7: Write TR descriptor cache
        -----------------------------------------------------------------
        report "Test 7: Write TR descriptor";

        test_desc.selector  := x"0028";
        test_desc.base      := x"00400000";
        test_desc.seg_limit := x"00067";  -- 104 bytes minimum TSS
        test_desc.rights    := x"89";     -- Present, TSS type (available)

        tr_wr.desc_out <= test_desc;
        tr_wr.wr_desc  <= '1';
        wait for CLK_PERIOD;
        tr_wr.wr_desc  <= '0';
        wait for 1 ns;

        check_reg32(tr_rd.base, x"00400000", "TR base after desc write");

        -----------------------------------------------------------------
        -- Test 7b: 20-bit TR limit preserved (not truncated to 16-bit)
        -----------------------------------------------------------------
        report "Test 7b: TR 20-bit limit";

        test_desc.selector  := x"0028";
        test_desc.base      := x"00400000";
        test_desc.seg_limit := x"F0067";  -- Upper 4 bits set (I/O bitmap TSS)
        test_desc.rights    := x"89";

        tr_wr.desc_out <= test_desc;
        tr_wr.wr_desc  <= '1';
        wait for CLK_PERIOD;
        tr_wr.wr_desc  <= '0';
        wait for 1 ns;

        check(tr_rd.lim = x"F0067",
            "TR 20-bit limit: expected F0067 got " & to_hstring(tr_rd.lim));

        -----------------------------------------------------------------
        -- Test 7c: 20-bit LDTR limit preserved
        -----------------------------------------------------------------
        report "Test 7c: LDTR 20-bit limit";

        test_desc.selector  := x"0018";
        test_desc.base      := x"00300000";
        test_desc.seg_limit := x"A1234";  -- Upper 4 bits set
        test_desc.rights    := x"82";

        ldtr_wr.desc_out <= test_desc;
        ldtr_wr.wr_desc  <= '1';
        wait for CLK_PERIOD;
        ldtr_wr.wr_desc  <= '0';
        wait for 1 ns;

        check(ldtr_rd.lim = x"A1234",
            "LDTR 20-bit limit: expected A1234 got " & to_hstring(ldtr_rd.lim));

        -----------------------------------------------------------------
        -- Test 8: Verify GDTR unchanged by IDTR writes
        -----------------------------------------------------------------
        report "Test 8: Independence check";

        check_reg16(gdtr_rd.limit, x"0017", "GDTR limit unchanged");
        check_reg32(gdtr_rd.base, x"00100000", "GDTR base unchanged");

        -----------------------------------------------------------------
        -- Test 9: Reset clears all
        -----------------------------------------------------------------
        report "Test 9: Reset";

        rst <= '1';
        wait for CLK_PERIOD;
        rst <= '0';
        wait for 1 ns;

        check_reg16(gdtr_rd.limit, x"FFFF", "GDTR limit reset again");
        check_reg32(gdtr_rd.base, x"00000000", "GDTR base reset again");
        check_reg16(idtr_rd.limit, x"03FF", "IDTR limit reset again");
        check_reg16(ldtr_rd.sel, x"0000", "LDTR selector reset again");
        check_reg16(tr_rd.sel, x"0000", "TR selector reset again");

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 2;
        std.env.stop(0);
    end process;

end architecture sim;
