-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 LGDT Integration Test
-- VHDL-2008
-- Tests LGDT instruction end-to-end

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;

entity tb_lgdt is
end entity tb_lgdt;

architecture sim of tb_lgdt is

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';

    signal cpu_axi_out : axi4_master_out_t;
    signal cpu_axi_in  : axi4_slave_out_t := AXI4_SLAVE_OUT_INIT;


    signal cpu_halted : std_logic;
    signal cpu_eip    : word_t;
    signal cpu_eflags : word_t;

    signal cpu_eax, cpu_ebx, cpu_ecx, cpu_edx : word_t;
    signal cpu_esi, cpu_edi, cpu_ebp, cpu_esp : word_t;
    signal cpu_cr0, cpu_cr2, cpu_cr3, cpu_cr4 : word_t;

    signal cpu_gdtr_base  : word_t;
    signal cpu_gdtr_limit : std_logic_vector(15 downto 0);
    signal cpu_idtr_base  : word_t;
    signal cpu_idtr_limit : std_logic_vector(15 downto 0);

    constant CLK_PERIOD : time := 10 ns;
    constant MAX_CYCLES : natural := 300;

    -- Memory size: 4KB
    constant MEM_SIZE : natural := 4096;
    type mem_array_t is array (0 to MEM_SIZE/4-1) of word_t;

    ---------------------------------------------------------------------------
    -- Test program: LGDT instruction
    ---------------------------------------------------------------------------
    -- Code:
    --   0F 01 16 80 00    LGDT [0x0080]  (ModR/M=16h: [disp16], reg=/2)
    --   F4                HLT
    --
    -- Instruction bytes: 0F 01 16 80 00 F4
    --   Byte 0: 0F (escape)
    --   Byte 1: 01 (opcode 2)
    --   Byte 2: 16 (ModR/M: mod=00, reg=010, rm=110 -> [disp16])
    --   Byte 3: 80 (disp16 low)
    --   Byte 4: 00 (disp16 high = 0x0080)
    --   Byte 5: F4 (HLT)
    --
    -- Memory layout (little-endian 32-bit words):
    --   Word 0 (bytes 0-3): 0x8016010F  (0F 01 16 80)
    --   Word 1 (bytes 4-7): 0x0000F400  (00 F4 00 00)
    --
    -- Pseudo-descriptor at 0x80 (6 bytes):
    --   Bytes 0x80-0x81: limit = 0x00FF (little-endian: FF 00)
    --   Bytes 0x82-0x85: base = 0x12345678 (little-endian: 78 56 34 12)
    --
    --   Word 32 (bytes 0x80-0x83): 0x567800FF (FF 00 78 56)
    --   Word 33 (bytes 0x84-0x87): 0x00001234 (34 12 00 00)

    constant TEST_MEMORY : mem_array_t := (
        0 => x"8016010F",   -- bytes 0-3: 0F 01 16 80
        1 => x"0000F400",   -- bytes 4-7: 00 F4 00 00
        32 => x"567800FF",  -- bytes 0x80-0x83: FF 00 78 56
        33 => x"00001234",  -- bytes 0x84-0x87: 34 12 00 00
        others => (others => '0')
    );

    signal memory : mem_array_t := TEST_MEMORY;

    signal mem_rvalid : std_logic := '0';
    signal mem_rdata  : word_t := (others => '0');
    signal mem_bvalid : std_logic := '0';

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_reg(
        actual   : std_logic_vector(31 downto 0);
        expected : std_logic_vector(31 downto 0);
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected 0x" & to_hstring(expected) &
            " got 0x" & to_hstring(actual));
    end procedure;

    procedure check_reg16(
        actual   : std_logic_vector(15 downto 0);
        expected : std_logic_vector(15 downto 0);
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected 0x" & to_hstring(expected) &
            " got 0x" & to_hstring(actual));
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Clock Generation
    ---------------------------------------------------------------------------
    clk <= not clk after CLK_PERIOD / 2;

    ---------------------------------------------------------------------------
    -- CPU Core
    ---------------------------------------------------------------------------
    cpu_inst : entity work.cpu_core
        generic map (
            G_RESET_CS_BASE => x"00000000",
            G_RESET_CS_SEL  => x"0000",
            G_RESET_EIP     => x"00000000"
        )
        port map (
            clk         => clk,
            rst         => rst,
            axi_mem_out => cpu_axi_out,
            axi_mem_in  => cpu_axi_in,
            halted      => cpu_halted,
            eip_out     => cpu_eip,
            eflags_out  => cpu_eflags,
            dbg_eax_out => cpu_eax,
            dbg_ebx_out => cpu_ebx,
            dbg_ecx_out => cpu_ecx,
            dbg_edx_out => cpu_edx,
            dbg_esi_out => cpu_esi,
            dbg_edi_out => cpu_edi,
            dbg_ebp_out => cpu_ebp,
            dbg_esp_out => cpu_esp,
            dbg_cr0_out => cpu_cr0,
            dbg_cr2_out => cpu_cr2,
            dbg_cr3_out => cpu_cr3,
            dbg_cr4_out => cpu_cr4,
            dbg_gdtr_base  => cpu_gdtr_base,
            dbg_gdtr_limit => cpu_gdtr_limit,
            dbg_idtr_base  => cpu_idtr_base,
            dbg_idtr_limit => cpu_idtr_limit
        );

    ---------------------------------------------------------------------------
    -- Memory Model
    ---------------------------------------------------------------------------
    mem_proc : process(clk)
        variable byte_addr : natural;
        variable word_addr : natural;
        variable byte_offset : natural;
        variable result_word : word_t;
    begin
        if rising_edge(clk) then
            mem_rvalid <= '0';
            mem_rdata <= (others => '0');
            mem_bvalid <= '0';

            -- Handle read requests
            if cpu_axi_out.arvalid = '1' then
                mem_rvalid <= '1';
                byte_addr := to_integer(unsigned(cpu_axi_out.araddr(31 downto 0)));

                -- Read: return 4 consecutive bytes
                for i in 0 to 3 loop
                    word_addr := (byte_addr + i) / 4;
                    byte_offset := (byte_addr + i) mod 4;
                    if word_addr < MEM_SIZE/4 then
                        result_word := memory(word_addr);
                        case byte_offset is
                            when 0 => mem_rdata(8*(i+1)-1 downto 8*i) <= result_word(7 downto 0);
                            when 1 => mem_rdata(8*(i+1)-1 downto 8*i) <= result_word(15 downto 8);
                            when 2 => mem_rdata(8*(i+1)-1 downto 8*i) <= result_word(23 downto 16);
                            when 3 => mem_rdata(8*(i+1)-1 downto 8*i) <= result_word(31 downto 24);
                            when others => null;
                        end case;
                    end if;
                end loop;
            end if;

            -- Handle write requests
            if cpu_axi_out.awvalid = '1' and cpu_axi_out.wvalid = '1' then
                mem_bvalid <= '1';
                byte_addr := to_integer(unsigned(cpu_axi_out.awaddr(31 downto 0)));
                word_addr := byte_addr / 4;
                if word_addr < MEM_SIZE/4 then
                    if cpu_axi_out.wstrb(0) = '1' then
                        memory(word_addr)(7 downto 0) <= cpu_axi_out.wdata(7 downto 0);
                    end if;
                    if cpu_axi_out.wstrb(1) = '1' then
                        memory(word_addr)(15 downto 8) <= cpu_axi_out.wdata(15 downto 8);
                    end if;
                    if cpu_axi_out.wstrb(2) = '1' then
                        memory(word_addr)(23 downto 16) <= cpu_axi_out.wdata(23 downto 16);
                    end if;
                    if cpu_axi_out.wstrb(3) = '1' then
                        memory(word_addr)(31 downto 24) <= cpu_axi_out.wdata(31 downto 24);
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- AXI4 slave response signals
    cpu_axi_in.arready <= '1';
    cpu_axi_in.rdata   <= mem_rdata;
    cpu_axi_in.rresp   <= AXI4_RESP_OKAY;
    cpu_axi_in.rvalid  <= mem_rvalid;
    cpu_axi_in.rlast   <= mem_rvalid;
    cpu_axi_in.awready <= '1';
    cpu_axi_in.wready  <= '1';
    cpu_axi_in.bresp   <= AXI4_RESP_OKAY;
    cpu_axi_in.bvalid  <= mem_bvalid;

    ---------------------------------------------------------------------------
    -- Test Process
    ---------------------------------------------------------------------------
    test_proc : process
        variable cycles : natural := 0;
    begin
        report "LGDT Integration Test Starting";

        -- Hold reset
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD;

        report "CPU running...";

        -- Wait for CPU to halt or timeout
        while cpu_halted = '0' and cycles < MAX_CYCLES loop
            wait for CLK_PERIOD;
            cycles := cycles + 1;
            -- Debug output every 20 cycles
            if cycles mod 20 = 0 then
                report "Cycle " & integer'image(cycles) &
                       " EIP=0x" & to_hstring(cpu_eip) &
                       " halted=" & std_logic'image(cpu_halted);
            end if;
        end loop;

        if cpu_halted = '0' then
            report "FAIL: CPU did not halt within " & integer'image(MAX_CYCLES) & " cycles"
                severity failure;
        end if;

        report "CPU halted after " & integer'image(cycles) & " cycles";
        report "Final EIP: 0x" & to_hstring(cpu_eip);

        -----------------------------------------------------------------
        -- Verify Results
        -----------------------------------------------------------------

        -- GDTR limit should be 0x00FF (loaded from pseudo-descriptor)
        report "GDTR limit = 0x" & to_hstring(cpu_gdtr_limit);
        check_reg16(cpu_gdtr_limit, x"00FF", "GDTR limit");

        -- GDTR base should be 0x12345678
        report "GDTR base = 0x" & to_hstring(cpu_gdtr_base);
        check_reg(cpu_gdtr_base, x"12345678", "GDTR base");

        -- IDTR should remain at reset values
        report "IDTR limit = 0x" & to_hstring(cpu_idtr_limit);
        check_reg16(cpu_idtr_limit, x"03FF", "IDTR limit (unchanged)");

        report "IDTR base = 0x" & to_hstring(cpu_idtr_base);
        check_reg(cpu_idtr_base, x"00000000", "IDTR base (unchanged)");

        report "=== LGDT INTEGRATION TEST PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;
