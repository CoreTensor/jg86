-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Page Table Walker
-- VHDL-2008
--
-- 2-level page table walker for 32-bit x86 paging (4KB and 4MB pages).
-- Performs PDE→PTE walk via AXI4 bus, returns physical address or fault.
--
-- States:
--   IDLE      - Waiting for walk request
--   FETCH_PDE - Issue PDE fetch request
--   WAIT_PDE  - Wait for PDE response
--   CHECK_PDE - Check PDE validity, handle 4MB pages (PSE)
--   FETCH_PTE - Issue PTE fetch request (4KB pages only)
--   WAIT_PTE  - Wait for PTE response
--   CHECK_PTE - Check PTE validity
--   DONE      - Walk complete, output valid
--   FAULT     - Page fault, output fault info

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.paging_pkg.all;

entity page_walker is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Walk request interface
        walk_req        : in  std_logic;                    -- Start walk
        walk_linear     : in  word_t;                       -- Linear address to translate
        walk_cr3        : in  word_t;                       -- Page directory base (CR3)
        walk_pae        : in  std_logic;                    -- CR4.PAE (PAE paging mode)
        walk_pse        : in  std_logic;                    -- CR4.PSE (4MB pages enabled)
        walk_is_write   : in  std_logic;                    -- Write access (for permission check)
        walk_is_user    : in  std_logic;                    -- User mode access (CPL=3)
        walk_is_exec    : in  std_logic;                    -- Instruction fetch (for NX + PF.ID)
        walk_wp         : in  std_logic;                    -- CR0.WP (write protect)
        walk_nxe        : in  std_logic;                    -- EFER.NXE (NX enable)

        -- Walk result interface
        walk_done       : out std_logic;                    -- Walk complete (hit or fault)
        walk_fault      : out std_logic;                    -- Page fault occurred
        walk_phys       : out phys_addr_t;                  -- Physical address (36-bit, valid if done and not fault)
        walk_pte        : out pte_t;                        -- Final PTE/PDE (for TLB fill)
        walk_is_large   : out std_logic;                    -- 4MB/2MB page (for TLB)
        walk_error      : out pf_error_t;                   -- Page fault error code

        -- Bus lock for SMP-safe A/D bit write-back
        ptw_bus_lock    : out std_logic;

        -- Latched PAE mode (for TLB fill — matches walk-start snapshot)
        walk_pae_latched: out std_logic;

        -- AXI4 master interface (for memory reads)
        axi_out         : out axi4_master_out_t;
        axi_in          : in  axi4_slave_out_t
    );
end entity page_walker;

architecture rtl of page_walker is

    ---------------------------------------------------------------------------
    -- FSM States
    ---------------------------------------------------------------------------
    type state_t is (
        S_IDLE,
        S_FETCH_PDPTE,
        S_WAIT_PDPTE,
        S_CHECK_PDPTE,
        S_FETCH_PDE,
        S_WAIT_PDE,
        S_CHECK_PDE,
        S_WRITE_PDE,        -- Write back PDE with A/D bits set
        S_WAIT_PDE_WR,      -- Wait for PDE write completion
        S_FETCH_PTE,
        S_WAIT_PTE,
        S_CHECK_PTE,
        S_WRITE_PTE,        -- Write back PTE with A/D bits set
        S_WAIT_PTE_WR,      -- Wait for PTE write completion
        S_DONE,
        S_FAULT
    );

    signal state : state_t := S_IDLE;

    ---------------------------------------------------------------------------
    -- Internal Registers
    ---------------------------------------------------------------------------
    signal linear_reg   : word_t := (others => '0');         -- Saved linear address
    signal cr3_reg      : word_t := (others => '0');         -- Saved CR3
    signal pae_reg      : std_logic := '0';                  -- Saved PAE flag
    signal pse_reg      : std_logic := '0';                  -- Saved PSE flag
    signal is_write_reg : std_logic := '0';                  -- Saved write flag
    signal is_user_reg  : std_logic := '0';                  -- Saved user flag
    signal wp_reg       : std_logic := '0';                  -- Saved WP flag (CR0.WP at walk start)
    signal nxe_reg      : std_logic := '0';                  -- Saved NXE flag (EFER.NXE at walk start)
    signal is_exec_reg  : std_logic := '0';                  -- Saved exec flag (instruction fetch)

    signal pde_reg      : pte_t := PTE_NOT_PRESENT;          -- Fetched PDE (non-PAE)
    signal pte_reg      : pte_t := PTE_NOT_PRESENT;          -- Fetched PTE (non-PAE)
    signal pde_write_reg: pte_t := PTE_NOT_PRESENT;          -- PDE with A/D bits to write back
    signal pte_write_reg: pte_t := PTE_NOT_PRESENT;          -- PTE with A/D bits to write back
    signal is_large_reg : std_logic := '0';                  -- 4MB/2MB page detected

    signal fault_reg    : std_logic := '0';                  -- Fault occurred
    signal error_reg    : pf_error_t := PF_ERROR_ZERO;      -- Fault error code

    -- PAE-specific registers
    signal pdpte_reg    : pae_entry_t := PAE_ENTRY_NOT_PRESENT; -- Fetched PDPTE (PAE)
    signal pae_pde_reg  : pae_entry_t := PAE_ENTRY_NOT_PRESENT; -- Fetched PDE (PAE)
    signal pae_pte_reg  : pae_entry_t := PAE_ENTRY_NOT_PRESENT; -- Fetched PTE (PAE)
    signal pae_pde_write_reg : pae_entry_t := PAE_ENTRY_NOT_PRESENT; -- PDE with A/D bits to write back (PAE)
    signal pae_pte_write_reg : pae_entry_t := PAE_ENTRY_NOT_PRESENT; -- PTE with A/D bits to write back (PAE)
    signal entry_lo_reg : word_t := (others => '0');         -- Low 32 bits for 64-bit reads/writes
    signal entry_hi_reg : word_t := (others => '0');         -- High 32 bits for 64-bit writes
    signal entry_hi_pde_reg : word_t := (others => '0');     -- High 32 bits of PDE for reserved bit check
    signal entry_hi_pte_reg : word_t := (others => '0');     -- High 32 bits of PTE for reserved bit check
    signal fetch_hi_word: std_logic := '0';                  -- Flag for second 32-bit read/write

    ---------------------------------------------------------------------------
    -- Address Calculations
    ---------------------------------------------------------------------------
    signal pde_addr     : word_t := (others => '0');         -- PDE physical address (non-PAE)
    signal pte_addr     : word_t := (others => '0');         -- PTE physical address (non-PAE)
    signal phys_addr    : phys_addr_t := (others => '0');    -- Final physical address (36-bit)

    -- PAE address calculations (36-bit for full PFN support)
    signal pdpte_addr   : word_t := (others => '0');         -- PDPTE physical address (PAE, always < 4GB)
    signal pae_pde_addr : phys_addr_t := (others => '0');    -- PDE physical address (PAE, 36-bit)
    signal pae_pte_addr : phys_addr_t := (others => '0');    -- PTE physical address (PAE, 36-bit)

