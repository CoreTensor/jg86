-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Translation Lookaside Buffer (TLB)
-- VHDL-2008
--
-- Fully associative TLB (NUM_ENTRIES, default 16; mmu uses 32) for 4KB and 4MB pages.
-- Uses LRU-ish replacement (next-to-fill pointer).
-- Supports:
--   - lookup: Check if linear address has valid translation
--   - fill: Add new TLB entry
--   - invalidate: Remove single entry (INVLPG)
--   - flush: Remove all entries (CR3 write)
--   - flush_non_global: Remove non-global entries (CR3 write with PGE)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.paging_pkg.all;

entity tlb is
    generic (
        NUM_ENTRIES : natural := 16
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Lookup interface (combinatorial output)
        lookup_linear   : in  word_t;                       -- Linear address to lookup
        lookup_hit      : out std_logic;                    -- TLB hit
        lookup_phys     : out phys_addr_t;                  -- Physical address (36-bit, valid if hit)
        lookup_pte      : out pte_t;                        -- Cached PTE (for permission checks)

        -- Fill interface
        fill_en         : in  std_logic;
        fill_linear     : in  word_t;                       -- Linear address tag (page-aligned)
        fill_phys       : in  phys_addr_t;                  -- Physical address (36-bit page frame)
        fill_pte        : in  pte_t;                        -- PTE for permissions/flags
        fill_is_large   : in  std_logic;                    -- 1 = 4MB/2MB page, 0 = 4KB page
        fill_is_pae     : in  std_logic;                    -- 1 = PAE mode

        -- Invalidate interface (INVLPG)
        invlpg_en       : in  std_logic;
        invlpg_linear   : in  word_t;                       -- Linear address to invalidate

        -- Flush interface
        flush_all       : in  std_logic;                    -- Flush entire TLB
        flush_non_global: in  std_logic                     -- Flush non-global entries only (PGE)
    );
end entity tlb;

