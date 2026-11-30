-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 (i686) Minimal FPGA Top — ECP5-5G Evaluation Board
-- VHDL-2008
--
-- Minimal wrapper: cpu_core + width converter + boot ROM only.
-- NO crossbar, NO soc_infra, NO DRAM, NO PCI — absolute minimum for FPGA.
--
-- Board: Lattice ECP5-5G-EVN (LFE5UM5G-85F-8CABGA381)
-- Config: 1 core, boot ROM only (BRAM), I/O port POST code LEDs
--
-- Memory map (32-bit physical, i686 boots in real mode):
--   0xFFFF0000 - 0xFFFFFFFF : Boot ROM (4KB BRAM, aliased)
--   Everything else         : DECERR (no DRAM)
--
-- I/O Port GPIO: x86 boots in 16-bit real mode (cannot reach MMIO above 1MB).
-- Port 0x80 (POST diagnostic code) → 8-bit LED register.
-- Software writes via OUT dx, al — works immediately, no protected mode needed.
--
-- LED Debug Map (active-low):
--   LED7 (D12):        Heartbeat (~0.5 Hz blink, proves PLL + fabric alive)
--   LED6..0 (D11..D5): I/O port GPIO[6:0] — 7-bit POST code

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.axi4_pkg.all;

entity jg86_ecp5_top is
    port (
        sys_clk  : in  std_logic;                      -- 15 MHz from PLL
        pll_lock : in  std_logic;                      -- PLL lock indicator
        led_o    : out std_logic_vector(7 downto 0)    -- Active-low LEDs
    );
end entity jg86_ecp5_top;

architecture rtl of jg86_ecp5_top is

    -- Reset
    signal rst_n     : std_logic := '0';
    signal rst       : std_logic;
    signal rst_sync  : std_logic_vector(1 downto 0) := "00";
    signal rst_cnt   : unsigned(4 downto 0) := (others => '0');

    -- Core AXI (32-bit)
    signal core_axi_out : axi4_master_out_t;
    signal core_axi_in  : axi4_slave_out_t;

    -- Boot ROM AXI (128-bit, from width converter)
    signal rom_axi_in  : axi4_m2s_t;
    signal rom_axi_out : axi4_s2m_t;

    -- I/O port bus
    signal io_addr     : std_logic_vector(15 downto 0);
    signal io_data_out : word_t;
    signal io_data_in  : word_t := (others => '0');
    signal io_read     : std_logic;
    signal io_write    : std_logic;

    -- I/O port GPIO register (POST code on port 0x80)
    signal io_gpio : std_logic_vector(7 downto 0) := (others => '0');

    -- Debug: heartbeat counter (~0.5 Hz blink at 15 MHz)
    signal heartbeat_cnt : unsigned(23 downto 0) := (others => '0');

begin

    rst <= not rst_n;

    ---------------------------------------------------------------------------
    -- Reset synchronizer: hold reset until PLL lock + 16-cycle delay
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            rst_sync <= rst_sync(0) & pll_lock;

            if rst_sync(1) = '0' then
                rst_cnt <= (others => '0');
                rst_n <= '0';
            elsif rst_cnt(4) = '0' then
                rst_cnt <= rst_cnt + 1;
                rst_n <= '0';
            else
                rst_n <= '1';
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Debug: heartbeat counter (free-running, independent of CPU)
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            heartbeat_cnt <= heartbeat_cnt + 1;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- i686 CPU Core
    ---------------------------------------------------------------------------
    u_core : entity work.cpu_core
        generic map (
            G_CORE_ID       => 0,
            G_NUM_CORES     => 1,
            -- Intel-spec reset vector: 0xFFFFFFF0 = CS.base 0xFFFF0000 + EIP 0xFFF0
            G_RESET_CS_BASE => x"FFFF0000",
            G_RESET_CS_SEL  => x"F000",
            G_RESET_EIP     => x"0000FFF0"
        )
        port map (
            clk         => sys_clk,
            rst         => rst,

            axi_mem_out => core_axi_out,
            axi_mem_in  => core_axi_in,

            a20_enable  => '1',

            halted      => open,
            eip_out     => open,
            eflags_out  => open,

            dbg_eax_out => open,
            dbg_ebx_out => open,
            dbg_ecx_out => open,
            dbg_edx_out => open,
            dbg_esi_out => open,
            dbg_edi_out => open,
            dbg_ebp_out => open,
            dbg_esp_out => open,
            dbg_cr0_out => open,
            dbg_cr2_out => open,
            dbg_cr3_out => open,
            dbg_cr4_out => open,
            dbg_gdtr_base  => open,
            dbg_gdtr_limit => open,
            dbg_idtr_base  => open,
            dbg_idtr_limit => open,

            io_addr     => io_addr,
            io_data_out => io_data_out,
            io_data_in  => io_data_in,
            io_read     => io_read,
            io_write    => io_write,
            io_ready    => '1',

            bus_lock_hold => open,

            snoop_req   => '0',
            snoop_addr  => (others => '0'),
            snoop_inv   => '0',
            snoop_ack   => open,

            clflush_req  => open,
            clflush_addr => open,
            clflush_ack  => '1',

            intr        => '0',
            intr_vector => x"00",
            nmi         => '0',
            intr_ack    => open
        );

    ---------------------------------------------------------------------------
    -- I/O Port Handler: POST code port 0x80 → GPIO LEDs
    ---------------------------------------------------------------------------
    process(sys_clk)
    begin
        if rising_edge(sys_clk) then
            if rst = '1' then
                io_gpio <= (others => '0');
            elsif io_write = '1' and io_addr = x"0080" then
                io_gpio <= io_data_out(7 downto 0);
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Width Converter (32-bit cpu_core → 128-bit boot ROM)
    ---------------------------------------------------------------------------
    u_width_conv : entity work.axi4_width_32to128
        port map (
            clk      => sys_clk,
            rst_n    => rst_n,
            m32_out  => core_axi_out,
            m32_in   => core_axi_in,
            m128_out => rom_axi_in,
            m128_in  => rom_axi_out
        );

    ---------------------------------------------------------------------------
    -- Boot ROM (4KB BRAM, 128-bit AXI slave)
    -- Entire address space maps to boot ROM (no DRAM, no crossbar)
    ---------------------------------------------------------------------------
    u_boot_rom : entity work.boot_rom
        generic map (
            G_SIZE_BYTES => 4096
        )
        port map (
            clk     => sys_clk,
            rst_n   => rst_n,
            axi_in  => rom_axi_in,
            axi_out => rom_axi_out
        );

    ---------------------------------------------------------------------------
    -- LED Output (active-low: '0' = LED ON)
    --   LED7: Heartbeat (~0.5 Hz blink)
    --   LED6..0: I/O port GPIO[6:0] — 7-bit POST code
    ---------------------------------------------------------------------------
    led_o(7) <= not heartbeat_cnt(23);
    led_o(6 downto 0) <= not io_gpio(6 downto 0);

end architecture rtl;
