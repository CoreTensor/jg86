-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 MOV CRx Integration Test
-- VHDL-2008
-- Tests MOV r32, CRn and MOV CRn, r32 instructions end-to-end

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;

entity tb_mov_cr is
end entity tb_mov_cr;

architecture sim of tb_mov_cr is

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
    constant MAX_CYCLES : natural := 200;

    -- Memory size: 4KB
    constant MEM_SIZE : natural := 4096;
    type mem_array_t is array (0 to MEM_SIZE/4-1) of word_t;

    ---------------------------------------------------------------------------
    -- Test program: MOV CRx instructions
    ---------------------------------------------------------------------------
    -- Test sequence (all in real mode, so we need 66h prefix for 32-bit regs):
    --
    -- ; Read CR0 into EAX (should be 0x60000010, CD=1, NW=1, ET=1)
    -- 0F 20 C0          MOV EAX, CR0
    --
    -- ; Write 0xDEADBEEF to CR3 (will be masked to 0xDEADB008)
    -- ; Note: 0xDEADBEEF has bit 4=0, so after masking: 0xDEADB008
    -- 66 B9 EF BE AD DE MOV ECX, 0xDEADBEEF
    -- 0F 22 D9          MOV CR3, ECX
    --
    -- ; Read CR3 back into EBX
    -- 0F 20 DB          MOV EBX, CR3
    --
    -- ; Write 0x10 to CR4 (PSE bit)
    -- 66 BA 10 00 00 00 MOV EDX, 0x00000010
    -- 0F 22 E2          MOV CR4, EDX
    --
    -- ; Read CR4 back into EDX
    -- 0F 20 E2          MOV EDX, CR4
    --
    -- F4                HLT
    --
    -- Byte layout (little-endian memory, words):
    -- 0x00: 0F 20 C0 66    (MOV EAX,CR0 | prefix for next)
    -- 0x04: B9 EF BE AD    (MOV ECX, imm32 low)
    -- 0x08: DE 0F 22 D9    (imm32 high | MOV CR3,ECX)
    -- 0x0C: 0F 20 DB 66    (MOV EBX,CR3 | prefix)
    -- 0x10: BA 10 00 00    (MOV EDX, 0x10 low)
    -- 0x14: 00 0F 22 E2    (imm32 high | MOV CR4,EDX)
    -- 0x18: 0F 20 E2 F4    (MOV EDX,CR4 | HLT)

    constant TEST_MEMORY : mem_array_t := (
        0 => x"66C0200F",   -- 0F 20 C0 66  (little-endian: bytes 0-3)
        1 => x"ADBEEFB9",   -- B9 EF BE AD
        2 => x"D9220FDE",   -- DE 0F 22 D9
        3 => x"66DB200F",   -- 0F 20 DB 66
        4 => x"000010BA",   -- BA 10 00 00
        5 => x"E2220F00",   -- 00 0F 22 E2
        6 => x"F4E2200F",   -- 0F 20 E2 F4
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
        report "MOV CRx Integration Test Starting";

        -- Hold reset
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD;

        report "CPU running...";

        -- Wait for CPU to halt or timeout
        while cpu_halted = '0' and cycles < MAX_CYCLES loop
            wait for CLK_PERIOD;
            cycles := cycles + 1;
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

        -- CR0 should still be reset value (0x60000010: CD=1, NW=1, ET=1)
        report "CR0 = 0x" & to_hstring(cpu_cr0);
        check_reg(cpu_cr0, x"60000010", "CR0 value");

        -- EAX should have CR0 value (read at start)
        report "EAX = 0x" & to_hstring(cpu_eax);
        check_reg(cpu_eax, x"60000010", "EAX = CR0");

        -- CR3 should be 0xDEADB008 (0xDEADBEEF with reserved bits cleared)
        -- Note: Input 0xDEADBEEF has bit 4=0, so result is 0xDEADB008
        report "CR3 = 0x" & to_hstring(cpu_cr3);
        check_reg(cpu_cr3, x"DEADB008", "CR3 value (reserved bits cleared)");

        -- EBX should have CR3 value
        report "EBX = 0x" & to_hstring(cpu_ebx);
        check_reg(cpu_ebx, x"DEADB008", "EBX = CR3");

        -- CR4 should be 0x00000010 (PSE=1)
        report "CR4 = 0x" & to_hstring(cpu_cr4);
        check_reg(cpu_cr4, x"00000010", "CR4 value (PSE=1)");

        -- EDX should have CR4 value
        report "EDX = 0x" & to_hstring(cpu_edx);
        check_reg(cpu_edx, x"00000010", "EDX = CR4");

        report "=== MOV CRx INTEGRATION TEST PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;
