-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Segment Register File
-- VHDL-2008
-- 6 segment registers (ES, CS, SS, DS, FS, GS) with hidden descriptor caches

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.pkg_types.all;

entity segfile is
    generic (
        -- Reset configuration for CS (Intel-spec: base=0xFFFF0000, sel=0xF000)
        -- For test harness: base=0x00000000, sel=0x0000
        G_RESET_CS_BASE : std_logic_vector(31 downto 0) := x"FFFF0000";
        G_RESET_CS_SEL  : std_logic_vector(15 downto 0) := x"F000"
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- CPU mode (0 = real mode, 1 = protected mode)
        cpu_mode    : in  std_logic;

        -- Read port 1 (for address calculation)
        rd_addr1    : in  seg_addr_t;
        rd_sel1     : out std_logic_vector(15 downto 0);  -- Visible selector
        rd_base1    : out std_logic_vector(31 downto 0);  -- Cached base
        rd_limit1   : out std_logic_vector(19 downto 0);  -- Segment limit

        -- Read port 2 (for segment prefix/overrides)
        rd_addr2    : in  seg_addr_t;
        rd_sel2     : out std_logic_vector(15 downto 0);
        rd_base2    : out std_logic_vector(31 downto 0);

        -- Write port (selector write, updates cache in real mode)
        wr_en       : in  std_logic;
        wr_addr     : in  seg_addr_t;
        wr_sel      : in  std_logic_vector(15 downto 0);  -- New selector value

        -- Protected mode write (for loading descriptors from GDT/LDT)
        wr_desc_en  : in  std_logic;
        wr_desc     : in  seg_desc_t;

        -- Default operand/address size from segment descriptors
        -- CS.D determines default code segment operand/address size
        -- SS.B determines default stack segment operand size
        cs_db       : out std_logic;   -- CS descriptor D bit (0=16-bit, 1=32-bit)
        ss_db       : out std_logic;   -- SS descriptor B bit (0=16-bit, 1=32-bit)

        -- Current Privilege Level (CPL = CS selector bits [1:0])
        cpl_out     : out std_logic_vector(1 downto 0)
    );
end entity segfile;

architecture rtl of segfile is

    -- Segment register array (6 segments)
    type seg_array_t is array (0 to 5) of seg_desc_t;
    signal seg_regs : seg_array_t := (others => SEG_DESC_RESET);

    -- Helper function: compute real mode base from selector
    function real_mode_base(selector : std_logic_vector(15 downto 0))
        return std_logic_vector is
        variable base : std_logic_vector(31 downto 0);
    begin
        -- In real mode, base = selector << 4 (selector * 16)
        base := x"000" & selector & "0000";
        return base;
    end function;

begin

    -- Synchronous write process
    process(clk)
        variable wr_idx : natural;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Reset all segments to real mode defaults
                for i in 0 to 5 loop
                    if i = to_integer(unsigned(SEG_CS)) then
                        -- CS gets configurable reset value (default: Intel-spec base=0xFFFF0000)
                        seg_regs(i).selector  <= G_RESET_CS_SEL;
                        seg_regs(i).base      <= G_RESET_CS_BASE;
                        seg_regs(i).seg_limit <= x"FFFFF";
                        seg_regs(i).rights    <= x"9B";   -- Present, DPL=0, code, execute/read
                        seg_regs(i).flags     <= "0000";  -- G=0, D/B=0 (16-bit), L=0, AVL=0
                    else
                        seg_regs(i) <= SEG_DESC_RESET;
                    end if;
                end loop;
            else
                -- Selector write (used by MOV Sreg instructions)
                if wr_en = '1' and wr_addr /= SEG_NONE then
                    wr_idx := safe_to_nat(unsigned(wr_addr));
                    if wr_idx <= 5 then
                        seg_regs(wr_idx).selector <= wr_sel;
                        if cpu_mode = '0' then
                            -- Real mode: auto-compute base from selector
                            seg_regs(wr_idx).base <= real_mode_base(wr_sel);
                            seg_regs(wr_idx).seg_limit <= x"0FFFF";  -- 64KB limit
                            seg_regs(wr_idx).rights <= x"93";       -- RW data
                            seg_regs(wr_idx).flags <= "0000";       -- D/B=0 (16-bit)
                        end if;
                        -- synthesis translate_off
                        report "SEGFILE SEL_WRITE: addr=" & to_hstring("00000" & wr_addr) &
                               " sel=" & to_hstring(wr_sel) &
                               " cpu_mode=" & std_logic'image(cpu_mode) &
                               " old_base=" & to_hstring(seg_regs(wr_idx).base);
                        -- synthesis translate_on
                    end if;
                end if;

                -- Descriptor write (for protected mode, loads from GDT/LDT)
                if wr_desc_en = '1' and wr_addr /= SEG_NONE then
                    wr_idx := safe_to_nat(unsigned(wr_addr));
                    if wr_idx <= 5 then
                        seg_regs(wr_idx) <= wr_desc;
                        -- synthesis translate_off
                        report "SEGFILE DESC_WRITE: addr=" & to_hstring("00000" & wr_addr) &
                               " flags=" & to_hstring("0000" & wr_desc.flags) &
                               " base=" & to_hstring(wr_desc.base) &
                               " sel=" & to_hstring(wr_desc.selector);
                        -- synthesis translate_on
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Read port 1 - combinational
    process(rd_addr1, seg_regs)
        variable rd_idx : natural;
    begin
        if rd_addr1 = SEG_NONE then
            rd_sel1 <= x"0000";
            rd_base1 <= x"00000000";
            rd_limit1 <= x"FFFFF";  -- Default max limit
        else
            rd_idx := safe_to_nat(unsigned(rd_addr1));
            if rd_idx <= 5 then
                rd_sel1 <= seg_regs(rd_idx).selector;
                rd_base1 <= seg_regs(rd_idx).base;
                rd_limit1 <= seg_regs(rd_idx).seg_limit;
            else
                rd_sel1 <= x"0000";
                rd_base1 <= x"00000000";
                rd_limit1 <= x"FFFFF";
            end if;
        end if;
    end process;

    -- Read port 2 - combinational
    process(rd_addr2, seg_regs)
        variable rd_idx : natural;
    begin
        if rd_addr2 = SEG_NONE then
            rd_sel2 <= x"0000";
            rd_base2 <= x"00000000";
        else
            rd_idx := safe_to_nat(unsigned(rd_addr2));
            if rd_idx <= 5 then
                rd_sel2 <= seg_regs(rd_idx).selector;
                rd_base2 <= seg_regs(rd_idx).base;
            else
                rd_sel2 <= x"0000";
                rd_base2 <= x"00000000";
            end if;
        end if;
    end process;

    -- CS.D and SS.B outputs - direct from segment register flags
    -- These determine default operand/address sizes per x86 architecture
    cs_db <= seg_regs(to_integer(unsigned(SEG_CS))).flags(SEG_FLAG_DB);
    ss_db <= seg_regs(to_integer(unsigned(SEG_SS))).flags(SEG_FLAG_DB);

    -- CPL = CS selector bits [1:0] (Current Privilege Level)
    cpl_out <= seg_regs(to_integer(unsigned(SEG_CS))).selector(1 downto 0);

end architecture rtl;
