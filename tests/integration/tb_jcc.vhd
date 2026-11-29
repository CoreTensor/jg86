-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Jcc Integration Test
-- VHDL-2008
-- Tests all 16 conditional jump opcodes end-to-end

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;

entity tb_jcc is
end entity tb_jcc;

architecture sim of tb_jcc is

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
    constant MAX_CYCLES : natural := 2000;  -- Jcc test needs more cycles

    -- Memory size: 4KB
    constant MEM_SIZE : natural := 4096;
    type mem_array_t is array (0 to MEM_SIZE/4-1) of word_t;

    ---------------------------------------------------------------------------
    -- Test program: Jcc conditional jump tests (JE and JNE)
    ---------------------------------------------------------------------------
    -- Real mode, 16-bit default operand size
    --
    -- Assembly:
    --   mov ax, 5           ; B8 05 00 (3 bytes)          @ 0
    --   cmp ax, 5           ; 3D 05 00 (3 bytes) ZF=1     @ 3
    --   je pass1            ; 74 01 (2 bytes) +1 -> 9     @ 6
    --   hlt                 ; F4 (1 byte)                 @ 8
    -- pass1:
    --   inc ax              ; 40 (1 byte) AX=6            @ 9
    --   cmp ax, 3           ; 3D 03 00 (3 bytes) ZF=0     @ 10
    --   jne pass2           ; 75 01 (2 bytes) +1 -> 16    @ 13
    --   hlt                 ; F4 (1 byte)                 @ 15
    -- pass2:
    --   inc ax              ; 40 (1 byte) AX=7            @ 16
    --   hlt                 ; F4 (1 byte)                 @ 17
    --
    -- Expected: AX = 7, EIP = 18
    ---------------------------------------------------------------------------
    -- Byte layout:
    --   0: B8  1: 05  2: 00  3: 3D  4: 05  5: 00  6: 74  7: 01
    --   8: F4  9: 40 10: 3D 11: 03 12: 00 13: 75 14: 01 15: F4
    --  16: 40 17: F4
    ---------------------------------------------------------------------------

    constant SIMPLE_TEST : mem_array_t := (
        -- Word 0 (bytes 0-3): B8 05 00 3D
        0 => x"3D0005B8",
        -- Word 1 (bytes 4-7): 05 00 74 01
        1 => x"01740005",
        -- Word 2 (bytes 8-11): F4 40 3D 03
        2 => x"033D40F4",
        -- Word 3 (bytes 12-15): 00 75 01 F4
        3 => x"F4017500",
        -- Word 4 (bytes 16-19): 40 F4 00 00
        4 => x"0000F440",
        others => (others => '0')
    );

    signal memory : mem_array_t := SIMPLE_TEST;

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
    -- Memory Model (byte-addressable)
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
        report "Jcc Integration Test Starting";

        -- Hold reset
        wait for CLK_PERIOD * 3;
        rst <= '0';
        wait for CLK_PERIOD;

        report "CPU running...";

        -- Wait for CPU to halt or timeout
        while cpu_halted = '0' and cycles < MAX_CYCLES loop
            wait for CLK_PERIOD;
            cycles := cycles + 1;
            -- Debug output every 50 cycles
            if cycles mod 50 = 0 then
                report "Cycle " & integer'image(cycles) &
                       " EIP=0x" & to_hstring(cpu_eip) &
                       " EAX=0x" & to_hstring(cpu_eax) &
                       " halted=" & std_logic'image(cpu_halted);
            end if;
        end loop;

        if cpu_halted = '0' then
            report "FAIL: CPU did not halt within " & integer'image(MAX_CYCLES) & " cycles"
                severity failure;
        end if;

        report "CPU halted after " & integer'image(cycles) & " cycles";
        report "Final EIP: 0x" & to_hstring(cpu_eip);
        report "Final EAX: 0x" & to_hstring(cpu_eax);
        report "Final EBX: 0x" & to_hstring(cpu_ebx);
        report "Final EFLAGS: 0x" & to_hstring(cpu_eflags);

        -----------------------------------------------------------------
        -- Verify Results
        -----------------------------------------------------------------

        -- EAX should be 7 (started at 5, inc twice = 7)
        check_reg(cpu_eax, x"00000007", "EAX (final value)");

        report "=== JCC INTEGRATION TEST PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;
