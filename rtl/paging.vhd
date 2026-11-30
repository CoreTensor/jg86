-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Paging Types and Address Translation
-- VHDL-2008
--
-- Defines page table entry (PDE/PTE) record types and address translation
-- functions for 32-bit x86 paging (4KB and 4MB pages with PSE) and PAE paging.
--
-- Non-PAE Linear Address Format (4KB pages):
--   [31:22] Page Directory Index (10 bits)
--   [21:12] Page Table Index (10 bits)
--   [11:0]  Page Offset (12 bits)
--
-- Non-PAE Linear Address Format (4MB pages with PSE):
--   [31:22] Page Directory Index (10 bits)
--   [21:0]  Page Offset (22 bits)
--
-- PAE Linear Address Format (4KB pages):
--   [31:30] PDPT Index (2 bits)
--   [29:21] Page Directory Index (9 bits)
--   [20:12] Page Table Index (9 bits)
--   [11:0]  Page Offset (12 bits)
--
-- PAE Linear Address Format (2MB pages):
--   [31:30] PDPT Index (2 bits)
--   [29:21] Page Directory Index (9 bits)
--   [20:0]  Page Offset (21 bits)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

package paging_pkg is

    ---------------------------------------------------------------------------
    -- Linear Address Decomposition Constants (Non-PAE)
    ---------------------------------------------------------------------------
    -- Page Directory Index: linear[31:22] (10 bits)
    constant PDI_HI          : natural := 31;
    constant PDI_LO          : natural := 22;
    constant PDI_WIDTH       : natural := 10;

    -- Page Table Index: linear[21:12] (10 bits)
    constant PTI_HI          : natural := 21;
    constant PTI_LO          : natural := 12;
    constant PTI_WIDTH       : natural := 10;

    -- Page Offset for 4KB pages: linear[11:0] (12 bits)
    constant OFFSET_4K_HI    : natural := 11;
    constant OFFSET_4K_LO    : natural := 0;
    constant OFFSET_4K_WIDTH : natural := 12;

    -- Page Offset for 4MB pages: linear[21:0] (22 bits)
    constant OFFSET_4M_HI    : natural := 21;
    constant OFFSET_4M_LO    : natural := 0;
    constant OFFSET_4M_WIDTH : natural := 22;

    ---------------------------------------------------------------------------
    -- Linear Address Decomposition Constants (PAE)
    ---------------------------------------------------------------------------
    -- PDPT Index: linear[31:30] (2 bits)
    constant PAE_PDPTI_HI    : natural := 31;
    constant PAE_PDPTI_LO    : natural := 30;
    constant PAE_PDPTI_WIDTH : natural := 2;

    -- PAE Page Directory Index: linear[29:21] (9 bits)
    constant PAE_PDI_HI      : natural := 29;
    constant PAE_PDI_LO      : natural := 21;
    constant PAE_PDI_WIDTH   : natural := 9;

    -- PAE Page Table Index: linear[20:12] (9 bits)
    constant PAE_PTI_HI      : natural := 20;
    constant PAE_PTI_LO      : natural := 12;
    constant PAE_PTI_WIDTH   : natural := 9;

    -- Page Offset for 2MB pages: linear[20:0] (21 bits)
    constant OFFSET_2M_HI    : natural := 20;
    constant OFFSET_2M_LO    : natural := 0;
    constant OFFSET_2M_WIDTH : natural := 21;

    ---------------------------------------------------------------------------
    -- Physical Address and TLB Constants
    ---------------------------------------------------------------------------
    -- Physical address width (36 bits for PAE)
    constant PHYS_ADDR_WIDTH : natural := 36;

    -- Non-PAE PFN width: bits [31:12] (20 bits)
    constant PFN_WIDTH       : natural := 20;

    -- PAE PFN width: bits [35:12] (24 bits)
    constant PAE_PFN_WIDTH   : natural := 24;

    -- TLB tag width for 4KB pages: VPN = linear[31:12] (20 bits)
    constant TLB_TAG_WIDTH   : natural := 20;

    -- TLB tag width for large pages: VPN = linear[31:22] (10 bits for 4MB)
    constant TLB_TAG_LARGE_WIDTH : natural := 10;

    ---------------------------------------------------------------------------
    -- CR3 Constants
    ---------------------------------------------------------------------------
    -- Non-PAE CR3 page directory base: CR3[31:12]
    constant CR3_BASE_HI     : natural := 31;
    constant CR3_BASE_LO     : natural := 12;

    -- PAE CR3 PDPT base: CR3[31:5]
    constant PAE_CR3_BASE_HI : natural := 31;
    constant PAE_CR3_BASE_LO : natural := 5;

    ---------------------------------------------------------------------------
    -- Page Table Entry Bit Positions
    ---------------------------------------------------------------------------
    constant PTE_P_BIT       : natural := 0;   -- Present
    constant PTE_RW_BIT      : natural := 1;   -- Read/Write
    constant PTE_US_BIT      : natural := 2;   -- User/Supervisor
    constant PTE_PWT_BIT     : natural := 3;   -- Page Write-Through
    constant PTE_PCD_BIT     : natural := 4;   -- Page Cache Disable
    constant PTE_A_BIT       : natural := 5;   -- Accessed
    constant PTE_D_BIT       : natural := 6;   -- Dirty
    constant PTE_PS_BIT      : natural := 7;   -- Page Size (4MB/2MB)
    constant PTE_G_BIT       : natural := 8;   -- Global
    constant PTE_AVL_HI      : natural := 11;  -- Available bits high
    constant PTE_AVL_LO      : natural := 9;   -- Available bits low
    constant PTE_PFN_HI      : natural := 31;  -- Page Frame Number high
    constant PTE_PFN_LO      : natural := 12;  -- Page Frame Number low

    ---------------------------------------------------------------------------
    -- PAE Entry Reserved Bit Masks
    ---------------------------------------------------------------------------
    -- PDPTE reserved bits [8:5] and [2:1] must be zero in some implementations
    -- But primarily bits [11:9] (within low 32 bits) and [M-1:MAXPHYADDR] must be 0
    -- For simplicity, check pfn[8:0] which corresponds to bits [20:12]
    constant PAE_PDPTE_RSVD_WIDTH : natural := 9;

    -- 2MB page reserved bits: bits [20:13] must be zero
    -- These correspond to pfn[8:1] after parsing
    constant PAE_2MB_RSVD_WIDTH : natural := 8;

    ---------------------------------------------------------------------------
    -- Physical Address Types
    ---------------------------------------------------------------------------
    -- 36-bit physical address for PAE mode
    subtype phys_addr_t is std_logic_vector(35 downto 0);
    
    -- Convert 32-bit word to 36-bit physical (zero-extend)
    function word_to_phys(w : word_t) return phys_addr_t;
    
    -- Convert 36-bit physical to 32-bit word (truncate)
    function phys_to_word(p : phys_addr_t) return word_t;

    -- Convert 36-bit physical to 64-bit AXI address (zero-extend)
    function phys_to_addr64(p : phys_addr_t) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- Page Table Entry Record (common to PDE and PTE) - Non-PAE 32-bit
    ---------------------------------------------------------------------------
    type pte_t is record
        p     : std_logic;                        -- Present
        rw    : std_logic;                        -- Read/Write (0=read-only, 1=read/write)
        us    : std_logic;                        -- User/Supervisor (0=supervisor, 1=user)
        pwt   : std_logic;                        -- Page Write-Through
        pcd   : std_logic;                        -- Page Cache Disable
        a     : std_logic;                        -- Accessed
        d     : std_logic;                        -- Dirty (PTE only, reserved in PDE)
        ps    : std_logic;                        -- Page Size (PDE only: 0=4KB, 1=4MB)
        g     : std_logic;                        -- Global (CR4.PGE=1 required)
        avl   : std_logic_vector(2 downto 0);    -- Available for software
        pfn   : std_logic_vector(19 downto 0);   -- Page Frame Number (bits 31:12)
        nx    : std_logic;                        -- No-execute (PAE only; 0 in non-PAE)
    end record pte_t;

    -- PTE with no page present
    constant PTE_NOT_PRESENT : pte_t := (
        p     => '0',
        rw    => '0',
        us    => '0',
        pwt   => '0',
        pcd   => '0',
        a     => '0',
        d     => '0',
        ps    => '0',
        g     => '0',
        avl   => "000",
        pfn   => (others => '0'),
        nx    => '0'
    );

    ---------------------------------------------------------------------------
    -- Page Fault Error Code
    ---------------------------------------------------------------------------
    type pf_error_t is record
        p     : std_logic;  -- bit 0: Present (0=not present, 1=protection violation)
        wr    : std_logic;  -- bit 1: Write (0=read, 1=write)
        us    : std_logic;  -- bit 2: User (0=supervisor, 1=user)
        rsvd  : std_logic;  -- bit 3: Reserved bit violation
        id    : std_logic;  -- bit 4: Instruction/Data (0=data, 1=instruction fetch)
    end record pf_error_t;

    constant PF_ERROR_ZERO : pf_error_t := (
        p    => '0',
        wr   => '0',
        us   => '0',
        rsvd => '0',
        id   => '0'
    );

    ---------------------------------------------------------------------------
    -- PAE Page Table Entry (PDPTE, PDE, PTE) - 64-bit
    ---------------------------------------------------------------------------
    type pae_entry_t is record
        p     : std_logic;                        -- Present
        rw    : std_logic;                        -- Read/Write
        us    : std_logic;                        -- User/Supervisor
        pwt   : std_logic;                        -- Page Write-Through
        pcd   : std_logic;                        -- Page Cache Disable
        a     : std_logic;                        -- Accessed
        d     : std_logic;                        -- Dirty
        ps    : std_logic;                        -- Page Size (0=4KB/next level, 1=2MB)
        g     : std_logic;                        -- Global
        avl   : std_logic_vector(2 downto 0);    -- Available
        pfn   : std_logic_vector(23 downto 0);   -- Page Frame Number [35:12]
        nx    : std_logic;                        -- No eXecute (bit 63)
    end record pae_entry_t;

    constant PAE_ENTRY_NOT_PRESENT : pae_entry_t := (
        p     => '0',
        rw    => '0',
        us    => '0',
        pwt   => '0',
        pcd   => '0',
        a     => '0',
        d     => '0',
        ps    => '0',
        g     => '0',
        avl   => "000",
        pfn   => (others => '0'),
        nx    => '0'
    );

    -- Parse 64-bit raw value to PAE entry (takes low/high 32-bit words)
    function parse_pae_entry(raw_lo, raw_hi : word_t) return pae_entry_t;

    -- Convert PAE entry back to 64-bit (returns low/high 32-bit words)
    procedure pae_entry_to_raw(pae : pae_entry_t; raw_lo, raw_hi : out word_t);

    ---------------------------------------------------------------------------
    -- Functions
    ---------------------------------------------------------------------------

    -- Parse raw 32-bit value to PTE record
    function parse_pte(raw : word_t) return pte_t;

    -- Convert PTE record back to raw 32-bit (for writing A/D bits)
    function pte_to_raw(pte : pte_t) return word_t;

    -- Extract page directory index from linear address
    function get_pd_index(linear : word_t) return std_logic_vector;

    -- Extract page table index from linear address
    function get_pt_index(linear : word_t) return std_logic_vector;

    -- Extract page offset (12-bit for 4KB pages)
    function get_page_offset_4k(linear : word_t) return std_logic_vector;

    -- Extract page offset (22-bit for 4MB pages)
    function get_page_offset_4m(linear : word_t) return std_logic_vector;

    -- Calculate physical address from 4KB PTE and linear address
    function calc_phys_4k(pte : pte_t; linear : word_t) return word_t;

    -- Calculate physical address from 4MB PDE and linear address (PSE)
    function calc_phys_4m(pde : pte_t; linear : word_t) return word_t;

    -- Convert page fault error record to 32-bit error code
    function pf_error_to_word(err : pf_error_t) return word_t;

    -- PAE-specific functions
    
    -- Extract PDPT index (linear[31:30])
    function get_pdpt_index(linear : word_t) return std_logic_vector;
    
    -- Extract PAE PD index (linear[29:21])
    function get_pae_pd_index(linear : word_t) return std_logic_vector;
    
    -- Extract PAE PT index (linear[20:12])
    function get_pae_pt_index(linear : word_t) return std_logic_vector;
    
    -- Extract page offset for 2MB pages (linear[20:0])
    function get_page_offset_2m(linear : word_t) return std_logic_vector;
    
    -- Calculate 36-bit physical from 4KB PAE PTE
    function calc_pae_phys_4k(pte : pae_entry_t; linear : word_t) return phys_addr_t;
    
    -- Calculate 36-bit physical from 2MB PAE PDE
    function calc_pae_phys_2m(pde : pae_entry_t; linear : word_t) return phys_addr_t;

