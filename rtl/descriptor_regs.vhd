-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Descriptor Table Registers (GDTR, IDTR, LDTR, TR)
-- VHDL-2008
--
-- Implements the x86 descriptor table registers for protected mode.
-- GDTR: Global Descriptor Table Register (48-bit: 16-bit limit + 32-bit base)
-- IDTR: Interrupt Descriptor Table Register (48-bit: 16-bit limit + 32-bit base)
-- LDTR: Local Descriptor Table Register (16-bit selector + cached descriptor)
-- TR:   Task Register (16-bit selector + cached descriptor)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity descriptor_regs is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- GDTR interface
        gdtr_wr     : in  dtr_write_t;
        gdtr_rd     : out dtr_read_t;

        -- IDTR interface
        idtr_wr     : in  dtr_write_t;
        idtr_rd     : out dtr_read_t;

        -- LDTR interface (selector + cached descriptor)
        ldtr_wr     : in  sys_seg_access_t;
        ldtr_rd     : out sys_seg_read_t;

        -- TR interface (selector + cached descriptor)
        tr_wr       : in  sys_seg_access_t;
        tr_rd       : out sys_seg_read_t
    );
end entity descriptor_regs;

architecture rtl of descriptor_regs is

    -- GDTR (reset: limit=0xFFFF, base=0 to match real mode IVT)
    signal gdtr_limit_r : std_logic_vector(15 downto 0) := x"FFFF";
    signal gdtr_base_r  : word_t := (others => '0');

    -- IDTR (reset: limit=0x3FF, base=0 for real mode IVT at 0x0000:0x0000)
    signal idtr_limit_r : std_logic_vector(15 downto 0) := x"03FF";
    signal idtr_base_r  : word_t := (others => '0');

    -- LDTR (reset: selector=0, marks as invalid)
    signal ldtr_sel_r   : std_logic_vector(15 downto 0) := (others => '0');
    signal ldtr_desc_r  : seg_desc_t := SEG_DESC_RESET;

    -- TR (reset: selector=0, invalid)
    signal tr_sel_r     : std_logic_vector(15 downto 0) := (others => '0');
    signal tr_desc_r    : seg_desc_t := SEG_DESC_RESET;

begin

    ---------------------------------------------------------------------------
    -- Synchronous Write Process
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Reset GDTR
                gdtr_limit_r <= x"FFFF";
                gdtr_base_r  <= (others => '0');

                -- Reset IDTR (real mode IVT)
                idtr_limit_r <= x"03FF";  -- 256 vectors * 4 bytes = 1024 bytes
                idtr_base_r  <= (others => '0');

                -- Reset LDTR
                ldtr_sel_r  <= (others => '0');
                ldtr_desc_r <= SEG_DESC_RESET;

                -- Reset TR
                tr_sel_r  <= (others => '0');
                tr_desc_r <= SEG_DESC_RESET;

            else
                -- GDTR write (from LGDT instruction)
                if gdtr_wr.wr_en = '1' then
                    gdtr_limit_r <= gdtr_wr.limit;
                    gdtr_base_r  <= gdtr_wr.base;
                end if;

                -- IDTR write (from LIDT instruction)
                if idtr_wr.wr_en = '1' then
                    idtr_limit_r <= idtr_wr.limit;
                    idtr_base_r  <= idtr_wr.base;
                end if;

                -- LDTR writes
                if ldtr_wr.wr_sel = '1' then
                    ldtr_sel_r <= ldtr_wr.sel_in;
                end if;
                if ldtr_wr.wr_desc = '1' then
                    ldtr_desc_r <= ldtr_wr.desc_out;
                end if;

                -- TR writes
                if tr_wr.wr_sel = '1' then
                    tr_sel_r <= tr_wr.sel_in;
                end if;
                if tr_wr.wr_desc = '1' then
                    tr_desc_r <= tr_wr.desc_out;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    gdtr_rd.limit  <= gdtr_limit_r;
    gdtr_rd.base   <= gdtr_base_r;

    idtr_rd.limit  <= idtr_limit_r;
    idtr_rd.base   <= idtr_base_r;

    ldtr_rd.sel    <= ldtr_sel_r;
    ldtr_rd.base   <= ldtr_desc_r.base;
    ldtr_rd.lim    <= ldtr_desc_r.seg_limit;
    ldtr_rd.rights <= (others => '0');

    tr_rd.sel      <= tr_sel_r;
    tr_rd.base     <= tr_desc_r.base;
    tr_rd.lim      <= tr_desc_r.seg_limit;
    tr_rd.rights   <= tr_desc_r.rights;

    ---------------------------------------------------------------------------
    -- PSL Assertions (Protocol Invariants) — simulation only
    ---------------------------------------------------------------------------
    -- synthesis translate_off

    -- GDTR limit should be >= 7 (at least null descriptor)
    assert not (gdtr_limit_r < x"0007")
        report "PROTOCOL WARNING: GDTR limit < 7 (no valid descriptors)"
        severity warning;

    -- TR selector TI bit should be 0 (TSS always in GDT)
    assert not (tr_sel_r(2) = '1')
        report "PROTOCOL VIOLATION: TR selector has TI=1 (must be in GDT)"
        severity warning;

    -- synthesis translate_on

end architecture rtl;
