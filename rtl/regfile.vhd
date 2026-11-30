-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 CPU Register File
-- VHDL-2008
-- 8 GPRs (EAX-EDI), EIP, EFLAGS
-- 2 asynchronous read ports, 2 synchronous write ports (wr2 wins on same-register conflict)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity regfile is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- Read port A
        rd_addr_a   : in  reg_addr_t;
        rd_data_a   : out word_t;

        -- Read port B
        rd_addr_b   : in  reg_addr_t;
        rd_data_b   : out word_t;

        -- Write port 1
        wr_en       : in  std_logic;
        wr_addr     : in  reg_addr_t;
        wr_data     : in  word_t;

        -- Write port 2 (for stack operations: ESP update)
        wr2_en      : in  std_logic;
        wr2_addr    : in  reg_addr_t;
        wr2_data    : in  word_t;

        -- Special registers (directly accessible)
        eip_out     : out word_t;
        eip_in      : in  word_t;
        eip_we      : in  std_logic;

        eflags_out  : out word_t;
        eflags_in   : in  word_t;
        eflags_we   : in  std_logic;

        -- Write-through bypass enable (active only for uop pipeline writes)
        bypass_en   : in  std_logic;

        -- Debug outputs (expose all GPRs for difftest/self-check)
        dbg_eax     : out word_t;
        dbg_ebx     : out word_t;
        dbg_ecx     : out word_t;
        dbg_edx     : out word_t;
        dbg_esi     : out word_t;
        dbg_edi     : out word_t;
        dbg_ebp     : out word_t;
        dbg_esp     : out word_t
    );
end entity regfile;

architecture rtl of regfile is

    -- GPR array (8 x 32-bit)
    type gpr_array_t is array (0 to 7) of word_t;
    signal gpr : gpr_array_t := (others => (others => '0'));

    -- Special registers
    signal eip    : word_t := (others => '0');
    signal eflags : word_t := EFLAGS_RESET;  -- Reserved bit 1 always set

begin

    ---------------------------------------------------------------------------
    -- Synchronous Write Process
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Reset all GPRs (EDX = 0x652 for CPU ID compatibility with QEMU)
                gpr <= (others => (others => '0'));
                gpr(2) <= x"00000652";  -- EDX: BIOS boot status / CPU type (matches QEMU)
                eip <= (others => '0');
                eflags <= EFLAGS_RESET;  -- Reserved bit 1 always set
            else
                -- GPR write ports (both can write simultaneously to different regs)
                -- When both write same register, wr2 wins (for XCHG edge case)
                if wr_en = '1' and wr2_en = '1' then
                    -- Dual write: both ports active (XCHG instruction)
                    if wr_addr = wr2_addr then
                        -- Same register: wr2 wins
                        gpr(safe_to_nat(wr2_addr)) <= wr2_data;
                    else
                        -- Different registers: both write
                        gpr(safe_to_nat(wr_addr)) <= wr_data;
                        gpr(safe_to_nat(wr2_addr)) <= wr2_data;
                    end if;
                elsif wr2_en = '1' then
                    gpr(safe_to_nat(wr2_addr)) <= wr2_data;
                elsif wr_en = '1' then
                    gpr(safe_to_nat(wr_addr)) <= wr_data;
                    -- synthesis translate_off
                    report "REGFILE: GPR[" & integer'image(safe_to_nat(wr_addr)) &
                           "] write=" & to_hstring(wr_data);
                    -- synthesis translate_on
                end if;

                -- Assertion: warn if both ports write same register (shouldn't happen in practice)
                -- synthesis translate_off
                assert not (wr_en = '1' and wr2_en = '1' and wr_addr = wr2_addr)
                    report "REGFILE: Simultaneous write to same register (addr=" &
                           integer'image(safe_to_nat(wr_addr)) & ")"
                    severity warning;
                -- synthesis translate_on

                -- EIP write
                if eip_we = '1' then
                    eip <= eip_in;
                end if;

                -- EFLAGS write (preserve reserved bit 1)
                if eflags_we = '1' then
                    eflags <= eflags_in or EFLAGS_RESET;
                    -- synthesis translate_off
                    report "REGFILE: EFLAGS write=" & to_hstring(eflags_in or EFLAGS_RESET) &
                           " ZF=" & std_logic'image(eflags_in(6));
                    -- synthesis translate_on
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Asynchronous Read Ports
    ---------------------------------------------------------------------------
    -- Write-through bypass: return about-to-be-written value during WB cycle.
    -- Gated by bypass_en to avoid corrupting executor reads (executor reads and
    -- writes same register on same cycle; bypass would return new value too early).
    -- wr2 priority matches synchronous write priority (wr2 wins on conflict).
    rd_data_a <= wr2_data when bypass_en = '1' and wr2_en = '1' and wr2_addr = rd_addr_a else
                 wr_data  when bypass_en = '1' and wr_en = '1'  and wr_addr = rd_addr_a  else
                 gpr(safe_to_nat(rd_addr_a));
    rd_data_b <= wr2_data when bypass_en = '1' and wr2_en = '1' and wr2_addr = rd_addr_b else
                 wr_data  when bypass_en = '1' and wr_en = '1'  and wr_addr = rd_addr_b  else
                 gpr(safe_to_nat(rd_addr_b));

    -- Special register outputs
    eip_out    <= eip;
    eflags_out <= (eflags_in or EFLAGS_RESET) when bypass_en = '1' and eflags_we = '1' else eflags;

    -- Debug outputs (direct access to GPR array)
    dbg_eax <= gpr(0);  -- REG_EAX = "000"
    dbg_ecx <= gpr(1);  -- REG_ECX = "001"
    dbg_edx <= gpr(2);  -- REG_EDX = "010"
    dbg_ebx <= gpr(3);  -- REG_EBX = "011"
    dbg_esp <= gpr(4);  -- REG_ESP = "100"
    dbg_ebp <= gpr(5);  -- REG_EBP = "101"
    dbg_esi <= gpr(6);  -- REG_ESI = "110"
    dbg_edi <= gpr(7);  -- REG_EDI = "111"

end architecture rtl;
