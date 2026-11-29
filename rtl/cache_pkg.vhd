-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Cache Package
-- VHDL-2008
--
-- Shared types and constants for D-cache and write buffer.
-- Follows patterns from frontend_pkg.vhd for I-cache.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

package cache_pkg is

    ---------------------------------------------------------------------------
    -- D-Cache Configuration Constants
    ---------------------------------------------------------------------------
    constant DCACHE_SIZE_BYTES   : natural := 4096;        -- 4KB total
    constant DCACHE_LINE_BYTES   : natural := 32;          -- 32B per line
    constant DCACHE_WAYS         : natural := 2;           -- 2-way set-associative
    constant DCACHE_SETS         : natural := DCACHE_SIZE_BYTES / DCACHE_WAYS / DCACHE_LINE_BYTES;  -- 64 sets
    constant DCACHE_OFFSET_BITS  : natural := log2(DCACHE_LINE_BYTES);
    constant DCACHE_INDEX_BITS   : natural := log2(DCACHE_SETS);
    constant DCACHE_TAG_BITS     : natural := 32 - DCACHE_INDEX_BITS - DCACHE_OFFSET_BITS;
    constant DCACHE_BEATS        : natural := 8;           -- 8 beats x 4 bytes = 32B

    -- D-cache line type (32 bytes = 256 bits)
    subtype dcache_line_t is std_logic_vector(DCACHE_LINE_BYTES * 8 - 1 downto 0);

    -- D-cache tag type (21 bits)
    subtype dcache_tag_t is std_logic_vector(DCACHE_TAG_BITS - 1 downto 0);

    -- D-cache index type (6 bits)
    subtype dcache_index_t is std_logic_vector(DCACHE_INDEX_BITS - 1 downto 0);

    -- D-cache offset type (5 bits)
    subtype dcache_offset_t is std_logic_vector(DCACHE_OFFSET_BITS - 1 downto 0);

    ---------------------------------------------------------------------------
    -- Write Buffer Configuration Constants
    ---------------------------------------------------------------------------
    constant WB_ENTRIES          : natural := 4;           -- 4-entry write buffer
    constant WB_ADDR_BITS        : natural := log2(WB_ENTRIES);

    ---------------------------------------------------------------------------
    -- D-Cache States
    ---------------------------------------------------------------------------
    type dcache_state_t is (
        DC_IDLE,        -- Ready for lookup
        DC_MISS_WAIT,   -- Waiting for refill request to be accepted
        DC_REFILL       -- Refilling cache line (8 beats)
    );

    ---------------------------------------------------------------------------
    -- Write Buffer States
    ---------------------------------------------------------------------------
    type wb_state_t is (
        WB_IDLE,        -- Ready for new write
        WB_WRITE,       -- Writing to memory
        WB_WRITE_WAIT   -- Waiting for write response
    );

    ---------------------------------------------------------------------------
    -- Cache Arbiter States
    ---------------------------------------------------------------------------
    type arb_state_t is (
        ARB_IDLE,       -- No transaction in progress
        ARB_WALKER,     -- Page walker transaction
        ARB_ICACHE,     -- I-cache refill
        ARB_DCACHE,     -- D-cache refill
        ARB_WRITEBUF    -- Write buffer drain
    );

    ---------------------------------------------------------------------------
    -- D-Cache Request Record
    ---------------------------------------------------------------------------
    type dcache_req_t is record
        valid    : std_logic;                              -- Request valid
        addr     : word_t;                                 -- Physical address
        is_write : std_logic;                              -- 0=read, 1=write
        wdata    : word_t;                                 -- Write data
        wstrb    : std_logic_vector(3 downto 0);           -- Byte write strobe
        lock     : std_logic;                              -- LOCK prefix (exclusive access)
    end record dcache_req_t;

    constant DCACHE_REQ_IDLE : dcache_req_t := (
        valid    => '0',
        addr     => (others => '0'),
        is_write => '0',
        wdata    => (others => '0'),
        wstrb    => "0000",
        lock     => '0'
    );

    ---------------------------------------------------------------------------
    -- D-Cache Response Record
    ---------------------------------------------------------------------------
    type dcache_resp_t is record
        hit      : std_logic;                              -- Cache hit (combinatorial)
        rdata    : word_t;                                 -- Read data
        ready    : std_logic;                              -- Response ready
        is_write : std_logic;                              -- Latched request was write
    end record dcache_resp_t;

    constant DCACHE_RESP_IDLE : dcache_resp_t := (
        hit      => '0',
        rdata    => (others => '0'),
        ready    => '0',
        is_write => '0'
    );

    ---------------------------------------------------------------------------
    -- Write Buffer Entry Record
    ---------------------------------------------------------------------------
    type wb_entry_t is record
        valid    : std_logic;                              -- Entry valid
        addr     : word_t;                                 -- Physical address (line-aligned for coalescing)
        data     : word_t;                                 -- Write data
        byte_en  : std_logic_vector(3 downto 0);           -- Byte enables
    end record wb_entry_t;

    constant WB_ENTRY_EMPTY : wb_entry_t := (
        valid    => '0',
        addr     => (others => '0'),
        data     => (others => '0'),
        byte_en  => "0000"
    );

    -- Write buffer array type
    type wb_array_t is array (0 to WB_ENTRIES - 1) of wb_entry_t;

    ---------------------------------------------------------------------------
    -- Invalidation Request Record
    ---------------------------------------------------------------------------
    type cache_inv_req_t is record
        inv_line   : std_logic;                            -- Invalidate single line
        flush_all  : std_logic;                            -- Flush entire cache
        addr       : word_t;                               -- Address for line invalidate
    end record cache_inv_req_t;

    constant CACHE_INV_NONE : cache_inv_req_t := (
        inv_line   => '0',
        flush_all  => '0',
        addr       => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Memory Ordering Request Record
    ---------------------------------------------------------------------------
    type fence_req_t is record
        mfence   : std_logic;                              -- Full memory fence
        sfence   : std_logic;                              -- Store fence
        lfence   : std_logic;                              -- Load fence (NOP in-order CPU)
    end record fence_req_t;

    constant FENCE_NONE : fence_req_t := (
        mfence   => '0',
        sfence   => '0',
        lfence   => '0'
    );

    ---------------------------------------------------------------------------
    -- D-Cache Lookup Records (ctrl <-> dcache)
    ---------------------------------------------------------------------------
    type dc_lookup_cmd_t is record
        req  : std_logic;
        addr : word_t;
    end record dc_lookup_cmd_t;

    constant DC_LOOKUP_CMD_RESET : dc_lookup_cmd_t := (
        req  => '0',
        addr => (others => '0')
    );

    type dc_lookup_resp_t is record
        hit  : std_logic;
        way  : std_logic;
        data : word_t;
    end record dc_lookup_resp_t;

    constant DC_LOOKUP_RESP_RESET : dc_lookup_resp_t := (
        hit  => '0',
        way  => '0',
        data => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- D-Cache Refill Command Record (ctrl -> dcache)
    -- refill_ready stays flat (dcache -> ctrl, single signal opposite dir)
    ---------------------------------------------------------------------------
    type dc_refill_cmd_t is record
        req   : std_logic;
        addr  : word_t;
        way   : std_logic;
        beat  : unsigned(2 downto 0);
        data  : word_t;
        valid : std_logic;
        last  : std_logic;
    end record dc_refill_cmd_t;

    constant DC_REFILL_CMD_RESET : dc_refill_cmd_t := (
        req   => '0',
        addr  => (others => '0'),
        way   => '0',
        beat  => (others => '0'),
        data  => (others => '0'),
        valid => '0',
        last  => '0'
    );

    ---------------------------------------------------------------------------
    -- D-Cache Store Command Record (ctrl -> dcache)
    -- store_hit stays flat (dcache -> ctrl)
    ---------------------------------------------------------------------------
    type dc_store_cmd_t is record
        req  : std_logic;
        addr : word_t;
        data : word_t;
        strb : std_logic_vector(3 downto 0);
    end record dc_store_cmd_t;

    constant DC_STORE_CMD_RESET : dc_store_cmd_t := (
        req  => '0',
        addr => (others => '0'),
        data => (others => '0'),
        strb => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Write Buffer Write Records (ctrl <-> wb)
    ---------------------------------------------------------------------------
    type wb_wr_cmd_t is record
        req  : std_logic;
        addr : word_t;
        data : word_t;
        strb : std_logic_vector(3 downto 0);
    end record wb_wr_cmd_t;

    constant WB_WR_CMD_RESET : wb_wr_cmd_t := (
        req  => '0',
        addr => (others => '0'),
        data => (others => '0'),
        strb => (others => '0')
    );

    type wb_wr_resp_t is record
        ready : std_logic;
        ack   : std_logic;
    end record wb_wr_resp_t;

    ---------------------------------------------------------------------------
    -- Write Buffer Forwarding Records (ctrl <-> wb)
    ---------------------------------------------------------------------------
    type wb_fwd_resp_t is record
        hit  : std_logic;
        data : word_t;
        strb : std_logic_vector(3 downto 0);
    end record wb_fwd_resp_t;

    constant WB_FWD_RESP_RESET : wb_fwd_resp_t := (
        hit  => '0',
        data => (others => '0'),
        strb => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Write Buffer Memory Write Records (wb <-> arbiter)
    ---------------------------------------------------------------------------
    type wb_mem_cmd_t is record
        req  : std_logic;
        addr : word_t;
        data : word_t;
        strb : std_logic_vector(3 downto 0);
    end record wb_mem_cmd_t;

    constant WB_MEM_CMD_RESET : wb_mem_cmd_t := (
        req  => '0',
        addr => (others => '0'),
        data => (others => '0'),
        strb => (others => '0')
    );

    type wb_mem_resp_t is record
        ack  : std_logic;
        done : std_logic;
    end record wb_mem_resp_t;

    constant WB_MEM_RESP_RESET : wb_mem_resp_t := (
        ack  => '0',
        done => '0'
    );

    ---------------------------------------------------------------------------
    -- Memory Read Records (ctrl <-> arbiter, for D-cache refill)
    ---------------------------------------------------------------------------
    type mem_rd_cmd_t is record
        req  : std_logic;
        addr : word_t;
    end record mem_rd_cmd_t;

    constant MEM_RD_CMD_RESET : mem_rd_cmd_t := (
        req  => '0',
        addr => (others => '0')
    );

    type mem_rd_resp_t is record
        ack   : std_logic;
        data  : word_t;
        valid : std_logic;
        last  : std_logic;
    end record mem_rd_resp_t;

    constant MEM_RD_RESP_RESET : mem_rd_resp_t := (
        ack   => '0',
        data  => (others => '0'),
        valid => '0',
        last  => '0'
    );

    ---------------------------------------------------------------------------
    -- Uncached Read Records (ctrl <-> arbiter)
    ---------------------------------------------------------------------------
    type uc_rd_cmd_t is record
        req  : std_logic;
        addr : word_t;
        lock : std_logic;
    end record uc_rd_cmd_t;

    constant UC_RD_CMD_RESET : uc_rd_cmd_t := (
        req  => '0',
        addr => (others => '0'),
        lock => '0'
    );

    type uc_rd_resp_t is record
        ack   : std_logic;
        data  : word_t;
        valid : std_logic;
    end record uc_rd_resp_t;

    constant UC_RD_RESP_RESET : uc_rd_resp_t := (
        ack   => '0',
        data  => (others => '0'),
        valid => '0'
    );

    ---------------------------------------------------------------------------
    -- Uncached Write Records (ctrl <-> arbiter)
    ---------------------------------------------------------------------------
    type uc_wr_cmd_t is record
        req  : std_logic;
        addr : word_t;
        data : word_t;
        strb : std_logic_vector(3 downto 0);
        lock : std_logic;
    end record uc_wr_cmd_t;

    constant UC_WR_CMD_RESET : uc_wr_cmd_t := (
        req  => '0',
        addr => (others => '0'),
        data => (others => '0'),
        strb => (others => '0'),
        lock => '0'
    );

    type uc_wr_resp_t is record
        ack  : std_logic;
        done : std_logic;
    end record uc_wr_resp_t;

    constant UC_WR_RESP_RESET : uc_wr_resp_t := (
        ack  => '0',
        done => '0'
    );

    ---------------------------------------------------------------------------
    -- Helper Functions
    ---------------------------------------------------------------------------

    -- Extract D-cache tag from physical address (bits 31:11)
    function get_dcache_tag(phys_addr : word_t) return dcache_tag_t;

    -- Extract D-cache index from physical address (bits 10:5)
    function get_dcache_index(phys_addr : word_t) return dcache_index_t;

    -- Extract D-cache line offset from physical address (bits 4:0)
    function get_dcache_offset(phys_addr : word_t) return dcache_offset_t;

    -- Get line-aligned address (clear offset bits)
    function get_line_addr(phys_addr : word_t) return word_t;

    -- Get word-aligned address within line (for beat selection)
    function get_word_offset(phys_addr : word_t) return natural;

    -- Merge bytes using byte enable mask
    function merge_bytes(old_data, new_data : word_t;
                         byte_en : std_logic_vector(3 downto 0)) return word_t;

    -- Check if address is uncacheable (MMIO region 0xFFFF_xxxx)
    function is_uncacheable(phys_addr : word_t) return std_logic;

end package cache_pkg;

package body cache_pkg is

    ---------------------------------------------------------------------------
    -- Extract D-cache tag from physical address (bits 31:11)
    ---------------------------------------------------------------------------
    function get_dcache_tag(phys_addr : word_t) return dcache_tag_t is
    begin
        return phys_addr(31 downto DCACHE_OFFSET_BITS + DCACHE_INDEX_BITS);
    end function;

    ---------------------------------------------------------------------------
    -- Extract D-cache index from physical address
    ---------------------------------------------------------------------------
    function get_dcache_index(phys_addr : word_t) return dcache_index_t is
    begin
        return phys_addr(DCACHE_OFFSET_BITS + DCACHE_INDEX_BITS - 1 downto DCACHE_OFFSET_BITS);
    end function;

    ---------------------------------------------------------------------------
    -- Extract D-cache line offset from physical address
    ---------------------------------------------------------------------------
    function get_dcache_offset(phys_addr : word_t) return dcache_offset_t is
    begin
        return phys_addr(DCACHE_OFFSET_BITS - 1 downto 0);
    end function;

    ---------------------------------------------------------------------------
    -- Get line-aligned address (clear offset bits)
    ---------------------------------------------------------------------------
    function get_line_addr(phys_addr : word_t) return word_t is
        variable result : word_t;
    begin
        result := phys_addr;
        result(DCACHE_OFFSET_BITS - 1 downto 0) := (others => '0');
        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Get word offset within line
    ---------------------------------------------------------------------------
    function get_word_offset(phys_addr : word_t) return natural is
    begin
        return safe_to_nat(unsigned(phys_addr(DCACHE_OFFSET_BITS - 1 downto 2)));
    end function;

    ---------------------------------------------------------------------------
    -- Merge bytes using byte enable mask
    ---------------------------------------------------------------------------
    function merge_bytes(old_data, new_data : word_t;
                         byte_en : std_logic_vector(3 downto 0)) return word_t is
        variable result : word_t;
    begin
        for i in 0 to 3 loop
            if byte_en(i) = '1' then
                result(i*8+7 downto i*8) := new_data(i*8+7 downto i*8);
            else
                result(i*8+7 downto i*8) := old_data(i*8+7 downto i*8);
            end if;
        end loop;
        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Check if address is uncacheable
    -- Fixed range: 0xFFFF_xxxx is MMIO
    -- (PCD/PWT from page tables handled separately)
    ---------------------------------------------------------------------------
    function is_uncacheable(phys_addr : word_t) return std_logic is
    begin
        if phys_addr(31 downto 16) = x"FFFF" then
            return '1';
        else
            return '0';
        end if;
    end function;

end package body cache_pkg;