end package paging_pkg;

package body paging_pkg is

    ---------------------------------------------------------------------------
    -- Parse raw 32-bit value to PTE record
    ---------------------------------------------------------------------------
    function parse_pte(raw : word_t) return pte_t is
        variable pte : pte_t;
    begin
        pte.p     := raw(0);
        pte.rw    := raw(1);
        pte.us    := raw(2);
        pte.pwt   := raw(3);
        pte.pcd   := raw(4);
        pte.a     := raw(5);
        pte.d     := raw(6);
        pte.ps    := raw(7);
        pte.g     := raw(8);
        pte.avl   := raw(11 downto 9);
        pte.pfn   := raw(31 downto 12);
        pte.nx    := '0';
        return pte;
    end function;

    ---------------------------------------------------------------------------
    -- Convert PTE record back to raw 32-bit
    ---------------------------------------------------------------------------
    function pte_to_raw(pte : pte_t) return word_t is
        variable raw : word_t;
    begin
        raw := (others => '0');
        raw(0)           := pte.p;
        raw(1)           := pte.rw;
        raw(2)           := pte.us;
        raw(3)           := pte.pwt;
        raw(4)           := pte.pcd;
        raw(5)           := pte.a;
        raw(6)           := pte.d;
        raw(7)           := pte.ps;
        raw(8)           := pte.g;
        raw(11 downto 9) := pte.avl;
        raw(31 downto 12):= pte.pfn;
        return raw;
    end function;

    ---------------------------------------------------------------------------
    -- Extract page directory index (bits 31:22)
    ---------------------------------------------------------------------------
    function get_pd_index(linear : word_t) return std_logic_vector is
    begin
        return linear(31 downto 22);
    end function;

    ---------------------------------------------------------------------------
    -- Extract page table index (bits 21:12)
    ---------------------------------------------------------------------------
    function get_pt_index(linear : word_t) return std_logic_vector is
    begin
        return linear(21 downto 12);
    end function;

    ---------------------------------------------------------------------------
    -- Extract page offset for 4KB pages (bits 11:0)
    ---------------------------------------------------------------------------
    function get_page_offset_4k(linear : word_t) return std_logic_vector is
    begin
        return linear(11 downto 0);
    end function;

    ---------------------------------------------------------------------------
    -- Extract page offset for 4MB pages (bits 21:0)
    ---------------------------------------------------------------------------
    function get_page_offset_4m(linear : word_t) return std_logic_vector is
    begin
        return linear(21 downto 0);
    end function;

    ---------------------------------------------------------------------------
    -- Calculate physical address from 4KB PTE
    -- Physical = PTE.PFN[19:0] << 12 | offset[11:0]
    ---------------------------------------------------------------------------
    function calc_phys_4k(pte : pte_t; linear : word_t) return word_t is
        variable phys : word_t;
    begin
        phys := pte.pfn & linear(11 downto 0);
        return phys;
    end function;

    ---------------------------------------------------------------------------
    -- Calculate physical address from 4MB PDE (PSE mode)
    -- Physical = PDE.PFN[19:10] << 22 | offset[21:0]
    -- Note: PDE bits 21:12 are reserved/extended PFN in PAE, here we ignore them
    ---------------------------------------------------------------------------
    function calc_phys_4m(pde : pte_t; linear : word_t) return word_t is
        variable phys : word_t;
    begin
        -- For 4MB pages, use top 10 bits of PFN as the 4MB-aligned frame
        phys := pde.pfn(19 downto 10) & linear(21 downto 0);
        return phys;
    end function;

    ---------------------------------------------------------------------------
    -- Convert page fault error record to 32-bit error code
    ---------------------------------------------------------------------------
    function pf_error_to_word(err : pf_error_t) return word_t is
        variable w : word_t;
    begin
        w := (others => '0');
        w(0) := err.p;
        w(1) := err.wr;
        w(2) := err.us;
        w(3) := err.rsvd;
        w(4) := err.id;
        return w;
    end function;

    ---------------------------------------------------------------------------
    -- Physical Address Conversion Functions
    ---------------------------------------------------------------------------
    function word_to_phys(w : word_t) return phys_addr_t is
        variable p : phys_addr_t;
    begin
        p := (others => '0');
        p(31 downto 0) := w;
        return p;
    end function;

    function phys_to_word(p : phys_addr_t) return word_t is
    begin
        return p(31 downto 0);
    end function;

    function phys_to_addr64(p : phys_addr_t) return std_logic_vector is
        variable a : std_logic_vector(63 downto 0);
    begin
        a := (others => '0');
        a(35 downto 0) := p;
        return a;
    end function;

    ---------------------------------------------------------------------------
    -- Parse 64-bit PAE entry (from low/high 32-bit words)
    ---------------------------------------------------------------------------
    function parse_pae_entry(raw_lo, raw_hi : word_t) return pae_entry_t is
        variable pae : pae_entry_t;
    begin
        -- Low 32 bits
        pae.p     := raw_lo(0);
        pae.rw    := raw_lo(1);
        pae.us    := raw_lo(2);
        pae.pwt   := raw_lo(3);
        pae.pcd   := raw_lo(4);
        pae.a     := raw_lo(5);
        pae.d     := raw_lo(6);
        pae.ps    := raw_lo(7);
        pae.g     := raw_lo(8);
        pae.avl   := raw_lo(11 downto 9);
        pae.pfn(19 downto 0) := raw_lo(31 downto 12);
        
        -- High 32 bits
        pae.pfn(23 downto 20) := raw_hi(3 downto 0);  -- bits [35:32]
        pae.nx    := raw_hi(31);  -- bit 63 (NX)
        
        return pae;
    end function;

    ---------------------------------------------------------------------------
    -- Convert PAE entry to 64-bit (output low/high 32-bit words)
    ---------------------------------------------------------------------------
    procedure pae_entry_to_raw(pae : pae_entry_t; raw_lo, raw_hi : out word_t) is
    begin
        -- Low 32 bits
        raw_lo := (others => '0');
        raw_lo(0)           := pae.p;
        raw_lo(1)           := pae.rw;
        raw_lo(2)           := pae.us;
        raw_lo(3)           := pae.pwt;
        raw_lo(4)           := pae.pcd;
        raw_lo(5)           := pae.a;
        raw_lo(6)           := pae.d;
        raw_lo(7)           := pae.ps;
        raw_lo(8)           := pae.g;
        raw_lo(11 downto 9) := pae.avl;
        raw_lo(31 downto 12):= pae.pfn(19 downto 0);
        
        -- High 32 bits
        raw_hi := (others => '0');
        raw_hi(3 downto 0)  := pae.pfn(23 downto 20);
        raw_hi(31)          := pae.nx;
    end procedure;

    ---------------------------------------------------------------------------
    -- PAE Address Extraction Functions
    ---------------------------------------------------------------------------
    function get_pdpt_index(linear : word_t) return std_logic_vector is
    begin
        return linear(31 downto 30);
    end function;

    function get_pae_pd_index(linear : word_t) return std_logic_vector is
    begin
        return linear(29 downto 21);
    end function;

    function get_pae_pt_index(linear : word_t) return std_logic_vector is
    begin
        return linear(20 downto 12);
    end function;

    function get_page_offset_2m(linear : word_t) return std_logic_vector is
    begin
        return linear(20 downto 0);
    end function;

    ---------------------------------------------------------------------------
    -- PAE Physical Address Calculation
    ---------------------------------------------------------------------------
    function calc_pae_phys_4k(pte : pae_entry_t; linear : word_t) return phys_addr_t is
        variable phys : phys_addr_t;
    begin
        -- Physical = PFN[23:0] << 12 | offset[11:0]
        phys := pte.pfn & linear(11 downto 0);
        return phys;
    end function;

    function calc_pae_phys_2m(pde : pae_entry_t; linear : word_t) return phys_addr_t is
        variable phys : phys_addr_t;
    begin
        -- Physical = PFN[23:9] << 21 | offset[20:0]
        -- For 2MB pages, bits [20:12] of PDE are reserved and should be zero
        phys := pde.pfn(23 downto 9) & linear(20 downto 0);
        return phys;
    end function;

end package body paging_pkg;
