-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- Testbench for FPU Execution State Machine (fpu_pipe)
-- Tests major FSM paths: arithmetic, memory load/store, FXCH, constant load

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pkg_types.all;
use work.uop_pkg.all;
use work.fpu_ucode_pkg.all;

entity tb_fpu_pipe is
end entity tb_fpu_pipe;

architecture tb of tb_fpu_pipe is

    constant CLK_PERIOD : time := 10 ns;

    -- DUT signals
    signal clk              : std_logic := '0';
    signal rst              : std_logic := '1';
    signal fpu_op_valid     : std_logic := '0';
    signal fpu_opcode       : std_logic_vector(7 downto 0) := (others => '0');
    signal fpu_imm          : std_logic_vector(31 downto 0) := (others => '0');
    signal exec_pc          : word_t := (others => '0');
    signal fpu_eff_addr     : word_t := (others => '0');

    -- FPU register file interface
    signal fpu_resp         : fpu_resp_t := FPU_RESP_RESET;
    signal fpu_cmd          : fpu_cmd_t := FPU_CMD_RESET;

    -- FPU ALU interface
    signal fpu_alu_result   : fpu_alu_result_t := FPU_ALU_RESULT_ZERO;
    signal fpu_alu_op       : fpu_alu_op_t := FPU_OP_NOP;
    signal fpu_alu_a        : fpu_reg_t := (others => '0');
    signal fpu_alu_b        : fpu_reg_t := (others => '0');

    -- FPU sequencer interface
    signal fpu_seq_done     : std_logic := '0';
    signal fpu_seq_output   : fpu_reg_t := (others => '0');
    signal fpu_seq_start    : std_logic;
    signal fpu_seq_opcode   : std_logic_vector(7 downto 0);

    -- AXI memory interface
    signal ar_for_fpu       : std_logic := '0';
    signal aw_for_fpu       : std_logic := '0';
    signal axi_rdata        : word_t := (others => '0');
    signal axi_rvalid       : std_logic := '0';
    signal axi_bvalid       : std_logic := '0';

    -- FPU memory requests
    signal fpu_mem_rd_req   : std_logic;
    signal fpu_mem_wr_req   : std_logic;
    signal fpu_mem_addr     : word_t;
    signal fpu_mem_wr_data  : word_t;

    -- GPR interface
    signal rf_rd_data_a     : word_t := (others => '0');
    signal rf_eflags_out    : word_t := (others => '0');
    signal fpu_gpr_rd_req   : std_logic;
    signal fpu_gpr_wr_en    : std_logic;
    signal fpu_gpr_wr_data  : word_t;

    -- EFLAGS write
    signal fpu_eflags_wr_en   : std_logic;
    signal fpu_eflags_wr_data : word_t;

    -- FPU addsub interface
    signal fpu_addsub_start  : std_logic;
    signal fpu_addsub_op     : fpu_alu_op_t;
    signal fpu_addsub_done   : std_logic := '0';
    signal fpu_addsub_result : fpu_alu_result_t := FPU_ALU_RESULT_ZERO;

    -- Status
    signal fpu_stall        : std_logic;
    signal fpu_is_idle      : std_logic;

    signal test_running     : boolean := true;

    ---------------------------------------------------------------------------
    -- FPU register file model (sole driver: regfile_model process)
    ---------------------------------------------------------------------------
    type fpu_regfile_t is array(0 to 7) of fpu_reg_t;
    signal model_regs : fpu_regfile_t := (others => (others => '0'));
    signal model_top  : unsigned(2 downto 0) := "000";

    -- Preload interface (driven by stim, consumed by regfile_model)
    signal preload_regs : fpu_regfile_t := (others => (others => '0'));
    signal preload_top  : unsigned(2 downto 0) := "000";
    signal preload_en   : std_logic := '0';

    ---------------------------------------------------------------------------
    -- AXI memory model (256 bytes, sole driver: axi_model process)
    ---------------------------------------------------------------------------
    type mem_array_t is array(0 to 63) of word_t;
    signal mem : mem_array_t := (others => (others => '0'));

    -- Memory preload interface (driven by stim, consumed by axi_model)
    signal mem_preload_idx  : natural range 0 to 63 := 0;
    signal mem_preload_data : word_t := (others => '0');
    signal mem_preload_en   : std_logic := '0';

    -- AXI read state
    signal axi_rd_pending : std_logic := '0';
    signal axi_rd_addr    : unsigned(7 downto 0) := (others => '0');

    -- AXI write state
    signal axi_wr_pending : std_logic := '0';
    signal axi_wr_addr    : unsigned(7 downto 0) := (others => '0');
    signal axi_wr_data_r  : word_t := (others => '0');

