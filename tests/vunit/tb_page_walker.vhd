-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Page Walker Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.paging_pkg.all;

entity tb_page_walker is
end entity tb_page_walker;

architecture sim of tb_page_walker is

    constant CLK_PERIOD : time := 10 ns;

    signal clk          : std_logic := '0';
    signal rst          : std_logic := '1';

    -- Walk request interface
    signal walk_req     : std_logic := '0';
    signal walk_linear  : word_t := (others => '0');
    signal walk_cr3     : word_t := (others => '0');
    signal walk_pae     : std_logic := '0';
    signal walk_pse     : std_logic := '0';
    signal walk_is_write: std_logic := '0';
    signal walk_is_user : std_logic := '0';
    signal walk_wp      : std_logic := '0';
    signal walk_nxe     : std_logic := '0';

    -- Walk result interface
    signal walk_done    : std_logic;
    signal walk_fault   : std_logic;
    signal walk_phys    : phys_addr_t;
    signal walk_pte     : pte_t;
    signal walk_is_large: std_logic;
    signal walk_error   : pf_error_t;

    -- AXI4 interface
    signal axi_out      : axi4_master_out_t;
    signal axi_in       : axi4_slave_out_t := AXI4_SLAVE_OUT_INIT;

    -- Simulated memory for page tables
    type mem_t is array (0 to 255) of word_t;
    
    -- Initialize memory with test data for all tests
    function init_all_tests_mem return mem_t is
        variable mem : mem_t := (others => (others => '0'));
    begin
        -- Test 1: Basic 4KB walk
        -- CR3 base = 0x50 -> PDE at idx 20
        -- Use PTI=10 to avoid PAE table overlap (PTE at idx 10)
        mem(0) := x"00000003";   -- PDE: PFN=0, Present, R/W
        mem(1) := x"00005003";   -- PTE: PFN=5, Present, R/W
        
        -- Test 2: 4MB page
        mem(2) := x"00C00087";   -- PDE: PFN=0x00C (4MB aligned), PS=1, Present, R/W
        
        -- Test 3: PDE not present
        mem(3) := x"00000000";   -- PDE: not present
        
        -- Test 4: PTE not present
        mem(4) := x"00000003";   -- PDE: PFN=0, present
        mem(5) := x"00000000";   -- PTE: not present
        
        -- Test 5: Write to read-only
        mem(6) := x"00000003";   -- PDE: present, R/W
        mem(7) := x"00007001";   -- PTE: present, read-only (RW=0)
        
        -- Test 6: User accessing supervisor
        mem(8) := x"00000003";   -- PDE: present, R/W, supervisor
        mem(9) := x"00009003";   -- PTE: present, R/W, supervisor (US=0)
        
        -- Test 7: User accessing user page
        mem(10) := x"00000007";  -- PDE: present, R/W, user (US=1)
        mem(11) := x"0000B007";  -- PTE: PFN=B, present, R/W, user
        
        -- Test 8: PAE 4KB page (use separate range to avoid non-PAE overlap)
        -- CR3[31:5] = 0x16 -> PDPTE addr = 0x2C0 (idx 176)
        -- Linear addr uses PDI=6, PTI=7
        --   PDE addr = 0 + (6 << 3) = 0x030 -> idx 12
        --   PTE addr = 0 + (7 << 3) = 0x038 -> idx 14
        mem(176) := x"00000001"; -- PDPTE low: P=1, PFN=0 (page dir at phys 0)
        mem(177) := x"00000000"; -- PDPTE high
        mem(12) := x"00000003";  -- PDE low at idx 12 (addr 0x30): P=1, RW=1, PFN=0
        mem(13) := x"00000000";  -- PDE high
        mem(14) := x"00070003";  -- PTE low at idx 14 (addr 0x38): P=1, RW=1, PFN=0x70
        mem(15) := x"00000000";  -- PTE high
        
        -- Test 10: PDPTE not present (use idx 200)
        mem(200) := x"00000000"; -- PDPTE low: P=0
        mem(201) := x"00000000"; -- PDPTE high

        -- Test 9: PAE 2MB page (PDPTE->PDE with PS=1)
        -- CR3 = 0x2D0 (PDPTE at idx 180), linear uses PDI=8
        -- PDE addr = 0 + (8 << 3) = 0x40 → idx 16
        -- For 2MB page: physical = pfn(23:9) << 21 | offset
        -- raw_lo[31:21] = pfn(19:9), raw_lo[20:12] = pfn(8:0) = 0 (reserved)
        -- For physical base 0x400000: pfn(23:9) = 2, raw_lo[31:21] = 2
        mem(180) := x"00000001"; -- PDPTE low: P=1, PFN=0
        mem(181) := x"00000000"; -- PDPTE high
        mem(16) := x"00400083";  -- PDE low: P=1, RW=1, PS=1, pfn(19:9)=2 → 2MB page at 0x400000
        mem(17) := x"00000000";  -- PDE high

        -- Test 11: PDPTE reserved bits (bit[5]=1 is reserved)
        -- CR3 = 0x2E0 (PDPTE at idx 184)
        mem(184) := x"00000021"; -- PDPTE low: P=1, bit[5]=1 (reserved)
        mem(185) := x"00000000"; -- PDPTE high

        -- Test 12: PAE PDE reserved bits (high word bit 4 = entry bit 36)
        -- CR3 = 0x2F0 (PDPTE at idx 188), linear uses PDI=10
        -- PDE addr = 0 + (10 << 3) = 0x50 → idx 20
        mem(188) := x"00000001"; -- PDPTE low: P=1, PFN=0
        mem(189) := x"00000000"; -- PDPTE high
        mem(20) := x"00000003";  -- PDE low: P=1, RW=1
        mem(21) := x"00000010";  -- PDE high: bit 4 set (reserved for 36-bit MAXPHYADDR)

        -- Test 13: PAE PTE reserved bits (high word bit 4 = entry bit 36)
        -- CR3 = 0x300 (PDPTE at idx 192), linear uses PDI=12, PTI=14
        -- PDE addr = 0 + (12 << 3) = 0x60 → idx 24
        -- PTE addr = 0 + (14 << 3) = 0x70 → idx 28
        mem(192) := x"00000001"; -- PDPTE low: P=1, PFN=0
        mem(193) := x"00000000"; -- PDPTE high
        mem(24) := x"00000003";  -- PDE low: P=1, RW=1, PFN=0 (PT at 0)
        mem(25) := x"00000000";  -- PDE high
        mem(28) := x"00080003";  -- PTE low: P=1, RW=1, PFN=0x80
        mem(29) := x"00000010";  -- PTE high: bit 4 set (reserved)

        -- Test 14: Non-PAE 4MB reserved bits (bit[13]=1, which is pfn[1])
        -- CR3 = 0, linear uses PDI=30
        -- PDE addr = 0 + (30 << 2) = 0x78 → idx 30
        mem(30) := x"00C02087"; -- PDE: PS=1, P=1, RW=1, but bit[13]=1 (reserved for 4MB)

        -- Test 15: PAE 4KB walk above 4GB (PFN[23:20] nonzero)
        -- CR3 = 0x310 (PDPTE at idx 196), linear uses PDI=16, PTI=17
        -- PDE addr = 0 + (16 << 3) = 0x80 → idx 32/33
        -- PTE addr = 0 + (17 << 3) = 0x88 → idx 34/35
        -- PTE PFN[23:0] = high[3:0] & low[31:12] = 0x5_00000
        -- Expected phys = PFN & offset = 0x500000ABC (36-bit)
        mem(196) := (PTE_P_BIT => '1', others => '0');   -- PDPTE low: P=1, PFN=0
        mem(197) := (others => '0');                       -- PDPTE high
        mem(32)  := (PTE_P_BIT => '1', PTE_RW_BIT => '1', others => '0'); -- PDE low
        mem(33)  := (others => '0');                       -- PDE high
        mem(34)  := (PTE_P_BIT => '1', PTE_RW_BIT => '1', others => '0'); -- PTE low: PFN[19:0]=0
        mem(35)  := x"00000005";  -- PTE high: PFN[23:20]=5

        -- Test 16: PAE 2MB walk above 4GB (PFN[23:20] nonzero, PS=1)
        -- CR3 = 0x318 (PDPTE at idx 198), linear uses PDI=18
        -- PDE addr = 0 + (18 << 3) = 0x90 → idx 36/37
        -- PDE PFN[23:0] = high[3:0] & low[31:12] = 0x5_00000
        -- Expected phys = PFN[23:9] & linear[20:0] = 0x500000ABC (36-bit)
        mem(198) := (PTE_P_BIT => '1', others => '0');   -- PDPTE low: P=1, PFN=0
        mem(199) := (others => '0');                       -- PDPTE high
        mem(36)  := (PTE_P_BIT => '1', PTE_RW_BIT => '1', PTE_PS_BIT => '1',
                     others => '0');                       -- PDE low: PS=1, PFN[19:0]=0
        mem(37)  := x"00000005";  -- PDE high: PFN[23:20]=5

        return mem;
    end function;
    
    signal sim_mem : mem_t := init_all_tests_mem;

    procedure check(condition : boolean; msg : string) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    -- Wait for walk to complete (no extra delay to avoid signal clearing)
    procedure wait_walk_done is
    begin
        while walk_done = '0' loop
            wait for CLK_PERIOD;
        end loop;
        -- Note: check signals immediately, they'll be cleared next clock
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- DUT Instantiation
    ---------------------------------------------------------------------------
    dut : entity work.page_walker
        port map (
            clk          => clk,
            rst          => rst,
            walk_req     => walk_req,
            walk_linear  => walk_linear,
            walk_cr3     => walk_cr3,
            walk_pae     => walk_pae,
            walk_pse     => walk_pse,
            walk_is_write=> walk_is_write,
            walk_is_user => walk_is_user,
            walk_is_exec => '0',
            walk_wp      => walk_wp,
            walk_nxe     => walk_nxe,
            walk_done    => walk_done,
            walk_fault   => walk_fault,
            walk_phys    => walk_phys,
            walk_pte     => walk_pte,
            walk_is_large=> walk_is_large,
            walk_error   => walk_error,
            ptw_bus_lock => open,
            walk_pae_latched => open,
            axi_out      => axi_out,
            axi_in       => axi_in
        );

    ---------------------------------------------------------------------------
    -- Simulated Memory (responds to AXI4 reads and writes)
    ---------------------------------------------------------------------------
    mem_proc : process(clk)
        variable addr_idx : natural;
    begin
        if rising_edge(clk) then
            axi_in.rvalid <= '0';
            axi_in.rdata <= (others => '0');
            axi_in.bvalid <= '0';

            -- Handle read requests
            if axi_out.arvalid = '1' then
                -- Read request: use low bits of address as index
                addr_idx := to_integer(unsigned(axi_out.araddr(9 downto 2)));
                axi_in.rdata <= sim_mem(addr_idx);
                axi_in.rvalid <= '1';
            end if;

            -- Handle write requests
            if axi_out.awvalid = '1' and axi_out.wvalid = '1' then
                -- Write request: write to sim_mem
                addr_idx := to_integer(unsigned(axi_out.awaddr(9 downto 2)));
                sim_mem(addr_idx) <= axi_out.wdata;
                axi_in.bvalid <= '1';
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
        variable pde_raw : word_t;
        variable pte_raw : word_t;
    begin
        -- Wait for reset
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------
        -- Setup: CR3 = 0x00001000 (page directory at physical 0x1000)
        -- Memory map:
        --   0x000: PDE for linear 0x00000000 (index 0)
        --   0x004: PDE for linear 0x00400000 (index 1)
        --   0x100: PTE for first page table entry
        -----------------------------------------------------------------
        walk_cr3 <= x"00001000";

        -----------------------------------------------------------------
        -- Test 1: Basic 4KB page walk (success)
        -----------------------------------------------------------------
        report "Test 1: Basic 4KB page walk (success)";

        -- Setup PDE at offset 0 (index = 0 from linear 0x00000000)
        -- PDE: Present=1, R/W=1, U/S=0, PS=0, PFN=0x00002 (page table at 0x2000)
        pde_raw := x"00002003";  -- Present, R/W, Supervisor

        -- Setup PTE at offset 0x100/4 = 64 (page table base 0x2000, index 0)
        -- Actually, PTE address = PDE.PFN * 0x1000 + PTI * 4
        -- For linear 0x00000000: PTI = linear[21:12] = 0
        -- PTE at physical 0x2000 + 0 = 0x2000, memory index = 0x2000/4 = 0x800
        -- But our sim_mem is small, so let's use lower addresses
        -- Let's adjust: PDE.PFN = 0x00000 (page table at 0x0000)
        pde_raw := x"00000003";  -- PFN=0, Present, R/W

        -- PTE at offset 0 (for linear 0x00000xxx)
        -- PTE: Present=1, R/W=1, U/S=0, PFN=0x00003 (physical page at 0x3000)
        pte_raw := x"00003003";
        -- For PTI = 0, PTE is at page_table_base + 0 = 0
        -- But that conflicts with PDE! Let's use different indices.

        -- Better setup:
        -- CR3 base = 0x1000, but we'll use low address sim_mem
        -- PDE address = CR3[31:12] & "00" & linear[31:22] & "00"
        -- For CR3=0x00001000, linear=0x00000000:
        --   PDE addr = 0x1000 + 0*4 = 0x1000 -> sim_mem index 0x400
        -- Let's simplify: CR3 = 0, so PDE at offset 0

        walk_cr3 <= x"00000000";  -- Page dir at physical 0
        -- PDE for linear 0x00000000: at offset 0
        -- Points to page table at physical 0x100 (PFN = 0x00000, but shifted)
        -- Actually PDE.PFN << 12 = page table base
        -- Let's use PFN = 1, so page table at 0x1000 -> sim_mem index 0x400
        -- That's still too high. Let's use tiny addresses.

        -- Simplify: all page tables at low addresses
        -- PDE at 0x00, points to PT at 0x40 (PFN = 0)
        -- But PFN is shifted, so we need to think differently.

        -- Let me redo this properly:
        -- CR3 = 0x00000050 (page directory base at index 20)
        -- Linear address = 0x00000ABC
        --   PDI = linear[31:22] = 0
        --   PTI = linear[21:12] = 0
        -- PDE addr = CR3_base + PDI*4 = 0 + 0 = 0 -> sim_mem(0)
        -- PDE = {PFN=0x00010, flags} -> page table at 0x00010000
        -- But that's too high for our 256-entry sim_mem.

        -- Let's use a different approach: our sim_mem is addressed by wb_adr[9:2]
        -- So it maps addresses 0x000-0x3FC to indices 0-255
        -- CR3 = 0x00000000, linear = 0x00000ABC
        -- PDE addr = 0 + 0*4 = 0x000 -> sim_mem(0)
        -- PDE.PFN = 0x00000 (page table at 0x00000000)
        -- But then PTE addr = 0 + 0*4 = 0x000, same as PDE!

        -- To avoid conflict, use linear address with non-zero PTI:
        -- Linear = 0x00001ABC (PTI = 1)
        -- PDE addr = 0 + 0*4 = 0x000 -> sim_mem(0)
        -- PTE addr = PDE.PFN*0x1000 + PTI*4 = 0 + 1*4 = 0x004 -> sim_mem(1)

        -- Note: sim_mem is initialized by mem_init process below
        
        walk_cr3 <= x"00000000";
        walk_linear <= x"00001ABC";  -- PDI=0, PTI=1, offset=0xABC
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '0', "4KB walk should succeed");
        check(walk_is_large = '0', "Should be 4KB page");
        check(phys_to_word(walk_phys) = x"00005ABC", "Physical address mismatch");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 2: 4MB page walk (PSE enabled)
        -----------------------------------------------------------------
        report "Test 2: 4MB page walk (PSE enabled)";

        -- PDE with PS=1 (4MB page)
        -- PDE at index 1 (for linear 0x00400000-0x007FFFFF)
        -- Linear 0x00400000: PDI = 1
        -- PDE addr = 0x50 + 1*4 = 0x054 -> sim_mem(21)
        -- Let's use a different PDE index to not conflict

        -- Linear 0x00800000: PDI = 2
        -- PDE addr = 0x50 + 2*4 = 0x058 -> sim_mem(22)
        -- Test uses linear 0x00812345 (PDI=2), so mem(22) or mem(42) are valid

        -- For 4MB pages, physical = PDE.PFN[19:10] & linear[21:0]
        -- If we want physical 0x00C00000-0x00FFFFFF for linear 0x00800000-0x00BFFFFF
        -- PDE.PFN[19:10] = 0x003 (0x00C00000 >> 22 = 3, so PFN[19:10] = 3)
        -- Let's use PFN = 0x00C00 (bits 19:10 = 3)
        -- Raw PDE = PFN(31:12) & flags = 0x00C00 << 12 | 0x87 = 0x00C00087
        -- But we store PFN in bits 31:12, so:
        -- PDE raw = 0x00C00087 means PFN = 0x00C00, flags = 0x87 (P=1, RW=1, PS=1)

        walk_linear <= x"00812345";  -- PDI=2, offset within 4MB = 0x12345
        walk_pse <= '1';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '0', "4MB walk should succeed");
        check(walk_is_large = '1', "Should be 4MB page");
        -- Physical = PFN[19:10] & linear[21:0] = 0x003 & 0x012345 = 0x00C12345
        check(phys_to_word(walk_phys) = x"00C12345", "4MB physical address mismatch");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 3: Page not present (PDE.P=0)
        -----------------------------------------------------------------
        report "Test 3: Page not present (PDE.P=0)";


        walk_linear <= x"00C00000";  -- PDI=3
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '1', "Should fault on not-present PDE");
        check(walk_error.p = '0', "Error code P=0 (not present)");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 4: PTE not present
        -----------------------------------------------------------------
        report "Test 4: PTE not present";


        -- Linear 0x01005000: PDI=4, PTI=5
        -- PDE addr = 0x50 + 4*4 = 0x060 -> sim_mem(24)
        -- PTE addr = 0 + 5*4 = 0x014 -> sim_mem(25)

        walk_linear <= x"01005000";
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '1', "Should fault on not-present PTE");
        check(walk_error.p = '0', "Error code P=0");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 5: Write to read-only page
        -----------------------------------------------------------------
        report "Test 5: Write to read-only page";


        -- Linear 0x01807000: PDI=6, PTI=7
        -- PDE addr = 0x50 + 6*4 = 0x068 -> sim_mem(26)
        -- PTE addr = 0 + 7*4 = 0x01C -> sim_mem(27)

        walk_linear <= x"01807000";
        walk_pse <= '0';
        walk_is_write <= '1';  -- Write access
        walk_is_user <= '0';
        walk_wp <= '1';  -- Enforce write-protect in supervisor mode
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '1', "Should fault on write to read-only");
        check(walk_error.p = '1', "Error code P=1 (protection)");
        check(walk_error.wr = '1', "Error code WR=1 (was write)");

        wait for CLK_PERIOD * 2;
        walk_wp <= '0';

        -----------------------------------------------------------------
        -- Test 6: User accessing supervisor page
        -----------------------------------------------------------------
        report "Test 6: User accessing supervisor page";


        -- Linear 0x02009000: PDI=8, PTI=9
        -- PDE addr = 0x50 + 8*4 = 0x070 -> sim_mem(28)
        -- PTE addr = 0 + 9*4 = 0x024 -> sim_mem(29)

        walk_linear <= x"02009000";
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '1';  -- User mode
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '1', "Should fault on user accessing supervisor");
        check(walk_error.p = '1', "Error code P=1 (protection)");
        check(walk_error.us = '1', "Error code US=1 (was user)");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 7: User accessing user page (success)
        -----------------------------------------------------------------
        report "Test 7: User accessing user page (success)";


        -- Linear 0x0280B000: PDI=10, PTI=11
        -- PDE addr = 0x50 + 10*4 = 0x078 -> sim_mem(30)
        -- PTE addr = 0 + 11*4 = 0x02C -> sim_mem(31)

        walk_linear <= x"0280B123";
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '1';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '0', "User access to user page should succeed");
        check(phys_to_word(walk_phys) = x"0000B123", "Physical address mismatch");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- PAE Tests
        -----------------------------------------------------------------

        -----------------------------------------------------------------
        -- Test 8: PAE 4KB page walk (PDPTE->PDE->PTE, all present)
        -----------------------------------------------------------------
        report "Test 8: PAE 4KB page walk (3-level)";

        -- Setup PAE page tables with all in sim_mem range (256 words = 1KB)
        -- CR3 = 0x00000000 (PDPT at index 0)
        -- Linear = 0x00001ABC
        --   PDPT index = linear[31:30] = 0
        --   PD index   = linear[29:21] = 0
        --   PT index   = linear[20:12] = 1
        --   Offset     = linear[11:0]  = 0xABC
        
        -- CR3[31:5] = 0x16 -> PDPTE addr = 0x2C0 (idx 176)
        -- Linear addr: PDI=6, PTI=7
        --   Build: linear[31:30]=00, [29:21]=6, [20:12]=7, [11:0]=0xABC
        --   = 0x00C07ABC
        -- PDE addr = 0 + (6 << 3) = 0x30 → idx 12
        -- PTE addr = 0 + (7 << 3) = 0x38 → idx 14
        
        walk_cr3 <= x"000002C0";  -- PDPTE at idx 176
        walk_linear <= x"00C07ABC";  -- PDPT=0, PDI=6, PTI=7, offset=0xABC
        walk_pae <= '1';
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '0', "PAE 4KB walk should succeed");
        check(walk_is_large = '0', "Should be 4KB page");
        check(phys_to_word(walk_phys) = x"00070ABC", "PAE 4KB physical address mismatch");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 9: PAE 2MB page walk (PDPTE->PDE with PS=1)
        -----------------------------------------------------------------
        report "Test 9: PAE 2MB page walk";

        -- CR3 = 0x2D0 (PDPTE at idx 180), linear = 0x01000ABC (PDPT=0, PDI=8, 2MB offset)
        walk_cr3 <= x"000002D0";
        walk_linear <= x"01000ABC";  -- PDPT=0, PDI=8, offset=0x000ABC within 2MB
        walk_pae <= '1';
        walk_pse <= '0';  -- PSE not needed for PAE large pages
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '0', "PAE 2MB walk should succeed");
        check(walk_is_large = '1', "Should be 2MB page");
        -- Physical = PFN[23:9] << 21 | offset[20:0] = 2 << 21 | 0x000ABC = 0x400ABC
        check(phys_to_word(walk_phys) = x"00400ABC", "PAE 2MB physical address mismatch");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 10: PDPTE not present
        -----------------------------------------------------------------
        report "Test 10: PDPTE not present";

        
        walk_cr3 <= x"00000320";  -- PDPT at 0x320 (index 200)
        walk_linear <= x"00012000";
        walk_pae <= '1';
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '1', "Should fault on not-present PDPTE");
        check(walk_error.p = '0', "Error code P=0 (not present)");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 11: PDPTE reserved bits fault
        -----------------------------------------------------------------
        report "Test 11: PDPTE reserved bits fault";

        -- CR3 = 0x2E0 (PDPTE at idx 184 with bit[5] set = reserved)
        walk_cr3 <= x"000002E0";
        walk_linear <= x"00012000";
        walk_pae <= '1';
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '1', "Should fault on PDPTE reserved bits");
        check(walk_error.rsvd = '1', "Error code RSVD=1");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 12: PAE PDE reserved bits fault (high word bit 4)
        -----------------------------------------------------------------
        report "Test 12: PAE PDE reserved bits fault";

        -- CR3 = 0x2F0 (PDPTE at idx 188), linear uses PDI=10
        -- PDE at idx 20-21 has high word bit 4 set (reserved for 36-bit MAXPHYADDR)
        walk_cr3 <= x"000002F0";
        walk_linear <= x"01400000";  -- PDPT=0, PDI=10
        walk_pae <= '1';
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        -- Note: PDE reserved bits for 4KB pages are currently not checked
        -- This test validates the walk completes (PDE reserved check is for 2MB only)
        -- For now, we expect success since this is a 4KB PDE
        -- TODO: Add PDE reserved bit check for PAE 4KB PTEs if required
        check(walk_fault = '1', "Should fault on PAE PDE reserved bits");
        check(walk_error.rsvd = '1', "Error code RSVD=1");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 13: PAE PTE reserved bits fault (high word bit 4)
        -----------------------------------------------------------------
        report "Test 13: PAE PTE reserved bits fault";

        -- CR3 = 0x300 (PDPTE at idx 192), linear uses PDI=12, PTI=14
        -- PTE at idx 28-29 has high word bit 4 set (reserved)
        walk_cr3 <= x"00000300";
        walk_linear <= x"0180E000";  -- PDPT=0, PDI=12, PTI=14
        walk_pae <= '1';
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '1', "Should fault on PAE PTE reserved bits");
        check(walk_error.rsvd = '1', "Error code RSVD=1");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 14: Non-PAE 4MB reserved bits fault (bit[13])
        -----------------------------------------------------------------
        report "Test 14: Non-PAE 4MB reserved bits fault";

        -- CR3 = 0, linear uses PDI=30
        -- PDE at idx 30 has PS=1 but bit[13]=1 (reserved for 4MB)
        walk_cr3 <= x"00000000";
        walk_linear <= x"07800000";  -- PDI=30
        walk_pae <= '0';
        walk_pse <= '1';  -- Enable PSE for 4MB pages
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '1', "Should fault on 4MB reserved bits");
        check(walk_error.rsvd = '1', "Error code RSVD=1");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 15: PAE 4KB walk above 4GB
        -----------------------------------------------------------------
        report "Test 15: PAE 4KB walk above 4GB";

        -- CR3 = 0x310 (PDPTE at idx 196), PDI=16, PTI=17, offset=0xABC
        -- linear[31:30]=0, [29:21]=16, [20:12]=17, [11:0]=0xABC
        walk_cr3 <= x"00000310";
        walk_linear <= x"02011ABC";
        walk_pae <= '1';
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '0', "PAE 4KB >4GB walk should succeed");
        check(walk_is_large = '0', "Should be 4KB page");
        -- Physical = PFN[23:0] & offset = 0x500000 & 0xABC = 36'h500000ABC
        check(walk_phys(35 downto 32) = x"5", "PAE 4KB >4GB: phys[35:32] must be 5");
        check(walk_phys(31 downto 0) = x"00000ABC", "PAE 4KB >4GB: phys[31:0] mismatch");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- Test 16: PAE 2MB walk above 4GB
        -----------------------------------------------------------------
        report "Test 16: PAE 2MB walk above 4GB";

        -- CR3 = 0x318 (PDPTE at idx 198), PDI=18, offset=0x00ABC within 2MB
        -- linear[31:30]=0, [29:21]=18, [20:0]=0x00ABC
        walk_cr3 <= x"00000318";
        walk_linear <= x"02400ABC";
        walk_pae <= '1';
        walk_pse <= '0';
        walk_is_write <= '0';
        walk_is_user <= '0';
        walk_req <= '1';
        wait for CLK_PERIOD;
        walk_req <= '0';

        wait_walk_done;

        check(walk_fault = '0', "PAE 2MB >4GB walk should succeed");
        check(walk_is_large = '1', "Should be 2MB page");
        -- Physical = PFN[23:9] & linear[20:0] = 0x2800 (15b) & 0x00ABC (21b) = 36'h500000ABC
        check(walk_phys(35 downto 32) = x"5", "PAE 2MB >4GB: phys[35:32] must be 5");
        check(walk_phys(31 downto 0) = x"00000ABC", "PAE 2MB >4GB: phys[31:0] mismatch");

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------
        -- All tests passed
        -----------------------------------------------------------------
        report "=== ALL PAGE WALKER TESTS PASSED (including PAE) ===" severity note;
        wait for CLK_PERIOD * 5;
        std.env.stop(0);
    end process;

end architecture sim;
