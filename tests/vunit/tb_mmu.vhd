-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 MMU Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.paging_pkg.all;

entity tb_mmu is
end entity tb_mmu;

architecture sim of tb_mmu is

    constant CLK_PERIOD : time := 10 ns;

    signal clk          : std_logic := '0';
    signal rst          : std_logic := '1';

    -- Translation interface (D-TLB via legacy interface)
    signal trans_req    : std_logic := '0';
    signal trans_linear : word_t := (others => '0');
    signal trans_is_write: std_logic := '0';
    signal trans_is_user : std_logic := '0';
    signal trans_done   : std_logic;
    signal trans_fault  : std_logic;
    signal trans_ready  : std_logic;
    signal trans_phys   : phys_addr_t;
    signal trans_error  : pf_error_t;

    -- I-TLB interface
    signal itrans_req    : std_logic := '0';
    signal itrans_linear : word_t := (others => '0');
    signal itrans_is_user: std_logic := '0';
    signal itrans_done   : std_logic;
    signal itrans_fault  : std_logic;
    signal itrans_phys   : phys_addr_t;
    signal itrans_error  : pf_error_t;

    -- Control registers
    signal cr3          : word_t := (others => '0');
    signal paging_en    : std_logic := '0';
    signal wp_en        : std_logic := '0';
    signal pae_en       : std_logic := '0';
    signal pse_en       : std_logic := '0';
    signal pge_en       : std_logic := '0';
    signal nxe_en       : std_logic := '0';

    -- TLB control
    signal invlpg_req   : std_logic := '0';
    signal invlpg_linear: word_t := (others => '0');
    signal cr3_write    : std_logic := '0';

    -- AXI4 interface
    signal axi_out      : axi4_master_out_t;
    signal axi_in       : axi4_slave_out_t := AXI4_SLAVE_OUT_INIT;

    -- Testbench memory write interface (used by stim_proc to modify sim_mem)
    signal tb_mem_wr_en   : std_logic := '0';
    signal tb_mem_wr_idx  : natural range 0 to 4095 := 0;
    signal tb_mem_wr_data : word_t := (others => '0');
    signal tb_mem_wr_done : std_logic := '0';

    -- Simulated memory for page tables (driven only by mem_proc)
    -- Size increased for PAE tests (need up to ~3KB for PAE page tables)
    type mem_t is array (0 to 4095) of word_t;
    signal sim_mem      : mem_t := (
        0 => x"00000003",  -- PDE at index 0: P=1, RW=1
        1 => x"00005003",  -- PTE at index 1: PFN=5, P=1, RW=1
        2 => x"00000000",  -- PDE at index 2: not present (for Test 6)
        3 => x"00C00087",  -- PDE at index 3: 4MB page (for Test 7)
        4 => x"00000003",  -- PDE at index 4
        5 => x"0000A001",  -- PTE at index 5: read-only (for Test 8)
        6 => x"00000003",  -- PDE at index 6
        7 => x"0000B103",  -- PTE at index 7: global (for Test 9)
        others => (others => '0')
    );

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    -- Wait for D-TLB translation to complete
    procedure wait_trans_done is
    begin
        while trans_done = '0' loop
            wait for CLK_PERIOD;
        end loop;
    end procedure;

    -- Wait for I-TLB translation to complete
    procedure wait_itrans_done is
    begin
        while itrans_done = '0' loop
            wait for CLK_PERIOD;
        end loop;
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.mmu
        port map (
            clk           => clk,
            rst           => rst,
            -- Translation interface (maps to D-TLB)
            trans_req     => trans_req,
            trans_linear  => trans_linear,
            trans_is_write=> trans_is_write,
            trans_is_user => trans_is_user,
            trans_done    => trans_done,
            trans_fault   => trans_fault,
            trans_ready   => trans_ready,
            trans_phys    => trans_phys,
            trans_error   => trans_error,
            -- I-TLB interface
            itrans_req    => itrans_req,
            itrans_linear => itrans_linear,
            itrans_is_user => itrans_is_user,
            itrans_done   => itrans_done,
            itrans_fault  => itrans_fault,
            itrans_phys   => itrans_phys,
            itrans_error  => itrans_error,
            -- Control registers
            cr3           => cr3,
            paging_en     => paging_en,
            wp_en         => wp_en,
            pae_en        => pae_en,
            pse_en        => pse_en,
            pge_en        => pge_en,
            nxe_en        => nxe_en,
            invlpg_req    => invlpg_req,
            invlpg_linear => invlpg_linear,
            cr3_write     => cr3_write,
            ptw_bus_lock  => open,
            axi_out       => axi_out,
            axi_in        => axi_in
        );

    ---------------------------------------------------------------------------
    -- Simulated Memory (responds to AXI reads/writes and testbench writes)
    ---------------------------------------------------------------------------
    mem_proc : process(clk)
        variable addr_idx : natural;
    begin
        if rising_edge(clk) then
            axi_in.rvalid <= '0';
            axi_in.bvalid <= '0';
            axi_in.rdata <= (others => '0');
            tb_mem_wr_done <= '0';

            -- Testbench write handling (priority over AXI to avoid conflicts)
            if tb_mem_wr_en = '1' then
                sim_mem(tb_mem_wr_idx) <= tb_mem_wr_data;
                tb_mem_wr_done <= '1';
            -- Write handling (A/D bit write-back from page walker)
            elsif axi_out.awvalid = '1' and axi_out.wvalid = '1' then
                addr_idx := to_integer(unsigned(axi_out.awaddr(13 downto 2)));
                sim_mem(addr_idx) <= axi_out.wdata;
                axi_in.bvalid <= '1';
            end if;

            -- Read handling
            if axi_out.arvalid = '1' then
                addr_idx := to_integer(unsigned(axi_out.araddr(13 downto 2)));
                axi_in.rdata <= sim_mem(addr_idx);
                axi_in.rvalid <= '1';
                report "MEM READ: addr=" & to_hstring(axi_out.araddr) &
                       " idx=" & integer'image(addr_idx) &
                       " data=" & to_hstring(sim_mem(addr_idx)) severity note;
            end if;
        end if;
    end process;

    -- AXI4 always-ready signals
    axi_in.arready <= '1';
    axi_in.rresp <= AXI4_RESP_OKAY;
    axi_in.rlast <= axi_in.rvalid;
    axi_in.awready <= '1';
    axi_in.wready <= '1';
    axi_in.bresp <= AXI4_RESP_OKAY;

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
    begin
        -- Wait for reset
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Test 1: Translation with paging disabled (passthrough)
        -----------------------------------------------------------------
        report "Test 1: Paging disabled (passthrough)";

        paging_en <= '0';
        trans_linear <= x"12345678";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "Paging disabled should not fault");
        check(trans_phys = x"012345678", "Passthrough: phys should equal linear");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 2: Translation with paging enabled (TLB miss -> walk)
        -----------------------------------------------------------------
        report "Test 2: Paging enabled, TLB miss, successful walk";

        -- Page tables initialized in sim_mem declaration:
        -- sim_mem(0) = 0x00000003: PDE at PDI=0, present, R/W, PFN=0
        -- sim_mem(1) = 0x00005003: PTE at PTI=1, present, R/W, PFN=5
        -- Linear 0x00001ABC: PDI=0, PTI=1, offset=0xABC -> Physical 0x00005ABC

        paging_en <= '1';
        cr3 <= x"00000000";
        pse_en <= '0';
        trans_linear <= x"00001ABC";  -- PDI=0, PTI=1, offset=0xABC
        trans_is_write <= '0';
        trans_is_user <= '0';
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "Walk should succeed");
        report "DEBUG Test 2: trans_phys = " & to_hstring(trans_phys) severity note;
        check(trans_phys = x"000005ABC", "Physical address mismatch");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 3: TLB hit (same page, different offset)
        -----------------------------------------------------------------
        report "Test 3: TLB hit";

        -- Same page as test 2, different offset - should hit TLB
        trans_linear <= x"00001123";  -- Same page, different offset
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "TLB hit should succeed");
        check(trans_phys = x"000005123", "TLB hit physical address");

        wait for CLK_PERIOD * 5;  -- Extra wait for arbiter/walker to settle

        -----------------------------------------------------------------
        -- Test 4: INVLPG clears TLB entry
        -----------------------------------------------------------------
        report "Test 4: INVLPG clears TLB entry";

        -- Invalidate the entry
        invlpg_req <= '1';
        invlpg_linear <= x"00001000";
        wait for CLK_PERIOD;
        invlpg_req <= '0';
        wait for CLK_PERIOD * 3;  -- Extra wait for INVLPG to propagate

        -- Change page table to point to different physical page
        tb_mem_wr_idx <= 1;
        tb_mem_wr_data <= x"00007003";  -- PTE: PFN=7 now
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD * 2;  -- Ensure write completes

        -- Access should trigger a new walk (TLB miss)
        trans_linear <= x"00001000";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "Walk after INVLPG should succeed");
        check(trans_phys = x"000007000", "Should use new PTE after INVLPG");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 5: CR3 write flushes TLB
        -----------------------------------------------------------------
        report "Test 5: CR3 write flushes TLB";

        -- Setup a different mapping
        tb_mem_wr_idx <= 1;
        tb_mem_wr_data <= x"00009003";  -- PTE: PFN=9 now
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Write CR3 (no PGE, so flush all)
        pge_en <= '0';
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD;

        -- Access should use new mapping
        trans_linear <= x"00001000";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "Walk after CR3 write should succeed");
        check(trans_phys = x"000009000", "Should use new PTE after CR3 flush");

        wait for CLK_PERIOD * 10;  -- Extra wait for arbiter/walker to fully complete

        -----------------------------------------------------------------
        -- Test 6: Page fault (not present)
        -----------------------------------------------------------------
        report "Test 6: Page fault (not present)";

        -- Setup not-present PDE (already in initial declaration)
        -- sim_mem(2) is already 0x00000000

        trans_linear <= x"00800000";  -- PDI=2
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '1', "Should fault on not-present");
        check(trans_error.p = '0', "Error P=0");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 7: 4MB page with PSE
        -----------------------------------------------------------------
        report "Test 7: 4MB page with PSE";

        -- 4MB PDE already set in initial declaration:
        -- sim_mem(3) = 0x00C00087: PS=1, present, R/W
        -- Physical 0x00C00000 (4MB aligned): PFN[19:10] = 3

        pse_en <= '1';
        trans_linear <= x"00C12345";  -- PDI=3, offset=0x12345
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "4MB page should succeed");
        check(trans_phys = x"000C12345", "4MB physical address");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 8: TLB permission check (write to read-only with WP=1)
        -----------------------------------------------------------------
        report "Test 8: TLB permission check";

        -- First, prime TLB with read-only page
        tb_mem_wr_idx <= 4;
        tb_mem_wr_data <= x"00000003";  -- PDE: present, R/W
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 5;
        tb_mem_wr_data <= x"0000A001";  -- PTE: PFN=A, present, read-only
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Flush TLB first
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD;

        -- Enable WP for supervisor R/O fault
        wp_en <= '1';

        -- Read access (should succeed)
        trans_linear <= x"01005000";  -- PDI=4, PTI=5
        trans_is_write <= '0';
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;
        check(trans_fault = '0', "Read should succeed");

        -- Now write access (should fault from TLB with WP=1)
        trans_linear <= x"01005000";
        trans_is_write <= '1';
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '1', "Write to read-only should fault with WP=1");
        check(trans_error.wr = '1', "Error WR=1");

        trans_is_write <= '0';  -- Reset
        wp_en <= '0';  -- Reset
        wait for CLK_PERIOD * 10;  -- Extra wait for arbiter/walker to settle

        -----------------------------------------------------------------
        -- Test 9: Global page survives non-global flush
        -----------------------------------------------------------------
        report "Test 9: Global page survives non-global flush";

        -- Setup global page
        tb_mem_wr_idx <= 6;
        tb_mem_wr_data <= x"00000003";  -- PDE: present
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 7;
        tb_mem_wr_data <= x"0000B103";  -- PTE: PFN=B, present, R/W, G=1 (bit 8)
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Flush TLB first
        pge_en <= '0';
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD;

        -- Prime TLB with global page
        trans_linear <= x"01807000";  -- PDI=6, PTI=7
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;
        check(trans_phys = x"00000B000", "Global page primed");

        -- Change PTE in memory
        tb_mem_wr_idx <= 7;
        tb_mem_wr_data <= x"0000C103";  -- PTE: PFN=C now
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Flush non-global entries (PGE=1)
        pge_en <= '1';
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD;

        -- Access should still use cached global entry
        trans_linear <= x"01807000";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "Global page should hit");
        check(trans_phys = x"00000B000", "Global page should use cached value");

        -- Now flush all (PGE=0)
        pge_en <= '0';
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 5;  -- Extra wait for flush to propagate

        -- Access should use new PTE
        trans_linear <= x"01807000";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "After full flush should succeed");
        check(trans_phys = x"00000C000", "Should use new PTE after full flush");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- PAE TESTS
        -- PAE mode uses 3-level paging with 64-bit entries:
        --   CR3[31:5] -> PDPTE table (4 entries)
        --   PDPTE.PFN -> Page Directory (512 entries per PD)
        --   PDE.PFN -> Page Table (512 entries per PT)
        --
        -- Memory layout for PAE tests:
        --   CR3 = 0x00000100 (PDPTE table at 0x100)
        --   PDPTE[0] at 0x100-0x107 -> sim_mem[64,65]
        --   PD at 0x200 -> PDE[0] at sim_mem[128,129]
        --   PT at 0x300 -> PTE[0] at sim_mem[192,193]
        -----------------------------------------------------------------

        -----------------------------------------------------------------
        -- Test 10: PAE 4KB page (PDPTE -> PDE -> PTE)
        -----------------------------------------------------------------
        report "Test 10: PAE 4KB page (3-level walk)";

        -- Flush TLB first
        pge_en <= '0';
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- Setup PAE page tables
        -- PDPTE[0] at 0x100 (sim_mem[64,65]): P=1, points to PD at 0x200
        -- PFN[19:0] = 0x200 >> 12 = 0, but we need PFN = 0x00200 >> 12 = 0
        -- Actually for PDPTE, the physical addr of PD is PDPTE.pfn << 12
        -- So to point to 0x200, PFN should be 0 (0x200 >> 12 = 0, but that's wrong)
        -- Wait, 0x200 >> 12 = 0. We need larger addresses or accept this.
        -- Let me use PD at 0x1000, PT at 0x2000, but sim_mem is only 256 entries.
        -- sim_mem[256] = addr 0x400. Not enough for 0x1000.
        --
        -- Alternative: Use byte addresses directly. PD at 0x200 means:
        -- PDPTE.pfn[19:0] = 0x200 >> 12 = 0, which gives PD base = 0.
        -- That's wrong. Let me reconsider.
        --
        -- For PAE, pae_pde_addr = pdpte_reg.pfn(19:0) & linear[29:21] & "000"
        -- If PDPTE.pfn = 0x00000 (pointing to physical 0), PDE[0] is at 0x000.
        -- But that conflicts with non-PAE PDE/PTE.
        --
        -- Better approach: Use different linear addresses for PAE.
        -- Linear 0x40000000 has PDPTI=1, so uses PDPTE[1].
        -- PDPTE[1] at 0x108 (sim_mem[66,67]).
        --
        -- For simplicity, let's use:
        --   CR3 = 0x00000100 (PDPTE table at 0x100)
        --   Linear = 0x40200000 (PDPTI=1, PDI=1, PTI=0)
        --   PDPTE[1] points to PD base = 0 -> PDE[1] at 0x008
        --   PDE[1] points to PT base = 0 -> PTE[0] at 0x000
        --   (but this still conflicts)
        --
        -- Actually, let me use completely separate memory regions.
        -- Linear 0x40000000 -> PDPTI=1, PDI=0, PTI=0
        -- PDPTE[1] at sim_mem[66,67], points to PD at sim_mem base 128
        -- For that, PDPTE.pfn needs to give address 0x200 (128*4).
        -- 0x200 >> 12 = 0, so PFN=0, PDE addr = 0 + PDI*8 = 0.
        --
        -- I need to think differently. The sim_mem index is addr[9:2].
        -- So sim_mem[128] is address 128*4 = 0x200.
        -- For PDPTE.pfn to produce addr 0x200 for PDE[0]:
        --   pae_pde_addr = pfn[19:0] & PDI[8:0] & "000"
        --   With PDI=0: pae_pde_addr = pfn[19:0] & "000000000" & "000" = pfn << 12
        --   To get 0x200, pfn << 12 = 0x200, so pfn = 0 (since 0x200 < 0x1000)
        --   That doesn't work.
        --
        -- The issue is the page walker uses 4KB-aligned tables. With sim_mem
        -- only having 256 entries (1KB), we can't have multiple 4KB tables.
        --
        -- Solution: Expand sim_mem to 4096 entries, or use overlapping tables.
        -- For now, let's use PFN=0 for all table bases, but use different
        -- indices (PDI, PTI) to access different sim_mem locations.
        --
        -- With PDPTE pointing to PD at base 0, and PDI=64:
        --   PDE addr = 0 + 64*8 = 0x200 -> sim_mem[128]
        -- Linear with PDI=64: linear[29:21]=64=0x40, so linear = 0x4xxxxxxx
        -- But PDPTI=1 for 0x4xxxxxxx.
        --
        -- Let's use: linear = 0x40800000
        --   PDPTI = 1 (bits 31:30)
        --   PDI = 4 (bits 29:21) -> PDE at 4*8 = 0x20 -> sim_mem[8] (conflicts!)
        --
        -- This is getting complicated. Let me just expand sim_mem to 4096 entries
        -- and use proper 4KB-aligned tables.

        -- For now, let's use a workaround: have PDPTE/PDE/PTE all point to
        -- overlapping regions, using different linear addresses to avoid conflicts.
        --
        -- Simpler approach: CR3=0 for PAE, PDPTE at 0, PD/PT also at 0.
        -- PDPTE[0] at sim_mem[0,1]
        -- With PDPTE.pfn=0, PDE[0] at sim_mem[0,1] (same as PDPTE!)
        -- That's not going to work either.
        --
        -- Let me just use linear addresses that produce non-conflicting indices.
        -- For PAE with CR3=0:
        --   PDPTE[0] at addr=0 (sim_mem[0,1])
        --   PDPTE[1] at addr=8 (sim_mem[2,3])
        --   PDPTE[2] at addr=16 (sim_mem[4,5])
        --   PDPTE[3] at addr=24 (sim_mem[6,7])
        --
        -- If PDPTE[0].pfn = 0x00008 (>> 12 gives PD at 0x8000):
        --   PDE addr = 0x8000 + PDI*8
        --   sim_mem[0x8000>>2 = 0x2000] - way too large
        --
        -- The fundamental problem is PAE uses 4KB-aligned tables, but we have
        -- limited sim_mem. Let me expand sim_mem to handle this.

        -- WORKAROUND: Use a minimal memory footprint by having:
        -- - PDPTE[0] at sim_mem[64,65] pointing to PD at physical 0 (pfn=0)
        -- - PDE[0] at sim_mem[0,1] (reuse non-PAE space with different content)
        -- - PTE at sim_mem[8,9] (adjacent)
        -- But wait, PDE[0] in PAE needs 64-bit, so sim_mem[0]=low, sim_mem[1]=high
        -- This conflicts with non-PAE PDE at sim_mem[0].
        --
        -- Best solution: Use dedicated PAE memory starting at sim_mem[64].
        -- CR3 = 0x00000100 (PDPTE at 0x100 = sim_mem[64])
        -- For PDPTE.pfn to give PD address, we need:
        --   With pfn=0 and PDI=32: PDE addr = 0 + 32*8 = 0x100 = sim_mem[64]
        --   That overlaps with PDPTE!
        --
        -- With pfn=0x00001 (points to 0x1000) and PDI=0:
        --   PDE addr = 0x1000 -> sim_mem[0x400] - too large
        --
        -- I'll expand sim_mem to 8192 entries to properly test PAE.

        -- Setup CR3 for PAE mode
        cr3 <= x"00000100";  -- PDPTE table at physical 0x100
        pae_en <= '1';
        pse_en <= '0';

        -- PDPTE[0] at 0x100 (sim_mem[64,65]): Present, points to PD at 0x1000
        -- Low word: P=1, pfn[19:0]=0x00001 (base addr 0x1000)
        tb_mem_wr_idx <= 64;
        tb_mem_wr_data <= x"00001001";  -- P=1, PFN[19:0]=1 -> PD at 0x1000
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 65;
        tb_mem_wr_data <= x"00000000";  -- High word: pfn[23:20]=0, NX=0
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- PDE[0] at 0x1000 (sim_mem[1024,1025]): Present, points to PT at 0x2000
        tb_mem_wr_idx <= 1024;
        tb_mem_wr_data <= x"00002003";  -- P=1, RW=1, PFN[19:0]=2 -> PT at 0x2000
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 1025;
        tb_mem_wr_data <= x"00000000";  -- High word
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- PTE[0] at 0x2000 (sim_mem[2048,2049]): Present, maps to phys 0x00012000
        tb_mem_wr_idx <= 2048;
        tb_mem_wr_data <= x"00012003";  -- P=1, RW=1, PFN[19:0]=0x12 -> phys 0x12000
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 2049;
        tb_mem_wr_data <= x"00000000";  -- High word: pfn[23:20]=0
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Translate linear 0x00000ABC (PDPTI=0, PDI=0, PTI=0, offset=0xABC)
        trans_linear <= x"00000ABC";
        trans_is_write <= '0';
        trans_is_user <= '0';
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "PAE 4KB walk should succeed");
        report "DEBUG Test 10: trans_phys = " & to_hstring(trans_phys) severity note;
        check(trans_phys = x"000012ABC", "PAE 4KB physical address");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 11: PAE 2MB page (PDPTE -> PDE with PS=1)
        -----------------------------------------------------------------
        report "Test 11: PAE 2MB page (2-level walk)";

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- Setup PDPTE[1] at 0x108 (sim_mem[66,67]) pointing to PD at 0x3000
        tb_mem_wr_idx <= 66;
        tb_mem_wr_data <= x"00003001";  -- P=1, PFN=3 -> PD at 0x3000
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 67;
        tb_mem_wr_data <= x"00000000";
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- PDE[0] at 0x3000 (sim_mem[3072,3073]): 2MB page (PS=1), maps to 0x00400000
        -- For 2MB page: PFN[23:9] gives physical base, offset is linear[20:0]
        -- Physical 0x00400000 = PFN 0x00400 (>> 12), so pfn[23:9] = 0x0020
        tb_mem_wr_idx <= 3072;
        tb_mem_wr_data <= x"00400087";  -- P=1, RW=1, PS=1, PFN[19:0]=0x400
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 3073;
        tb_mem_wr_data <= x"00000000";  -- High: pfn[23:20]=0
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Translate linear 0x40012345 (PDPTI=1, PDI=0, offset=0x12345)
        trans_linear <= x"40012345";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "PAE 2MB walk should succeed");
        report "DEBUG Test 11: trans_phys = " & to_hstring(trans_phys) severity note;
        check(trans_phys = x"000412345", "PAE 2MB physical address");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 12: PAE not-present PDPTE
        -----------------------------------------------------------------
        report "Test 12: PAE not-present PDPTE";

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- PDPTE[2] at 0x110 (sim_mem[68,69]): Not present
        tb_mem_wr_idx <= 68;
        tb_mem_wr_data <= x"00000000";  -- P=0
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 69;
        tb_mem_wr_data <= x"00000000";
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Translate linear 0x80000000 (PDPTI=2)
        trans_linear <= x"80000000";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '1', "PAE not-present PDPTE should fault");
        check(trans_error.p = '0', "PAE PDPTE fault: P=0");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 13: PAE not-present PDE
        -----------------------------------------------------------------
        report "Test 13: PAE not-present PDE";

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- Setup PDPTE[0] valid (already done), but make PDE[1] not present
        -- PDE[1] at 0x1008 (sim_mem[1026,1027]): Not present
        tb_mem_wr_idx <= 1026;
        tb_mem_wr_data <= x"00000000";  -- P=0
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 1027;
        tb_mem_wr_data <= x"00000000";
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Translate linear 0x00200000 (PDPTI=0, PDI=1, PTI=0)
        trans_linear <= x"00200000";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '1', "PAE not-present PDE should fault");
        check(trans_error.p = '0', "PAE PDE fault: P=0");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 14: PAE not-present PTE
        -----------------------------------------------------------------
        report "Test 14: PAE not-present PTE";

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- PDE[0] valid (from Test 10), but make PTE[1] not present
        -- PTE[1] at 0x2008 (sim_mem[2050,2051]): Not present
        tb_mem_wr_idx <= 2050;
        tb_mem_wr_data <= x"00000000";  -- P=0
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 2051;
        tb_mem_wr_data <= x"00000000";
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Translate linear 0x00001000 (PDPTI=0, PDI=0, PTI=1)
        trans_linear <= x"00001000";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '1', "PAE not-present PTE should fault");
        check(trans_error.p = '0', "PAE PTE fault: P=0");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 15: PAE reserved bit violation in PDPTE
        -----------------------------------------------------------------
        report "Test 15: PAE reserved bit violation in PDPTE";

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- PDPTE[3] at 0x118 (sim_mem[70,71]): Present but reserved bits set
        -- Intel Vol 3A 4.4.1: PDPTE reserved bits [8:5] and [2:1] must be 0
        tb_mem_wr_idx <= 70;
        tb_mem_wr_data <= x"00001021";  -- P=1, bit 5 set (reserved)
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 71;
        tb_mem_wr_data <= x"00000000";
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Translate linear 0xC0000000 (PDPTI=3)
        trans_linear <= x"C0000000";
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '1', "PAE PDPTE reserved bit should fault");
        check(trans_error.rsvd = '1', "PAE PDPTE fault: RSVD=1");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 16: PAE write to read-only page
        -----------------------------------------------------------------
        report "Test 16: PAE write to read-only page";

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- Setup PTE[2] as read-only
        -- PTE[2] at 0x2010 (sim_mem[2052,2053]): P=1, RW=0
        tb_mem_wr_idx <= 2052;
        tb_mem_wr_data <= x"00020001";  -- P=1, RW=0, PFN=0x20
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 2053;
        tb_mem_wr_data <= x"00000000";
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Enable WP for write protection testing
        wp_en <= '1';

        -- Read access should succeed
        trans_linear <= x"00002000";  -- PDPTI=0, PDI=0, PTI=2
        trans_is_write <= '0';
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;
        check(trans_fault = '0', "PAE read of read-only should succeed");

        -- Write access should fault (TLB hit with WP=1)
        trans_linear <= x"00002000";
        trans_is_write <= '1';
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '1', "PAE write to read-only should fault with WP=1");
        check(trans_error.wr = '1', "PAE write fault: WR=1");

        trans_is_write <= '0';  -- Reset
        wp_en <= '0';  -- Reset
        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 17: PAE TLB hit after walk
        -----------------------------------------------------------------
        report "Test 17: PAE TLB hit";

        -- Don't flush TLB, use cached entry from Test 10
        -- Access same page with different offset
        trans_linear <= x"00000123";  -- Same page as Test 10
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "PAE TLB hit should succeed");
        check(trans_phys = x"000012123", "PAE TLB hit physical address");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Restore non-PAE mode for I-TLB tests
        -----------------------------------------------------------------
        pae_en <= '0';
        cr3 <= x"00000000";
        pse_en <= '0';

        -- Flush TLB
        pge_en <= '0';
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -----------------------------------------------------------------
        -- I-TLB TESTS
        -----------------------------------------------------------------

        -----------------------------------------------------------------
        -- Test 18: I-TLB paging-disabled passthrough
        -----------------------------------------------------------------
        report "Test 18: I-TLB paging disabled passthrough";

        paging_en <= '0';
        itrans_linear <= x"AABB0000";
        itrans_req <= '1';
        wait for CLK_PERIOD;
        itrans_req <= '0';

        wait_itrans_done;

        check(itrans_fault = '0', "I-TLB passthrough should not fault");
        check(itrans_phys = x"0AABB0000", "I-TLB passthrough: phys=linear");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 19: I-TLB miss -> walk -> fill (basic translation)
        -----------------------------------------------------------------
        report "Test 19: I-TLB miss -> walk -> fill";

        paging_en <= '1';

        -- Restore PTE[0] at sim_mem[1] for non-PAE walk (PDI=0, PTI=0)
        -- PDE at sim_mem[0] = 0x00000003 (present, R/W, PFN=0)
        -- PTE at sim_mem[0] = need to set up for PTI=0
        -- Actually sim_mem[0] is the PDE for PDI=0. PTE index = PDI + PTI.
        -- For linear 0x00000000: PDI=0, PTI=0 -> PDE at sim_mem[0], PTE at PFN*1024+0
        -- PDE PFN=0, so PT at phys 0. PTE[0] at sim_mem[0] = same as PDE!
        -- Need to use a different linear address.
        -- Use linear 0x00001000: PDI=0, PTI=1 -> PTE at sim_mem[1]
        tb_mem_wr_idx <= 1;
        tb_mem_wr_data <= x"00005063";  -- PTE: PFN=5, P=1, RW=1, US=1, A=1, D=1
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        itrans_linear <= x"00001ABC";  -- PDI=0, PTI=1, offset=0xABC
        itrans_is_user <= '0';
        itrans_req <= '1';
        wait for CLK_PERIOD;
        itrans_req <= '0';

        wait_itrans_done;

        check(itrans_fault = '0', "I-TLB walk should succeed");
        check(itrans_phys = x"000005ABC", "I-TLB physical address");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 20: I-TLB NX fault (nxe_en=1, PTE with nx=1)
        -----------------------------------------------------------------
        report "Test 20: I-TLB NX fault";

        -- Enable PAE mode (NX requires PAE)
        pae_en <= '1';
        nxe_en <= '1';
        cr3 <= x"00000100";

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- Setup PTE[3] at 0x2018 (sim_mem[2054,2055]): Present, NX=1
        tb_mem_wr_idx <= 2054;
        tb_mem_wr_data <= x"00030063";  -- P=1, RW=1, US=1, A=1, D=1, PFN=0x30
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 2055;
        tb_mem_wr_data <= x"80000000";  -- High word: NX=1 (bit 31 of high = bit 63)
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- I-TLB translation of NX page should fault
        itrans_linear <= x"00003000";  -- PDPTI=0, PDI=0, PTI=3
        itrans_is_user <= '0';
        itrans_req <= '1';
        wait for CLK_PERIOD;
        itrans_req <= '0';

        wait_itrans_done;

        check(itrans_fault = '1', "I-TLB NX should fault");
        check(itrans_error.id = '1', "I-TLB NX fault: ID=1 (instruction)");

        -- D-TLB should NOT fault on same NX page (data access)
        trans_linear <= x"00003000";
        trans_is_write <= '0';
        trans_is_user <= '0';
        trans_req <= '1';
        wait for CLK_PERIOD;
        trans_req <= '0';

        wait_trans_done;

        check(trans_fault = '0', "D-TLB should not fault on NX page");

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- Test 21: I-TLB user/supervisor fault
        -----------------------------------------------------------------
        report "Test 21: I-TLB user/supervisor fault";

        -- Flush TLB
        cr3_write <= '1';
        wait for CLK_PERIOD;
        cr3_write <= '0';
        wait for CLK_PERIOD * 3;

        -- Setup PTE[4] at 0x2020 (sim_mem[2056,2057]): Present, US=0 (supervisor)
        tb_mem_wr_idx <= 2056;
        tb_mem_wr_data <= x"00040063";  -- P=1, RW=1, US=0 (bit2=0), A=1, D=1, PFN=0x40
        -- Actually US=0 means bit 2 is 0. 0x63 = 0110_0011 -> bit2=0.
        -- Wait: 0x63 = 0b01100011, bit2 = 0. So US=0. Correct.
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        tb_mem_wr_idx <= 2057;
        tb_mem_wr_data <= x"00000000";  -- NX=0
        tb_mem_wr_en <= '1';
        wait for CLK_PERIOD;
        tb_mem_wr_en <= '0';
        wait for CLK_PERIOD;

        -- User-mode fetch from supervisor page should fault
        itrans_linear <= x"00004000";  -- PDPTI=0, PDI=0, PTI=4
        itrans_is_user <= '1';
        itrans_req <= '1';
        wait for CLK_PERIOD;
        itrans_req <= '0';

        wait_itrans_done;

        check(itrans_fault = '1', "I-TLB US fault: user accessing supervisor page");
        check(itrans_error.us = '1', "I-TLB US fault: US=1");
        check(itrans_error.id = '1', "I-TLB US fault: ID=1 (instruction)");
        check(itrans_error.wr = '0', "I-TLB US fault: WR=0 (instruction fetch)");

        -- Cleanup
        nxe_en <= '0';
        pae_en <= '0';
        cr3 <= x"00000000";
        itrans_is_user <= '0';

        wait for CLK_PERIOD * 10;

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL MMU TESTS PASSED ===" severity note;
        wait for CLK_PERIOD * 5;
        std.env.stop(0);
    end process;

end architecture sim;
