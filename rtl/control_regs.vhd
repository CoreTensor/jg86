-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Control Registers (CR0, CR2, CR3, CR4)
-- VHDL-2008
--
-- Implements the x86 control registers for protected mode and paging.
-- CR0: Mode control (PE, PG, etc.)
-- CR2: Page fault linear address
-- CR3: Page directory base register (PDBR)
-- CR4: Extension control (PSE, PGE, etc.)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity control_regs is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- Read port (asynchronous)
        rd_addr     : in  cr_addr_t;
        rd_data     : out word_t;

        -- Write port (synchronous)
        wr_en       : in  std_logic;
        wr_addr     : in  cr_addr_t;
        wr_data     : in  word_t;

        -- Direct read outputs for common signals
        cr0_out     : out word_t;
        cr2_out     : out word_t;
        cr3_out     : out word_t;
        cr4_out     : out word_t;

        -- Decoded mode signals
        pe_out      : out std_logic;   -- Protected mode enable (CR0.PE)
        pg_out      : out std_logic;   -- Paging enable (CR0.PG)
        wp_out      : out std_logic;   -- Write protect (CR0.WP)
        pae_out     : out std_logic;   -- Physical address extension (CR4.PAE)
        pse_out     : out std_logic;   -- Page size extensions (CR4.PSE)
        pge_out     : out std_logic;   -- Page global enable (CR4.PGE)

        -- FPU control signals
        em_out      : out std_logic;   -- FPU emulation (CR0.EM)
        ts_out      : out std_logic;   -- Task switched (CR0.TS)
        mp_out      : out std_logic;   -- Monitor coprocessor (CR0.MP)
        ne_out      : out std_logic    -- Numeric error (CR0.NE)
    );
end entity control_regs;

architecture rtl of control_regs is

    -- Control registers
    signal cr0_r : word_t := CR0_RESET;
    signal cr2_r : word_t := (others => '0');
    signal cr3_r : word_t := (others => '0');
    signal cr4_r : word_t := CR4_RESET;

begin

    ---------------------------------------------------------------------------
    -- Synchronous Write Process
    ---------------------------------------------------------------------------
    process(clk)
        variable wr_val : word_t;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                cr0_r <= CR0_RESET;
                cr2_r <= (others => '0');
                cr3_r <= (others => '0');
                cr4_r <= CR4_RESET;
            elsif wr_en = '1' then
                case wr_addr is
                    when CR_0 =>
                        -- CR0: Enforce reserved bits stay 0, ET stays 1
                        wr_val := wr_data;
                        wr_val := wr_val and not CR0_RESERVED_MASK;  -- Clear reserved
                        wr_val(CR0_ET) := '1';  -- ET always 1 on i486+
                        cr0_r <= wr_val;

                    when CR_2 =>
                        -- CR2: Page fault linear address (fully writable)
                        cr2_r <= wr_data;

                    when CR_3 =>
                        -- CR3: Clear reserved bits, enforce alignment
                        -- PAE mode: bits [4:0] must be 0 (32-byte aligned PDPT)
                        -- Non-PAE: bits [11:0] cleared by mask (4KB aligned)
                        wr_val := wr_data;
                        wr_val := wr_val and not CR3_RESERVED_MASK;
                        if cr4_r(CR4_PAE) = '1' then
                            -- PAE: enforce 32-byte alignment (clear bits [4:0])
                            wr_val(4 downto 0) := "00000";
                        end if;
                        cr3_r <= wr_val;

                    when CR_4 =>
                        -- CR4: Clear reserved bits
                        wr_val := wr_data;
                        wr_val := wr_val and not CR4_RESERVED_MASK;
                        cr4_r <= wr_val;

                    when others =>
                        -- CR1, CR5-CR7: Reserved, writes ignored
                        null;
                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Asynchronous Read Port
    ---------------------------------------------------------------------------
    process(all)
    begin
        case rd_addr is
            when CR_0   => rd_data <= cr0_r;
            when CR_2   => rd_data <= cr2_r;
            when CR_3   => rd_data <= cr3_r;
            when CR_4   => rd_data <= cr4_r;
            when others => rd_data <= (others => '0');  -- CR1, CR5-7 return 0
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Direct Outputs
    ---------------------------------------------------------------------------
    cr0_out <= cr0_r;
    cr2_out <= cr2_r;
    cr3_out <= cr3_r;
    cr4_out <= cr4_r;

    -- Decoded mode signals
    pe_out  <= cr0_r(CR0_PE);
    pg_out  <= cr0_r(CR0_PG);
    wp_out  <= cr0_r(CR0_WP);
    pae_out <= cr4_r(CR4_PAE);
    pse_out <= cr4_r(CR4_PSE);
    pge_out <= cr4_r(CR4_PGE);

    -- FPU control signals
    em_out  <= cr0_r(CR0_EM);
    ts_out  <= cr0_r(CR0_TS);
    mp_out  <= cr0_r(CR0_MP);
    ne_out  <= cr0_r(CR0_NE);

    ---------------------------------------------------------------------------
    -- PSL Assertions (Protocol Invariants) — simulation only
    ---------------------------------------------------------------------------
    -- synthesis translate_off

    -- CR0.PG=1 implies CR0.PE=1 (paging requires protected mode)
    -- psl assert always (cr0_r(CR0_PG) = '1' -> cr0_r(CR0_PE) = '1')
    --     report "PROTOCOL: CR0.PG=1 requires CR0.PE=1";
    assert not (cr0_r(CR0_PG) = '1' and cr0_r(CR0_PE) = '0')
        report "PROTOCOL VIOLATION: CR0.PG=1 requires CR0.PE=1"
        severity warning;

    -- CR3 bits 11:0 should be zero (page-aligned PDBR)
    assert (cr3_r and CR3_RESERVED_MASK) = x"00000000"
        report "PROTOCOL VIOLATION: CR3 reserved bits non-zero"
        severity warning;

    -- CR4 reserved bits must be zero
    assert (cr4_r and CR4_RESERVED_MASK) = x"00000000"
        report "PROTOCOL VIOLATION: CR4 reserved bits non-zero"
        severity warning;

    -- CR0 reserved bits must be zero (except ET)
    assert (cr0_r and CR0_RESERVED_MASK and not x"00000010") = x"00000000"
        report "PROTOCOL VIOLATION: CR0 reserved bits non-zero"
        severity warning;

    -- synthesis translate_on

end architecture rtl;
