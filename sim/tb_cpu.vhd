-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 CPU Full System Testbench
-- VHDL-2008
-- Integrates CPU core with BRAM for testing
-- Supports loading test programs from hex files via generic parameter

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;

entity tb_cpu_i686 is
    generic (
        -- Test configuration generics (can be overridden via ghdl -g)
        TEST_FILE     : string := "";                  -- Hex file to load (empty = use embedded)
        EXPECTED_EIP  : natural := 0;                  -- Expected final EIP value (0 = skip check)
        CHECK_ZF      : std_logic := 'X';              -- Expected ZF value (or 'X' to skip)
        CHECK_SF      : std_logic := 'X';              -- Expected SF value (or 'X' to skip)
        CHECK_CF      : std_logic := 'X';              -- Expected CF value (or 'X' to skip)
        MAX_CYCLES    : natural := 1000                -- Maximum simulation cycles
    );
end entity tb_cpu_i686;

architecture sim of tb_cpu_i686 is

    signal clk      : std_logic := '0';
    signal rst      : std_logic := '1';

    -- CPU <-> Memory (AXI4)
    signal cpu_axi_out : axi4_master_out_t;
    signal cpu_axi_in  : axi4_slave_out_t;

    -- CPU status
    signal cpu_halted : std_logic;
    signal cpu_eip    : word_t;
    signal cpu_eflags : word_t;

    -- CPU debug outputs (GPRs for difftest/self-check)
    signal cpu_eax    : word_t;
    signal cpu_ebx    : word_t;
    signal cpu_ecx    : word_t;
    signal cpu_edx    : word_t;
    signal cpu_esi    : word_t;
    signal cpu_edi    : word_t;
    signal cpu_ebp    : word_t;
    signal cpu_esp    : word_t;

    -- CPU debug outputs (control registers)
    signal cpu_cr0    : word_t;
    signal cpu_cr2    : word_t;
    signal cpu_cr3    : word_t;
    signal cpu_cr4    : word_t;

    -- CPU debug outputs (descriptor table registers)
    signal cpu_gdtr_base  : word_t;
    signal cpu_gdtr_limit : std_logic_vector(15 downto 0);
    signal cpu_idtr_base  : word_t;
    signal cpu_idtr_limit : std_logic_vector(15 downto 0);

    -- Self-check constants
    constant SELF_CHECK_PASS : word_t := x"50415353";  -- "PASS" in ASCII
    constant SELF_CHECK_FAIL : word_t := x"4C494146";  -- "FAIL" in ASCII

    constant CLK_PERIOD : time := 10 ns;

    -- Memory size: 64KB
    constant MEM_SIZE : natural := 65536;

    -- Memory array
    type mem_array_t is array (0 to MEM_SIZE/4-1) of word_t;

    ---------------------------------------------------------------------------
    -- Function to load memory from hex file
    ---------------------------------------------------------------------------
    -- Hex file format: one 32-bit hex word per line (no 0x prefix)
    -- Example:
    --   BEEFB866
    --   34B8DEAD
    --   ...
    impure function load_hex_file(filename : string) return mem_array_t is
        file hex_file : text;
        variable line_buf : line;
        variable word_val : word_t;
        variable ok : boolean;
        variable mem : mem_array_t := (others => (others => '0'));
        variable idx : natural := 0;
    begin
        if filename = "" then
            return mem;  -- Return empty memory
        end if;

        file_open(hex_file, filename, read_mode);
        while not endfile(hex_file) and idx < MEM_SIZE/4 loop
            readline(hex_file, line_buf);
            -- Skip empty lines and comments (lines starting with --)
            if line_buf'length > 0 and line_buf.all(1) /= '-' then
                hread(line_buf, word_val, ok);
                if ok then
                    mem(idx) := word_val;
                    idx := idx + 1;
                end if;
            end if;
        end loop;
        file_close(hex_file);
        return mem;
    end function;

    ---------------------------------------------------------------------------
    -- Default embedded test program: Simplified 16-bit mode test
    ---------------------------------------------------------------------------
    -- Pure 16-bit mode (no prefixes) to debug decoder
    --
    -- MOV AX, 0x1234  (3 bytes)  B8 34 12
    -- HLT             (1 byte)   F4
    --
    -- Expected: AX=0x1234 (EAX=0x00001234), EIP=4 (past HLT at byte 3)
    constant DEFAULT_MEMORY : mem_array_t := (
        0 => x"F41234B8",   -- bytes 0-3: B8, 34, 12, F4
        others => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Memory initialization
    ---------------------------------------------------------------------------
    -- Try to load from file, fall back to embedded test
    impure function init_memory return mem_array_t is
        variable mem : mem_array_t;
    begin
        if TEST_FILE = "" then
            return DEFAULT_MEMORY;
        else
            mem := load_hex_file(TEST_FILE);
            -- Check if anything was loaded (first word non-zero indicates load success)
            if mem(0) = x"00000000" and mem(1) = x"00000000" then
                report "Warning: File load failed or empty, using default test" severity warning;
                return DEFAULT_MEMORY;
            end if;
            return mem;
        end if;
    end function;

    signal memory : mem_array_t := init_memory;

    -- AXI4 response signals
    signal mem_rvalid : std_logic := '0';
    signal mem_rdata  : word_t := (others => '0');
    signal mem_bvalid : std_logic := '0';

    -- Track pending read request (proper AXI4 handshake)
    signal read_pending : std_logic := '0';
    signal read_addr_captured : word_t := (others => '0');

    -- I/O port signals
    signal io_addr     : std_logic_vector(15 downto 0);
    signal io_data_out : word_t;
    signal io_data_in  : word_t := (others => '1');
    signal io_port_61  : std_logic_vector(7 downto 0) := x"30";
    signal io_read     : std_logic;
    signal io_write    : std_logic;
    signal io_ready    : std_logic := '1';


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
            G_RESET_CS_BASE => x"00000000",  -- Difftest: start at address 0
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
            dbg_idtr_limit => cpu_idtr_limit,
            -- I/O ports
            io_addr        => io_addr,
            io_data_out    => io_data_out,
            io_data_in     => io_data_in,
            io_read        => io_read,
            io_write       => io_write,
            io_ready       => io_ready,
            -- Bus lock (unused in single-core testbench)
            bus_lock_hold  => open,
            -- External interrupts (tied low for basic tests)
            intr           => '0',
            intr_vector    => x"00",
            nmi            => '0',
            intr_ack       => open
        );

    ---------------------------------------------------------------------------
    -- I/O Port Model
    -- Port 0x61 returns a stable value, others default to 0xFF
    ---------------------------------------------------------------------------
    io_data_in <= x"000000" & io_port_61 when io_addr = x"0061" else
                  (others => '1');

    io_proc : process(clk)
    begin
        if rising_edge(clk) then
            if io_write = '1' and io_addr = x"0061" then
                io_port_61 <= io_data_out(7 downto 0);
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Memory Model (AXI4 Slave)
    ---------------------------------------------------------------------------
    -- Simple memory model supporting byte-addressable reads/writes
    -- Proper AXI4 handshake: one response per request
    mem_proc : process(clk)
        variable byte_addr : natural;
        variable word_addr : natural;
        variable byte_offset : natural;
        variable result_word : word_t;
    begin
        if rising_edge(clk) then
            -- Default: clear response signals
            mem_rvalid <= '0';
            mem_bvalid <= '0';

            -- Handle read requests (AR channel) - proper handshake
            if read_pending = '0' then
                -- Accept new read request
                if cpu_axi_out.arvalid = '1' then
                    read_pending <= '1';
                    read_addr_captured <= cpu_axi_out.araddr(31 downto 0);
                end if;
            else
                -- Respond to pending read (1 cycle latency)
                read_pending <= '0';
                mem_rvalid <= '1';
                byte_addr := to_integer(unsigned(read_addr_captured));

                -- Read: return 4 consecutive bytes starting at byte_addr
                for i in 0 to 3 loop
                    word_addr := (byte_addr + i) / 4;
                    byte_offset := (byte_addr + i) mod 4;

                    if word_addr < MEM_SIZE/4 then
                        case byte_offset is
                            when 0 => result_word((i+1)*8-1 downto i*8) := memory(word_addr)(7 downto 0);
                            when 1 => result_word((i+1)*8-1 downto i*8) := memory(word_addr)(15 downto 8);
                            when 2 => result_word((i+1)*8-1 downto i*8) := memory(word_addr)(23 downto 16);
                            when 3 => result_word((i+1)*8-1 downto i*8) := memory(word_addr)(31 downto 24);
                            when others => null;
                        end case;
                    else
                        result_word((i+1)*8-1 downto i*8) := x"90";  -- NOP for out-of-bounds
                    end if;
                end loop;
                -- Debug: show read details
                report "MEM READ: addr=0x" & to_hstring(read_addr_captured) &
                       ", result=" & to_hstring(result_word);
                mem_rdata <= result_word;
            end if;

            -- Handle write requests (AW+W channels)
            if cpu_axi_out.awvalid = '1' and cpu_axi_out.wvalid = '1' then
                mem_bvalid <= '1';
                byte_addr := to_integer(unsigned(cpu_axi_out.awaddr(31 downto 0)));

                -- Write: store with byte enables
                report "MEM WRITE: addr=0x" & to_hstring(cpu_axi_out.awaddr) &
                       ", data=" & to_hstring(cpu_axi_out.wdata) &
                       ", strb=" & to_hstring("0000" & cpu_axi_out.wstrb);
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
    cpu_axi_in.arready <= not read_pending;  -- Only ready when not processing a read
    cpu_axi_in.rdata   <= mem_rdata;
    cpu_axi_in.rresp   <= AXI4_RESP_OKAY;
    cpu_axi_in.rvalid  <= mem_rvalid;
    cpu_axi_in.rlast   <= mem_rvalid;  -- Single beat, always last
    cpu_axi_in.awready <= '1';  -- Always ready to accept write address
    cpu_axi_in.wready  <= '1';  -- Always ready to accept write data
    cpu_axi_in.bresp   <= AXI4_RESP_OKAY;
    cpu_axi_in.bvalid  <= mem_bvalid;

    ---------------------------------------------------------------------------
    -- Stimulus Process
    ---------------------------------------------------------------------------
    stim_proc : process
        variable cycle_count : natural := 0;
        variable test_passed : boolean := true;
    begin
        -- Report test configuration
        if TEST_FILE = "" then
            report "Using embedded test (real mode 16-bit operand size)";
        else
            report "Loading test from: " & TEST_FILE;
        end if;
        if EXPECTED_EIP /= 0 then
            report "Expected EIP: " & integer'image(EXPECTED_EIP);
        end if;
        report "Max cycles: " & integer'image(MAX_CYCLES);

        -- Release reset
        report "Starting CPU...";
        wait for CLK_PERIOD * 3;
        rst <= '0';

        -- Wait for CPU to halt or timeout
        while cpu_halted = '0' and cycle_count < MAX_CYCLES loop
            wait for CLK_PERIOD;
            cycle_count := cycle_count + 1;
        end loop;

        -- Check results
        if cpu_halted = '1' then
            report "CPU halted after " & integer'image(cycle_count) & " cycles";
            report "Final EIP: 0x" & to_hstring(cpu_eip);
            report "Final EFLAGS: 0x" & to_hstring(cpu_eflags);

            -- Report all GPR values for difftest comparison
            report "Final EAX: 0x" & to_hstring(cpu_eax);
            report "Final EBX: 0x" & to_hstring(cpu_ebx);
            report "Final ECX: 0x" & to_hstring(cpu_ecx);
            report "Final EDX: 0x" & to_hstring(cpu_edx);
            report "Final ESI: 0x" & to_hstring(cpu_esi);
            report "Final EDI: 0x" & to_hstring(cpu_edi);
            report "Final EBP: 0x" & to_hstring(cpu_ebp);
            report "Final ESP: 0x" & to_hstring(cpu_esp);
        else
            report "ERROR: CPU did not halt within " & integer'image(MAX_CYCLES) & " cycles"
                severity failure;
            test_passed := false;
        end if;

        -- Self-check indicator: ECX contains pass/fail status
        -- Tests can use ECX = 0x50415353 ("PASS") or 0x4C494146 ("FAIL")
        if cpu_ecx = SELF_CHECK_PASS then
            report "Self-check PASSED" severity note;
        elsif cpu_ecx = SELF_CHECK_FAIL then
            report "Self-check FAILED" severity error;
            test_passed := false;
        end if;
        -- Note: If ECX is neither PASS nor FAIL, no self-check was performed

        -- Verify EIP (skip when EXPECTED_EIP=0 or explicit FAIL used for trap tests)
        if EXPECTED_EIP = 0 then
            report "Skipping EIP check (EXPECTED_EIP=0)" severity note;
        elsif cpu_ecx = SELF_CHECK_FAIL then
            report "Skipping EIP check due to FAIL self-check" severity note;
        else
            if to_integer(unsigned(cpu_eip)) /= EXPECTED_EIP then
                report "ERROR: Expected EIP=" & integer'image(EXPECTED_EIP) &
                       ", got 0x" & to_hstring(cpu_eip)
                    severity error;
                test_passed := false;
            end if;
        end if;

        -- Verify flags (only if not 'X')
        if CHECK_ZF /= 'X' then
            if cpu_eflags(FLAG_ZF) /= CHECK_ZF then
                report "ERROR: Expected ZF=" & std_logic'image(CHECK_ZF) &
                       ", got " & std_logic'image(cpu_eflags(FLAG_ZF))
                    severity error;
                test_passed := false;
            end if;
        end if;

        if CHECK_SF /= 'X' then
            if cpu_eflags(FLAG_SF) /= CHECK_SF then
                report "ERROR: Expected SF=" & std_logic'image(CHECK_SF) &
                       ", got " & std_logic'image(cpu_eflags(FLAG_SF))
                    severity error;
                test_passed := false;
            end if;
        end if;

        if CHECK_CF /= 'X' then
            if cpu_eflags(FLAG_CF) /= CHECK_CF then
                report "ERROR: Expected CF=" & std_logic'image(CHECK_CF) &
                       ", got " & std_logic'image(cpu_eflags(FLAG_CF))
                    severity error;
                test_passed := false;
            end if;
        end if;

        -- Final verdict
        if test_passed then
            report "=== TEST PASSED ===" severity note;
            std.env.stop(0);
        else
            report "=== TEST FAILED ===" severity failure;
        end if;
    end process;

end architecture sim;
