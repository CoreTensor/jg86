-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Memory Management Unit (MMU)
-- VHDL-2008
--
-- Split TLB architecture with separate I-TLB (32 entries) and D-TLB (32 entries)
-- sharing a single page walker via arbiter.
--
-- This version maintains backward compatibility with the old single-interface
-- design by mapping the legacy trans_* signals to the D-TLB interface.
-- The I-TLB interface is exposed separately for future I-cache integration.
--
-- Control:
--   - INVLPG: Invalidate matching entries in both TLBs
--   - CR3 write: Flush both TLBs (or non-global entries if PGE)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.paging_pkg.all;

entity mmu is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Legacy Translation Interface (maps to D-TLB for backward compatibility)
        ---------------------------------------------------------------------------
        trans_req       : in  std_logic;                    -- Start translation
        trans_linear    : in  word_t;                       -- Linear address
        trans_is_write  : in  std_logic;                    -- Write access
        trans_is_user   : in  std_logic;                    -- User mode (CPL=3)
        trans_done      : out std_logic;                    -- Translation complete
        trans_fault     : out std_logic;                    -- Page fault
        trans_ready     : out std_logic;                    -- Ready for new request (idle)
        trans_phys      : out phys_addr_t;                   -- Physical address (36-bit)
        trans_error     : out pf_error_t;                   -- Fault error code

        ---------------------------------------------------------------------------
        -- I-TLB Translation Interface (for instruction fetch)
        ---------------------------------------------------------------------------
        itrans_req      : in  std_logic;                    -- Start I-TLB translation
        itrans_linear   : in  word_t;                       -- Linear address
        itrans_is_user  : in  std_logic;                    -- User mode (CPL=3)
        itrans_done     : out std_logic;                    -- Translation complete
        itrans_fault    : out std_logic;                    -- Page fault
        itrans_phys     : out phys_addr_t;                   -- Physical address (36-bit)
        itrans_error    : out pf_error_t;                   -- Fault error code

        ---------------------------------------------------------------------------
        -- Control registers (from cpu_core)
        ---------------------------------------------------------------------------
        cr3             : in  word_t;                       -- Page directory base
        paging_en       : in  std_logic;                    -- CR0.PG (paging enabled)
        wp_en           : in  std_logic;                    -- CR0.WP (write protect)
        pae_en          : in  std_logic;                    -- CR4.PAE (PAE paging)
        pse_en          : in  std_logic;                    -- CR4.PSE (4MB pages)
        pge_en          : in  std_logic;                    -- CR4.PGE (global pages)
        nxe_en          : in  std_logic;                    -- EFER.NXE (NX enable)

        ---------------------------------------------------------------------------
        -- TLB control
        ---------------------------------------------------------------------------
        invlpg_req      : in  std_logic;                    -- INVLPG request
        invlpg_linear   : in  word_t;                       -- Address to invalidate
        cr3_write       : in  std_logic;                    -- CR3 was written (flush TLB)

        ---------------------------------------------------------------------------
        -- Bus lock for SMP-safe A/D bit write-back
        ---------------------------------------------------------------------------
        ptw_bus_lock    : out std_logic;

        ---------------------------------------------------------------------------
        -- AXI4 master interface (for page walker)
        ---------------------------------------------------------------------------
        axi_out         : out axi4_master_out_t;
        axi_in          : in  axi4_slave_out_t
    );
end entity mmu;