architecture rtl of tlb is

    ---------------------------------------------------------------------------
    -- TLB Entry Type
    ---------------------------------------------------------------------------
    type tlb_entry_t is record
        valid       : std_logic;                                           -- Entry is valid
        tag         : std_logic_vector(TLB_TAG_WIDTH-1 downto 0);          -- Virtual page number (bits 31:12)
        pfn         : std_logic_vector(PAE_PFN_WIDTH-1 downto 0);          -- Physical page frame number (24-bit for PAE)
        is_large    : std_logic;                                           -- 4MB/2MB page
        is_pae      : std_logic;                                           -- PAE mode for this entry
        pte         : pte_t;                                               -- Cached PTE for permission checks
    end record tlb_entry_t;

    constant TLB_ENTRY_RESET : tlb_entry_t := (
        valid       => '0',
        tag         => (others => '0'),
        pfn         => (others => '0'),
        is_large    => '0',
        is_pae      => '0',
        pte         => PTE_NOT_PRESENT
    );

    type tlb_array_t is array (0 to NUM_ENTRIES - 1) of tlb_entry_t;

    signal entries : tlb_array_t := (others => TLB_ENTRY_RESET);

    -- Calculate bits needed for fill pointer (log2 of NUM_ENTRIES)
    function clog2(n : natural) return natural is
        variable result : natural := 0;
        variable val    : natural := n - 1;
    begin
        while val > 0 loop
            result := result + 1;
            val := val / 2;
        end loop;
        return result;
    end function;

    constant FILL_PTR_WIDTH : natural := clog2(NUM_ENTRIES);

    -- Round-robin fill pointer for replacement
    signal fill_ptr : unsigned(FILL_PTR_WIDTH-1 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Lookup signals (fully associative search)
    ---------------------------------------------------------------------------
    type hit_array_t is array (0 to NUM_ENTRIES - 1) of std_logic;
    signal hits : hit_array_t := (others => '0');
    signal hit_index : natural range 0 to NUM_ENTRIES - 1 := 0;
    signal any_hit : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Lookup Logic (Combinatorial, Fully Associative)
    ---------------------------------------------------------------------------
    -- Generate hit signals for each entry
    gen_hits: for i in 0 to NUM_ENTRIES - 1 generate
        hits(i) <= '1' when entries(i).valid = '1' and
                           entries(i).is_large = '1' and
                           entries(i).is_pae = '0' and
                           entries(i).tag(TLB_TAG_WIDTH-1 downto TLB_TAG_LARGE_WIDTH) =
                               lookup_linear(PDI_HI downto PDI_LO)
              else '1' when entries(i).valid = '1' and
                           entries(i).is_large = '1' and
                           entries(i).is_pae = '1' and
                           entries(i).tag(TLB_TAG_WIDTH-1 downto PAE_PDI_WIDTH) =
                               lookup_linear(PDI_HI downto PAE_PDI_LO)
              else '1' when entries(i).valid = '1' and
                           entries(i).is_large = '0' and
                           entries(i).tag = lookup_linear(PDI_HI downto PTI_LO)
              else '0';
    end generate;

    -- Priority encoder to find first hit
    process(all)
        variable found : boolean;
    begin
        found := false;  -- Reset each process execution
        any_hit <= '0';
        hit_index <= 0;
        for i in 0 to NUM_ENTRIES - 1 loop
            if hits(i) = '1' and not found then
                any_hit <= '1';
                hit_index <= i;
                found := true;
            end if;
        end loop;
    end process;

    lookup_hit <= any_hit;

    -- Output cached PTE from hit entry
    lookup_pte <= entries(hit_index).pte when any_hit = '1' else PTE_NOT_PRESENT;

    -- Calculate physical address from hit entry (36-bit output)
    process(all)
        variable entry : tlb_entry_t;
        variable phys : phys_addr_t;
    begin
        entry := entries(hit_index);
        if entry.is_large = '1' then
            if entry.is_pae = '1' then
                -- PAE 2MB page: PFN[23:9] & offset[20:0]
                phys := entry.pfn(PAE_PFN_WIDTH-1 downto PAE_PDI_WIDTH) &
                        lookup_linear(OFFSET_2M_HI downto OFFSET_2M_LO);
            else
                -- Non-PAE 4MB page: PFN[23:10] & offset[21:0]
                phys := entry.pfn(PAE_PFN_WIDTH-1 downto TLB_TAG_LARGE_WIDTH) &
                        lookup_linear(OFFSET_4M_HI downto OFFSET_4M_LO);
            end if;
        else
            -- 4KB page: PFN is full 24 bits, offset is bits 11:0
            phys := entry.pfn & lookup_linear(OFFSET_4K_HI downto OFFSET_4K_LO);
        end if;
        lookup_phys <= phys;
    end process;

    ---------------------------------------------------------------------------
    -- Fill/Invalidate/Flush Logic (Synchronous)
    ---------------------------------------------------------------------------
    process(clk)
        variable tag_4k : std_logic_vector(19 downto 0);
        variable tag_4m : std_logic_vector(19 downto 0);
        variable tag_pae_2m : std_logic_vector(19 downto 0);
        variable found_empty : boolean;
        variable fill_idx : natural range 0 to NUM_ENTRIES - 1;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Reset: invalidate all entries
                for i in 0 to NUM_ENTRIES - 1 loop
                    entries(i) <= TLB_ENTRY_RESET;
                end loop;
                fill_ptr <= (others => '0');

            elsif flush_all = '1' then
                -- Flush all: invalidate all entries
                for i in 0 to NUM_ENTRIES - 1 loop
                    entries(i).valid <= '0';
                end loop;
                fill_ptr <= (others => '0');

            elsif flush_non_global = '1' then
                -- Flush non-global: keep entries with G=1
                for i in 0 to NUM_ENTRIES - 1 loop
                    if entries(i).pte.g = '0' then
                        entries(i).valid <= '0';
                    end if;
                end loop;

            elsif invlpg_en = '1' then
                -- Invalidate matching entries
                for i in 0 to NUM_ENTRIES - 1 loop
                    if entries(i).valid = '1' then
                        if entries(i).is_large = '1' and entries(i).is_pae = '1' then
                            -- PAE 2MB page: compare top 11 bits of tag
                            if entries(i).tag(TLB_TAG_WIDTH-1 downto PAE_PDI_WIDTH) =
                                   invlpg_linear(PDI_HI downto PAE_PDI_LO) then
                                entries(i).valid <= '0';
                            end if;
                        elsif entries(i).is_large = '1' then
                            -- Non-PAE 4MB page: compare top 10 bits
                            if entries(i).tag(TLB_TAG_WIDTH-1 downto TLB_TAG_LARGE_WIDTH) =
                                   invlpg_linear(PDI_HI downto PDI_LO) then
                                entries(i).valid <= '0';
                            end if;
                        else
                            -- 4KB page: compare all 20 bits
                            if entries(i).tag = invlpg_linear(PDI_HI downto PTI_LO) then
                                entries(i).valid <= '0';
                            end if;
                        end if;
                    end if;
                end loop;

            elsif fill_en = '1' then
                -- Generate tags
                tag_4k := fill_linear(PDI_HI downto PTI_LO);
                tag_4m := (others => '0');
                tag_4m(TLB_TAG_WIDTH-1 downto TLB_TAG_LARGE_WIDTH) :=
                    fill_linear(PDI_HI downto PDI_LO);
                -- PAE 2MB: linear[31:21] = 11 bits into tag[19:9]
                tag_pae_2m := (others => '0');
                tag_pae_2m(TLB_TAG_WIDTH-1 downto PAE_PDI_WIDTH) :=
                    fill_linear(PDI_HI downto PAE_PDI_LO);

                -- First, check if entry already exists (update it)
                found_empty := false;
                fill_idx := to_integer(fill_ptr);

                for i in 0 to NUM_ENTRIES - 1 loop
                    -- Check for existing entry to update
                    if entries(i).valid = '1' then
                        if fill_is_large = '1' and entries(i).is_large = '1' and
                           entries(i).is_pae = fill_is_pae and
                           ((fill_is_pae = '0' and
                             entries(i).tag(TLB_TAG_WIDTH-1 downto TLB_TAG_LARGE_WIDTH) =
                                 fill_linear(PDI_HI downto PDI_LO)) or
                            (fill_is_pae = '1' and
                             entries(i).tag(TLB_TAG_WIDTH-1 downto PAE_PDI_WIDTH) =
                                 fill_linear(PDI_HI downto PAE_PDI_LO))) then
                            fill_idx := i;
                            found_empty := true;
                        elsif fill_is_large = '0' and entries(i).is_large = '0' and
                              entries(i).tag = fill_linear(PDI_HI downto PTI_LO) then
                            fill_idx := i;
                            found_empty := true;
                        end if;
                    end if;
                end loop;

                -- If no existing entry, look for empty slot
                if not found_empty then
                    for i in 0 to NUM_ENTRIES - 1 loop
                        if entries(i).valid = '0' and not found_empty then
                            fill_idx := i;
                            found_empty := true;
                        end if;
                    end loop;
                end if;

                -- If still no slot found, use round-robin
                if not found_empty then
                    fill_idx := to_integer(fill_ptr);
                    fill_ptr <= fill_ptr + 1;
                end if;

                -- Fill the entry
                entries(fill_idx).valid <= '1';
                if fill_is_large = '1' and fill_is_pae = '1' then
                    entries(fill_idx).tag <= tag_pae_2m;
                elsif fill_is_large = '1' then
                    entries(fill_idx).tag <= tag_4m;
                else
                    entries(fill_idx).tag <= tag_4k;
                end if;
                -- Extract 24-bit PFN from 36-bit physical address (bits [35:12])
                entries(fill_idx).pfn <= fill_phys(PHYS_ADDR_WIDTH-1 downto OFFSET_4K_WIDTH);
                entries(fill_idx).is_large <= fill_is_large;
                entries(fill_idx).is_pae <= fill_is_pae;
                entries(fill_idx).pte <= fill_pte;
            end if;
        end if;
    end process;

end architecture rtl;
