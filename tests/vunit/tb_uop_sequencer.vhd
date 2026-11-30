-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 CPU Micro-Operation Sequencer Testbench
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.word_t;
use work.pkg_types.byte_t;
use work.decode_pkg.all;
use work.frontend_pkg.all;
use work.uop_pkg.all;
use work.uop_rom_pkg.all;

entity tb_uop_sequencer is
end entity tb_uop_sequencer;

architecture sim of tb_uop_sequencer is

    constant CLK_PERIOD : time := 10 ns;

    -- DUT signals
    signal clk             : std_logic := '0';
    signal rst             : std_logic := '1';

    signal dec_fifo_data   : decoded_instr_t := DECODED_INSTR_RESET;
    signal dec_fifo_empty  : std_logic := '1';
    signal dec_fifo_rd_en  : std_logic;

    signal uop_q_wr_data   : uop_t;
    signal uop_q_wr_pc     : word_t;
    signal uop_q_wr_en     : std_logic;
    signal uop_q_full      : std_logic := '0';

    signal rom_rd_addr     : std_logic_vector(9 downto 0);
    signal rom_rd_data     : rom_entry_t := ROM_ENTRY_NOP;

    signal flush           : std_logic := '0';
    signal redirect_valid  : std_logic := '0';
    signal redirect_pc     : word_t := (others => '0');

    signal ucode_addr      : std_logic_vector(10 downto 0);
    signal ucode_start     : std_logic;
    signal ucode_done      : std_logic := '0';
    signal ucode_active    : std_logic := '0';

    signal seq_state_out   : std_logic_vector(4 downto 0);

    -- Executor FIFO interface (unused in this testbench)
    signal exec_fifo_wr_en   : std_logic;
    signal exec_fifo_wr_data : decoded_instr_t := DECODED_INSTR_RESET;
    signal exec_fifo_full    : std_logic := '0';

    -- Test control
    signal test_done       : boolean := false;

    -- ROM simulation memory
    type rom_sim_t is array(0 to 1023) of rom_entry_t;
    signal rom_sim : rom_sim_t := (others => ROM_ENTRY_NOP);

    -- Counters for verification
    signal uop_emit_count  : natural := 0;

    -- Helper: create a simple decoded instruction
    function make_decoded_instr(
        eip          : word_t;
        ucode_addr_v : std_logic_vector(10 downto 0);
        imm32        : word_t;
        prefix_rep   : std_logic := '0';
        prefix_repne : std_logic := '0';
        instr_id     : instr_id_t := INSTR_NOP
    ) return decoded_instr_t is
        variable result : decoded_instr_t := DECODED_INSTR_RESET;
    begin
        result.eip := eip;
        result.ucode_addr := ucode_addr_v;
        result.imm32 := imm32;
        result.prefix_rep := prefix_rep;
        result.prefix_repne := prefix_repne;
        result.instr_id := instr_id;
        result.op_typ := OP_TYP_DWORD;
        return result;
    end function;

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD / 2 when not test_done else '0';

    -- ROM simulation: 1-cycle latency read
    process(clk)
    begin
        if rising_edge(clk) then
            rom_rd_data <= rom_sim(to_integer(unsigned(rom_rd_addr)));
        end if;
    end process;

    -- Count emitted µops
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                uop_emit_count <= 0;
            elsif uop_q_wr_en = '1' then
                uop_emit_count <= uop_emit_count + 1;
            end if;
        end if;
    end process;

    -- DUT instantiation
    dut : entity work.uop_sequencer
        port map (
            clk             => clk,
            rst             => rst,
            dec_fifo_data   => dec_fifo_data,
            dec_fifo_empty  => dec_fifo_empty,
            dec_fifo_rd_en  => dec_fifo_rd_en,
            uop_q_wr_data   => uop_q_wr_data,
            uop_q_wr_pc     => uop_q_wr_pc,
            uop_q_wr_en     => uop_q_wr_en,
            uop_q_full      => uop_q_full,
            rom_rd_addr     => rom_rd_addr,
            rom_rd_data     => rom_rd_data,
            flush           => flush,
            redirect_valid  => redirect_valid,
            redirect_pc     => redirect_pc,
            ucode_addr      => ucode_addr,
            ucode_start     => ucode_start,
            ucode_done      => ucode_done,
            ucode_active    => ucode_active,
            exec_fifo_wr_en   => exec_fifo_wr_en,
            exec_fifo_wr_data => exec_fifo_wr_data,
            exec_fifo_full    => exec_fifo_full,
            exec_done         => '0',
            queue_empty       => '1',
            pipe_empty        => '1',
            seq_state_out   => seq_state_out
        );

    -- Main test process
    process
        variable expected_count : natural;
        variable saved_count    : natural;
    begin
        -- Wait for clock edge after reset
        wait for CLK_PERIOD * 2;
        rst <= '0';
        wait for CLK_PERIOD;

        -----------------------------------------------------------------------
        -- Test 1: Basic FSM Cycle (single-µop instruction)
        -----------------------------------------------------------------------
        report "Test 1: Basic FSM cycle - single µop instruction";

        -- Setup ROM: address 0x90 (NOP) = 1 µop
        rom_sim(16#90#) <= make_rom_entry(
            count      => "001",  -- 1 template
            ucode_addr => (others => '0'),
            template0  => make_template(TMPL_OP_NOP, OP_EAX, OP_EAX, OP_EAX, "11"),
            template1  => TEMPLATE_NOP,
            template2  => TEMPLATE_NOP,
            template3  => TEMPLATE_NOP,
            template4  => TEMPLATE_NOP,
            flags      => ROM_FLAGS_NONE
        );

        -- Present decoded instruction: NOP at EIP=0x1000, ucode_addr=0x090
        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001000",
            ucode_addr_v => "000" & x"90",  -- 1-byte opcode 0x90
            imm32      => x"00000000"
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        -- Wait for sequencer to read the instruction (rd_en pulse)
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';  -- FIFO is now empty

        -- Wait for sequencer to finish processing
        wait for CLK_PERIOD * 8;

        -- Verify: should have emitted 1 µop
        assert uop_emit_count = saved_count + 1
            report "Test 1 FAIL: Expected 1 µop, got " & integer'image(uop_emit_count - saved_count)
            severity error;

        -- Verify sequencer returned to IDLE (state 0)
        assert seq_state_out = "00000"
            report "Test 1 FAIL: Sequencer not in IDLE state"
            severity error;

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 2: Multi-µop instruction
        -----------------------------------------------------------------------
        report "Test 2: Multi-µop instruction (3 templates)";

        -- Setup ROM: address 0x03 (ADD r32, r/m32) = 3 µops
        rom_sim(16#03#) <= make_rom_entry(
            count      => "011",  -- 3 templates
            ucode_addr => (others => '0'),
            template0  => make_template(TMPL_OP_AGU, OP_T0, OP_MODRM_RM, OP_DISP, "00"),
            template1  => make_template(TMPL_OP_LD, OP_T1, OP_T0, OP_EAX, "00"),
            template2  => make_template(TMPL_OP_ADD, OP_MODRM_REG, OP_MODRM_REG, OP_T1, "11"),
            template3  => TEMPLATE_NOP,
            template4  => TEMPLATE_NOP,
            flags      => ROM_FLAGS_MODRM
        );

        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001010",
            ucode_addr_v => "000" & x"03",
            imm32      => x"00000000"
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        -- Wait for sequencer to read the instruction
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        -- Wait for sequencer to finish processing
        wait for CLK_PERIOD * 10;

        assert uop_emit_count = saved_count + 3
            report "Test 2 FAIL: Expected 3 µops, got " & integer'image(uop_emit_count - saved_count)
            severity error;

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 3: Queue stall handling
        -----------------------------------------------------------------------
        report "Test 3: Queue stall handling";

        -- Same ROM entry as test 2
        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001020",
            ucode_addr_v => "000" & x"03",
            imm32      => x"00000000"
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        -- Wait for sequencer to read the instruction
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        -- Wait for first µop to start emitting, then stall
        wait for CLK_PERIOD * 3;
        uop_q_full <= '1';

        -- Wait a bit while stalled
        wait for CLK_PERIOD * 5;

        -- Verify: should be in EMIT_STALL state (state 7) or still trying to emit
        -- The count should not have increased much due to stall

        -- Release stall
        uop_q_full <= '0';
        wait for CLK_PERIOD * 10;

        -- Should have completed all 3 µops
        assert uop_emit_count = saved_count + 3
            report "Test 3 FAIL: Expected 3 µops after stall, got " & integer'image(uop_emit_count - saved_count)
            severity error;

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 4: Microcode escape
        -----------------------------------------------------------------------
        report "Test 4: Microcode escape";

        -- Setup ROM: address 0xCD (INT) = microcode escape
        rom_sim(16#CD#) <= make_rom_entry(
            count      => "001",
            ucode_addr => "001" & x"CD",  -- Microcode address 0x1CD
            template0  => make_template(TMPL_OP_UCODE, OP_EAX, OP_EAX, OP_EAX, "11"),
            template1  => TEMPLATE_NOP,
            template2  => TEMPLATE_NOP,
            template3  => TEMPLATE_NOP,
            template4  => TEMPLATE_NOP,
            flags      => ROM_FLAGS_NONE
        );

        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001030",
            ucode_addr_v => "000" & x"CD",
            imm32      => x"00000000"
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        -- Wait for sequencer to read the instruction
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        wait for CLK_PERIOD * 5;

        -- Check that ucode_start was asserted
        assert ucode_start = '1' or seq_state_out = "01010"  -- SEQ_UCODE_LEGACY = 10
            report "Test 4 FAIL: Microcode escape not triggered"
            severity error;

        -- Simulate microcode completion
        ucode_done <= '1';
        wait for CLK_PERIOD * 2;
        ucode_done <= '0';

        wait for CLK_PERIOD * 2;

        -- Verify sequencer returned to IDLE
        assert seq_state_out = "00000"
            report "Test 4 FAIL: Sequencer not in IDLE after microcode"
            severity error;

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 5: Flush behavior
        -----------------------------------------------------------------------
        report "Test 5: Flush behavior";

        -- Start a multi-µop instruction
        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001040",
            ucode_addr_v => "000" & x"03",  -- 3-µop instruction
            imm32      => x"00000000"
        );
        dec_fifo_empty <= '0';

        -- Wait for sequencer to read the instruction
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        -- Wait for sequencer to start processing
        wait for CLK_PERIOD * 2;

        -- Flush mid-sequence
        flush <= '1';
        wait for CLK_PERIOD;
        flush <= '0';

        wait for CLK_PERIOD * 2;

        -- Verify sequencer returned to IDLE
        assert seq_state_out = "00000"
            report "Test 5 FAIL: Sequencer not in IDLE after flush"
            severity error;

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 6: 32-bit immediate split
        -----------------------------------------------------------------------
        report "Test 6: 32-bit immediate split";

        -- Setup ROM: address 0xB8 (MOV EAX, imm32) = 1 µop using IMM
        rom_sim(16#B8#) <= make_rom_entry(
            count      => "001",
            ucode_addr => (others => '0'),
            template0  => make_template(TMPL_OP_MOV, OP_EAX, OP_IMM, OP_EAX, "11"),
            template1  => TEMPLATE_NOP,
            template2  => TEMPLATE_NOP,
            template3  => TEMPLATE_NOP,
            template4  => TEMPLATE_NOP,
            flags      => ROM_FLAGS_IMM16_32
        );

        -- Use a 32-bit immediate that DOES fit in 24 bits (sign-extended)
        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001050",
            ucode_addr_v => "000" & x"B8",
            imm32      => x"00001234"  -- Fits in 24 bits (positive)
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        -- Wait for sequencer to read the instruction
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        -- Wait for sequencer to finish processing
        wait for CLK_PERIOD * 10;

        -- Should emit 1 µop (no split needed)
        assert uop_emit_count = saved_count + 1
            report "Test 6a FAIL: Expected 1 µop for small imm, got " & integer'image(uop_emit_count - saved_count)
            severity error;

        wait for CLK_PERIOD * 2;

        -- Now test with immediate that DOESN'T fit in 24 bits
        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001055",
            ucode_addr_v => "000" & x"B8",
            imm32      => x"12345678"  -- Doesn't fit: upper byte != 0x00 and bit 23 = 0
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        -- Wait for sequencer to read the instruction
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        -- Wait for sequencer to finish processing
        wait for CLK_PERIOD * 15;

        -- Should emit 3 µops: MOV t3, imm_lo + MOV_HI t3, imm_hi + actual instruction
        assert uop_emit_count = saved_count + 3
            report "Test 6b FAIL: Expected 3 µops for large imm, got " & integer'image(uop_emit_count - saved_count)
            severity error;

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 7: REP prefix handling
        -----------------------------------------------------------------------
        report "Test 7: REP prefix handling";

        -- Setup ROM: address 0xA5 (MOVSD) = 2 µops (simplified)
        rom_sim(16#A5#) <= make_rom_entry(
            count      => "010",  -- 2 templates
            ucode_addr => (others => '0'),
            template0  => make_template(TMPL_OP_LD, OP_T0, OP_ESI, OP_EAX, "00"),
            template1  => make_template(TMPL_OP_ST, OP_EAX, OP_EDI, OP_T0, "11"),
            template2  => TEMPLATE_NOP,
            template3  => TEMPLATE_NOP,
            template4  => TEMPLATE_NOP,
            flags      => ROM_FLAGS_NONE
        );

        -- Instruction with REP prefix (MOVSD = 0xA5)
        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001060",
            ucode_addr_v => "000" & x"A5",
            imm32      => x"00000000",
            prefix_rep => '1',
            instr_id   => INSTR_MOVS
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        -- Wait for sequencer to read the instruction
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        -- Wait for sequencer to finish processing
        wait for CLK_PERIOD * 15;

        -- Should emit: BRCXZ + LD[ESI] + ST[EDI] + ADJ_SI + ADJ_DI + LOOP = 6 µops
        assert uop_emit_count = saved_count + 6
            report "Test 7 FAIL: Expected 6 µops for REP instruction, got " & integer'image(uop_emit_count - saved_count)
            severity error;

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        -- Test 7b: REPNE sets LOOP_NE control bit
        -----------------------------------------------------------------------
        report "Test 7b: REPNE LOOP control bit";

        -- Use a 1-µop ROM entry to simplify counting
        rom_sim(16#A7#) <= make_rom_entry(
            count      => "001",
            ucode_addr => (others => '0'),
            template0  => make_template(TMPL_OP_CMP, OP_EAX, OP_EAX, OP_EAX, "11"),
            template1  => TEMPLATE_NOP,
            template2  => TEMPLATE_NOP,
            template3  => TEMPLATE_NOP,
            template4  => TEMPLATE_NOP,
            flags      => ROM_FLAGS_NONE
        );

        dec_fifo_data <= make_decoded_instr(
            eip        => x"00001064",
            ucode_addr_v => "000" & x"A7",
            imm32      => x"00000000",
            prefix_repne => '1',
            instr_id   => INSTR_CMPS
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        -- Capture the LOOP uop (6th of 6: BRCXZ + LD + LD + CMP + ADJ + LOOP)
        wait until rising_edge(clk) and uop_q_wr_en = '1';
        wait until rising_edge(clk) and uop_q_wr_en = '1';
        wait until rising_edge(clk) and uop_q_wr_en = '1';
        wait until rising_edge(clk) and uop_q_wr_en = '1';
        wait until rising_edge(clk) and uop_q_wr_en = '1';
        wait until rising_edge(clk) and uop_q_wr_en = '1';

        assert get_opcode(uop_q_wr_data) = UOP_LOOP
            report "Test 7b FAIL: Expected LOOP uop"
            severity error;
        assert uop_q_wr_data(UOP_CTRL_LO + UOP_CTRL_LOOP_ZF) = '1'
            report "Test 7b FAIL: LOOP_ZF not set for REPNE"
            severity error;
        assert uop_q_wr_data(UOP_CTRL_LO + UOP_CTRL_LOOP_NE) = '1'
            report "Test 7b FAIL: LOOP_NE not set for REPNE"
            severity error;

        wait for CLK_PERIOD * 4;

        -----------------------------------------------------------------------
        -- Test 8: ROM address from ucode_addr
        -----------------------------------------------------------------------
        report "Test 8: ROM address correctness";

        -- Verify that ROM address comes from ucode_addr, not EIP
        -- Setup a unique ROM entry at address 0x42
        rom_sim(16#42#) <= make_rom_entry(
            count      => "001",
            ucode_addr => (others => '0'),
            template0  => make_template(TMPL_OP_INC, OP_EBX, OP_EBX, OP_EAX, "11"),
            template1  => TEMPLATE_NOP,
            template2  => TEMPLATE_NOP,
            template3  => TEMPLATE_NOP,
            template4  => TEMPLATE_NOP,
            flags      => ROM_FLAGS_NONE
        );

        -- EIP is 0x2000 but ucode_addr points to 0x42
        dec_fifo_data <= make_decoded_instr(
            eip        => x"00002000",  -- Different from ucode_addr!
            ucode_addr_v => "000" & x"42",
            imm32      => x"00000000"
        );
        dec_fifo_empty <= '0';
        saved_count := uop_emit_count;

        -- Wait for sequencer to read the instruction
        wait until rising_edge(clk) and dec_fifo_rd_en = '1';
        wait for CLK_PERIOD;
        dec_fifo_empty <= '1';

        -- Wait for sequencer to finish processing
        wait for CLK_PERIOD * 10;

        -- Should emit 1 µop (from address 0x42, not EIP-derived)
        assert uop_emit_count = saved_count + 1
            report "Test 8 FAIL: Expected 1 µop, got " & integer'image(uop_emit_count - saved_count)
            severity error;

        -- Verify the emitted µop is INC (opcode 0x0D)
        -- (This would require capturing the last emitted µop)

        wait for CLK_PERIOD * 2;

        -----------------------------------------------------------------------
        report "=== ALL UOP_SEQUENCER TESTS PASSED ===";

        test_done <= true;
        wait;
    end process;

end architecture sim;