architecture rtl of mmu is

    ---------------------------------------------------------------------------
    -- I-TLB Interface Signals
    ---------------------------------------------------------------------------
    signal itlb_lookup_linear : word_t := (others => '0');
    signal itlb_lookup_hit    : std_logic := '0';
    signal itlb_lookup_phys   : phys_addr_t := (others => '0');
    signal itlb_lookup_pte    : pte_t := PTE_NOT_PRESENT;

    signal itlb_fill_en       : std_logic := '0';
    signal itlb_fill_linear   : word_t := (others => '0');
    signal itlb_fill_phys     : phys_addr_t := (others => '0');
    signal itlb_fill_pte      : pte_t := PTE_NOT_PRESENT;
    signal itlb_fill_large    : std_logic := '0';

    ---------------------------------------------------------------------------
    -- I-TLB Control Signals
    ---------------------------------------------------------------------------
    signal itlb_invlpg_en     : std_logic := '0';
    signal itlb_flush_all     : std_logic := '0';
    signal itlb_flush_non_global : std_logic := '0';

    ---------------------------------------------------------------------------
    -- I-TLB Arbiter Interface Signals
    ---------------------------------------------------------------------------
    signal arb_itlb_miss_req    : std_logic := '0';
    signal arb_itlb_miss_linear : word_t := (others => '0');
    signal arb_itlb_miss_user   : std_logic := '0';
    signal arb_itlb_miss_ack    : std_logic := '0';
    signal arb_itlb_fill_en     : std_logic := '0';
    signal arb_itlb_fill_linear : word_t := (others => '0');
    signal arb_itlb_fill_phys   : phys_addr_t := (others => '0');
    signal arb_itlb_fill_pte    : pte_t := PTE_NOT_PRESENT;
    signal arb_itlb_fill_large  : std_logic := '0';
    signal arb_itlb_fault       : std_logic := '0';
    signal arb_itlb_fault_error : pf_error_t := PF_ERROR_ZERO;

    ---------------------------------------------------------------------------
    -- D-TLB Interface Signals
    ---------------------------------------------------------------------------
    signal dtlb_lookup_linear : word_t := (others => '0');
    signal dtlb_lookup_hit    : std_logic := '0';
    signal dtlb_lookup_phys   : phys_addr_t := (others => '0');
    signal dtlb_lookup_pte    : pte_t := PTE_NOT_PRESENT;

    signal dtlb_fill_en       : std_logic := '0';
    signal dtlb_fill_linear   : word_t := (others => '0');
    signal dtlb_fill_phys     : phys_addr_t := (others => '0');
    signal dtlb_fill_pte      : pte_t := PTE_NOT_PRESENT;
    signal dtlb_fill_large    : std_logic := '0';

    signal dtlb_invlpg_en     : std_logic := '0';
    signal dtlb_flush_all     : std_logic := '0';
    signal dtlb_flush_non_global : std_logic := '0';

    ---------------------------------------------------------------------------
    -- TLB Arbiter Interface Signals
    ---------------------------------------------------------------------------
    -- D-TLB miss interface
    signal arb_dtlb_miss_req    : std_logic := '0';
    signal arb_dtlb_miss_linear : word_t := (others => '0');
    signal arb_dtlb_miss_write  : std_logic := '0';
    signal arb_dtlb_miss_user   : std_logic := '0';
    signal arb_dtlb_miss_ack    : std_logic := '0';
    signal arb_dtlb_fill_en     : std_logic := '0';
    signal arb_dtlb_fill_linear : word_t := (others => '0');
    signal arb_dtlb_fill_phys   : phys_addr_t := (others => '0');
    signal arb_dtlb_fill_pte    : pte_t := PTE_NOT_PRESENT;
    signal arb_dtlb_fill_large  : std_logic := '0';
    signal arb_dtlb_fault       : std_logic := '0';
    signal arb_dtlb_fault_error : pf_error_t := PF_ERROR_ZERO;

    ---------------------------------------------------------------------------
    -- Page Walker Interface Signals (from arbiter)
    ---------------------------------------------------------------------------
    signal walker_req        : std_logic := '0';
    signal walker_linear     : word_t := (others => '0');
    signal walker_is_write   : std_logic := '0';
    signal walker_is_user    : std_logic := '0';
    signal walker_is_exec    : std_logic := '0';

    signal walker_done       : std_logic := '0';
    signal walker_fault      : std_logic := '0';
    signal walker_phys       : phys_addr_t := (others => '0');
    signal walker_pte        : pte_t := PTE_NOT_PRESENT;
    signal walker_is_large   : std_logic := '0';
    signal walker_error      : pf_error_t := PF_ERROR_ZERO;
    signal walker_ptw_bus_lock : std_logic := '0';
    signal walker_pae_latched  : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- I-TLB Instance (32 entries) - for future I-cache integration
    ---------------------------------------------------------------------------
    itlb_inst : entity work.tlb
        generic map (
            NUM_ENTRIES => 32
        )
        port map (
            clk              => clk,
            rst              => rst,
            lookup_linear    => itlb_lookup_linear,
            lookup_hit       => itlb_lookup_hit,
            lookup_phys      => itlb_lookup_phys,
            lookup_pte       => itlb_lookup_pte,
            fill_en          => itlb_fill_en,
            fill_linear      => itlb_fill_linear,
            fill_phys        => itlb_fill_phys,
            fill_pte         => itlb_fill_pte,
            fill_is_large    => itlb_fill_large,
            fill_is_pae      => walker_pae_latched,
            invlpg_en        => itlb_invlpg_en,
            invlpg_linear    => invlpg_linear,
            flush_all        => itlb_flush_all,
            flush_non_global => itlb_flush_non_global
        );

    ---------------------------------------------------------------------------
    -- D-TLB Instance (32 entries)
    ---------------------------------------------------------------------------
    dtlb_inst : entity work.tlb
        generic map (
            NUM_ENTRIES => 32
        )
        port map (
            clk              => clk,
            rst              => rst,
            lookup_linear    => dtlb_lookup_linear,
            lookup_hit       => dtlb_lookup_hit,
            lookup_phys      => dtlb_lookup_phys,
            lookup_pte       => dtlb_lookup_pte,
            fill_en          => dtlb_fill_en,
            fill_linear      => dtlb_fill_linear,
            fill_phys        => dtlb_fill_phys,
            fill_pte         => dtlb_fill_pte,
            fill_is_large    => dtlb_fill_large,
            fill_is_pae      => walker_pae_latched,
            invlpg_en        => dtlb_invlpg_en,
            invlpg_linear    => invlpg_linear,
            flush_all        => dtlb_flush_all,
            flush_non_global => dtlb_flush_non_global
        );

    ---------------------------------------------------------------------------
    -- TLB Arbiter Instance
    ---------------------------------------------------------------------------
    arbiter_inst : entity work.tlb_arbiter
        port map (
            clk              => clk,
            rst              => rst,
            -- I-TLB interface
            itlb_miss_req    => arb_itlb_miss_req,
            itlb_miss_linear => arb_itlb_miss_linear,
            itlb_miss_user   => arb_itlb_miss_user,
            itlb_miss_ack    => arb_itlb_miss_ack,
            itlb_fill_en     => arb_itlb_fill_en,
            itlb_fill_linear => arb_itlb_fill_linear,
            itlb_fill_phys   => arb_itlb_fill_phys,
            itlb_fill_pte    => arb_itlb_fill_pte,
            itlb_fill_large  => arb_itlb_fill_large,
            itlb_fault       => arb_itlb_fault,
            itlb_fault_error => arb_itlb_fault_error,
            -- D-TLB interface
            dtlb_miss_req    => arb_dtlb_miss_req,
            dtlb_miss_linear => arb_dtlb_miss_linear,
            dtlb_miss_write  => arb_dtlb_miss_write,
            dtlb_miss_user   => arb_dtlb_miss_user,
            dtlb_miss_ack    => arb_dtlb_miss_ack,
            dtlb_fill_en     => arb_dtlb_fill_en,
            dtlb_fill_linear => arb_dtlb_fill_linear,
            dtlb_fill_phys   => arb_dtlb_fill_phys,
            dtlb_fill_pte    => arb_dtlb_fill_pte,
            dtlb_fill_large  => arb_dtlb_fill_large,
            dtlb_fault       => arb_dtlb_fault,
            dtlb_fault_error => arb_dtlb_fault_error,
            -- Page walker interface
            walk_req         => walker_req,
            walk_linear      => walker_linear,
            walk_is_write    => walker_is_write,
            walk_is_user     => walker_is_user,
            walk_is_exec     => walker_is_exec,
            walk_done        => walker_done,
            walk_fault       => walker_fault,
            walk_phys        => walker_phys,
            walk_pte         => walker_pte,
            walk_is_large    => walker_is_large,
            walk_error       => walker_error
        );

    ---------------------------------------------------------------------------
    -- Page Walker Instance
    ---------------------------------------------------------------------------
    walker_inst : entity work.page_walker
        port map (
            clk          => clk,
            rst          => rst,
            walk_req     => walker_req,
            walk_linear  => walker_linear,
            walk_cr3     => cr3,
            walk_pae     => pae_en,
            walk_pse     => pse_en,
            walk_is_write=> walker_is_write,
            walk_is_user => walker_is_user,
            walk_is_exec => walker_is_exec,
            walk_wp      => wp_en,
            walk_nxe     => nxe_en,
            walk_done    => walker_done,
            walk_fault   => walker_fault,
            walk_phys    => walker_phys,
            walk_pte     => walker_pte,
            walk_is_large=> walker_is_large,
            walk_error   => walker_error,
            ptw_bus_lock => walker_ptw_bus_lock,
            walk_pae_latched => walker_pae_latched,
            axi_out      => axi_out,
            axi_in       => axi_in
        );

    ---------------------------------------------------------------------------
    -- Bus lock passthrough from page walker
    ---------------------------------------------------------------------------
    ptw_bus_lock <= walker_ptw_bus_lock;

    ---------------------------------------------------------------------------
    -- D-TLB FSM Instance (Legacy Interface)
    ---------------------------------------------------------------------------
    dtlb_fsm_inst : entity work.tlb_fsm
        generic map (
            IS_INSTRUCTION => false
        )
        port map (
            clk             => clk,
            rst             => rst,
            req             => trans_req,
            linear          => trans_linear,
            is_write        => trans_is_write,
            is_user         => trans_is_user,
            done            => trans_done,
            fault           => trans_fault,
            ready           => trans_ready,
            phys            => trans_phys,
            error           => trans_error,
            lookup_linear   => dtlb_lookup_linear,
            tlb_hit         => dtlb_lookup_hit,
            tlb_phys        => dtlb_lookup_phys,
            tlb_pte         => dtlb_lookup_pte,
            arb_miss_req    => arb_dtlb_miss_req,
            arb_miss_linear => arb_dtlb_miss_linear,
            arb_miss_write  => arb_dtlb_miss_write,
            arb_miss_user   => arb_dtlb_miss_user,
            arb_miss_ack    => arb_dtlb_miss_ack,
            arb_fill_en     => arb_dtlb_fill_en,
            arb_fill_phys   => arb_dtlb_fill_phys,
            arb_fault       => arb_dtlb_fault,
            arb_fault_error => arb_dtlb_fault_error,
            paging_en       => paging_en,
            wp_en           => wp_en,
            nxe_en          => nxe_en
        );

    ---------------------------------------------------------------------------
    -- I-TLB FSM Instance (Instruction Fetch)
    ---------------------------------------------------------------------------
    itlb_fsm_inst : entity work.tlb_fsm
        generic map (
            IS_INSTRUCTION => true
        )
        port map (
            clk             => clk,
            rst             => rst,
            req             => itrans_req,
            linear          => itrans_linear,
            is_write        => '0',
            is_user         => itrans_is_user,
            done            => itrans_done,
            fault           => itrans_fault,
            ready           => open,
            phys            => itrans_phys,
            error           => itrans_error,
            lookup_linear   => itlb_lookup_linear,
            tlb_hit         => itlb_lookup_hit,
            tlb_phys        => itlb_lookup_phys,
            tlb_pte         => itlb_lookup_pte,
            arb_miss_req    => arb_itlb_miss_req,
            arb_miss_linear => arb_itlb_miss_linear,
            arb_miss_write  => open,
            arb_miss_user   => arb_itlb_miss_user,
            arb_miss_ack    => arb_itlb_miss_ack,
            arb_fill_en     => arb_itlb_fill_en,
            arb_fill_phys   => arb_itlb_fill_phys,
            arb_fault       => arb_itlb_fault,
            arb_fault_error => arb_itlb_fault_error,
            paging_en       => paging_en,
            wp_en           => wp_en,
            nxe_en          => nxe_en
        );

    ---------------------------------------------------------------------------
    -- TLB Control (INVLPG and CR3 flush - applied to both TLBs)
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                itlb_invlpg_en <= '0';
                dtlb_invlpg_en <= '0';
                itlb_flush_all <= '0';
                dtlb_flush_all <= '0';
                itlb_flush_non_global <= '0';
                dtlb_flush_non_global <= '0';
            else
                -- Default: deassert
                itlb_invlpg_en <= '0';
                dtlb_invlpg_en <= '0';
                itlb_flush_all <= '0';
                dtlb_flush_all <= '0';
                itlb_flush_non_global <= '0';
                dtlb_flush_non_global <= '0';

                -- INVLPG affects both TLBs
                if invlpg_req = '1' then
                    itlb_invlpg_en <= '1';
                    dtlb_invlpg_en <= '1';
                end if;

                -- CR3 write flushes both TLBs
                if cr3_write = '1' then
                    if pge_en = '1' then
                        itlb_flush_non_global <= '1';
                        dtlb_flush_non_global <= '1';
                    else
                        itlb_flush_all <= '1';
                        dtlb_flush_all <= '1';
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- D-TLB Fill from Arbiter
    ---------------------------------------------------------------------------
    dtlb_fill_en     <= arb_dtlb_fill_en;
    dtlb_fill_linear <= arb_dtlb_fill_linear;
    dtlb_fill_phys   <= arb_dtlb_fill_phys;
    dtlb_fill_pte    <= arb_dtlb_fill_pte;
    dtlb_fill_large  <= arb_dtlb_fill_large;

    ---------------------------------------------------------------------------
    -- I-TLB Fill from Arbiter
    ---------------------------------------------------------------------------
    itlb_fill_en     <= arb_itlb_fill_en;
    itlb_fill_linear <= arb_itlb_fill_linear;
    itlb_fill_phys   <= arb_itlb_fill_phys;
    itlb_fill_pte    <= arb_itlb_fill_pte;
    itlb_fill_large  <= arb_itlb_fill_large;

end architecture rtl;
