-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 PUSH/POP Integration Test
-- VHDL-2008
-- Tests PUSH and POP instructions end-to-end in real mode (16-bit)
--
-- This demonstrates the end-to-end integration test methodology:
-- 1. Instantiate cpu_core with simple AXI4 memory
-- 2. Preload test program bytes
-- 3. Run until HLT
-- 4. Verify final register/memory state

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;

entity tb_push_pop is
end entity tb_push_pop;

architecture sim of tb_push_pop is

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
    constant MAX_CYCLES : natural := 2000;

    -- Memory size: 8KB (need stack space)
    constant MEM_SIZE : natural := 8192;
    type mem_array_t is array (0 to MEM_SIZE/4-1) of word_t;

    ---------------------------------------------------------------------------
    -- Test program: PUSH/POP round-trip test
    ---------------------------------------------------------------------------
    -- Real mode, 16-bit default operand size
    -- SP initialized to 0x0100 (stack grows down)
    --
    -- Assembly:
    --   mov sp, 0x0100      ; BC 00 01         @ 0   ; set up stack
    --   mov ax, 0x1234      ; B8 34 12         @ 3   ; AX = 0x1234
    --   mov bx, 0x5678      ; BB 78 56         @ 6   ; BX = 0x5678
    --   push ax             ; 50               @ 9   ; push 0x1234
    --   push bx             ; 53               @ 10  ; push 0x5678
    --   mov ax, 0           ; B8 00 00         @ 11  ; clear AX
    --   mov bx, 0           ; BB 00 00         @ 14  ; clear BX
    --   pop bx              ; 5B               @ 17  ; BX = 0x5678 (LIFO)
    --   pop ax              ; 58               @ 18  ; AX = 0x1234
    --   hlt                 ; F4               @ 19
    --
    -- Expected final state:
    --   AX = 0x1234 (popped second, was pushed first)
    --   BX = 0x5678 (popped first, was pushed second)
    --   SP = 0x0100 (back to original after 2 push + 2 pop)
    ---------------------------------------------------------------------------
    -- Byte layout:
    --   0: BC  1: 00  2: 01  3: B8  4: 34  5: 12  6: BB  7: 78
    --   8: 56  9: 50 10: 53 11: B8 12: 00 13: 00 14: BB 15: 00
    --  16: 00 17: 5B 18: 58 19: F4
    ---------------------------------------------------------------------------

    constant PUSH_POP_TEST : mem_array_t := (
        -- Bytes 0-3:   BC 00 01 B8
        0 => x"B80100BC",
        -- Bytes 4-7:   34 12 BB 78
        1 => x"78BB1234",
        -- Bytes 8-11:  56 50 53 B8
        2 => x"B8535056",
        -- Bytes 12-15: 00 00 BB 00
        3 => x"00BB0000",
        -- Bytes 16-19: 00 5B 58 F4
        4 => x"F4585B00",
        others => (others => '0')
    );

    signal memory : mem_array_t := PUSH_POP_TEST;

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

    procedure check_reg16(
        actual   : std_logic_vector(31 downto 0);
        expected : std_logic_vector(15 downto 0);
        msg      : string
    ) is
    begin
        check(actual(15 downto 0) = expected,
            msg & ": expected 0x" & to_hstring(expected) &
            " got 0x" & to_hstring(actual(15 downto 0)));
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
    -- Memory Model (byte-addressable, supports stack operations)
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
                word_addr := byte_addr / 4;
                -- Return naturally word-aligned data (let mem_align in executor do extraction)
                if word_addr < MEM_SIZE/4 then
                    mem_rdata <= memory(word_addr);
                end if;
            end if;

            -- Handle write requests (for PUSH stack writes)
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
        report "PUSH/POP Integration Test Starting";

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
        report "Final state:";
        report "  AX=0x" & to_hstring(cpu_eax(15 downto 0)) &
               " BX=0x" & to_hstring(cpu_ebx(15 downto 0)) &
               " SP=0x" & to_hstring(cpu_esp(15 downto 0));

        -----------------------------------------------------------------
        -- Verify Results
        -----------------------------------------------------------------

        -- AX should be 0x1234 (pushed first, popped second = LIFO)
        check_reg16(cpu_eax, x"1234", "AX (popped from stack)");

        -- BX should be 0x5678 (pushed second, popped first = LIFO)
        check_reg16(cpu_ebx, x"5678", "BX (popped from stack)");

        -- SP should be back to 0x0100 after balanced push/pop
        check_reg16(cpu_esp, x"0100", "SP (restored after push/pop)");

        report "=== PUSH/POP INTEGRATION TEST PASSED ===" severity note;
        std.env.stop(0);
    end process;

end architecture sim;
