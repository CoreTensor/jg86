-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 AXI4 Width Converter (32-bit → 128-bit)
-- VHDL-2008
--
-- Upsizes i686's 32-bit AXI4 data interface to 128-bit crossbar interface.
-- Addresses are 64-bit on both sides (passthrough).
--
-- Features:
--   - Single-beat read: route address, extract correct lane from 128-bit
--   - Single-beat write: place 32-bit data in correct lane with byte enables
--   - Address passthrough: 64-bit on both sides
--   - Pass-through for control signals (ID, burst, cache, etc.)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.jg86_axi4_pkg.all;
use work.axi4_pkg.all;
use work.safe_numeric_pkg.all;

entity axi4_width_32to128 is
    port (
        clk   : in  std_logic;
        rst_n : in  std_logic;

        -- 32-bit master interface (from i686)
        m32_out : in  axi4_master_out_t;
        m32_in  : out axi4_slave_out_t;

        -- 128-bit master interface (to crossbar)
        m128_out : out axi4_m2s_t;
        m128_in  : in  axi4_s2m_t
    );
end entity axi4_width_32to128;

architecture rtl of axi4_width_32to128 is

    -- Latch the byte lane selector from address for read data extraction
    signal rd_lane : std_logic_vector(1 downto 0) := "00";  -- Which 32-bit lane (0-3)
    signal rd_active : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Address Passthrough (both sides 64-bit)
    ---------------------------------------------------------------------------
    m128_out.awaddr <= m32_out.awaddr;
    m128_out.araddr <= m32_out.araddr;

    ---------------------------------------------------------------------------
    -- Write Address Channel (passthrough with zero-extension)
    ---------------------------------------------------------------------------
    m128_out.awid    <= m32_out.awid;
    m128_out.awlen   <= m32_out.awlen;
    m128_out.awsize  <= m32_out.awsize;  -- Keep original size (32-bit)
    m128_out.awburst <= m32_out.awburst;
    m128_out.awlock  <= m32_out.awlock;
    m128_out.awcache <= m32_out.awcache;
    m128_out.awprot  <= m32_out.awprot;
    m128_out.awqos   <= m32_out.awqos;
    m128_out.awvalid <= m32_out.awvalid;

    m32_in.awready <= m128_in.awready;

    ---------------------------------------------------------------------------
    -- Write Data Channel (place data in correct 32-bit lane)
    ---------------------------------------------------------------------------
    process(m32_out.awaddr, m32_out.wdata, m32_out.wstrb)
        variable lane : natural range 0 to 3;
    begin
        -- Determine lane from address bits [3:2]
        lane := safe_to_nat(unsigned(m32_out.awaddr(3 downto 2)));

        -- Default: all zeros
        m128_out.wdata <= (others => '0');
        m128_out.wstrb <= (others => '0');

        -- Place data and strobes in correct lane
        case lane is
            when 0 =>
                m128_out.wdata(31 downto 0)   <= m32_out.wdata;
                m128_out.wstrb(3 downto 0)    <= m32_out.wstrb;
            when 1 =>
                m128_out.wdata(63 downto 32)  <= m32_out.wdata;
                m128_out.wstrb(7 downto 4)    <= m32_out.wstrb;
            when 2 =>
                m128_out.wdata(95 downto 64)  <= m32_out.wdata;
                m128_out.wstrb(11 downto 8)   <= m32_out.wstrb;
            when 3 =>
                m128_out.wdata(127 downto 96) <= m32_out.wdata;
                m128_out.wstrb(15 downto 12)  <= m32_out.wstrb;
        end case;
    end process;

    m128_out.wlast  <= m32_out.wlast;
    m128_out.wvalid <= m32_out.wvalid;

    m32_in.wready <= m128_in.wready;

    ---------------------------------------------------------------------------
    -- Write Response Channel (passthrough)
    ---------------------------------------------------------------------------
    m128_out.bready <= m32_out.bready;

    m32_in.bid   <= m128_in.bid;
    m32_in.bresp <= m128_in.bresp;
    m32_in.bvalid <= m128_in.bvalid;

    ---------------------------------------------------------------------------
    -- Read Address Channel (passthrough with address extension)
    ---------------------------------------------------------------------------
    m128_out.arid    <= m32_out.arid;
    m128_out.arlen   <= m32_out.arlen;
    m128_out.arsize  <= m32_out.arsize;  -- Keep original size
    m128_out.arburst <= m32_out.arburst;
    m128_out.arlock  <= m32_out.arlock;
    m128_out.arcache <= m32_out.arcache;
    m128_out.arprot  <= m32_out.arprot;
    m128_out.arqos   <= m32_out.arqos;
    m128_out.arvalid <= m32_out.arvalid;

    m32_in.arready <= m128_in.arready;

    ---------------------------------------------------------------------------
    -- Track Read Lane Selection
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                rd_lane <= "00";
                rd_active <= '0';
            else
                -- Capture lane on AR handshake
                if m32_out.arvalid = '1' and m128_in.arready = '1' then
                    rd_lane <= m32_out.araddr(3 downto 2);
                    rd_active <= '1';
                end if;

                -- Clear on R handshake with rlast
                if m128_in.rvalid = '1' and m32_out.rready = '1' and m128_in.rlast = '1' then
                    rd_active <= '0';
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Read Data Channel (extract correct 32-bit lane)
    ---------------------------------------------------------------------------
    process(m128_in.rdata, rd_lane)
    begin
        case rd_lane is
            when "00" => m32_in.rdata <= m128_in.rdata(31 downto 0);
            when "01" => m32_in.rdata <= m128_in.rdata(63 downto 32);
            when "10" => m32_in.rdata <= m128_in.rdata(95 downto 64);
            when "11" => m32_in.rdata <= m128_in.rdata(127 downto 96);
            when others => m32_in.rdata <= (others => '0');
        end case;
    end process;

    m128_out.rready <= m32_out.rready;

    m32_in.rid   <= m128_in.rid;
    m32_in.rresp <= m128_in.rresp;
    m32_in.rlast <= m128_in.rlast;
    m32_in.rvalid <= m128_in.rvalid;

end architecture rtl;
