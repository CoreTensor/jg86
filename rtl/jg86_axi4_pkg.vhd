-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86_axi4_pkg.vhd
-- Standard: VHDL-2008
-- 32-bit data AXI4 bus types for jg86 CPU internal bus.
-- Protocol constants imported from unified axi4_pkg.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.axi4_pkg.all;

package jg86_axi4_pkg is

    ---------------------------------------------------------------------------
    -- Constant Aliases (mapping old AXI4_ names to unified AXI_ names)
    ---------------------------------------------------------------------------
    constant AXI4_RESP_OKAY   : std_logic_vector(1 downto 0) := AXI_RESP_OKAY;
    constant AXI4_RESP_EXOKAY : std_logic_vector(1 downto 0) := AXI_RESP_EXOKAY;
    constant AXI4_RESP_SLVERR : std_logic_vector(1 downto 0) := AXI_RESP_SLVERR;
    constant AXI4_RESP_DECERR : std_logic_vector(1 downto 0) := AXI_RESP_DECERR;

    constant AXI4_BURST_FIXED : std_logic_vector(1 downto 0) := AXI_BURST_FIXED;
    constant AXI4_BURST_INCR  : std_logic_vector(1 downto 0) := AXI_BURST_INCR;
    constant AXI4_BURST_WRAP  : std_logic_vector(1 downto 0) := AXI_BURST_WRAP;

    constant AXI4_LEN_1  : std_logic_vector(7 downto 0) := AXI_LEN_1;
    constant AXI4_LEN_2  : std_logic_vector(7 downto 0) := AXI_LEN_2;
    constant AXI4_LEN_4  : std_logic_vector(7 downto 0) := AXI_LEN_4;
    constant AXI4_LEN_8  : std_logic_vector(7 downto 0) := AXI_LEN_8;
    constant AXI4_LEN_16 : std_logic_vector(7 downto 0) := AXI_LEN_16;

    constant AXI4_SIZE_1  : std_logic_vector(2 downto 0) := AXI_SIZE_1;
    constant AXI4_SIZE_2  : std_logic_vector(2 downto 0) := AXI_SIZE_2;
    constant AXI4_SIZE_4  : std_logic_vector(2 downto 0) := AXI_SIZE_4;
    constant AXI4_SIZE_8  : std_logic_vector(2 downto 0) := AXI_SIZE_8;
    constant AXI4_SIZE_16 : std_logic_vector(2 downto 0) := AXI_SIZE_16;
    constant AXI4_SIZE_32 : std_logic_vector(2 downto 0) := AXI_SIZE_32;

    constant AXI4_LOCK_NORMAL    : std_logic := AXI_LOCK_NORMAL;
    constant AXI4_LOCK_EXCLUSIVE : std_logic := AXI_LOCK_EXCLUSIVE;

    constant AXI4_CACHE_DEVICE_NON_BUF : std_logic_vector(3 downto 0) := AXI_CACHE_DEVICE_NON_BUF;
    constant AXI4_CACHE_DEVICE_BUF     : std_logic_vector(3 downto 0) := AXI_CACHE_DEVICE_BUF;

    constant AXI4_PROT_UNPRIV_SEC_DATA : std_logic_vector(2 downto 0) := AXI_PROT_UNPRIV_SEC_DATA;
    constant AXI4_PROT_PRIV_SEC_DATA   : std_logic_vector(2 downto 0) := AXI_PROT_PRIV_SEC_DATA;
    constant AXI4_PROT_UNPRIV_SEC_INST : std_logic_vector(2 downto 0) := "100";

    ---------------------------------------------------------------------------
    -- 32-bit AXI4-Full Master Output (Master -> Slave)
    ---------------------------------------------------------------------------
    type axi4_master_out_t is record
        -- Write address channel (AW)
        awid    : std_logic_vector(AXI4_ID_WIDTH-1 downto 0);
        awaddr  : std_logic_vector(63 downto 0);
        awlen   : std_logic_vector(7 downto 0);
        awsize  : std_logic_vector(2 downto 0);
        awburst : std_logic_vector(1 downto 0);
        awlock  : std_logic;
        awcache : std_logic_vector(3 downto 0);
        awprot  : std_logic_vector(2 downto 0);
        awqos   : std_logic_vector(3 downto 0);
        awvalid : std_logic;
        -- Write data channel (W)
        wdata   : std_logic_vector(31 downto 0);
        wstrb   : std_logic_vector(3 downto 0);
        wlast   : std_logic;
        wvalid  : std_logic;
        -- Write response channel (B) - master side
        bready  : std_logic;
        -- Read address channel (AR)
        arid    : std_logic_vector(AXI4_ID_WIDTH-1 downto 0);
        araddr  : std_logic_vector(63 downto 0);
        arlen   : std_logic_vector(7 downto 0);
        arsize  : std_logic_vector(2 downto 0);
        arburst : std_logic_vector(1 downto 0);
        arlock  : std_logic;
        arcache : std_logic_vector(3 downto 0);
        arprot  : std_logic_vector(2 downto 0);
        arqos   : std_logic_vector(3 downto 0);
        arvalid : std_logic;
        -- Read data channel (R) - master side
        rready  : std_logic;
    end record axi4_master_out_t;

    ---------------------------------------------------------------------------
    -- 32-bit AXI4-Full Slave Output (Slave -> Master)
    ---------------------------------------------------------------------------
    type axi4_slave_out_t is record
        awready : std_logic;
        wready  : std_logic;
        bid     : std_logic_vector(AXI4_ID_WIDTH-1 downto 0);
        bresp   : std_logic_vector(1 downto 0);
        bvalid  : std_logic;
        arready : std_logic;
        rid     : std_logic_vector(AXI4_ID_WIDTH-1 downto 0);
        rdata   : std_logic_vector(31 downto 0);
        rresp   : std_logic_vector(1 downto 0);
        rlast   : std_logic;
        rvalid  : std_logic;
    end record axi4_slave_out_t;

    ---------------------------------------------------------------------------
    -- Initial/Reset Values
    ---------------------------------------------------------------------------
    constant AXI4_MASTER_OUT_INIT : axi4_master_out_t := (
        awid     => (others => '0'),
        awaddr   => (others => '0'),
        awlen    => AXI4_LEN_1,
        awsize   => AXI4_SIZE_4,
        awburst  => AXI4_BURST_INCR,
        awlock   => AXI4_LOCK_NORMAL,
        awcache  => AXI4_CACHE_DEVICE_NON_BUF,
        awprot   => AXI4_PROT_UNPRIV_SEC_DATA,
        awqos    => (others => '0'),
        awvalid  => '0',
        wdata    => (others => '0'),
        wstrb    => (others => '0'),
        wlast    => '1',
        wvalid   => '0',
        bready   => '0',
        arid     => (others => '0'),
        araddr   => (others => '0'),
        arlen    => AXI4_LEN_1,
        arsize   => AXI4_SIZE_4,
        arburst  => AXI4_BURST_INCR,
        arlock   => AXI4_LOCK_NORMAL,
        arcache  => AXI4_CACHE_DEVICE_NON_BUF,
        arprot   => AXI4_PROT_UNPRIV_SEC_DATA,
        arqos    => (others => '0'),
        arvalid  => '0',
        rready   => '0'
    );

    constant AXI4_SLAVE_OUT_INIT : axi4_slave_out_t := (
        awready => '0',
        wready  => '0',
        bid     => (others => '0'),
        bresp   => AXI4_RESP_OKAY,
        bvalid  => '0',
        arready => '0',
        rid     => (others => '0'),
        rdata   => (others => '0'),
        rresp   => AXI4_RESP_OKAY,
        rlast   => '1',
        rvalid  => '0'
    );

    ---------------------------------------------------------------------------
    -- Byte Strobe Helpers (32-bit bus specific)
    ---------------------------------------------------------------------------
    function axi4_strb_byte(addr : std_logic_vector(1 downto 0)) return std_logic_vector;
    function axi4_strb_half(addr : std_logic_vector(1 downto 0)) return std_logic_vector;
    constant AXI4_STRB_WORD : std_logic_vector(3 downto 0) := "1111";

    ---------------------------------------------------------------------------
    -- Protocol Helpers (delegate to axi4_pkg)
    ---------------------------------------------------------------------------
    function axi4_burst_increment(size : std_logic_vector(2 downto 0)) return natural;
    function axi4_burst_beats(len : std_logic_vector(7 downto 0)) return natural;

end package jg86_axi4_pkg;

package body jg86_axi4_pkg is

    function axi4_strb_byte(addr : std_logic_vector(1 downto 0)) return std_logic_vector is
    begin
        case addr is
            when "00"   => return "0001";
            when "01"   => return "0010";
            when "10"   => return "0100";
            when "11"   => return "1000";
            when others => return "0001";
        end case;
    end function;

    function axi4_strb_half(addr : std_logic_vector(1 downto 0)) return std_logic_vector is
    begin
        case addr(1) is
            when '0'    => return "0011";
            when '1'    => return "1100";
            when others => return "0011";
        end case;
    end function;

    function axi4_burst_increment(size : std_logic_vector(2 downto 0)) return natural is
    begin
        return axi_burst_increment(size);
    end function;

    function axi4_burst_beats(len : std_logic_vector(7 downto 0)) return natural is
    begin
        return axi_burst_beats(len);
    end function;

end package body jg86_axi4_pkg;