begin

    ---------------------------------------------------------------------------
    -- Non-PAE Address Calculations
    ---------------------------------------------------------------------------
    -- PDE Address: CR3[31:12] (page directory base) | (PDI << 2)
    -- PDI = linear[31:22] (Page Directory Index)
    -- [31:12] = CR3 base, [11:2] = PDI, [1:0] = 00
    ---------------------------------------------------------------------------
    pde_addr <= cr3_reg(CR3_BASE_HI downto CR3_BASE_LO) &
                linear_reg(PDI_HI downto PDI_LO) & "00";

    ---------------------------------------------------------------------------
    -- PTE Address: PDE.PFN[19:0] << 12 | (PTI << 2)
    -- PTI = linear[21:12] (Page Table Index)
    -- [31:12] = PFN (page table base), [11:2] = PTI, [1:0] = 00
    ---------------------------------------------------------------------------
    pte_addr <= pde_reg.pfn & linear_reg(PTI_HI downto PTI_LO) & "00";

    ---------------------------------------------------------------------------
    -- PAE Address Calculations
    ---------------------------------------------------------------------------
    -- PDPTE Address: CR3[31:5] & linear[31:30] & "000"
    -- Only 4 PDPTEs, indexed by bits [31:30], each 8 bytes
    ---------------------------------------------------------------------------
    pdpte_addr <= cr3_reg(PAE_CR3_BASE_HI downto PAE_CR3_BASE_LO) &
                  linear_reg(PAE_PDPTI_HI downto PAE_PDPTI_LO) & "000";

    ---------------------------------------------------------------------------
    -- PAE PDE Address: PDPTE.PFN[23:0] << 12 | (PDI << 3)
    -- PDI = linear[29:21] (9 bits), each entry is 8 bytes
    -- [35:12] = PFN[23:0] (full 24 bits), [11:3] = PDI, [2:0] = 000
    ---------------------------------------------------------------------------
    pae_pde_addr <= pdpte_reg.pfn &
                    linear_reg(PAE_PDI_HI downto PAE_PDI_LO) & "000";

    ---------------------------------------------------------------------------
    -- PAE PTE Address: PDE.PFN[23:0] << 12 | (PTI << 3)
    -- PTI = linear[20:12] (9 bits), each entry is 8 bytes
    -- [35:12] = PFN[23:0] (full 24 bits), [11:3] = PTI, [2:0] = 000
    ---------------------------------------------------------------------------
    pae_pte_addr <= pae_pde_reg.pfn &
                    linear_reg(PAE_PTI_HI downto PAE_PTI_LO) & "000";

    ---------------------------------------------------------------------------
    -- Final Physical Address (36-bit output)
    ---------------------------------------------------------------------------
    process(all)
    begin
        if pae_reg = '1' then
            -- PAE mode: full 36-bit physical address
            if is_large_reg = '1' then
                -- 2MB page: PFN[23:9] << 21 | offset[20:0]
                phys_addr <= pae_pde_reg.pfn(PAE_PFN_WIDTH-1 downto PAE_PDI_WIDTH) &
                             linear_reg(OFFSET_2M_HI downto OFFSET_2M_LO);
            else
                -- 4KB page: PFN[23:0] << 12 | offset[11:0]
                phys_addr <= pae_pte_reg.pfn &
                             linear_reg(OFFSET_4K_HI downto OFFSET_4K_LO);
            end if;
        else
            -- Non-PAE mode: zero-extend 32-bit to 36-bit
            if is_large_reg = '1' then
                -- 4MB page: zero-extend to 36-bit
                phys_addr <= word_to_phys(pde_reg.pfn(PFN_WIDTH-1 downto PDI_WIDTH) &
                                          linear_reg(OFFSET_4M_HI downto OFFSET_4M_LO));
            else
                -- 4KB page: zero-extend to 36-bit
                phys_addr <= word_to_phys(pte_reg.pfn &
                                          linear_reg(OFFSET_4K_HI downto OFFSET_4K_LO));
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Main FSM
    ---------------------------------------------------------------------------
    process(clk)
        variable pde_v : pte_t;
        variable pte_v : pte_t;
        variable pae_pde_v : pae_entry_t;
        variable pae_pte_v : pae_entry_t;
        variable err_v : pf_error_t;
        variable write_lo_v : word_t;
        variable write_hi_v : word_t;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= S_IDLE;
                fault_reg <= '0';
                is_large_reg <= '0';
                axi_out <= AXI4_MASTER_OUT_INIT;
                walk_done <= '0';
                walk_fault <= '0';

            else
                -- Default: deassert done/fault after one cycle
                walk_done <= '0';
                walk_fault <= '0';

                case state is
                    when S_IDLE =>
                        if walk_req = '1' then
                            -- Latch inputs
                            linear_reg <= walk_linear;
                            cr3_reg <= walk_cr3;
                            pae_reg <= walk_pae;
                            pse_reg <= walk_pse;
                            is_write_reg <= walk_is_write;
                            is_user_reg <= walk_is_user;
                            wp_reg <= walk_wp;
                            nxe_reg <= walk_nxe;
                            is_exec_reg <= walk_is_exec;
                            fault_reg <= '0';
                            is_large_reg <= '0';
                            error_reg <= PF_ERROR_ZERO;
                            fetch_hi_word <= '0';

                            -- Start PAE or non-PAE walk
                            if walk_pae = '1' then
                                state <= S_FETCH_PDPTE;
                            else
                                state <= S_FETCH_PDE;
                            end if;
                        end if;

                    when S_FETCH_PDPTE =>
                        -- PAE: Issue PDPTE read request (first of two 32-bit reads)
                        axi_out.arvalid <= '1';
                        if fetch_hi_word = '0' then
                            axi_out.araddr <= (63 downto 32 => '0') & pdpte_addr;
                        else
                            axi_out.araddr <= (63 downto 32 => '0') & std_logic_vector(unsigned(pdpte_addr) + 4);
                        end if;
                        axi_out.rready <= '1';
                        if axi_in.arready = '1' then
                            state <= S_WAIT_PDPTE;
                        end if;

                    when S_FETCH_PDE =>
                        -- Issue PDE read request (AXI4 AR channel)
                        axi_out.arvalid <= '1';
                        if pae_reg = '1' then
                            -- PAE: 64-bit read (two 32-bit transactions)
                            if fetch_hi_word = '0' then
                                axi_out.araddr <= phys_to_addr64(pae_pde_addr);
                            else
                                axi_out.araddr <= phys_to_addr64(std_logic_vector(unsigned(pae_pde_addr) + 4));
                            end if;
                        else
                            -- Non-PAE: single 32-bit read
                            axi_out.araddr <= (63 downto 32 => '0') & pde_addr;
                        end if;
                        axi_out.rready <= '1';
                        if axi_in.arready = '1' then
                            state <= S_WAIT_PDE;
                        end if;

                    when S_WAIT_PDPTE =>
                        axi_out.arvalid <= '0';
                        if axi_in.rvalid = '1' then
                            if axi_in.rresp /= AXI4_RESP_OKAY then
                                -- Bus error during PDPTE fetch
                                fault_reg <= '1';
                                error_reg.p <= '0';
                                error_reg.wr <= is_write_reg;
                                error_reg.us <= is_user_reg;
                                error_reg.rsvd <= '0';
                                error_reg.id <= is_exec_reg;
                                state <= S_FAULT;
                            elsif fetch_hi_word = '0' then
                                -- First word (low 32 bits) received
                                entry_lo_reg <= axi_in.rdata;
                                fetch_hi_word <= '1';
                                state <= S_FETCH_PDPTE;  -- Fetch high word
                            else
                                -- Second word (high 32 bits) received, parse complete entry
                                pdpte_reg <= parse_pae_entry(entry_lo_reg, axi_in.rdata);
                                fetch_hi_word <= '0';
                                state <= S_CHECK_PDPTE;
                            end if;
                        end if;

                    when S_CHECK_PDPTE =>
                        err_v := PF_ERROR_ZERO;
                        err_v.id := is_exec_reg;

                        if pdpte_reg.p = '0' then
                            -- PDPTE not present
                            err_v.p := '0';
                            err_v.wr := is_write_reg;
                            err_v.us := is_user_reg;
                            error_reg <= err_v;
                            fault_reg <= '1';
                            state <= S_FAULT;
                        elsif entry_lo_reg(8 downto 5) /= "0000" or entry_lo_reg(2 downto 1) /= "00" then
                            -- Intel Vol 3A 4.4.1: PDPTE reserved bits [8:5] and [2:1] must be 0
                            -- entry_lo_reg still contains the raw low 32 bits of PDPTE
                            err_v.p := '1';
                            err_v.wr := is_write_reg;
                            err_v.us := is_user_reg;
                            err_v.rsvd := '1';
                            error_reg <= err_v;
                            fault_reg <= '1';
                            state <= S_FAULT;
                        else
                            -- PDPTE valid, continue to PDE
                            state <= S_FETCH_PDE;
                        end if;

                    when S_WAIT_PDE =>
                        axi_out.arvalid <= '0';
                        if axi_in.rvalid = '1' then
                            if axi_in.rresp /= AXI4_RESP_OKAY then
                                -- Bus error during PDE fetch
                                fault_reg <= '1';
                                error_reg.p <= '0';
                                error_reg.wr <= is_write_reg;
                                error_reg.us <= is_user_reg;
                                error_reg.rsvd <= '0';
                                error_reg.id <= is_exec_reg;
                                state <= S_FAULT;
                            elsif pae_reg = '1' then
                                -- PAE mode: 64-bit read
                                if fetch_hi_word = '0' then
                                    -- First word (low 32 bits)
                                    entry_lo_reg <= axi_in.rdata;
                                    fetch_hi_word <= '1';
                                    state <= S_FETCH_PDE;  -- Fetch high word
                                else
                                    -- Second word (high 32 bits)
                                    pae_pde_reg <= parse_pae_entry(entry_lo_reg, axi_in.rdata);
                                    entry_hi_pde_reg <= axi_in.rdata;  -- Save for reserved bit check
                                    fetch_hi_word <= '0';
                                    state <= S_CHECK_PDE;
                                end if;
                            else
                                -- Non-PAE mode: single 32-bit read
                                pde_reg <= parse_pte(axi_in.rdata);
                                state <= S_CHECK_PDE;
                            end if;
                        end if;

                    when S_CHECK_PDE =>
                        err_v := PF_ERROR_ZERO;
                        err_v.id := is_exec_reg;

                        if pae_reg = '1' then
                            -- PAE mode: check pae_pde_reg
                            if pae_pde_reg.p = '0' then
                                -- PDE not present
                                err_v.p := '0';
                                err_v.wr := is_write_reg;
                                err_v.us := is_user_reg;
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            elsif pae_pde_reg.ps = '1' then
                                -- 2MB page (PS bit set in PAE mode)
                                is_large_reg <= '1';

                                -- Check reserved bits for 2MB pages: bits [20:13] and [62:36] must be zero
                                -- pfn[8:1] (bits [20:13]) and high word [30:4] (bits [62:36])
                                if pae_pde_reg.pfn(PAE_2MB_RSVD_WIDTH downto 1) /= (PAE_2MB_RSVD_WIDTH downto 1 => '0') then
                                    err_v.p := '1';
                                    err_v.wr := is_write_reg;
                                    err_v.us := is_user_reg;
                                    err_v.rsvd := '1';
                                    error_reg <= err_v;
                                    fault_reg <= '1';
                                    state <= S_FAULT;
                                elsif entry_hi_pde_reg(30 downto 4) /= (30 downto 4 => '0') then
                                    -- PAE 2MB PDE reserved bits [62:36] must be 0 (for 36-bit MAXPHYADDR)
                                    err_v.p := '1';
                                    err_v.wr := is_write_reg;
                                    err_v.us := is_user_reg;
                                    err_v.rsvd := '1';
                                    error_reg <= err_v;
                                    fault_reg <= '1';
                                    state <= S_FAULT;
                                -- Check permissions
                                elsif is_user_reg = '1' and pae_pde_reg.us = '0' then
                                    -- User accessing supervisor page
                                    err_v.p := '1';
                                    err_v.wr := is_write_reg;
                                    err_v.us := '1';
                                    error_reg <= err_v;
                                    fault_reg <= '1';
                                    state <= S_FAULT;
                                elsif is_write_reg = '1' and pae_pde_reg.rw = '0' and
                                      (is_user_reg = '1' or wp_reg = '1') then
                                    -- Write to read-only page (user or WP=1)
                                    err_v.p := '1';
                                    err_v.wr := '1';
                                    err_v.us := is_user_reg;
                                    error_reg <= err_v;
                                    fault_reg <= '1';
                                    state <= S_FAULT;
                                elsif is_exec_reg = '1' and nxe_reg = '1' and pae_pde_reg.nx = '1' then
                                    -- NX violation on instruction fetch (large page)
                                    err_v.p := '1';
                                    err_v.wr := '0';
                                    err_v.us := is_user_reg;
                                    error_reg <= err_v;
                                    fault_reg <= '1';
                                    state <= S_FAULT;
                                else
                                    -- Access allowed - update A/D bits in PDE
                                    pae_pde_v := pae_pde_reg;
                                    pae_pde_v.a := '1';
                                    if is_write_reg = '1' then
                                        pae_pde_v.d := '1';
                                    end if;
                                    pae_pde_write_reg <= pae_pde_v;
                                    pae_pde_reg <= pae_pde_v;  -- Also update pae_pde_reg for walk_pte output
                                    fetch_hi_word <= '0';  -- Prepare for 64-bit write
                                    if pae_pde_reg.a = '0' or (is_write_reg = '1' and pae_pde_reg.d = '0') then
                                        state <= S_WRITE_PDE;
                                    else
                                        state <= S_DONE;
                                    end if;
                                end if;

                            elsif entry_hi_pde_reg(30 downto 4) /= (30 downto 4 => '0') then
                                -- PAE PDE reserved bits [62:36] must be 0 (for 36-bit MAXPHYADDR)
                                -- High word bits [30:4] correspond to entry bits [62:36]
                                err_v.p := '1';
                                err_v.wr := is_write_reg;
                                err_v.us := is_user_reg;
                                err_v.rsvd := '1';
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            else
                                -- 4KB page, set PDE.A and continue to PTE fetch
                                pae_pde_v := pae_pde_reg;
                                pae_pde_v.a := '1';
                                pae_pde_write_reg <= pae_pde_v;
                                pae_pde_reg <= pae_pde_v;  -- Also update pae_pde_reg for walk_pte output
                                fetch_hi_word <= '0';  -- Prepare for 64-bit write
                                if pae_pde_reg.a = '0' then
                                    state <= S_WRITE_PDE;
                                else
                                    state <= S_FETCH_PTE;
                                end if;
                            end if;

                        else
                            -- Non-PAE mode: check pde_reg
                            pde_v := pde_reg;

                            if pde_v.p = '0' then
                                -- PDE not present
                                err_v.p := '0';
                                err_v.wr := is_write_reg;
                                err_v.us := is_user_reg;
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            elsif pse_reg = '1' and pde_v.ps = '1' then
                                -- 4MB page (PSE enabled and PS bit set)
                                is_large_reg <= '1';

                                -- Check reserved bits [21:13] (must be 0 for 4MB pages)
                                -- These are pfn[9:1] after parsing
                                if pde_v.pfn(9 downto 1) /= "000000000" then
                                    err_v.p := '1';
                                    err_v.wr := is_write_reg;
                                    err_v.us := is_user_reg;
                                    err_v.rsvd := '1';
                                    error_reg <= err_v;
                                    fault_reg <= '1';
                                    state <= S_FAULT;

                                -- Check permissions
                                elsif is_user_reg = '1' and pde_v.us = '0' then
                                    -- User accessing supervisor page
                                    err_v.p := '1';  -- Present but protection fault
                                    err_v.wr := is_write_reg;
                                    err_v.us := '1';
                                    error_reg <= err_v;
                                    fault_reg <= '1';
                                    state <= S_FAULT;
                                elsif is_write_reg = '1' and pde_v.rw = '0' and
                                      (is_user_reg = '1' or wp_reg = '1') then
                                    -- Write to read-only page (user or WP=1)
                                    err_v.p := '1';
                                    err_v.wr := '1';
                                    err_v.us := is_user_reg;
                                    error_reg <= err_v;
                                    fault_reg <= '1';
                                    state <= S_FAULT;
                                else
                                    -- Access allowed - update A/D bits in PDE
                                    pde_v.a := '1';
                                    if is_write_reg = '1' then
                                        pde_v.d := '1';
                                    end if;
                                    pde_write_reg <= pde_v;
                                    pde_reg <= pde_v;  -- Also update pde_reg for walk_pte output
                                    if pde_reg.a = '0' or (is_write_reg = '1' and pde_reg.d = '0') then
                                        state <= S_WRITE_PDE;
                                    else
                                        state <= S_DONE;
                                    end if;
                                end if;

                            else
                                -- 4KB page, set PDE.A and continue to PTE fetch
                                -- PDE permissions are combined with PTE at final check
                                pde_v.a := '1';
                                pde_write_reg <= pde_v;
                                pde_reg <= pde_v;  -- Also update pde_reg for walk_pte output
                                if pde_reg.a = '0' then
                                    state <= S_WRITE_PDE;
                                else
                                    state <= S_FETCH_PTE;
                                end if;
                            end if;
                        end if;

                    when S_FETCH_PTE =>
                        -- Issue PTE read request (AXI4 AR channel)
                        axi_out.arvalid <= '1';
                        if pae_reg = '1' then
                            -- PAE: 64-bit read (two 32-bit transactions)
                            if fetch_hi_word = '0' then
                                axi_out.araddr <= phys_to_addr64(pae_pte_addr);
                            else
                                axi_out.araddr <= phys_to_addr64(std_logic_vector(unsigned(pae_pte_addr) + 4));
                            end if;
                        else
                            -- Non-PAE: single 32-bit read
                            axi_out.araddr <= (63 downto 32 => '0') & pte_addr;
                        end if;
                        axi_out.rready <= '1';
                        if axi_in.arready = '1' then
                            state <= S_WAIT_PTE;
                        end if;

                    when S_WAIT_PTE =>
                        axi_out.arvalid <= '0';
                        if axi_in.rvalid = '1' then
                            if axi_in.rresp /= AXI4_RESP_OKAY then
                                -- Bus error during PTE fetch
                                fault_reg <= '1';
                                error_reg.p <= '0';
                                error_reg.wr <= is_write_reg;
                                error_reg.us <= is_user_reg;
                                error_reg.rsvd <= '0';
                                error_reg.id <= is_exec_reg;
                                state <= S_FAULT;
                            elsif pae_reg = '1' then
                                -- PAE mode: 64-bit read
                                if fetch_hi_word = '0' then
                                    -- First word (low 32 bits)
                                    entry_lo_reg <= axi_in.rdata;
                                    fetch_hi_word <= '1';
                                    state <= S_FETCH_PTE;  -- Fetch high word
                                else
                                    -- Second word (high 32 bits)
                                    pae_pte_reg <= parse_pae_entry(entry_lo_reg, axi_in.rdata);
                                    entry_hi_pte_reg <= axi_in.rdata;  -- Save for reserved bit check
                                    fetch_hi_word <= '0';
                                    state <= S_CHECK_PTE;
                                end if;
                            else
                                -- Non-PAE mode: single 32-bit read
                                pte_reg <= parse_pte(axi_in.rdata);
                                state <= S_CHECK_PTE;
                            end if;
                        end if;

                    when S_CHECK_PTE =>
                        err_v := PF_ERROR_ZERO;
                        err_v.id := is_exec_reg;

                        if pae_reg = '1' then
                            -- PAE mode: check pae_pte_reg and pae_pde_reg
                            if pae_pte_reg.p = '0' then
                                -- PTE not present
                                err_v.p := '0';
                                err_v.wr := is_write_reg;
                                err_v.us := is_user_reg;
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            elsif entry_hi_pte_reg(30 downto 4) /= (30 downto 4 => '0') then
                                -- PAE PTE reserved bits [62:36] must be 0 (for 36-bit MAXPHYADDR)
                                -- High word bits [30:4] correspond to entry bits [62:36]
                                err_v.p := '1';
                                err_v.wr := is_write_reg;
                                err_v.us := is_user_reg;
                                err_v.rsvd := '1';
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            elsif is_user_reg = '1' and (pae_pde_reg.us = '0' or pae_pte_reg.us = '0') then
                                -- User accessing supervisor page (check both PDE and PTE)
                                err_v.p := '1';
                                err_v.wr := is_write_reg;
                                err_v.us := '1';
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            elsif is_write_reg = '1' and (pae_pde_reg.rw = '0' or pae_pte_reg.rw = '0') and
                                  (is_user_reg = '1' or wp_reg = '1') then
                                -- Write to read-only page (check both PDE and PTE, user or WP=1)
                                err_v.p := '1';
                                err_v.wr := '1';
                                err_v.us := is_user_reg;
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            elsif is_exec_reg = '1' and nxe_reg = '1' and pae_pte_reg.nx = '1' then
                                -- NX violation on instruction fetch (4KB PAE)
                                err_v.p := '1';
                                err_v.wr := '0';
                                err_v.us := is_user_reg;
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            else
                                -- Access allowed - update A/D bits in PTE
                                pae_pte_v := pae_pte_reg;
                                pae_pte_v.a := '1';
                                if is_write_reg = '1' then
                                    pae_pte_v.d := '1';
                                end if;
                                pae_pte_write_reg <= pae_pte_v;
                                pae_pte_reg <= pae_pte_v;  -- Also update pae_pte_reg for walk_pte output
                                is_large_reg <= '0';
                                fetch_hi_word <= '0';  -- Prepare for 64-bit write
                                if pae_pte_reg.a = '0' or (is_write_reg = '1' and pae_pte_reg.d = '0') then
                                    state <= S_WRITE_PTE;
                                else
                                    state <= S_DONE;
                                end if;
                            end if;

                        else
                            -- Non-PAE mode: check pte_reg and pde_reg
                            pte_v := pte_reg;
                            pde_v := pde_reg;

                            if pte_v.p = '0' then
                                -- PTE not present
                                err_v.p := '0';
                                err_v.wr := is_write_reg;
                                err_v.us := is_user_reg;
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            elsif is_user_reg = '1' and (pde_v.us = '0' or pte_v.us = '0') then
                                -- User accessing supervisor page (check both PDE and PTE)
                                err_v.p := '1';
                                err_v.wr := is_write_reg;
                                err_v.us := '1';
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            elsif is_write_reg = '1' and (pde_v.rw = '0' or pte_v.rw = '0') and
                                  (is_user_reg = '1' or wp_reg = '1') then
                                -- Write to read-only page (check both PDE and PTE, user or WP=1)
                                err_v.p := '1';
                                err_v.wr := '1';
                                err_v.us := is_user_reg;
                                error_reg <= err_v;
                                fault_reg <= '1';
                                state <= S_FAULT;

                            else
                                -- Access allowed - update A/D bits in PTE
                                pte_v.a := '1';
                                if is_write_reg = '1' then
                                    pte_v.d := '1';
                                end if;
                                pte_write_reg <= pte_v;
                                pte_reg <= pte_v;  -- Also update pte_reg for walk_pte output
                                is_large_reg <= '0';
                                if pte_reg.a = '0' or (is_write_reg = '1' and pte_reg.d = '0') then
                                    state <= S_WRITE_PTE;
                                else
                                    state <= S_DONE;
                                end if;
                            end if;
                        end if;

                    when S_WRITE_PDE =>
                        -- Write back PDE with A/D bits set
                        if pae_reg = '1' then
                            -- PAE mode: 64-bit write (two 32-bit transactions)
                            if fetch_hi_word = '0' then
                                -- Prepare low and high words
                                pae_entry_to_raw(pae_pde_write_reg, write_lo_v, write_hi_v);
                                entry_lo_reg <= write_lo_v;
                                entry_hi_reg <= write_hi_v;
                                -- Write low 32 bits
                                axi_out.awvalid <= '1';
                                axi_out.wvalid <= '1';
                                axi_out.bready <= '1';
                                axi_out.awaddr <= phys_to_addr64(pae_pde_addr);
                                axi_out.wdata <= write_lo_v;
                                if axi_in.awready = '1' and axi_in.wready = '1' then
                                    fetch_hi_word <= '1';
                                    state <= S_WAIT_PDE_WR;
                                end if;
                            else
                                -- Write high 32 bits
                                axi_out.awvalid <= '1';
                                axi_out.wvalid <= '1';
                                axi_out.bready <= '1';
                                axi_out.awaddr <= phys_to_addr64(std_logic_vector(unsigned(pae_pde_addr) + 4));
                                axi_out.wdata <= entry_hi_reg;
                                if axi_in.awready = '1' and axi_in.wready = '1' then
                                    fetch_hi_word <= '0';
                                    state <= S_WAIT_PDE_WR;
                                end if;
                            end if;
                        else
                            -- Non-PAE mode: single 32-bit write
                            axi_out.awvalid <= '1';
                            axi_out.wvalid <= '1';
                            axi_out.bready <= '1';
                            axi_out.awaddr <= (63 downto 32 => '0') & pde_addr;
                            axi_out.wdata <= pte_to_raw(pde_write_reg);
                            if axi_in.awready = '1' and axi_in.wready = '1' then
                                state <= S_WAIT_PDE_WR;
                            end if;
                        end if;

                    when S_WAIT_PDE_WR =>
                        axi_out.awvalid <= '0';
                        axi_out.wvalid <= '0';
                        if axi_in.bvalid = '1' then
                            axi_out.bready <= '0';

                            if pae_reg = '1' and fetch_hi_word = '1' then
                                -- PAE: wrote low word, now write high word
                                state <= S_WRITE_PDE;
                            elsif is_large_reg = '1' then
                                -- Large page complete
                                fetch_hi_word <= '0';
                                state <= S_DONE;
                            else
                                -- 4KB page, continue to PTE fetch
                                fetch_hi_word <= '0';
                                state <= S_FETCH_PTE;
                            end if;
                        end if;

                    when S_WRITE_PTE =>
                        -- Write back PTE with A/D bits set
                        if pae_reg = '1' then
                            -- PAE mode: 64-bit write (two 32-bit transactions)
                            if fetch_hi_word = '0' then
                                -- Prepare low and high words
                                pae_entry_to_raw(pae_pte_write_reg, write_lo_v, write_hi_v);
                                entry_lo_reg <= write_lo_v;
                                entry_hi_reg <= write_hi_v;
                                -- Write low 32 bits
                                axi_out.awvalid <= '1';
                                axi_out.wvalid <= '1';
                                axi_out.bready <= '1';
                                axi_out.awaddr <= phys_to_addr64(pae_pte_addr);
                                axi_out.wdata <= write_lo_v;
                                if axi_in.awready = '1' and axi_in.wready = '1' then
                                    fetch_hi_word <= '1';
                                    state <= S_WAIT_PTE_WR;
                                end if;
                            else
                                -- Write high 32 bits
                                axi_out.awvalid <= '1';
                                axi_out.wvalid <= '1';
                                axi_out.bready <= '1';
                                axi_out.awaddr <= phys_to_addr64(std_logic_vector(unsigned(pae_pte_addr) + 4));
                                axi_out.wdata <= entry_hi_reg;
                                if axi_in.awready = '1' and axi_in.wready = '1' then
                                    fetch_hi_word <= '0';
                                    state <= S_WAIT_PTE_WR;
                                end if;
                            end if;
                        else
                            -- Non-PAE mode: single 32-bit write
                            axi_out.awvalid <= '1';
                            axi_out.wvalid <= '1';
                            axi_out.bready <= '1';
                            axi_out.awaddr <= (63 downto 32 => '0') & pte_addr;
                            axi_out.wdata <= pte_to_raw(pte_write_reg);
                            if axi_in.awready = '1' and axi_in.wready = '1' then
                                state <= S_WAIT_PTE_WR;
                            end if;
                        end if;

                    when S_WAIT_PTE_WR =>
                        axi_out.awvalid <= '0';
                        axi_out.wvalid <= '0';
                        if axi_in.bvalid = '1' then
                            axi_out.bready <= '0';

                            if pae_reg = '1' and fetch_hi_word = '1' then
                                -- PAE: wrote low word, now write high word
                                state <= S_WRITE_PTE;
                            else
                                -- Write complete
                                fetch_hi_word <= '0';
                                state <= S_DONE;
                            end if;
                        end if;

                    when S_DONE =>
                        walk_done <= '1';
                        walk_fault <= '0';
                        -- Clear AXI outputs for clean protocol compliance
                        axi_out <= AXI4_MASTER_OUT_INIT;
                        state <= S_IDLE;

                    when S_FAULT =>
                        walk_done <= '1';
                        walk_fault <= '1';
                        -- Clear AXI outputs for clean protocol compliance
                        axi_out <= AXI4_MASTER_OUT_INIT;
                        state <= S_IDLE;

                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    walk_phys <= phys_addr;
    walk_is_large <= is_large_reg;
    walk_error <= error_reg;

    -- Bus lock for SMP-safe A/D bit write-back
    -- Assert during PDE/PTE write-back states to block other cores' AXI traffic
    ptw_bus_lock <= '1' when state = S_WRITE_PDE or state = S_WAIT_PDE_WR or
                              state = S_WRITE_PTE or state = S_WAIT_PTE_WR
                   else '0';

    -- Latched PAE mode for TLB fill (stable during and after walk)
    walk_pae_latched <= pae_reg;

    -- walk_pte: Convert to pte_t for TLB fill
    -- In PAE mode, convert pae_entry_t to pte_t (take lower 20 bits of PFN)
    process(all)
        variable pae_entry : pae_entry_t;
        variable result : pte_t;
    begin
        if pae_reg = '1' then
            -- PAE mode: convert pae_pde_reg (large page) or pae_pte_reg
            if is_large_reg = '1' then
                pae_entry := pae_pde_reg;
            else
                pae_entry := pae_pte_reg;
            end if;
            -- Convert pae_entry_t to pte_t
            result.p   := pae_entry.p;
            result.rw  := pae_entry.rw;
            result.us  := pae_entry.us;
            result.pwt := pae_entry.pwt;
            result.pcd := pae_entry.pcd;
            result.a   := pae_entry.a;
            result.d   := pae_entry.d;
            result.ps  := pae_entry.ps;
            result.g   := pae_entry.g;
            result.avl := pae_entry.avl;
            result.pfn := pae_entry.pfn(19 downto 0);  -- Take lower 20 bits
            result.nx  := pae_entry.nx;
            walk_pte <= result;
        else
            -- Non-PAE mode: use pde_reg (large page) or pte_reg
            if is_large_reg = '1' then
                walk_pte <= pde_reg;
            else
                walk_pte <= pte_reg;
            end if;
        end if;
    end process;

end architecture rtl;