begin

    -- Clock generation
    clk <= not clk after CLK_PERIOD/2 when test_running else '0';

    -- DUT instantiation
    dut: entity work.fpu_pipe
        port map (
            clk              => clk,
            rst              => rst,
            fpu_op_valid     => fpu_op_valid,
            fpu_opcode       => fpu_opcode,
            fpu_imm          => fpu_imm,
            exec_pc          => exec_pc,
            fpu_eff_addr     => fpu_eff_addr,
            fpu_resp         => fpu_resp,
            fpu_cmd          => fpu_cmd,
            fpu_alu_result   => fpu_alu_result,
            fpu_alu_op       => fpu_alu_op,
            fpu_alu_a        => fpu_alu_a,
            fpu_alu_b        => fpu_alu_b,
            fpu_seq_done     => fpu_seq_done,
            fpu_seq_output   => fpu_seq_output,
            fpu_seq_start    => fpu_seq_start,
            fpu_seq_opcode   => fpu_seq_opcode,
            ar_for_fpu       => ar_for_fpu,
            aw_for_fpu       => aw_for_fpu,
            axi_rdata        => axi_rdata,
            axi_rvalid       => axi_rvalid,
            axi_bvalid       => axi_bvalid,
            fpu_mem_rd_req   => fpu_mem_rd_req,
            fpu_mem_wr_req   => fpu_mem_wr_req,
            fpu_mem_addr     => fpu_mem_addr,
            fpu_mem_wr_data  => fpu_mem_wr_data,
            rf_rd_data_a     => rf_rd_data_a,
            rf_eflags_out    => rf_eflags_out,
            fpu_gpr_rd_req   => fpu_gpr_rd_req,
            fpu_gpr_wr_en    => fpu_gpr_wr_en,
            fpu_gpr_wr_data  => fpu_gpr_wr_data,
            fpu_eflags_wr_en   => fpu_eflags_wr_en,
            fpu_eflags_wr_data => fpu_eflags_wr_data,
            fpu_stall        => fpu_stall,
            fpu_is_idle      => fpu_is_idle,
            fpu_addsub_start  => fpu_addsub_start,
            fpu_addsub_op     => fpu_addsub_op,
            fpu_addsub_done   => fpu_addsub_done,
            fpu_addsub_result => fpu_addsub_result,
            fpu_div_start    => open,
            fpu_div_done     => '0',
            fpu_div_result   => (others => '0'),
            fpu_div_flags    => FPU_EXC_NONE,
            fpu_sqrt_start   => open,
            fpu_sqrt_done    => '0',
            fpu_sqrt_result  => (others => '0'),
            fpu_sqrt_flags   => FPU_EXC_NONE,
            fpu_mul_start    => open,
            fpu_mul_done     => '0',
            fpu_mul_result   => (others => '0'),
            fpu_mul_flags    => FPU_EXC_NONE
        );

    ---------------------------------------------------------------------------
    -- FPU register file behavioral model (sole driver of model_regs/model_top)
    ---------------------------------------------------------------------------
    regfile_model: process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                model_top <= "000";
                model_regs <= (others => (others => '0'));
            elsif preload_en = '1' then
                -- Preload takes priority over DUT writes
                model_regs <= preload_regs;
                model_top <= preload_top;
            else
                -- Handle writes from DUT
                if fpu_cmd.init = '1' then
                    model_top <= "000";
                    model_regs <= (others => (others => '0'));
                end if;
                if fpu_cmd.top_wr_en = '1' then
                    model_top <= unsigned(fpu_cmd.top_wr_data);
                end if;
                if fpu_cmd.reg_wr_en = '1' then
                    model_regs(to_integer(unsigned(fpu_cmd.reg_wr_idx))) <= fpu_cmd.reg_wr_data;
                end if;
            end if;
        end if;
    end process;

    -- Combinational read response from model
    fpu_resp.top <= std_logic_vector(model_top);
    fpu_resp.st0_data <= model_regs(to_integer(model_top));
    fpu_resp.st1_data <= model_regs(to_integer(model_top + 1));
    fpu_resp.reg_rd_data <= model_regs(to_integer(unsigned(fpu_cmd.reg_rd_idx)));
    fpu_resp.cw <= FPU_CW_RESET;
    fpu_resp.sw <= FPU_SW_RESET;
    fpu_resp.tw <= FPU_TW_RESET;
    fpu_resp.error <= '0';
    fpu_resp.accessed <= '0';

    ---------------------------------------------------------------------------
    -- FPU addsub (real entity for multi-cycle ADD/SUB/CMP/FRNDINT)
    ---------------------------------------------------------------------------
    addsub_inst: entity work.fpu_addsub
        port map (
            clk    => clk,
            rst    => rst,
            start  => fpu_addsub_start,
            op     => fpu_addsub_op,
            a      => fpu_alu_a,
            b      => fpu_alu_b,
            rmode  => "00",  -- RNE
            result => fpu_addsub_result,
            done   => fpu_addsub_done,
            busy   => open
        );

    ---------------------------------------------------------------------------
    -- FPU ALU behavioral model (combinational — only ABS/NEG/NOP remain)
    ---------------------------------------------------------------------------
    alu_model: process(fpu_alu_op, fpu_alu_a, fpu_alu_b)
    begin
        fpu_alu_result <= FPU_ALU_RESULT_ZERO;
        case fpu_alu_op is
            when FPU_OP_ABS =>
                fpu_alu_result.value <= '0' & fpu_alu_a(78 downto 0);
            when FPU_OP_NOP =>
                fpu_alu_result.value <= fpu_alu_a;
            when others =>
                fpu_alu_result.value <= fpu_alu_a;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- AXI memory model (sole driver of mem, ar_for_fpu, axi_rdata, etc.)
    ---------------------------------------------------------------------------
    axi_model: process(clk)
        variable addr_idx : natural;
    begin
        if rising_edge(clk) then
            -- Default: clear response signals
            ar_for_fpu <= '0';
            axi_rvalid <= '0';
            aw_for_fpu <= '0';
            axi_bvalid <= '0';

            if rst = '1' then
                axi_rd_pending <= '0';
                axi_wr_pending <= '0';
            else
                -- Memory preload from stim
                if mem_preload_en = '1' then
                    mem(mem_preload_idx) <= mem_preload_data;
                end if;

                -- Read handling: 1-cycle latency
                if fpu_mem_rd_req = '1' and axi_rd_pending = '0' then
                    axi_rd_pending <= '1';
                    axi_rd_addr <= unsigned(fpu_mem_addr(7 downto 0));
                end if;

                if axi_rd_pending = '1' then
                    addr_idx := to_integer(axi_rd_addr(7 downto 2));
                    axi_rdata <= mem(addr_idx);
                    ar_for_fpu <= '1';
                    axi_rvalid <= '1';
                    axi_rd_pending <= '0';
                end if;

                -- Write handling: 1-cycle latency
                if fpu_mem_wr_req = '1' and axi_wr_pending = '0' then
                    axi_wr_pending <= '1';
                    axi_wr_addr <= unsigned(fpu_mem_addr(7 downto 0));
                    axi_wr_data_r <= fpu_mem_wr_data;
                end if;

                if axi_wr_pending = '1' then
                    addr_idx := to_integer(axi_wr_addr(7 downto 2));
                    mem(addr_idx) <= axi_wr_data_r;
                    aw_for_fpu <= '1';
                    axi_bvalid <= '1';
                    axi_wr_pending <= '0';
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Test stimulus
    ---------------------------------------------------------------------------
    stim: process
        -- Helper to wait for FPU idle with timeout
        procedure wait_idle(timeout : time := 1 us) is
        begin
            wait until fpu_is_idle = '1' for timeout;
            assert fpu_is_idle = '1'
                report "Timeout waiting for FPU idle" severity failure;
        end procedure;

        -- Helper to preload FPU register file model (waits 1 cycle for apply)
        procedure preload_fpu(
            top : unsigned(2 downto 0);
            r0, r1, r2, r3, r4, r5, r6, r7 : fpu_reg_t := (others => '0')
        ) is
        begin
            preload_regs(0) <= r0;
            preload_regs(1) <= r1;
            preload_regs(2) <= r2;
            preload_regs(3) <= r3;
            preload_regs(4) <= r4;
            preload_regs(5) <= r5;
            preload_regs(6) <= r6;
            preload_regs(7) <= r7;
            preload_top <= top;
            preload_en <= '1';
            wait until rising_edge(clk);
            preload_en <= '0';
            wait until rising_edge(clk);  -- Let model settle
        end procedure;

        -- Helper to preload one word of AXI memory (waits 1 cycle for apply)
        procedure preload_mem(idx : natural; data : word_t) is
        begin
            mem_preload_idx <= idx;
            mem_preload_data <= data;
            mem_preload_en <= '1';
            wait until rising_edge(clk);
            mem_preload_en <= '0';
            wait until rising_edge(clk);  -- Let model settle
        end procedure;
    begin
        -- Reset
        rst <= '1';
        wait for 50 ns;
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- =====================================================================
        report "=== Test 1: FPU_ARITH register-register (FADD ST(0),ST(1)) ===";
        -- =====================================================================
        -- Pre-load registers: ST(0) = CONST_ONE (1.0), ST(1) = CONST_ONE (1.0)
        preload_fpu("000", r0 => CONST_ONE, r1 => CONST_ONE);

        -- Issue FADD ST(0), ST(1): alu_op=ADD, st_idx=1, pop=0, swap=0, dst_st0=1
        fpu_opcode <= UOP_FPU_ARITH;
        fpu_imm <= make_fpu_imm(
            alu_op     => FPU_ALU_ADD,
            st_idx     => "001",
            pop_count  => "00",
            swap_ops   => '0',
            dst_st0    => '1',
            cmp_eflags => '0',
            mem_size   => "0000",
            subop      => x"00"
        );
        fpu_op_valid <= '1';
        wait until rising_edge(clk);
        fpu_op_valid <= '0';

        -- Wait for completion
        wait_idle;
        wait until rising_edge(clk);  -- Let model update

        -- Check result: 1.0 + 1.0 = 2.0 = x"40008000000000000000"
        assert model_regs(0) = x"40008000000000000000"
            report "Test 1: Expected 2.0, got " & to_hstring(model_regs(0)) severity error;
        report "Test 1: PASS";

        wait for 50 ns;

        -- =====================================================================
        report "=== Test 2: FPU_MEM_RD (FLD m32fp) ===";
        -- =====================================================================
        -- Pre-store 0x3F800000 (1.0f IEEE754) at memory offset 0x10 (word index 4)
        preload_mem(4, x"3F800000");
        preload_fpu("010");  -- TOP=2

        -- Issue FLD m32fp
        fpu_opcode <= UOP_FPU_LD;
        fpu_imm <= make_fpu_imm(
            alu_op     => FPU_ALU_NONE,
            st_idx     => "000",
            pop_count  => "00",
            swap_ops   => '0',
            dst_st0    => '0',
            cmp_eflags => '0',
            mem_size   => FPU_MEM_SIZE_32FP,
            subop      => x"00"
        );
        fpu_eff_addr <= x"00000010";
        fpu_op_valid <= '1';
        wait until rising_edge(clk);
        fpu_op_valid <= '0';

        -- Wait for memory read request
        wait until fpu_mem_rd_req = '1' for 500 ns;
        assert fpu_mem_rd_req = '1'
            report "Test 2: No memory read request" severity error;

        -- Wait for FPU idle (load + convert + push)
        wait_idle(2 us);
        wait until rising_edge(clk);  -- Let model update

        -- Check: TOP should have decremented (push): 2 -> 1
        assert model_top = "001"
            report "Test 2: Expected TOP=1 after push, got " &
                   integer'image(to_integer(model_top)) severity error;

        -- Check: new ST(0) = regs[1] should be float32_to_ext80(0x3F800000) = 1.0 ext80
        assert model_regs(1) = CONST_ONE
            report "Test 2: Expected 1.0 ext80 at ST(0), got " &
                   to_hstring(model_regs(1)) severity error;
        report "Test 2: PASS";

        wait for 50 ns;

        -- =====================================================================
        report "=== Test 3: FPU_MEM_WR (FST m32fp) ===";
        -- =====================================================================
        preload_fpu("000", r0 => CONST_ONE);
        -- Clear target memory location
        preload_mem(8, x"00000000");

        -- Issue FST m32fp to address 0x20
        fpu_opcode <= UOP_FPU_ST;
        fpu_imm <= make_fpu_imm(
            alu_op     => FPU_ALU_NONE,
            st_idx     => "000",
            pop_count  => "00",
            swap_ops   => '0',
            dst_st0    => '0',
            cmp_eflags => '0',
            mem_size   => FPU_MEM_SIZE_32FP,
            subop      => x"00"
        );
        fpu_eff_addr <= x"00000020";
        fpu_op_valid <= '1';
        wait until rising_edge(clk);
        fpu_op_valid <= '0';

        -- Wait for memory write request
        wait until fpu_mem_wr_req = '1' for 500 ns;
        assert fpu_mem_wr_req = '1'
            report "Test 3: No memory write request" severity error;

        -- Wait for completion
        wait_idle(2 us);
        wait until rising_edge(clk);  -- Let model update

        -- Check: memory at offset 0x20 should contain 0x3F800000 (1.0f)
        assert mem(8) = x"3F800000"
            report "Test 3: Expected 0x3F800000 at mem[0x20], got " &
                   to_hstring(mem(8)) severity error;
        report "Test 3: PASS";

        wait for 50 ns;

        -- =====================================================================
        report "=== Test 4: FXCH ST(1) ===";
        -- =====================================================================
        preload_fpu("000", r0 => CONST_ONE, r1 => CONST_ZERO);

        -- Issue FXCH ST(1)
        fpu_opcode <= UOP_FPU_STACK;
        fpu_imm <= make_fpu_imm(
            alu_op     => FPU_ALU_NONE,
            st_idx     => "001",
            pop_count  => "00",
            swap_ops   => '0',
            dst_st0    => '0',
            cmp_eflags => '0',
            mem_size   => "0000",
            subop      => FPU_STK_XCHG
        );
        fpu_op_valid <= '1';
        wait until rising_edge(clk);
        fpu_op_valid <= '0';

        -- Wait for completion (XCHG_SETUP -> XCHG2 -> IDLE)
        wait_idle(1 us);
        wait until rising_edge(clk);  -- Let model update

        -- Check: values should be swapped
        assert model_regs(0) = CONST_ZERO
            report "Test 4: Expected ST(0)=ZERO after FXCH, got " &
                   to_hstring(model_regs(0)) severity error;
        assert model_regs(1) = CONST_ONE
            report "Test 4: Expected ST(1)=ONE after FXCH, got " &
                   to_hstring(model_regs(1)) severity error;
        report "Test 4: PASS";

        wait for 50 ns;

        -- =====================================================================
        report "=== Test 5: FPU_CTRL constant load (FLD1) ===";
        -- =====================================================================
        preload_fpu("011");  -- TOP=3, push goes to phys[2]

        -- Issue FLD1
        fpu_opcode <= UOP_FPU_CTRL;
        fpu_imm <= make_fpu_imm(
            alu_op     => FPU_ALU_NONE,
            st_idx     => "000",
            pop_count  => "00",
            swap_ops   => '0',
            dst_st0    => '0',
            cmp_eflags => '0',
            mem_size   => "0000",
            subop      => FPU_CTRL_FLD1
        );
        fpu_op_valid <= '1';
        wait until rising_edge(clk);
        fpu_op_valid <= '0';

        -- Wait for completion (immediate path: IDLE -> IDLE)
        wait_idle;
        wait until rising_edge(clk);  -- Let model update

        -- Check: TOP decremented from 3 to 2
        assert model_top = "010"
            report "Test 5: Expected TOP=2 after FLD1, got " &
                   integer'image(to_integer(model_top)) severity error;
        -- Check: regs[2] = CONST_ONE
        assert model_regs(2) = CONST_ONE
            report "Test 5: Expected CONST_ONE at new ST(0), got " &
                   to_hstring(model_regs(2)) severity error;
        report "Test 5: PASS";

        wait for 50 ns;

        -- =====================================================================
        report "=== Test 6: FABS latency (no WRITEBACK dead cycle) ===";
        -- =====================================================================
        -- Preload ST(0) with -1.0 (flip sign bit of CONST_ONE)
        preload_fpu("000", r0 => (CONST_ONE xor x"80000000000000000000"));

        -- Issue FABS: alu_op=ABS, dst_st0=1
        fpu_opcode <= UOP_FPU_ARITH;
        fpu_imm <= make_fpu_imm(
            alu_op     => FPU_ALU_ABS,
            st_idx     => "000",
            pop_count  => "00",
            swap_ops   => '0',
            dst_st0    => '1',
            cmp_eflags => '0',
            mem_size   => "0000",
            subop      => x"00"
        );
        fpu_op_valid <= '1';
        wait until rising_edge(clk);  -- Edge 1: dispatch (IDLE -> ARITH_EXEC)
        fpu_op_valid <= '0';
        wait until rising_edge(clk);  -- Edge 2: exec (ARITH_EXEC -> IDLE)
        wait for 1 ps;  -- Let combinational signals settle

        -- After exactly 2 rising edges, FSM should be back in IDLE
        assert fpu_is_idle = '1'
            report "Test 6: FABS should complete in 2 cycles (no WRITEBACK), but fpu_is_idle=0"
            severity error;

        wait until rising_edge(clk);  -- Let fpu_cmd_r propagate to model
        wait until rising_edge(clk);  -- Let model_regs settle

        -- Check result: sign bit should be cleared (positive 1.0)
        assert model_regs(0)(79) = '0'
            report "Test 6: FABS result should have sign bit cleared" severity error;
        assert model_regs(0) = CONST_ONE
            report "Test 6: Expected +1.0 after FABS(-1.0), got " &
                   to_hstring(model_regs(0)) severity error;
        report "Test 6: PASS";

        wait for 50 ns;

        report "=== All tests PASSED ===";
        test_running <= false;
        wait;
    end process;

end architecture tb;
