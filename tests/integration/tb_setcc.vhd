-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 SETcc Integration Test
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.pkg_integration_tb.all;

entity tb_setcc is
end entity tb_setcc;

architecture sim of tb_setcc is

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

    constant MAX_CYCLES : natural := 2000;

    ---------------------------------------------------------------------------
    -- Test program: Conditional set
    ---------------------------------------------------------------------------
    --   mov ax, 0x0005      ; B8 05 00       @ 0
    --   cmp ax, 0x0005      ; 3D 05 00       @ 3   ; ZF=1
    --   setz bl             ; 0F 94 C3       @ 6   ; BL = 1
    --   setnz bh            ; 0F 95 C7       @ 9   ; BH = 0
    --   cmp ax, 0x0010      ; 3D 10 00       @ 12  ; CF=1
    --   setc cl             ; 0F 92 C1       @ 15  ; CL = 1
    --   setnc ch            ; 0F 93 C5       @ 18  ; CH = 0
    --   hlt                 ; F4             @ 21
    -- Expected: AX=0x0005, BX=0x0001, CX=0x0001
    ---------------------------------------------------------------------------
    constant TEST_PROG : mem_array_t := (
        0 => x"3D0005B8",  1 => x"940F0005",  2 => x"C7950FC3",
        3 => x"0F00103D",  4 => x"930FC192",  5 => x"0000F4C5",
        others => (others => '0')
    );

    signal memory : mem_array_t := TEST_PROG;
    signal mem_rvalid : std_logic := '0';
    signal mem_rdata  : word_t := (others => '0');
    signal mem_bvalid : std_logic := '0';

begin

    clk <= not clk after CLK_PERIOD / 2;

    cpu_inst : entity work.cpu_core
        generic map (
            G_RESET_CS_BASE => x"00000000",
            G_RESET_CS_SEL  => x"0000",
            G_RESET_EIP     => x"00000000"
        )
        port map (
            clk => clk, rst => rst,
            axi_mem_out => cpu_axi_out, axi_mem_in => cpu_axi_in,
            halted => cpu_halted, eip_out => cpu_eip, eflags_out => cpu_eflags,
            dbg_eax_out => cpu_eax, dbg_ebx_out => cpu_ebx,
            dbg_ecx_out => cpu_ecx, dbg_edx_out => cpu_edx,
            dbg_esi_out => cpu_esi, dbg_edi_out => cpu_edi,
            dbg_ebp_out => cpu_ebp, dbg_esp_out => cpu_esp,
            dbg_cr0_out => cpu_cr0, dbg_cr2_out => cpu_cr2,
            dbg_cr3_out => cpu_cr3, dbg_cr4_out => cpu_cr4,
            dbg_gdtr_base => cpu_gdtr_base, dbg_gdtr_limit => cpu_gdtr_limit,
            dbg_idtr_base => cpu_idtr_base, dbg_idtr_limit => cpu_idtr_limit
        );

    mem_proc : process(clk)
        variable byte_addr, word_addr, byte_offset : natural;
        variable result_word : word_t;
    begin
        if rising_edge(clk) then
            mem_rvalid <= '0'; mem_rdata <= (others => '0'); mem_bvalid <= '0';

            if cpu_axi_out.arvalid = '1' then
                mem_rvalid <= '1';
                byte_addr := to_integer(unsigned(cpu_axi_out.araddr(31 downto 0)));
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

            if cpu_axi_out.awvalid = '1' and cpu_axi_out.wvalid = '1' then
                mem_bvalid <= '1';
                byte_addr := to_integer(unsigned(cpu_axi_out.awaddr(31 downto 0)));
                word_addr := byte_addr / 4;
                if word_addr < MEM_SIZE/4 then
                    if cpu_axi_out.wstrb(0) = '1' then memory(word_addr)(7 downto 0) <= cpu_axi_out.wdata(7 downto 0); end if;
                    if cpu_axi_out.wstrb(1) = '1' then memory(word_addr)(15 downto 8) <= cpu_axi_out.wdata(15 downto 8); end if;
                    if cpu_axi_out.wstrb(2) = '1' then memory(word_addr)(23 downto 16) <= cpu_axi_out.wdata(23 downto 16); end if;
                    if cpu_axi_out.wstrb(3) = '1' then memory(word_addr)(31 downto 24) <= cpu_axi_out.wdata(31 downto 24); end if;
                end if;
            end if;
        end if;
    end process;

    cpu_axi_in.arready <= '1';
    cpu_axi_in.rdata   <= mem_rdata;
    cpu_axi_in.rresp   <= AXI4_RESP_OKAY;
    cpu_axi_in.rvalid  <= mem_rvalid;
    cpu_axi_in.rlast   <= mem_rvalid;
    cpu_axi_in.awready <= '1';
    cpu_axi_in.wready  <= '1';
    cpu_axi_in.bresp   <= AXI4_RESP_OKAY;
    cpu_axi_in.bvalid  <= mem_bvalid;

    test_proc : process
        variable cycles : natural := 0;
    begin
        report "SETcc Integration Test Starting";
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD;

        while cpu_halted = '0' and cycles < MAX_CYCLES loop
            wait for CLK_PERIOD;
            cycles := cycles + 1;
        end loop;

        check(cpu_halted = '1', "CPU did not halt");
        check_reg16(cpu_eax, x"0005", "AX (unchanged)");
        check_reg16(cpu_ebx, x"0001", "BX (SETZ=1,SETNZ=0)");
        check_reg16(cpu_ecx, x"0001", "CX (SETC=1,SETNC=0)");

        report "=== SETCC TEST PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;
